import Foundation

/// Discover only sends broad topic searches. Viewing records and the ranking
/// derived from them stay on the device, including when Watch is connected.
enum WatchTopic: String, Sendable, CaseIterable, Codable {
    case tech = "Tech", science = "Science", film = "Film", music = "Music", gaming = "Gaming"
    case nature = "Nature", sports = "Sports", travel = "Travel", art = "Art", food = "Food"

    var tag: String {
        switch self {
        case .tech: "technology"
        case .film: "filmmaking"
        default: rawValue.lowercased()
        }
    }

    private var terms: [String] {
        switch self {
        case .tech: ["technology explained", "gadget reviews", "smartphone tips", "software design"]
        case .science: ["space exploration", "science experiments", "physics explained", "engineering projects"]
        case .film: ["short films", "animation behind the scenes", "independent cinema", "filmmaking breakdown"]
        case .music: ["live music sessions", "music production", "concert performances", "piano covers"]
        case .gaming: ["gaming highlights", "game reviews", "indie game showcases", "game development"]
        case .nature: ["wildlife documentary", "ocean life", "nature photography", "national parks"]
        case .sports: ["sports highlights", "basketball highlights", "football highlights", "skateboarding"]
        case .travel: ["cinematic travel", "travel guides", "city walks", "rail journeys"]
        case .art: ["digital art process", "graphic design", "illustration tutorial", "painting landscapes"]
        case .food: ["street food tour", "home cooking", "restaurant kitchen", "baking recipes"]
        }
    }

    func query(_ index: Int) -> String { terms[index % terms.count] }

    func matches(_ video: WatchVideo) -> Bool {
        if let topic = video.topic { return topic == rawValue }
        let words = Set(WatchFeed.words(video))
        return words.contains(tag) || words.contains(rawValue.lowercased()) ||
            terms.joined(separator: " ").split(separator: " ").contains { words.contains(String($0)) }
    }
}

enum WatchFeedBlock: Identifiable, Equatable {
    case video(WatchVideo)
    case shorts([WatchVideo])

    var id: String {
        switch self {
        case .video(let video): video.id
        case .shorts(let videos): "shorts-" + (videos.first?.id ?? "")
        }
    }
}

struct WatchTabletRow: Identifiable {
    let items: [WatchVideo]
    let shelf: Bool
    var id: String { items[0].id }

    static func rows(_ videos: [WatchVideo], columns: Int) -> [Self] {
        let movies = videos.filter { !$0.identifiedShort }
        let clips = videos.filter(\.identifiedShort)
        let count = min(3, max(2, columns))
        var rows = [Self]()
        var offset = 0
        func shelf() {
            let next = Array(clips.dropFirst(offset).prefix(12))
            if !next.isEmpty { rows.append(.init(items: next, shelf: true)); offset += next.count }
        }
        for index in stride(from: 0, to: movies.count, by: count) {
            rows.append(.init(items: Array(movies.dropFirst(index).prefix(count)), shelf: false))
            if index % 12 == 0 { shelf() }
        }
        while offset < clips.count { shelf() }
        return rows
    }
}

struct WatchFeed {
    let topic: WatchTopic?
    let round: Int
    let history: [WatchRecord]
    let watched: Set<String>
    let finished: Set<String>
    let previous: Set<String>
    let available: [WatchTopic]

    init(topic: WatchTopic?, round: Int, history: [WatchRecord], previous: Set<String> = [],
         available: [WatchTopic] = WatchTopic.allCases, watched: Set<String>? = nil, finished: Set<String>? = nil) {
        self.topic = topic
        self.round = max(0, round) % 1_000_000
        // Keep interest scoring recent without letting older watches surface
        // again as new. The ID sets span the full local profile.
        self.history = Array(history.prefix(24))
        self.watched = watched ?? Set(history.map(\.id))
        self.finished = finished ?? Set(history.filter(\.finished).map(\.id))
        self.previous = previous
        let active = WatchTopic.allCases.filter(available.contains)
        self.available = active.isEmpty ? WatchTopic.allCases : active
    }

    static func words(_ video: WatchVideo) -> [String] {
        video.title.lowercased().split { !$0.isLetter && !$0.isNumber }
            .filter { $0.count >= 4 }.prefix(18).map(String.init)
    }

