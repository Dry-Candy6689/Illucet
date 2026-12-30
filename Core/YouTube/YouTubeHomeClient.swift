import Foundation
import YouTubeKit

/// A separate website account enabled only by an explicit YouTubeKit connection.
/// Keep the credentials out of SwiftUI state, preferences and feed models.
struct HomeSession: Codable, Sendable, CustomReflectable {
    let id: UUID
    private let cookies: [YouTubeAccountCookie]
    // Optional for earlier test sessions. Permissions belong to one connection.
    var personalSearch: Bool?
    var savePlays: Bool?
    var identity: HomeIdentity?

    init(cookies: [YouTubeAccountCookie], now: Date = .now) throws {
        id = UUID()
        self.cookies = try Self.scoped(cookies, now: now)
    }

    var customMirror: Mirror { Mirror(self, children: [:]) }

    private static func scoped(_ cookies: [YouTubeAccountCookie], now: Date) throws -> [YouTubeAccountCookie] {
        let selected = cookies.filter {
            ($0.domain == ".youtube.com" || $0.domain == "www.youtube.com") && $0.path == "/"
        }
        let valid = try YouTubeAccountCookie.validated(selected, now: now)
        // Never send paths or accounts from another site. Ambiguous session
        // credentials must be resolved in the browser, not by array order.
        guard valid.filter({ $0.name == "SAPISID" && $0.secure }).count == 1,
              valid.filter({ $0.name == "SAPISID" }).count == 1 else { throw AccountError.invalidSession }
        return valid
    }

    enum Destination: String {
        case browse = "/youtubei/v1/browse"
        case profile = "/youtubei/v1/account/account_menu"
        case search = "/youtubei/v1/search"
        case player = "/youtubei/v1/player"
        case playback = "/api/stats/playback"
        case watchTime = "/api/stats/watchtime"

        var isProgress: Bool { self == .playback || self == .watchTime }
    }

    func authenticated(_ request: URLRequest, to destination: Destination = .browse,
                       now: Date = .now) throws -> URLRequest {
        guard let url = request.url, url.scheme == "https", url.host == "www.youtube.com",
              url.port == nil, url.user == nil, url.password == nil, url.fragment == nil,
              url.path(percentEncoded: true) == destination.rawValue,
              request.httpMethod == (destination.isProgress ? "GET" : "POST"),
              (url.query?.isEmpty == false) == destination.isProgress else { throw YouTubeError.invalidResponse }
        if destination == .search && personalSearch != true { throw YouTubeError.denied }
        if (destination.isProgress || destination == .player) && savePlays != true { throw YouTubeError.denied }
        if destination == .browse {
            guard let body = request.httpBody,
                  let values = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                throw YouTubeError.invalidResponse
            }
            switch values["browseId"] as? String {
            case "FEwhat_to_watch", "FEsubscriptions", "FEchannels": break
            case "FEhistory" where savePlays == true: break
            case nil where values["continuation"] is String: break
            default: throw YouTubeError.denied
            }
        }
        let current = try Self.scoped(cookies, now: now)
        let fields = current.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        guard let secure = current.first(where: { $0.name == "SAPISID" }),
              let signature = YouTubeModel().generateSAPISIDHASHForCookies("SAPISID=" + secure.value)
        else { throw AccountError.invalidSession }
        var signed = request
        signed.httpShouldHandleCookies = false
        signed.cachePolicy = .reloadIgnoringLocalCacheData
        signed.timeoutInterval = 10
        signed.setValue(fields, forHTTPHeaderField: "Cookie")
        signed.setValue(signature, forHTTPHeaderField: "Authorization")
        return signed
    }
}

/// Cursors stay in process memory and are discarded when their source changes.
struct YouTubeHomePage: Sendable {
    struct Cursor: Sendable, Equatable, CustomReflectable {
        let visitor: String
        let continuation: String
        var customMirror: Mirror { Mirror(self, children: [:]) }

        init?(visitor: String?, continuation: String?) {
            // YouTubeKit inserts these values into a JSON string.
            func valid(_ value: String) -> Bool {
                (1...32_768).contains(value.utf8.count) && value.utf8.allSatisfy {
                    (33...126).contains($0) && $0 != 34 && $0 != 92
                }
            }
            guard let visitor, let continuation, valid(visitor), valid(continuation) else { return nil }
            self.visitor = visitor
            self.continuation = continuation
        }
    }

    let videos: [WatchVideo]
    let next: Cursor?
}

struct YouTubeHomeClient: Sendable {
    enum Collection: String {
        case home = "FEwhat_to_watch"
        case subscriptions = "FEsubscriptions"
        case channels = "FEchannels"
        case history = "FEhistory"
    }

