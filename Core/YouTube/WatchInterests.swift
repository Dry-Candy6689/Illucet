import Foundation

/// A bounded, portable summary for one local profile. No video IDs, search
/// terms, titles, transport data, timestamps or account details are included.
struct WatchInterests: Codable, Equatable, Sendable {
    struct Weights: Codable, Equatable, Sendable {
        var channels = [String: Int]()
        var topics = [String: Int]()

        var valid: Bool {
            channels.count <= 24 && channels.keys.allSatisfy(YouTubeIdentity.isChannel)
                && channels.values.allSatisfy { (-60...60).contains($0) }
                && topics.keys.allSatisfy { WatchTopic(rawValue: $0) != nil }
                && topics.values.allSatisfy { (1...60).contains($0) }
        }

        mutating func collect(_ record: WatchRecord, scale: Double, skipped: Bool = false) {
            let short = record.video.identifiedShort
            let points = skipped ? -2 : record.finished ? 12 : record.seconds >= (short ? 15 : 60) ? 9 : 4
            let value = Int((Double(points) * scale).rounded())
            if let id = record.video.channelID, YouTubeIdentity.isChannel(id) {
                channels[id, default: 0] += value
            }
            guard value > 0 else { return }
            for topic in WatchTopic.classify(record.video) { topics[topic.rawValue, default: 0] += value }
        }

        mutating func fade(_ amount: Double) {
            func scaled(_ value: Int) -> Int? {
                let number = Int((Double(value) * amount).rounded())
                return number == 0 ? nil : number
            }
            channels = channels.compactMapValues(scaled)
            topics = topics.compactMapValues(scaled)
        }

        mutating func limit() {
            let top = channels.filter { $0.value != 0 }.sorted {
                abs($0.value) == abs($1.value) ? $0.key < $1.key : abs($0.value) > abs($1.value)
            }.prefix(24)
            channels = Dictionary(uniqueKeysWithValues: top.map { ($0.key, max(-60, min(60, $0.value))) })
            topics = topics.mapValues { min(60, $0) }
        }
    }

    private(set) var movies = Weights()
    private(set) var shorts = Weights()
    var valid: Bool { movies.valid && shorts.valid }
    var isEmpty: Bool { self == Self() }

    static func engaged(_ record: WatchRecord) -> Bool {
        record.video.identifiedShort ? record.seconds > 5 : record.seconds >= 5 || record.finished
    }

    func learning(from records: [WatchRecord], suggestions: WatchSuggestionMemory = .init(), now: Date = .now) -> Self {
        var result = valid ? self : Self()
        // An app interruption or a single quick flick says little about a
        // creator. Only repeated, deliberate skips of different clips count.
        let sample = records.prefix(64)
        let skips = sample.filter { suggestions.skipped($0, now: now) }
        let repeated = Set(Dictionary(grouping: skips, by: { $0.video.channelID })
            .compactMap { owner, items in Set(items.map(\.id)).count > 1 ? owner : nil })
        let recent = sample.filter { record in
            if Self.engaged(record) { return true }
            guard let owner = record.video.channelID, repeated.contains(owner) else { return false }
            return suggestions.skipped(record, now: now)
        }
        // New behavior gradually takes precedence over an imported profile.
        let clips = recent.filter { $0.video.identifiedShort }.count
        result.shorts.fade(exp(-Double(clips) / 12))
        result.movies.fade(exp(-Double(recent.count - clips) / 12))
        for (rank, record) in recent.enumerated() {
            let days = max(0, now.timeIntervalSince(record.watchedAt) / 86_400)
            let weight = exp(-Double(rank) / 23 - days / 35)
            if record.video.identifiedShort {
                result.shorts.collect(record, scale: weight, skipped: !Self.engaged(record))
            }
            else { result.movies.collect(record, scale: weight) }
        }
        result.movies.limit()
        result.shorts.limit()
        return result
    }

    func interest(in topic: WatchTopic, short: Bool) -> Int {
        let primary = short ? shorts : movies
        let secondary = short ? movies : shorts
        return primary.topics[topic.rawValue, default: 0] + secondary.topics[topic.rawValue, default: 0] / 2
    }
}

/// Per-profile rotation for recommendations only. An impression delays a
/// repeat of that item, never a whole channel. Never exported with interests.
struct WatchSuggestionMemory: Codable, Equatable, Sendable {
    private struct Impression: Codable, Equatable, Sendable {
        var count: Int
        var shown: Date
        var swiped: Date?

        var delay: TimeInterval {
            switch count {
            case 1: 3_600
            case 2: 86_400
            case 3: 7 * 86_400
            default: 21 * 86_400
            }
        }
    }
    private var impressions = [String: Impression]()
    private static let limit = 256
    private static let retention: TimeInterval = 28 * 86_400

    var valid: Bool {
        impressions.count <= Self.limit && impressions.allSatisfy {
            YouTubeIdentity.isVideo($0.key) && (1...4).contains($0.value.count)
        }
    }
    var isEmpty: Bool { impressions.isEmpty }

    func cooling(_ id: String, now: Date) -> Bool {
        guard let entry = impressions[id] else { return false }
        let elapsed = now.timeIntervalSince(entry.shown)
        return elapsed >= 0 && elapsed < entry.delay
    }

    func skipped(_ record: WatchRecord, now: Date) -> Bool {
        guard record.video.identifiedShort, !record.finished, record.seconds > 0, record.seconds <= 5,
              let swipe = impressions[record.id]?.swiped else { return false }
        return (0...7 * 86_400).contains(now.timeIntervalSince(swipe))
    }

    @discardableResult
    mutating func record(_ ids: Set<String>, swipe: Bool = false, now: Date = .now) -> Bool {
        var changed = false
        for id in ids where YouTubeIdentity.isVideo(id) {
            if cooling(id, now: now) {
                if swipe { impressions[id]?.swiped = now; changed = true }
                continue
            }
            let previous = impressions[id]
            let elapsed = previous.map { now.timeIntervalSince($0.shown) } ?? .infinity
            let recent = elapsed >= 0 && elapsed < Self.retention
            let count = recent ? min(4, (previous?.count ?? 0) + 1) : 1
            impressions[id] = Impression(count: count, shown: now, swiped: swipe ? now : previous?.swiped)
            changed = true
        }
        guard changed else { return false }
        impressions = impressions.filter { (0..<Self.retention).contains(now.timeIntervalSince($0.value.shown)) }
        if impressions.count > Self.limit {
            let oldest = impressions.sorted { $0.value.shown < $1.value.shown }.prefix(impressions.count - Self.limit)
            for key in oldest.map(\.key) { impressions[key] = nil }
        }
        return true
    }

    mutating func forget(_ id: String) -> Bool { impressions.removeValue(forKey: id) != nil }
}