    var topics: [WatchTopic] {
        if let topic { return [topic] }
        let all = available
        guard all.count > 1 else { return all }
        let recent = history.filter { $0.seconds >= 5 || $0.finished }
        let ordered = all.map { category in
            (category, recent.enumerated().reduce(0) { sum, entry in
                sum + (category.matches(entry.element.video) ? 24 - entry.offset : 0)
            })
        }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
        let primary = ordered.isEmpty ? all[round % all.count] : ordered[round % min(ordered.count, 3)].0
        let alternatives = all.filter { $0 != primary }
        return [primary, alternatives[(round + 1) % alternatives.count]]
    }

    var shortsTopic: WatchTopic {
        let choices = topics
        return choices[round % choices.count]
    }

    /// Rank locally within each source, then interleave. A refresh uses unseen
    /// IDs first and a different rotation even if YouTube returns the same rows.
    func mix(groups: [[WatchVideo]], subscriptions: [WatchVideo], shorts: [WatchVideo],
             excluding: Set<String>, hideFinished: Bool, keepingFirst: String? = nil) -> [WatchVideo] {
        let creators = Set(history.compactMap { $0.video.channelID ?? $0.video.creator })
        let words = Set(history.prefix(8).flatMap { Self.words($0.video) })
        var seen = excluding
        if hideFinished { seen.formUnion(finished) }
        func score(_ video: WatchVideo) -> Int {
            let familiar = (video.channelID ?? video.creator).map(creators.contains) ?? false
            return (familiar ? 5 : 0) + min(5, words.intersection(Self.words(video)).count * 2)
                - (previous.contains(video.id) ? 30 : 0) - (watched.contains(video.id) ? 12 : 0)
        }
        func ranked(_ videos: [WatchVideo]) -> [WatchVideo] {
            let entries = WatchVideo.unique(videos, showShorts: true).filter { !seen.contains($0.id) }
            guard !entries.isEmpty else { return [] }
            let offset = (round * 7) % entries.count
            let rotated = Array(entries[offset...]) + entries[..<offset]
            let values = rotated.map { ($0, score($0)) }
            return values.sorted { $0.1 > $1.1 }.map(\.0)
        }
        var lanes = groups.map { ranked($0.filter { !$0.identifiedShort }) }
        if !subscriptions.isEmpty {
            lanes.insert(ranked(subscriptions.filter { !$0.identifiedShort }), at: 0)
        }
        var regular = [WatchVideo]()
        for index in 0..<(lanes.map(\.count).max() ?? 0) {
            for lane in lanes where index < lane.count {
                let video = lane[index]
                if seen.insert(video.id).inserted { regular.append(video) }
            }
        }
        // Keep a visible card under the user's finger as later sources finish.
        // Only move an eligible result, never restore an excluded item.
        if let keepingFirst, let index = regular.firstIndex(where: { $0.id == keepingFirst }), index > 0 {
            let first = regular.remove(at: index)
            regular.insert(first, at: 0)
        }
        let vertical = ranked((shorts + subscriptions).filter(\.identifiedShort))
        func freshFirst(_ videos: [WatchVideo]) -> [WatchVideo] {
            let fresh = videos.filter { !watched.contains($0.id) }
            if fresh.count >= 12 { return Array(fresh.prefix(12)) }
            return fresh + videos.filter { watched.contains($0.id) }.prefix(12 - fresh.count)
        }
        return freshFirst(regular) + freshFirst(vertical)
    }

    /// Discover groups exactly four Shorts after two full-size videos, then
    /// every three. Keep the tail in the inventory for the next page.
    static func blocks(_ rows: [WatchVideo], requireFour: Bool) -> [WatchFeedBlock] {
        let shorts = rows.filter(\.identifiedShort)
        let regular = rows.filter { !$0.identifiedShort }
        var result = [WatchFeedBlock]()
        var offset = 0
        func addShelf() {
            guard offset < shorts.count, !requireFour || shorts.count - offset >= 4 else { return }
            let end = min(offset + 4, shorts.count)
            result.append(.shorts(Array(shorts[offset..<end])))
            offset = end
        }
        for (index, item) in regular.enumerated() {
            result.append(.video(item))
            if index % 3 == 1 { addShelf() }
        }
        while offset < shorts.count && (!requireFour || shorts.count - offset >= 4) { addShelf() }
        return result
    }
}
