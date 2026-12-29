import Foundation

enum YouTubeError: Error, LocalizedError, Equatable {
    case clientID, signIn, canceled, noChannel, channelChanged, storage, unavailable, invalidResponse, quota, denied
    case playlistUnavailable

    var errorDescription: String? {
        switch self {
        case .clientID: "Enter the iOS OAuth client ID from Google Cloud."
        case .signIn: "Connect your YouTube channel again to continue."
        case .canceled: "Sign-in canceled."
        case .noChannel: "This account needs a YouTube channel. Create one on YouTube, then connect again."
        case .channelChanged: "Reconnect the original YouTube channel before continuing."
        case .storage: "Illucet couldn’t access the device Keychain. Unlock your device and try again."
        case .unavailable: "Can’t reach YouTube. Check your connection and try again."
        case .invalidResponse: "YouTube sent an unexpected response."
        case .quota: "This project has reached its YouTube API limit. Try again later."
        case .denied: "YouTube denied access. Check the project, channel permissions and API settings."
        case .playlistUnavailable: "This channel’s uploads are unavailable."
        }
    }
}

enum YouTubeIdentity {
    static func isVideo(_ value: String) -> Bool { valid(value, count: 11) }
    static func isChannel(_ value: String) -> Bool { value.hasPrefix("UC") && valid(value, count: 24) }

    private static func valid(_ value: String, count: Int) -> Bool {
        value.utf8.count == count && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }

    static func watchURL(_ id: String) -> URL? {
        guard isVideo(id) else { return nil }
        return URL(string: "https://www.youtube.com/watch?v=\(id)")
    }
}

struct YouTubeChannel: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let title: String
}

/// OAuth and Data API requests never inherit the download accounts' cookies or redirects.
private final class NoYouTubeRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct YouTubeReply: Sendable {
    let response: HTTPURLResponse
    let data: Data

    private var reasons: Set<String> {
        struct Failure: Decodable {
            struct Details: Decodable {
                struct Item: Decodable { let reason: String }
                let errors: [Item]
            }
            let error: Details
        }
        guard let failure = try? JSONDecoder().decode(Failure.self, from: data) else { return [] }
        return Set(failure.error.errors.map(\.reason))
    }

    func checked() throws -> Self {
        switch response.statusCode {
        case 200..<300: return self
        case 401: throw YouTubeError.signIn
        case 403, 404, 429:
            let quota = ["quotaExceeded", "dailyLimitExceeded", "rateLimitExceeded", "uploadLimitExceeded"]
            let body = String(decoding: data, as: UTF8.self)
            if response.statusCode == 429 || quota.contains(where: body.contains) { throw YouTubeError.quota }
            if (response.statusCode == 404 && reasons == ["playlistNotFound"]) ||
                (response.statusCode == 403 && reasons == ["playlistItemsNotAccessible"]) {
                throw YouTubeError.playlistUnavailable
            }
            throw YouTubeError.denied
        case 400...499: throw YouTubeError.denied
        default: throw YouTubeError.unavailable
        }
    }

    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        _ = try checked()
        guard let result = try? JSONDecoder().decode(type, from: data) else { throw YouTubeError.invalidResponse }
        return result
    }
}

struct YouTubeAPI: Sendable {
    let send: @Sendable (URLRequest) async throws -> YouTubeReply
    static let live = isolated(maximumBytes: 2_000_000)

    static func isolated(maximumBytes: Int) -> Self {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 50
        let session = URLSession(configuration: config, delegate: NoYouTubeRedirects(), delegateQueue: nil)
        return Self { request in
            do {
                let (bytes, response) = try await session.bytes(for: request)
                guard let http = response as? HTTPURLResponse, http.url == request.url,
                      response.expectedContentLength <= maximumBytes else { throw YouTubeError.invalidResponse }
                var data = Data()
                for try await byte in bytes {
                    guard data.count < maximumBytes else { throw YouTubeError.invalidResponse }
                    data.append(byte)
                }
                return YouTubeReply(response: http, data: data)
            } catch let error as YouTubeError { throw error }
            catch {
                try Task.checkCancellation()
                throw YouTubeError.unavailable
            }
        }
    }

    func resourceRequest(_ resource: String, _ items: [String: String], token: String) throws -> URLRequest {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.googleapis.com"
        components.path = "/youtube/v3/" + resource
        components.queryItems = items.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components.url else { throw YouTubeError.invalidResponse }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    func list<T: Decodable>(_ type: T.Type, _ resource: String, _ items: [String: String], token: String,
                            timeout: TimeInterval? = nil) async throws -> T {
        var request = try resourceRequest(resource, items, token: token)
        if let timeout { request.timeoutInterval = timeout }
        return try await send(request).decode(type)
    }

    func channel(token: String) async throws -> YouTubeChannel {
        struct Channels: Decodable {
            struct Item: Decodable {
                struct Snippet: Decodable { let title: String }
                let id: String
                let snippet: Snippet
            }
            let items: [Item]
        }
        let channels = try await list(Channels.self, "channels", [
            "part": "snippet", "mine": "true", "fields": "items(id,snippet/title)"
        ], token: token)
        guard let item = channels.items.first, channels.items.count == 1,
              YouTubeIdentity.isChannel(item.id), !item.snippet.title.isEmpty else { throw YouTubeError.noChannel }
        return .init(id: item.id, title: item.snippet.title)
    }

    static func form(_ fields: [String: String]) -> Data {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let pairs = fields.sorted { $0.key < $1.key }.map { name, value in
            name + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }
        return Data(pairs.joined(separator: "&").utf8)
    }
}
