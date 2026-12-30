import Foundation
import YouTubeKit

/// A continuous portion of a video actually seen in the native player.
struct YouTubeWatchedPortion: Sendable, Equatable {
    let start: Double
    let end: Double
    let finished: Bool

    init?(start: Double, end: Double, finished: Bool = false) {
        guard start.isFinite, end.isFinite, 0 <= start, start < end, end < 7 * 86_400 else { return nil }
        self.start = start
        self.end = end
        self.finished = finished
    }
}

/// In-memory only. Bind server-issued tracking information to a single
/// actively playing video. Do not send extraction or download credentials.
struct YouTubeWatchTime: Sendable, CustomReflectable {
    enum Failure: Error { case identity, status, tracking, response, transport }

    private let playback: URL
    private let watchTime: URL
    private let version: String
    private let nonce: String
    private let duration: Double

    var customMirror: Mirror { Mirror(self, children: [:]) }

    /// Reuse the connected website context. No media URLs, age assertions,
    /// restricted-mode overrides or device identifiers are required.
    static func request(video: String) throws -> (request: URLRequest, version: String) {
        guard YouTubeIdentity.isVideo(video) else { throw Failure.identity }
        var request = try YouTubeHomeClient.request(cursor: nil)
        guard let data = request.httpBody,
              let values = try JSONSerialization.jsonObject(with: data) as? [String:Any],
              let context = values["context"] as? [String:Any],
              var client = context["client"] as? [String:Any],
              client["clientName"] as? String == "WEB",
              let version = client["clientVersion"] as? String, !version.isEmpty else { throw Failure.response }
        client.removeValue(forKey: "mainAppWebInfo")
        request.url = URL(string: "https://www.youtube.com/youtubei/v1/player")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("1", forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(version, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["context":["client":client],"videoId":video])
        request.httpShouldHandleCookies = false
        return (request, version)
    }

    init(response root: JSON, video: String, version: String, length: Double) throws {
        guard root["playabilityStatus","status"].string == "OK" else { throw Failure.status }
        let details = root["videoDetails"]
        guard YouTubeIdentity.isVideo(video), details["videoId"].string == video,
              !details["isLiveContent"].boolValue,
              let seconds = Double(details["lengthSeconds"].stringValue), seconds.isFinite, seconds > 0,
              length.isFinite, length > 0, abs(seconds - length) < max(2, length * 0.002)
        else { throw Failure.identity }
        duration = length
        self.version = version
        let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        nonce = String((0..<16).map { _ in alphabet[Int.random(in: alphabet.indices)] })

        func endpoint(_ field: String, _ destination: HomeSession.Destination) throws -> URL {
            guard let link = root["playbackTracking", field, "baseUrl"].string,
                  link.utf8.count < 16_384, var url = URLComponents(string: link),
                  url.scheme == "https", url.host == "s.youtube.com" || url.host == "www.youtube.com",
                  url.port == nil, url.user == nil, url.password == nil, url.fragment == nil,
                  url.percentEncodedPath == destination.rawValue, let items = url.queryItems, !items.isEmpty,
                  items.filter({ $0.name == "docid" || $0.name == "video_id" }).allSatisfy({ $0.value == video })
            else { throw Failure.tracking }
            // YouTube.js sends authenticated progress to the website origin.
            url.host = "www.youtube.com"
            guard let result = url.url else { throw Failure.tracking }
            return result
        }
        playback = try endpoint("videostatsPlaybackUrl", .playback)
        watchTime = try endpoint("videostatsWatchtimeUrl", .watchTime)
    }

    /// Follow YouTube.js's playback and watchtime flow. An extracted
    /// format is not necessarily the one AVPlayer chose. Do not invent it.
    func request(_ segment: YouTubeWatchedPortion, first: Bool) throws -> URLRequest {
        guard segment.end <= duration + 0.1,
              var url = URLComponents(url: first ? playback : watchTime, resolvingAgainstBaseURL: false)
        else { throw Failure.identity }
        func timestamp(_ seconds: Double) -> String {
            String(format: "%.3f", locale: Locale(identifier:"en_US_POSIX"), min(duration, seconds))
        }
        var fields = ["ver":"2", "c":"web", "cver":version, "cpn":nonce]
        if first {
            fields["cmt"] = timestamp(segment.start)
        } else {
            fields["st"] = timestamp(segment.start)
            fields["et"] = timestamp(segment.end)
            fields["cmt"] = timestamp(segment.end)
            if segment.finished { fields["final"] = "1" }
        }
        var items = (url.queryItems ?? []).filter {
            fields[$0.name] == nil && !["st", "et", "final"].contains($0.name)
        }
        for key in fields.keys.sorted() { items.append(URLQueryItem(name:key, value:fields[key])) }
        url.queryItems = items
        guard let target = url.url else { throw Failure.tracking }
        var request = URLRequest(url:target)
        request.httpShouldHandleCookies = false
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")
        return request
    }
}

extension YouTubeHomeClient {
    func timing(for video: String, length: Double, session: HomeSession) async throws -> YouTubeWatchTime {
        let (base, version) = try YouTubeWatchTime.request(video: video)
        let request = try session.authenticated(base, to: .player)
        try Task.checkCancellation()
        let response = try await transport.send(request)
        try Task.checkCancellation()
        guard response.response.url == request.url else { throw YouTubeError.invalidResponse }
        let root = try YouTubeHomePage.verified(response.checked().data)
        return try YouTubeWatchTime(response:root, video:video, version:version, length:length)
    }

    func record(_ portion: YouTubeWatchedPortion, timing: YouTubeWatchTime,
                first: Bool, session: HomeSession) async throws {
        let request = try session.authenticated(timing.request(portion, first: first),
                                                to: first ? .playback : .watchTime)
        try Task.checkCancellation()
        let reply = try await transport.send(request)
        try Task.checkCancellation()
        guard reply.response.url == request.url, reply.response.statusCode == 204 ||
                (reply.response.statusCode == 200 && reply.data.isEmpty) else { throw YouTubeWatchTime.Failure.transport }
    }
}
