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
    var hasReplies: Bool?

    var valid: Bool {
        !text.isEmpty && text.utf8.count <= 8_000 && !author.isEmpty && author.utf8.count <= 512 &&
            (likes ?? 0) >= 0 && id.wholeMatch(of: /[a-zA-Z0-9_.\-]{1,200}/) != nil
    }
}

struct WatchReplyPage: Decodable, Sendable {
    let id: String
    let parent: String
    let comments: [WatchComment]

    func valid(for video: String, parent expected: String) -> Bool {
        guard id == video, YouTubeIdentity.isVideo(id), parent == expected,
              parent.wholeMatch(of: /[a-zA-Z0-9_.\-]{1,200}/) != nil, comments.count <= 8 else { return false }
        var seen = Set([parent])
        return comments.allSatisfy { $0.valid && $0.parent == parent && seen.insert($0.id).inserted }
    }
}

/// One small read after playback starts. The actual continuation stays in
/// the public reader and is never included in the app's page or history.
struct WatchTopPage: Decodable, Sendable {
    let id: String
    let afterTop: String
    let comments: [WatchComment]

    func appending(to first: WatchDetails) -> WatchDetails? {
        guard id == first.video.id, first.hasMoreTop == true, first.commentsAvailable,
              first.valid(for: id, expanded: false), first.comments.last?.id == afterTop,
              comments.count <= 12, comments.allSatisfy({ $0.valid && $0.parent == nil }) else { return nil }
        // Pinned rows may also appear in the next batch.
        var seen = Set(first.comments.map(\.id))
        var page = first
        page.comments += comments.filter { seen.insert($0.id).inserted }
        page.hasMoreTop = nil
        return page
    }
}

struct WatchDetails: Decodable, Sendable, Equatable {
    var video: WatchVideo
    var likes: Int64?
    var commentCount: Int64?
    var description: String?
    var chapters: [ExtractedChapter] = []
    var comments: [WatchComment] = []
    var commentsAvailable = true
    var hasMoreTop: Bool?

    var threads: [WatchComment] { comments.filter { $0.parent == nil } }
    func replies(to id: String) -> [WatchComment] { comments.filter { $0.parent == id } }

    func valid(for id: String, expanded: Bool, commentLimit: Int? = nil) -> Bool {
        guard video.id == id, video.valid, chapters.count <= 500, (likes ?? 0) >= 0,
              (commentCount ?? 0) >= 0, (description?.utf8.count ?? 0) <= 20_000,
              comments.count <= min(600, commentLimit ?? (expanded ? 60 : 24)) else { return false }
        var seen = Set<String>()
        for item in comments {
            guard item.valid, item.parent.map(seen.contains) ?? true, seen.insert(item.id).inserted else { return false }
        }
        return true
    }

    /// Two responses for the same ID can show different titles. They do
    /// not tell us whether this was an edit, localization or an experiment.
    func listingTitle(for original: WatchVideo) -> String? {
        guard original.id == video.id, original.valid, video.valid,
              !original.identifiedShort, !video.identifiedShort,
              let listing = WatchVideo.safeText(original.title),
              let current = WatchVideo.safeText(video.title) else { return nil }
        func normalized(_ text: String) -> String {
            text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let a = normalized(listing), b = normalized(current)
        guard a != b, a != "youtube video", b != "youtube video" else { return nil }
        for (short, full) in [(a, b), (b, a)] {
            if short.hasSuffix("…") || short.hasSuffix("...") {
                let prefix = short.dropLast(short.hasSuffix("…") ? 1 : 3)
                if full.hasPrefix(prefix) { return nil }
            }
        }
        return listing
    }

    /// Store only the independently supplied public fields for a video
    /// opened from a signed-in list. Keep private labels out of history.
    func historyVideo(for original: WatchVideo) -> WatchVideo {
        guard original.accountMetadata == true, original.id == video.id,
              video.accountMetadata != true, video.valid else { return original }
        var result = video
        result.duration = original.duration ?? video.duration
        result.isShort = original.identifiedShort || video.identifiedShort
        return result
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

    static func isNewShort(_ video: WatchVideo, watched: Bool, now: Date = .now, calendar: Calendar = .current) -> Bool {
        guard video.identifiedShort, !watched, let value = video.publishedAt,
              var published = try? Date(value, strategy: .iso8601) else { return false }
        if value.hasSuffix("T00:00:00Z"), video.accountMetadata != true {
            // YouTube may supply just a date. Keep that day in the viewer's
            // calendar instead of shifting it to yesterday west of UTC.
            var utc = calendar
            utc.timeZone = .gmt
            let day = utc.dateComponents([.year, .month, .day], from: published)
            guard let localDate = calendar.date(from: day) else { return false }
            published = localDate
        }
        guard published <= now, let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)) else { return false }
        return published >= yesterday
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
