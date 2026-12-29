import AuthenticationServices
import Combine
import CryptoKit
import Foundation
import UIKit

enum YouTubePurpose: String, Sendable {
    case upload, watch

    var scopes: [String] {
        let base = "https://www.googleapis.com/auth/youtube."
        return self == .upload ? [base + "readonly", base + "upload"] : [base + "readonly"]
    }
    private static let actionScope = "https://www.googleapis.com/auth/youtube.force-ssl"

    func scopes(actions: Bool) -> [String] {
        self == .watch && actions ? scopes + [Self.actionScope] : scopes
    }

    /// Google can grant either checkbox independently. The actions scope also
    /// covers reads, but an earlier grant must never override a read-only choice.
    func grantedActions(scope: String?, requested: Bool, refreshing: Bool) throws -> Bool {
        guard let scope else {
            // A refresh may omit unchanged scopes. Never infer new write access.
            return self == .watch && requested && refreshing
        }
        let granted = Set(scope.split(whereSeparator: \.isWhitespace).map(String.init))
        let includesActions = self == .watch && granted.contains(Self.actionScope)
        guard includesActions || granted.isSuperset(of: scopes) else { throw YouTubeError.denied }
        return requested && includesActions
    }
}

struct YouTubeOAuthRequest {
    let clientID: String
    let purpose: YouTubePurpose
    let callbackScheme: String
    let actions: Bool
    let verifier = UUID().uuidString + UUID().uuidString
    let state = UUID().uuidString
    var redirect: String { callbackScheme + ":/oauth2redirect" }

    init(clientID: String, purpose: YouTubePurpose, actions: Bool = false) throws {
        let value = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.count < 256,
              value.wholeMatch(of: /[0-9]+(?:-[a-zA-Z0-9_-]+)?\.apps\.googleusercontent\.com/) != nil
        else { throw YouTubeError.clientID }
        self.clientID = value
        self.purpose = purpose
        self.actions = purpose == .watch && actions
        callbackScheme = value.split(separator: ".").reversed().joined(separator: ".")
    }

    var url: URL {
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let fields = [
            "client_id": clientID, "redirect_uri": redirect, "response_type": "code",
            "scope": purpose.scopes(actions: actions).joined(separator: " "), "state": state,
            "code_challenge_method": "S256", "code_challenge": challenge,
            "prompt": "select_account consent", "access_type": "offline"
        ]
        return URL(string: "https://accounts.google.com/o/oauth2/v2/auth?"
                   + String(decoding: YouTubeAPI.form(fields), as: UTF8.self))!
    }

    func code(from callback: URL) throws -> String {
        guard let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              parts.scheme == callbackScheme, parts.host == nil, parts.user == nil,
              parts.fragment == nil, parts.percentEncodedPath == "/oauth2redirect",
              let items = parts.queryItems, !items.contains(where: { $0.name == "error" }),
              items.filter({ $0.name == "state" }).map(\.value) == [state],
              items.filter({ $0.name == "code" }).count == 1,
              let code = items.first(where: { $0.name == "code" })?.value,
              !code.isEmpty, code.utf8.count <= 4096 else { throw YouTubeError.denied }
        return code
    }
}

@MainActor
private final class SignInPresentation: NSObject, ASWebAuthenticationPresentationContextProviding {
    let window: UIWindow
    init(window: UIWindow) { self.window = window }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }
}

@MainActor
final class YouTubeAuthorization: ObservableObject {
    private struct Grant: Codable {
        let id: UUID
        let clientID: String
        let refreshToken: String
        let channel: YouTubeChannel
        var actions: Bool?
    }

    private struct Token: Decodable, Sendable {
        let access_token: String
        let expires_in: Int
        let refresh_token: String?
        let scope: String?
    }

    let purpose: YouTubePurpose
    let api: YouTubeAPI
    let portrait: WatchAccountPortrait?
    private let storage: any AccountSecureStorage
    private var session: ASWebAuthenticationSession?
    private var presentation: SignInPresentation?
    private var grant: Grant?
    /// An opaque, local identity for matching user consent across asynchronous operations.
    var authorizationID: UUID? { grant?.id }
    private var cached: (value: String, expiry: Date)?
    private var refresh: Task<Token, Error>?
    @Published private(set) var channel: YouTubeChannel?
    @Published private(set) var allowsActions = false
    @Published private(set) var connecting = false
    @Published private(set) var storageFailed = false

    init(_ purpose: YouTubePurpose, api: YouTubeAPI = .live, storage: (any AccountSecureStorage)? = nil,
         portraitDirectory: URL? = nil) {
        self.purpose = purpose
        self.api = api
        portrait = purpose == .watch ? WatchAccountPortrait(directory: portraitDirectory) : nil
        self.storage = storage ?? KeychainAccountStorage(
            service: (Bundle.main.bundleIdentifier ?? "com.local.illucet") + ".youtube-oauth." + purpose.rawValue
        )
        reload()
    }

    #if DEBUG && targetEnvironment(simulator)
    /// An isolated presentation fixture. No grant, token or network access.
    static func previewFlowChannel() -> YouTubeAuthorization {
        let account = YouTubeAuthorization(.watch, api: .init(send: { _ in throw YouTubeError.denied }),
                                           storage: PreviewAccountStorage())
        account.channel = .init(id: "UC0000000000000000000000", title: "Sample channel")
        account.allowsActions = true
        return account
    }
    #endif

