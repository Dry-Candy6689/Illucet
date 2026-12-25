import Foundation

enum WatchCommentOrder: String, CaseIterable, Sendable {
    case top, new
    var label: String { self == .top ? "Top" : "Newest" }
}

struct WatchComment: Codable, Identifiable, Sendable, Equatable {
    let id: String
    var parent: String?
    let author: String
    let text: String
    var likes: Int64?
    var publishedAt: String?
    var creator = false
    var pinned = false
    var avatarID: String?
}

struct WatchDetails: Decodable, Sendable, Equatable {
    var video: WatchVideo
    var likes: Int64?
    var commentCount: Int64?
    var description: String?
    var chapters: [ExtractedChapter] = []
    var comments: [WatchComment] = []
    var commentsAvailable = true

    var threads: [WatchComment] { comments.filter { $0.parent == nil } }
    func replies(to id: String) -> [WatchComment] { comments.filter { $0.parent == id } }

    func valid(for id: String, expanded: Bool, offlineLimit: Int? = nil) -> Bool {
        guard video.id == id, video.valid, chapters.count <= 500, (likes ?? 0) >= 0,
              (commentCount ?? 0) >= 0, (description?.utf8.count ?? 0) <= 20_000,
              comments.count <= min(600, offlineLimit ?? (expanded ? 60 : 24)) else { return false }
        var seen = Set<String>()
        for item in comments {
            guard !item.text.isEmpty, item.text.utf8.count <= 8_000, !item.author.isEmpty,
                  item.author.utf8.count <= 512, (item.likes ?? 0) >= 0,
                  item.id.wholeMatch(of: /[a-zA-Z0-9_.\-]{1,200}/) != nil,
                  item.parent.map(seen.contains) ?? true, seen.insert(item.id).inserted else { return false }
        }
        return true
    }

    /// Detail pages use a canonical watch URL even for Shorts. Preserve the
    /// original thumbnail, source section and known content type across refresh.
    func enriched(_ original: WatchVideo) -> WatchVideo {
        guard original.id == video.id else { return original }
        var merged = video
        merged.isShort = original.isShort || video.isShort
        merged.portrait = original.portrait ?? video.portrait
        merged.topic = original.topic
        merged.genre = video.genre ?? original.genre
        merged.creator = video.creator ?? original.creator
        merged.channelID = video.channelID ?? original.channelID
        merged.handle = video.handle ?? original.handle
        merged.duration = video.duration ?? original.duration
        merged.publishedAt = video.publishedAt ?? original.publishedAt
        merged.views = video.views ?? original.views
        // A music video can be credited to an artist in the feed and to a
        // distributor on the watch page. Keep the displayed channel together
        // with its photo, actions and destination. Never relabel a different ID.
        if let owner = original.channelID, owner != merged.channelID,
           original.avatarID != nil || original.channelPicture != nil {
            merged.channelID = owner
            merged.creator = original.creator
            merged.handle = original.handle
            merged.avatarID = original.avatarID
        }
        if merged.channelID == original.channelID {
            merged.avatarID = original.avatarID ?? merged.avatarID
            merged.channelPicture = original.channelPicture ?? merged.channelPicture
        }
        merged.accountMetadata = original.accountMetadata ?? video.accountMetadata
        return merged
    }
}

enum WatchFormat {
    static func compact(_ count: Int64) -> String {
        count.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
    }

    /// The extractor represents a date without a time as midnight UTC.
    /// Format that calendar day in UTC even when the viewer is west of Greenwich.
    static func uploadDate(_ value: String?, format: Date.FormatStyle) -> String? {
        guard let value, let date = try? Date(value, strategy: .iso8601) else { return nil }
        var style = format
        if value.hasSuffix("T00:00:00Z") { style.timeZone = .gmt }
        return date.formatted(style)
    }

    static func age(_ value: String?, now: Date = .now) -> String? {
        guard let value, let date = try? Date(value, strategy: .iso8601) else { return nil }
        let seconds = max(0, now.timeIntervalSince(date))
        for (unit, suffix) in [(31_536_000.0, "y"), (2_592_000, "mo"), (604_800, "w"),
                               (86_400, "d"), (3_600, "h"), (60, "m")] where seconds >= unit {
            return "\(Int(seconds / unit))\(suffix) ago"
        }
        return "Just now"
    }
}

/// Read-only Return YouTube Dislike estimates. Isolated from all three Google sessions.
actor WatchDislikes {
    static let shared = WatchDislikes()
    private struct Votes: Decodable {
        let id: String
        let dislikes: Int64
        let deleted: Bool?
    }
    private var cache = [String: (count: Int64?, expiry: Date)]()
    private var pending = Set<String>()
    private var requests = [Date]()
    private var retryAfter = Date.distantPast
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 6
        session = URLSession(configuration: config)
    }

    static func decode(_ data: Data, id: String) -> Int64? {
        guard data.count <= 32_768, let votes = try? JSONDecoder().decode(Votes.self, from: data),
              votes.id == id, votes.deleted != true, votes.dislikes >= 0 else { return nil }
        return votes.dislikes
    }

    func count(_ id: String) async -> Int64? {
        guard !Task.isCancelled, YouTubeIdentity.isVideo(id),
              let url = URL(string: "https://returnyoutubedislikeapi.com/votes?videoId=\(id)") else { return nil }
        while pending.contains(id) {
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return nil }
        }
        if let hit = cache[id], hit.expiry > .now { return hit.count }
        let now = Date.now
        requests.removeAll { now.timeIntervalSince($0) > 86_400 }
        guard retryAfter <= now, requests.count < 10_000,
              requests.count < 100 || now.timeIntervalSince(requests[requests.count - 100]) > 60 else { return nil }
        requests.append(now)
        pending.insert(id)
        defer { pending.remove(id) }
        var result: Int64?
        if let (data, response) = try? await session.data(from: url), let http = response as? HTTPURLResponse {
            if http.statusCode == 429 { retryAfter = now.addingTimeInterval(120) }
            if http.statusCode == 200 { result = Self.decode(data, id: id) }
        }
        if !Task.isCancelled {
            cache = cache.filter { $0.value.expiry > now }
            cache[id] = (result, now.addingTimeInterval(result == nil ? 60 : 600))
        }
        return result
    }
}
