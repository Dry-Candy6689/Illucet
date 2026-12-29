import Foundation

/// Topic requests use only these broad terms. Viewing records and scores
/// stay on the device, including when Flow is connected.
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
        Self.classify(video).contains(self)
    }

    /// An extra lane for discovery when the strongest interests or the
    /// current video would otherwise produce several pages on one topic.
    var neighbors: [Self] {
        switch self {
        case .tech: [.science, .art]
        case .science: [.tech, .nature]
        case .film: [.art, .music]
        case .music: [.film, .art]
        case .gaming: [.tech, .film]
        case .nature: [.science, .travel]
        case .sports: [.travel, .nature]
        case .travel: [.nature, .food]
        case .art: [.film, .tech]
        case .food: [.travel, .science]
        }
    }

    static func classify(_ video: WatchVideo) -> [Self] {
        if let topic = video.topic.flatMap(Self.init(rawValue:)) { return [topic] }
        return contentTopics(video)
    }

    static func contentTopics(_ video: WatchVideo) -> [Self] {
        if video.genre == .music { return [.music] }
        let text = video.title + " " + (video.creator ?? "")
        let words = Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count >= 3 }.prefix(28).map(String.init))
        return allCases.filter { $0.matches(words) }
    }

    private func matches(_ words: Set<String>) -> Bool {
        if words.contains(tag) || words.contains(rawValue.lowercased()) { return true }
        // Generic terms like "highlights" and "reviews" match unrelated genres.
        let signals: [String] = switch self {
        case .tech: ["iphone", "apple", "android", "pixel", "samsung", "macbook", "ipad", "smartphone", "software", "gadget", "laptop", "smartphones", "computers", "gadgets", "phones", "macos", "ios", "laptops", "hardware", "earbuds", "headphones", "earphones", "coding", "programming", "processor", "bluetooth", "smartwatch", "usb"]
        case .science: ["space", "experiments", "physics", "chemistry", "engineering", "biology", "robotics", "astronomy", "experiment", "rockets", "math", "scientific", "scientists", "scientist", "chemists", "laboratory"]
        case .film: ["films", "movies", "cinema", "animation", "cinematic"]
        case .music: ["concert", "piano", "guitar", "remix", "lyrics", "vocals", "instrumental", "soundtrack", "acoustic", "songs", "album"]
        case .gaming: ["game", "games", "gameplay", "playstation", "xbox", "nintendo", "brawl", "minecraft", "fortnite", "esports", "roblox", "gamers", "gamer", "gaming"]
        case .nature: ["wildlife", "ocean", "animals", "safari", "parks"]
        case .sports: ["football", "basketball", "soccer", "skateboarding", "baseball", "hockey", "tennis", "rugby", "cricket", "nfl", "nba", "nhl", "mlb"]
        case .travel: ["traveling", "travelling", "journey", "tourism", "vacation", "trips"]
        case .art: ["painting", "drawing", "illustration", "sketch", "sculpture"]
        case .food: ["cooking", "restaurant", "kitchen", "baking", "recipe", "recipes"]
        }
        return !words.isDisjoint(with: signals)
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
    var movieColumns: Int?
    var id: String { items[0].id }

    /// Fit the same Home sequence into columns without flattening four
    /// Shorts into one long horizontal rail or moving a shelf to the tail.
    static func home(_ blocks: [WatchFeedBlock], columns: Int) -> [Self] {
        var result = [Self]()
        var row = [WatchVideo]()
        // Reserve the final track widths even if the movies arrive first.
        // A late shelf should not move a video to another column.
        var remaining = WatchFeed.firstShelf
        var capacity = min(remaining, columns)
        func flush() {
            guard !row.isEmpty else { return }
            result.append(.init(items: row, shelf: false, movieColumns: capacity))
            row.removeAll(keepingCapacity: true)
        }
        for block in blocks {
            switch block {
            case .video(let movie):
                row.append(movie)
                remaining -= 1
                if row.count == capacity || remaining == 0 {
                    flush()
                    if remaining == 0 { remaining = WatchFeed.shelfSpacing }
                    capacity = min(remaining, columns)
                }
            case .shorts(let shelf):
                flush()
                result.append(.init(items: shelf, shelf: true))
            }
        }
        flush()
        return result
    }

    static func rows(_ videos: [WatchVideo], columns: Int) -> [Self] {
        let (movies, clips) = WatchFeed.split(videos)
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

/// Plan from the same rows SwiftUI renders. A four-tile shelf is one vertical
/// stop on a phone, as is an entire horizontal rail on an iPad.
struct WatchHomeLayout {
    let rows: [WatchVideo]
    let blocks: [WatchFeedBlock]
    let groups: [WatchTabletRow]
    let columns: Int
    let ordered: [WatchVideo]
    private let locations: [String: (row: Int, offset: Int, movies: Int)]
    private let movieCount: Int
    private let clipCount: Int

    // The player, preview and visible feed all read the same immutable page.
    // A scroll changes the visible IDs, never the way the page is grouped.
    @MainActor final class Cache {
        private var input = [WatchVideo]()
        private var feedback = WatchFeedback()
        private var finished = Set<String>()
        private var requireFour = false
        private var showShorts = true
        private var page: WatchHomeLayout?
        private var clips: [WatchVideo]?

        func layout(_ rows: [WatchVideo], columns: Int, requireFour: Bool, showShorts: Bool = true,
                    feedback: WatchFeedback = .init(), finished: Set<String> = []) -> WatchHomeLayout {
            if let page, page.columns == columns, self.requireFour == requireFour, self.showShorts == showShorts,
               self.feedback == feedback, self.finished == finished, input == rows { return page }
            self.input = rows
            self.feedback = feedback
            self.finished = finished
            self.requireFour = requireFour
            self.showShorts = showShorts
            self.clips = nil
            var shown = rows
            if requireFour && (!feedback.isEmpty || !finished.isEmpty) {
                let filtered = rows.filter { feedback.includes($0) && !finished.contains($0.id) }
                if filtered.count < rows.count { shown = WatchFeed.spaced(filtered) }
            }
            if !showShorts { shown.removeAll(where: \.identifiedShort) }
            let layout = WatchHomeLayout(shown, columns: columns, requireFour: requireFour && showShorts)
            page = layout
            return layout
        }

        func openingClips(in layout: WatchHomeLayout) -> [WatchVideo] {
            if let clips, page?.rows == layout.rows { return clips }
            let available = layout.rows.filter { $0.identifiedShort && feedback.includes($0) }
            let ordered = WatchFeed.arranged(available, short: true)
            if page?.rows == layout.rows { clips = ordered }
            return ordered
        }
    }

    init(_ rows: [WatchVideo], columns: Int, requireFour: Bool) {
        self.columns = columns
        self.rows = rows
        let sequence = requireFour || columns == 1 ? WatchFeed.blocks(rows, requireFour: requireFour) : []
        groups = columns <= 1 ? [] : requireFour ? WatchTabletRow.home(sequence, columns: columns)
            : WatchTabletRow.rows(rows, columns: columns)
        blocks = columns > 1 ? [] : sequence
        var ordered = [WatchVideo]()
        ordered.reserveCapacity(rows.count)
        var locations = [String: (row: Int, offset: Int, movies: Int)]()
        var movies = 0
        func append(_ video: WatchVideo, row: Int, clip: Bool = false) {
            if !clip { movies += 1 }
            if locations[video.id] == nil { locations[video.id] = (row, ordered.count, movies) }
            ordered.append(video)
        }
        for (index, block) in blocks.enumerated() {
            switch block {
            case .video(let movie): append(movie, row: index)
            case .shorts(let clips): for clip in clips { append(clip, row: index, clip: true) }
            }
        }
        for (index, group) in groups.enumerated() {
            for video in group.items { append(video, row: index, clip: group.shelf) }
        }
        self.ordered = ordered
        self.locations = locations
        movieCount = movies
        clipCount = rows.count - movies
    }

    func offsets(of visible: Set<String>) -> [Int] {
        visible.compactMap { locations[$0]?.offset }.sorted()
    }

    struct Window {
        var posters = [WatchVideo]()
        var nextPage = false
        var missingShelf = 0
    }

    func ahead(of visible: Set<String>, path: NetworkPathSnapshot, openings: Int = 0) -> Window {
        guard !visible.isEmpty, path.isSatisfied, !path.isConstrained else { return Window() }
        let count = columns > 1 ? groups.count : blocks.count
        func items(_ index: Int) -> [WatchVideo] {
            if columns > 1 { return groups[index].items }
            switch blocks[index] {
            case .video(let movie): return [movie]
            case .shorts(let clips): return clips
            }
        }
        guard let last = visible.compactMap({ locations[$0]?.row }).max() else { return Window() }
        let remaining = count - last - 1
        let nearEnd = remaining <= (columns > 1 ? 1 : 2)
        guard path.isUnmeteredLocalNetwork else { return Window(nextPage: nearEnd) }
        // Start around halfway through a normal 12-movie page. Any later row
        // also qualifies, including one already on screen as loading finishes.
        let lead = columns > 1 ? 3 : 6
        var window = Window(nextPage: nearEnd || (last > 0 && remaining <= lead))
        // The server may return a long page with only one shelf. Ask for
        // the next group while the current one is still in reach, even
        // when the long-form window is already completely populated.
        let position = visible.compactMap { locations[$0]?.movies }.max() ?? 0
        let target = WatchFeed.homeClipCount(movies: min(movieCount, position + WatchFeed.shelfSpacing + 1))
        if target > clipCount { window.missingShelf = target }
        if openings > 0 {
            // Match the moving player window. Only count complete shelves
            // that are actually shown, and stop at the first full window.
            for index in (last + 1)..<count {
                window.posters += items(index).prefix(openings - window.posters.count)
                if window.posters.count == openings { return window }
            }
            window.nextPage = true
            return window
        }
        for index in (last + 1)..<min(count, last + 1 + lead) {
            let limit = columns > 1 ? columns * 2 : 4
            window.posters += items(index).prefix(min(limit, 10 - window.posters.count))
            if window.posters.count == 10 { break }
        }
        return window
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
    let interests: WatchInterests
    private let suggestions: WatchSuggestionMemory
    private let now: Date

    init(topic: WatchTopic?, round: Int, history: [WatchRecord], previous: Set<String> = [],
         available: [WatchTopic] = WatchTopic.allCases, watched: Set<String>? = nil, finished: Set<String>? = nil,
         seed: WatchInterests = .init(), suggestions: WatchSuggestionMemory = .init(), now: Date = .now) {
        self.topic = topic
        self.round = max(0, round) % 1_000_000
        // Keep interest scoring recent without letting older watches surface
        // again as new. The ID sets span the full local profile.
        self.now = now
        self.suggestions = suggestions
        self.interests = seed.learning(from: history, suggestions: suggestions, now: now)
        self.history = Array(history.prefix(64).filter(WatchInterests.engaged).prefix(24))
        let completed = finished ?? Set(history.filter(\.finished).map(\.id))
        // Keep history and badges truthful without treating a brief opening
        // as a completed recommendation.
        let brief = history.prefix(64).filter { !WatchInterests.engaged($0) && !completed.contains($0.id) }
        self.watched = (watched ?? Set(history.map(\.id))).subtracting(brief.map(\.id))
        self.finished = completed
        self.previous = previous
        let active = WatchTopic.allCases.filter(available.contains)
        self.available = active.isEmpty ? WatchTopic.allCases : active
    }

    // Reposts sometimes have different video IDs. Deduplicate recommendations
    // only, never collections, progress, downloads or explicit search results.
    static func shortKey(_ video: WatchVideo) -> String? {
        guard video.identifiedShort else { return nil }
        let title = video.title.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard title.count >= 15, title.split(separator: " ").contains(where: { !$0.hasPrefix("#") && $0.count > 3 }) else {
            return nil
        }
        let author = video.channelID ?? video.handle?.lowercased() ?? video.creator?.lowercased() ?? ""
        return author + "\n" + title
    }

    static func appending(_ incoming: [WatchVideo], after existing: [WatchVideo], showShorts: Bool) -> [WatchVideo] {
        let rows = WatchVideo.unique(incoming, showShorts: showShorts)
        return existing + distinct(rows, excluding: existing)
    }

    static func distinct(_ rows: [WatchVideo], excluding existing: [WatchVideo] = []) -> [WatchVideo] {
        var ids = Set(existing.map(\.id))
        var seen = Set(existing.compactMap(shortKey))
        return rows.filter { video in
            guard ids.insert(video.id).inserted else { return false }
            guard let key = shortKey(video) else { return true }
            return seen.insert(key).inserted
        }
    }

    private static let maximumShortDuration: Double = 3 * 60

    /// A channel can publish the same clip as two uploads. Require a matching
    /// owner, day and descriptive title, and keep full episodes independently.
    /// This is a presentation check only. Never transfer state between IDs.
    private static func clipEdition(_ video: WatchVideo) -> String? {
        guard let owner = video.channelID, (video.duration ?? 0) <= maximumShortDuration,
              let date = video.publishedAt, date.prefix(10).wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil else { return nil }
        let words = video.title.lowercased().split(whereSeparator: \.isWhitespace).filter { $0 != "#shorts" }
        guard words.count >= 2, words.filter({ !$0.hasPrefix("#") && $0.count >= 4 }).count >= 2 else { return nil }
        return owner + "\n" + date.prefix(10) + "\n" + words.joined(separator: " ")
    }

    static func words(_ video: WatchVideo) -> [String] {
        video.title.lowercased().split { !$0.isLetter && !$0.isNumber }
            .filter { $0.count >= 4 }.prefix(18).map(String.init)
    }

    var topics: [WatchTopic] { suggestedTopics(subscriptions: []) }

    private func preferredTopics(subscriptions: [WatchVideo], short: Bool) -> [WatchTopic] {
        if let topic { return [topic] }
        guard available.count > 1 else { return available }
        // Count creators once per subject so five uploads from one creator
        // don't outweigh the other channels in a subscriptions page.
        var authors = [WatchTopic: Set<String>]()
        for item in subscriptions {
            for topic in WatchTopic.classify(item) {
                authors[topic, default: []].insert(Self.author(item))
            }
        }
        return available.map { topic in
            (topic, interests.interest(in: topic, short: short) + min(6, authors[topic]?.count ?? 0) * 3)
        }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    func suggestedTopics(subscriptions: [WatchVideo], short: Bool = false) -> [WatchTopic] {
        let ranked = preferredTopics(subscriptions: subscriptions, short: short)
        if let favorite = ranked.first {
            guard ranked.count > 1 else { return [favorite] }
            return [favorite, ranked[1 + round % (ranked.count - 1)]]
        }
        let primary = available[round % available.count]
        let alternatives = available.filter { $0 != primary }
        return [primary, alternatives[(round + 1) % alternatives.count]]
    }

    func discoveryTopics(subscriptions: [WatchVideo], short: Bool = false) -> [WatchTopic] {
        let favorites = suggestedTopics(subscriptions: subscriptions, short: short)
        guard topic == nil, favorites.count == 1, let favorite = favorites.first else { return favorites }
        let options = favorite.neighbors.filter(available.contains)
        return options.isEmpty ? favorites : favorites + [options[round % options.count]]
    }

    /// A video audience designation is a content signal. We don't infer the
    /// viewer's age or change what they can open, search for or subscribe to.
    private static func directedAtChildren(_ item: WatchVideo) -> Bool {
        if let known = item.madeForKids { return known }
        let title = " " + item.title.lowercased().split { !$0.isLetter }.joined(separator: " ") + " "
        return [" for kids ", " for toddlers ", " nursery rhymes ", " preschool ", " kids songs ",
                " baby songs ", " for children ", " kindergarten "].contains(where: title.contains)
    }

    /// Browsing one game or seeing an off-topic search hit is weak evidence.
    /// For discovery use stronger signals than a broad tag alone.
    struct Audience {
        let followed: Set<String>
        let subjects: Set<WatchTopic>
        let familiar: Set<String>
        let acceptsFamily: Bool

        init(subscriptions: [WatchVideo], history: [WatchRecord], current: WatchVideo? = nil) {
            let examples = subscriptions + history.map(\.video) + [current].compactMap { $0 }
            followed = Set(subscriptions.map(WatchFeed.author))
            subjects = Set(examples.flatMap(WatchTopic.classify))
            familiar = Set(examples.flatMap(WatchFeed.words).filter { !$0.allSatisfy(\.isNumber) }).subtracting(
                ["games", "gaming", "game", "live", "highlights", "episode", "with", "best", "this", "that",
                 "video", "full", "watch", "official", "from", "what", "your", "more", "shorts"])
            acceptsFamily = examples.contains(where: WatchFeed.directedAtChildren)
        }

        func matches(_ item: WatchVideo, topic: WatchTopic?) -> Bool {
            if followed.contains(WatchFeed.author(item)) { return true }
            if !acceptsFamily && WatchFeed.directedAtChildren(item) { return false }
            guard !subjects.isEmpty, topic != .gaming else { return true }
            let evidence = WatchTopic.contentTopics(item)
            // Sports simulations are tagged as games too. A general gaming
            // interest alone doesn't imply an interest in a particular sport.
            if evidence.contains(.sports) && (evidence.contains(.gaming) || item.topic == WatchTopic.gaming.rawValue) {
                if topic == .sports { return true }
                return subjects.contains(.sports)
            }
            guard evidence.contains(.gaming) else { return true }
            guard subjects.contains(.gaming) else { return false }
            // A broad gaming tag can span unrelated audiences. Prefer a title
            // match, or a new game from a familiar series or a review.
            let words = Set(WatchFeed.words(item))
            return !words.isDisjoint(with: familiar) || !words.isDisjoint(with: ["review", "reviews", "design", "development"])
        }
    }

    var shortsTopic: WatchTopic {
        let choices = suggestedTopics(subscriptions: [], short: true)
        return choices[round % choices.count]
    }

    static func author(_ item: WatchVideo) -> String {
        if let channel = item.channelID { return channel }
        if let name = item.handle ?? item.creator, !name.isEmpty { return "@" + WatchSearchTerm.normalized(name) }
        return "video-" + item.id
    }

    /// Page and shelf boundaries don't reset a creator's distance. After the
    /// minimum gap, a fading penalty still favors equally relevant new voices.
    private struct CreatorSpacing {
        private let minimum: Int
        private var last = [String: Int]()
        private var count = 0

        init(short: Bool, after earlier: [WatchVideo] = []) {
            minimum = short ? 3 : 2
            for video in earlier { record(video) }
        }

        mutating func record(_ item: WatchVideo) {
            last[WatchFeed.author(item)] = count
            count += 1
        }

        func allows(_ item: WatchVideo) -> Bool {
            guard let prior = last[WatchFeed.author(item)] else { return true }
            return count - prior > minimum
        }

        func best(_ candidates: [Int], in items: [WatchVideo], scores: [String: Int]) -> Int? {
            // Sorted input gives stable tie breaking even when scores match.
            var bestIndex: Int?
            var bestScore = Int.min
            for index in candidates {
                let item = items[index]
                let raw = scores[item.id, default: 0]
                if raw <= bestScore { break }
                let penalty = last[WatchFeed.author(item)].map { 24 / max(1, count - $0) } ?? 0
                if raw - penalty > bestScore {
                    bestScore = raw - penalty
                    bestIndex = index
                }
            }
            return bestIndex
        }
    }

    /// Filtering can remove the videos that previously separated two entries.
    /// Preserve rank where possible and never change a queue or playlist.
    static func spaced(_ rows: [WatchVideo]) -> [WatchVideo] {
        let (movies, clips) = split(rows)
        return arranged(movies, short: false) + arranged(clips, short: true)
    }

    /// Classifying an unmarked video can require scanning the title.
    /// Check each item only once when building the scrolling layout.
    fileprivate static func split(_ rows: [WatchVideo]) -> ([WatchVideo], [WatchVideo]) {
        var movies = [WatchVideo]()
        var clips = [WatchVideo]()
        for row in rows {
            if row.identifiedShort { clips.append(row) }
            else { movies.append(row) }
        }
        return (movies, clips)
    }

    static func arranged(_ candidates: [WatchVideo], short: Bool, after earlier: [WatchVideo] = []) -> [WatchVideo] {
        var spacing = CreatorSpacing(short: short, after: earlier)
        // Most pages were already spaced. Walk the prefix without shifting
        // an array or copying its rows every time the player updates.
        var pending = candidates[...]
        while let first = pending.first, spacing.allows(first) {
            spacing.record(first)
            pending = pending.dropFirst()
        }
        guard !pending.isEmpty else { return candidates }
        var result = Array(candidates[..<pending.startIndex])
        result.reserveCapacity(candidates.count)
        while let index = pending.firstIndex(where: spacing.allows) {
            let item = index == pending.startIndex ? pending.removeFirst() : pending.remove(at: index)
            spacing.record(item)
            result.append(item)
        }
        return result
    }

    private func age(_ item: WatchVideo) -> Double? {
        guard let value = item.publishedAt, let date = try? Date(value, strategy: .iso8601) else { return nil }
        return max(0, now.timeIntervalSince(date) / 86_400)
    }

    /// Compare a fresh upload with the median of its creator's own recent
    /// views and likes. Avoid treating a very large channel as a breakout.
    private func breakouts(_ items: [WatchVideo]) -> Set<String> {
        var hits = Set<String>()
        for videos in Dictionary(grouping: items, by: Self.author).values where videos.count >= 3 {
            for short in [false, true] {
                let group = videos.filter { $0.identifiedShort == short }
                func threshold(_ values: [Int64]) -> Double {
                    guard values.count >= 3 else { return .infinity }
                    return max(1, Double(values.sorted()[(values.count - 1) / 2])) * 3
                }
                let views = threshold(group.compactMap(\.views))
                let likes = threshold(group.compactMap(\.rankingLikes))
                for item in group where (age(item) ?? .infinity) <= 14 {
                    if Double(item.views ?? 0) >= max(100, views) || Double(item.rankingLikes ?? 0) >= max(10, likes) {
                        hits.insert(item.id)
                    }
                }
            }
        }
        return hits
    }

    private func watchNext(_ related: [WatchVideo], audience: Audience) -> [WatchVideo] {
        guard topic == nil else { return [] }
        return related.filter { row in
            guard audience.matches(row, topic: nil) else { return false }
            let topics = WatchTopic.classify(row)
            return topics.isEmpty || topics.contains(where: available.contains)
        }
    }

    /// Put public watch-next Shorts in the same statistics request as discovery.
    /// Apply the same topic and audience checks as ranking before merging them.
    func shortCandidates(opening: [WatchVideo], clips: [WatchVideo], following: [WatchVideo],
                         nearby: [WatchVideo], excluding existing: [WatchVideo], feedback: WatchFeedback) -> [WatchVideo] {
        let audience = Audience(subscriptions: following, history: history)
        let extra = watchNext(nearby, audience: audience).filter { $0.identifiedShort && $0.accountMetadata != true }
        let rows = WatchVideo.unique(opening + extra + clips, showShorts: true)
            .filter { $0.identifiedShort && feedback.includes($0) }
        return Self.distinct(rows, excluding: existing)
    }

    /// Fill the next page without pushing the same few creators into every
    /// position. The previous page counts even when a Shorts shelf intervenes.
    func mix(groups: [[WatchVideo]], subscriptions: [WatchVideo], shorts: [WatchVideo],
             excluding: Set<String>, hideFinished: Bool, leadingIDs: [String] = [],
             existing: [WatchVideo] = [], related: [WatchVideo] = [], awaitingShorts: Bool = false,
             leadingClips: [String] = []) -> [WatchVideo] {
        let recent = Set(history.prefix(10).flatMap { Self.words($0.video) })
        let audience = Audience(subscriptions: subscriptions, history: history)
        // Public watch-next cards compete for the same discovery slots.
        // Do not let a single video's sidebar replace the subscription mix.
        let nearby = watchNext(related, audience: audience)
        let contextual = Set(nearby.map(\.id))
        let trending = breakouts(subscriptions + groups.flatMap { $0 })
        let following = Set(subscriptions.map(Self.author))
        let (earlier, previousClips) = Self.split(existing)
        var hidden = excluding.union(existing.map(\.id))
        if hideFinished { hidden.formUnion(finished) }
        func score(_ item: WatchVideo) -> Int {
            let short = item.identifiedShort
            let weights = short ? interests.shorts : interests.movies
            let creator = weights.channels[Self.author(item), default: 0]
            let subjects = WatchTopic.classify(item)
            let taste = subjects.map { interests.interest(in: $0, short: short) }.max() ?? 0
            let days = age(item)
            let fresh = days.map { Int(18 * exp(-$0 / 9)) } ?? 4
            let popular = min(5, Int(log10(1 + Double(item.views ?? 0) / max(1, days ?? 30))))
            let relevance = max(-14, min(10, creator)) + min(8, taste) + min(6, recent.intersection(Self.words(item)).count * 2)
            let watchNext = contextual.contains(item.id) ? 6 : 0
            // A search label alone is weak evidence. Within discovery slots,
            // a subject supported by the title can beat raw popularity.
            let evidence = !following.contains(Self.author(item)) && !audience.subjects.isEmpty &&
                !audience.subjects.isDisjoint(with: item.topic == nil ? subjects : WatchTopic.contentTopics(item))
            return fresh + relevance + popular + watchNext + (evidence ? 8 : 0) + (trending.contains(item.id) ? 26 : 0)
                - (previous.contains(item.id) ? 60 : 0) - (watched.contains(item.id) ? 120 : 0)
        }
        var scores = [String: Int]()
        func ranked(_ rows: [WatchVideo]) -> [WatchVideo] {
            let available = WatchVideo.unique(rows, showShorts: true).filter { !hidden.contains($0.id) }
            guard !available.isEmpty else { return [] }
            let ready = suggestions.isEmpty ? available : available.filter {
                leadingIDs.contains($0.id) || leadingClips.contains($0.id) || !suggestions.cooling($0.id, now: now)
            }
            let pool = ready.isEmpty ? available : ready
            let offset = (round * 7) % pool.count
            let rotated = Array(pool[offset...]) + pool[..<offset]
            return rotated.map { item in
                let value = score(item)
                scores[item.id] = value
                return (item, value)
            }.sorted { $0.1 > $1.1 }.map(\.0)
        }

        // A statistics response may supply a previously unknown channel or
        // audience. Never put a stale, unfiltered copy back into the pool.
        let supplied = Set(shorts.map(\.id))
        let discoveries = (groups.flatMap { $0 }.filter { audience.matches($0, topic: topic) } + nearby)
            .filter { !supplied.contains($0.id) }
        let seenMovies = Set(earlier.compactMap(Self.clipEdition))
        let vertical = (shorts.filter { audience.matches($0, topic: topic) } + subscriptions + discoveries).filter {
            $0.identifiedShort && (seenMovies.isEmpty || Self.clipEdition($0).map(seenMovies.contains) != true)
        }
        var clipIDs = Set(vertical.map(\.id))
        let editions = Set((vertical + previousClips).compactMap(Self.clipEdition))
        // A playlist entry has no aspect ratio. Hold uncertain uploads out
        // of the interim results, including search copies of the same IDs.
        // Duration alone never marks a video as a Short.
        if awaitingShorts {
            for row in subscriptions + discoveries where row.accountMetadata == true &&
                (row.duration ?? 0) <= Self.maximumShortDuration {
                clipIDs.insert(row.id)
            }
        }
        var choices = ranked((subscriptions + discoveries).filter { row in
            guard !row.identifiedShort, !clipIDs.contains(row.id) else { return false }
            return editions.isEmpty || Self.clipEdition(row).map(editions.contains) != true
        })
        var regular = [WatchVideo]()
        var movies = CreatorSpacing(short: false, after: earlier)
        while regular.count < 12 {
            let eligible = choices.indices.filter { movies.allows(choices[$0]) }
            guard !eligible.isEmpty else { break }
            let slot = earlier.count + regular.count
            let preferFollowed = slot % 4 != 3
            // A result already on screen stays under the user's finger.
            let pin = leadingIDs.indices.contains(regular.count)
                ? eligible.first { choices[$0].id == leadingIDs[regular.count] } : nil
            let fresh = eligible.filter { !watched.contains(choices[$0].id) }
            let pick = fresh.isEmpty ? eligible : fresh
            let preferred = pick.filter { following.contains(Self.author(choices[$0])) == preferFollowed }
            let pool = preferred.isEmpty ? pick : preferred
            let index = pin ?? movies.best(pool, in: choices, scores: scores) ?? pool[0]
            let next = choices.remove(at: index)
            movies.record(next)
            regular.append(next)
        }

        let subjects = discoveryTopics(subscriptions: subscriptions, short: true)
        var clips = Self.distinct(ranked(vertical), excluding: previousClips)
        var verticalSpacing = CreatorSpacing(short: true, after: previousClips)
        var selected = [WatchVideo]()
        while selected.count < 12 && !clips.isEmpty {
            let slot = (previousClips.count + selected.count) % 4
            let eligible = clips.indices.filter { verticalSpacing.allows(clips[$0]) }
            guard !eligible.isEmpty else { break }
            let fresh = eligible.filter { !watched.contains(clips[$0].id) }
            let unseen = fresh.isEmpty ? eligible : fresh
            // With real publisher IDs we can guarantee distinct channels.
            // Anonymous hashtag rows only fill a gap after those run out.
            let named = unseen.filter { clips[$0].channelID != nil }
            let pick = named.isEmpty ? unseen : named
            let subscribed = pick.filter { following.contains(Self.author(clips[$0])) }
            let explore = pick.filter { !following.contains(Self.author(clips[$0])) }
            let target = slot < 3 ? subjects.first : subjects.dropFirst().first
            let related = explore.filter { index in target?.matches(clips[index]) == true }
            let preferred = slot < 2 ? subscribed : (related.isEmpty ? explore : related)
            let pool = preferred.isEmpty ? pick : preferred
            // A later ranking pass may fill the next shelf. Preserve an
            // already displayed tile only while it is still eligible.
            let pin = leadingClips.indices.contains(selected.count)
                ? eligible.first { clips[$0].id == leadingClips[selected.count] } : nil
            let next = clips.remove(at: pin ?? verticalSpacing.best(pool, in: clips, scores: scores) ?? pool[0])
            selected.append(next)
            verticalSpacing.record(next)
        }
        return regular + selected
    }

    /// Keep the title search in Related. In All alternate those results
    /// with Home and nearby interests, including when opening a direct link.
    /// Choose an adjacent topic before repeating a single dominant subject.
    func discoveryQuery(for video: WatchVideo, following: [WatchVideo], page: Int) -> WatchTopic {
        let seed = WatchTopic.classify(video).first
        // With no history, stay near the actual video. The rotating guest
        // Home topics are not evidence of a viewer's taste.
        let favorites = preferredTopics(subscriptions: following, short: false)
        var choices = [WatchTopic]()
        let neighbors = seed?.neighbors ?? []
        for item in favorites + neighbors + [seed].compactMap({ $0 })
            where available.contains(item) && !choices.contains(item) && item != seed {
            choices.append(item)
        }
        if !choices.isEmpty {
            return choices[(round + page) % choices.count]
        }
        if let seed, available.contains(seed) { return seed }
        return favorites.first ?? available[round % available.count]
    }

    func movieSuggestions(for video: WatchVideo, related: [WatchVideo], home: [WatchVideo],
                          discovery: [WatchVideo], following: [WatchVideo], after earlier: [WatchVideo]) -> [WatchVideo] {
        let audience = Audience(subscriptions: following, history: history, current: video)
        let current = Set(WatchTopic.classify(video))
        let known = Set(earlier.map(\.id)).union([video.id])
        var seen = known
        let subjects = Set(preferredTopics(subscriptions: following, short: false)).union(current)
        let words = Set((history.prefix(8).map(\.video) + [video]).flatMap(Self.words))
        let outside = discovery.filter { audience.matches($0, topic: topic) }
        let hits = breakouts(outside)
        let ranked = outside.map { item -> (WatchVideo, Int) in
            let matching = !subjects.isDisjoint(with: WatchTopic.classify(item))
            let overlap = min(4, words.intersection(Self.words(item)).count)
            let reach = min(6, Int(log10(1 + Double(max(0, item.views ?? 0)) / max(1, age(item) ?? 30))))
            return (item, (matching ? 4 : 0) + overlap * 2 + reach + (hits.contains(item.id) ? 12 : 0))
        }.sorted { $0.1 > $1.1 }.map(\.0)

        // A title search can repeat the same product or event for pages.
        // Keep its best hits, but give other subjects space between them.
        var contextual = [WatchVideo](), varied = [WatchVideo](), familiar = [WatchVideo]()
        let pool = WatchVideo.withKnownOwners(related + home + ranked, from: following + earlier + [video])
        let exact = Set(related.map(\.id))
        let broader = Set(ranked.map(\.id))
        for item in pool where !item.identifiedShort && item.valid && seen.insert(item.id).inserted {
            guard audience.matches(item, topic: topic) else { continue }
            if exact.contains(item.id) || !current.isDisjoint(with: WatchTopic.classify(item)) {
                contextual.append(item)
            } else if broader.contains(item.id) {
                varied.append(item)
            } else {
                familiar.append(item)
            }
        }
        var result = [WatchVideo]()
        var spacing = CreatorSpacing(short: false, after: earlier.suffix(2).map { $0 })
        func take(_ items: inout [WatchVideo]) -> WatchVideo? {
            guard let index = items.firstIndex(where: spacing.allows) else { return nil }
            return items.remove(at: index)
        }
        // Keep new creators near the top even after a long Home scroll.
        // Previously a large collection could bury all independent results.
        while !contextual.isEmpty || !varied.isEmpty || !familiar.isEmpty {
            let slot = (earlier.count + result.count) % 4
            var item = slot.isMultiple(of: 2) ? take(&contextual) : nil
            if item == nil && slot == 3 { item = take(&familiar) }
            if item == nil { item = take(&varied) ?? take(&familiar) ?? take(&contextual) }
            guard let item else { break }
            result.append(item)
            spacing.record(item)
        }
        return result
    }

    /// Two subscribed creators and one from each discovery topic get
    /// the first chance to fill a shelf. Keep a few backups for empty feeds.
    static func openingCreators(topics: [[WatchVideo]], following: [WatchVideo], turn: Int) -> [WatchVideo] {
        func creators(_ rows: [WatchVideo]) -> [WatchVideo] {
            var seen = Set<String>()
            return rows.filter { row in
                guard let channel = row.channelID, YouTubeIdentity.isChannel(channel) else { return false }
                return seen.insert(channel).inserted
            }
        }
        let subscriptions = creators(following)
        let followed = Set(subscriptions.compactMap(\.channelID))
        let groups = topics.prefix(2).map { group in
            creators(group).filter { !followed.contains($0.channelID ?? "") }
        }.filter { !$0.isEmpty }
        var seeds = [WatchVideo]()
        func add(_ index: Int, from group: [WatchVideo]) {
            guard index < group.count, seeds.count < 8 else { return }
            let candidate = group[(max(0, turn) % group.count + index) % group.count]
            if !seeds.contains(where: { $0.channelID == candidate.channelID }) { seeds.append(candidate) }
        }
        for offset in 0..<8 where seeds.count < 8 {
            if offset < 2 {
                add(2 * offset, from: subscriptions)
                add(2 * offset + 1, from: subscriptions)
            }
            for group in groups { add(offset, from: group) }
        }
        return seeds
    }

    /// Warm the opening row, four portrait posters and one more row of
    /// movies in display order. Never request an incomplete Home shelf.
    static func openingPosters(_ rows: [WatchVideo], columns: Int, requireFour: Bool) -> [WatchVideo] {
        let lead = requireFour ? firstShelf : max(2, min(3, columns))
        var movies = [WatchVideo]()
        var clips = [WatchVideo]()
        for row in rows {
            if row.identifiedShort {
                if clips.count < 4 { clips.append(row) }
            } else if movies.count < lead + 3 { movies.append(row) }
            if movies.count == lead + 3 && clips.count == 4 { break }
        }
        if !requireFour || clips.count == 4 { movies.insert(contentsOf: clips, at: min(lead, movies.count)) }
        return movies
    }

    /// Put the first shelf below two videos and subsequent shelves five
    /// videos apart. Surplus clips remain available to the pager.
    static let firstShelf = 2
    static let shelfSpacing = 5
    static let shelfSize = 4

    static func homeClipCount(movies: Int) -> Int {
        guard movies >= firstShelf else { return 0 }
        return (1 + (movies - firstShelf) / shelfSpacing) * shelfSize
    }

    static func blocks(_ rows: [WatchVideo], requireFour: Bool) -> [WatchFeedBlock] {
        let (regular, shorts) = split(rows)
        var result = [WatchFeedBlock]()
        var offset = 0
        func addShelf() {
            guard offset < shorts.count, !requireFour || shorts.count - offset >= shelfSize else { return }
            let end = min(offset + shelfSize, shorts.count)
            result.append(.shorts(Array(shorts[offset..<end])))
            offset = end
        }
        for (index, item) in regular.enumerated() {
            result.append(.video(item))
            if requireFour ? (index + 1 >= firstShelf && (index + 1 - firstShelf).isMultiple(of: shelfSpacing))
                : index % 3 == 1 { addShelf() }
        }
        // Collections and clips-only results must still expose all entries.
        if !requireFour || regular.isEmpty {
            while offset < shorts.count && (!requireFour || shorts.count - offset >= shelfSize) { addShelf() }
        } else if regular.count < firstShelf {
            addShelf()
        }
        return result
    }
}