    // Use the package's request builder and decoders with Illucet's own
    // ephemeral, non-redirecting transport. No URLSession.shared or logger.
    static let live = Self(transport: .isolated(maximumBytes: 8_000_000))
    let transport: YouTubeAPI

    func identity(session: HomeSession) async throws -> HomeIdentity? {
        let headers = YouTubeModel().getHeaders(forType: .userAccountHeaders)
        var base = HeadersList.setHeadersAgentFor(content: headers, data: [:])
        guard let body = base.httpBody,
              let request = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              let context = request["context"] as? [String: Any],
              let client = context["client"] as? [String: Any] else { throw YouTubeError.invalidResponse }
        base.url = URL(string: "https://www.youtube.com/youtubei/v1/account/account_menu")
        base.httpBody = try JSONSerialization.data(withJSONObject: ["context": ["client": client]])
        let signed = try session.authenticated(base, to: .profile)
        try Task.checkCancellation()
        let response = try await transport.send(signed)
        try Task.checkCancellation()
        guard response.response.url == signed.url else { throw YouTubeError.invalidResponse }
        return try HomeIdentity(menu: YouTubeHomePage.verified(response.checked().data))
    }

    static func request(cursor: YouTubeHomePage.Cursor?, collection: Collection = .home) throws -> URLRequest {
        let model = YouTubeModel()
        let headers = model.getHeaders(forType: cursor == nil ? .home : .homeVideosContinuationHeader)
        var request = HeadersList.setHeadersAgentFor(content: headers,
            data: cursor.map { [.visitorData: $0.visitor, .continuation: $0.continuation] } ?? [:])
        // The library appends an empty query even for POST-only calls.
        request.url = URL(string: "https://www.youtube.com/youtubei/v1/browse")
        guard let payload = request.httpBody,
              var body = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              var context = body["context"] as? [String: Any],
              cursor.map({ body["continuation"] as? String == $0.continuation }) ?? (body["browseId"] as? String == "FEwhat_to_watch")
        else { throw YouTubeError.invalidResponse }
        // Leave the account's Restricted Mode and any managed policy alone.
        // The package otherwise hard-codes a user safety preference.
        context.removeValue(forKey: "user")
        body["context"] = context
        if cursor == nil { body["browseId"] = collection.rawValue }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    func browse(_ collection: Collection, session: HomeSession, cursor: YouTubeHomePage.Cursor?) async throws -> Data {
        if collection == .history && (session.savePlays != true || cursor != nil) { throw YouTubeError.denied }
        try Task.checkCancellation()
        let request = try session.authenticated(Self.request(cursor: cursor, collection: collection))
        let response = try await transport.send(request)
        try Task.checkCancellation()
        guard response.response.url == request.url else { throw YouTubeError.invalidResponse }
        return try response.checked().data
    }

    func page(session: HomeSession, cursor: YouTubeHomePage.Cursor?, collection: Collection = .home) async throws -> YouTubeHomePage {
        let data = try await browse(collection, session: session, cursor: cursor)
        return try YouTubeHomePage.read(data, cursor: cursor, collection: collection)
    }
}


/// Bind only to the active channel in the account header. Other menu links
/// can identify unrelated channels or another profile on the same account.
struct HomeIdentity: Codable, Equatable, Sendable {
    let channel: YouTubeChannel
    let handle: String?
    let avatarID: String?

    init?(menu: JSON) {
        let profile = AccountInfosResponse.decodeJSON(json: menu)
        guard !profile.isDisconnected, let title = WatchVideo.safeText(profile.name),
              title.utf8.count <= 512 else { return nil }
        let headers = menu["actions"].arrayValue.prefix(10).compactMap { item -> JSON? in
            let header = item["openPopupAction", "popup", "multiPageMenuRenderer", "header", "activeAccountHeaderRenderer"]
            return header.dictionary != nil ? header : nil
        }
        guard headers.count == 1, let header = headers.first else { return nil }
        let ids = Set(header["manageAccountTitle", "runs"].arrayValue.prefix(8).compactMap {
            $0["navigationEndpoint", "browseEndpoint", "browseId"].string
        }.filter(YouTubeIdentity.isChannel))
        guard ids.count == 1, let id = ids.first else { return nil }
        channel = .init(id: id, title: title)
        handle = WatchVideo.safeText(profile.channelHandle).flatMap {
            $0.hasPrefix("@") && $0.utf8.count <= 360 && !$0.contains("/") ? $0 : nil
        }
        avatarID = profile.avatar.lazy.compactMap { WatchPicture.identifier($0.url.absoluteString) }.first
    }

    var profile: WatchChannelProfile {
        .init(channel: channel, handle: handle, picture: WatchPicture.url(avatarID), likes: nil)
    }
}