    func reload() {
        do {
            guard !connecting else { return }
            cached = nil
            refresh?.cancel()
            refresh = nil
            grant = nil
            channel = nil
            allowsActions = false
            if let data = try storage.read(), !data.isEmpty {
                let saved = try JSONDecoder().decode(Grant.self, from: data)
                guard YouTubeIdentity.isChannel(saved.channel.id), !saved.refreshToken.isEmpty,
                      (try? YouTubeOAuthRequest(clientID: saved.clientID, purpose: purpose)) != nil else {
                    throw YouTubeError.storage
                }
                grant = saved
                channel = saved.channel
                allowsActions = purpose == .watch && saved.actions == true
            }
            storageFailed = false
        } catch { storageFailed = true }
        if channel == nil && !storageFailed { portrait?.disconnect() }
        else { portrait?.restore(for: channel?.id) }
    }

    func connect(clientID: String, actions: Bool = false) async throws {
        guard !connecting, !storageFailed else { throw YouTubeError.storage }
        let request = try YouTubeOAuthRequest(clientID: grant?.clientID ?? clientID, purpose: purpose, actions: actions)
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?.keyWindow else { throw YouTubeError.signIn }
        presentation = SignInPresentation(window: window)
        connecting = true
        defer { connecting = false; session = nil; presentation = nil }
        let callback: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: request.url, callback: .customScheme(request.callbackScheme)) {
                url, error in
                if let url { continuation.resume(returning: url) }
                else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                    continuation.resume(throwing: YouTubeError.canceled)
                } else { continuation.resume(throwing: YouTubeError.signIn) }
            }
            session.presentationContextProvider = presentation
            session.prefersEphemeralWebBrowserSession = true
            self.session = session
            if !session.start() { continuation.resume(throwing: YouTubeError.signIn) }
        }
        try await authorize(request, callback: callback)
    }

    func authorize(_ request: YouTubeOAuthRequest, callback: URL) async throws {
        guard request.purpose == purpose else { throw YouTubeError.denied }
        let original = grant
        let (token, allowed) = try await exchange([
            "client_id": request.clientID, "grant_type": "authorization_code",
            "code": try request.code(from: callback), "code_verifier": request.verifier,
            "redirect_uri": request.redirect
        ], actions: request.actions)
        guard let refreshToken = token.refresh_token, !refreshToken.isEmpty else { throw YouTubeError.signIn }
        let owner = try await api.channel(token: token.access_token)
        try Task.checkCancellation()
        guard grant?.id == original?.id, original == nil || original?.channel.id == owner.id else {
            throw YouTubeError.channelChanged
        }
        let saved = Grant(id: UUID(), clientID: request.clientID, refreshToken: refreshToken, channel: owner,
                          actions: allowed)
        do { try storage.write(JSONEncoder().encode(saved)) }
        catch { throw YouTubeError.storage }
        refresh?.cancel()
        refresh = nil
        grant = saved
        if original == nil { portrait?.disconnect() }
        portrait?.restore(for: owner.id)
        channel = owner
        allowsActions = allowed
        cache(token)
    }

    func disconnect() async throws {
        guard !connecting else { throw YouTubeError.signIn }
        guard let grant else { return }
        do { try storage.write(Data()) } catch { throw YouTubeError.storage }
        self.grant = nil
        portrait?.disconnect()
        channel = nil
        allowsActions = false
        refresh?.cancel()
        refresh = nil
        cached = nil
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/revoke")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = YouTubeAPI.form(["token": grant.refreshToken])
        _ = try await api.send(request).checked()
    }

    func accessToken(for channelID: String, renew: Bool = false) async throws -> String {
        guard let grant else { throw YouTubeError.signIn }
        guard channelID == grant.channel.id else { throw YouTubeError.channelChanged }
        if !renew, let cached, cached.expiry > .now { return cached.value }
        if let refresh { return try await refresh.value.access_token }
        let task = Task {
            let (token, allowed) = try await exchange([
                "client_id": grant.clientID, "refresh_token": grant.refreshToken, "grant_type": "refresh_token"
            ], actions: grant.actions == true, refreshing: true)
            guard self.grant?.id == grant.id else { throw YouTubeError.channelChanged }
            if grant.actions == true && !allowed {
                var reduced = grant
                reduced.actions = false
                allowsActions = false
                self.grant = reduced
                cached = nil
                do { try storage.write(JSONEncoder().encode(reduced)) }
                catch { throw YouTubeError.storage }
            }
            cache(token)
            return token
        }
        refresh = task
        defer { if self.grant?.id == grant.id { refresh = nil } }
        return try await task.value.access_token
    }

    private func exchange(_ fields: [String: String], actions: Bool, refreshing: Bool = false) async throws -> (Token, Bool) {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = YouTubeAPI.form(fields)
        let reply = try await api.send(request)
        if reply.response.statusCode == 400 { throw YouTubeError.signIn }
        let token = try reply.decode(Token.self)
        guard !token.access_token.isEmpty, token.expires_in > 0 else { throw YouTubeError.signIn }
        return (token, try purpose.grantedActions(scope: token.scope, requested: actions, refreshing: refreshing))
    }

    /// Recheck both the grant and channel before any user-initiated change.
    func actionToken(owner: String) async throws -> String {
        guard purpose == .watch, allowsActions, let original = grant, !connecting,
              channel?.id == owner else { throw YouTubeError.denied }
        let token = try await accessToken(for: owner)
        guard try await api.channel(token: token).id == owner, original.id == grant?.id,
              allowsActions, !connecting else { throw YouTubeError.channelChanged }
        try Task.checkCancellation()
        return token
    }

    private func cache(_ token: Token) {
        cached = (token.access_token, Date.now.addingTimeInterval(TimeInterval(token.expires_in) - 90))
    }
}
