import SwiftUI

enum WatchSection: String, CaseIterable {
    case discover = "Discover", subscriptions = "Subscriptions", recent = "Recent", saved = "Saved"
    var label: String { self == .discover ? "For you" : rawValue }
}

enum WatchPreviewMode: String, CaseIterable {
    case wifi = "Wi-Fi only", all = "Wi-Fi and cellular", off = "Off"

    func allows(_ path: NetworkPathSnapshot) -> Bool {
        switch self {
        case .off: false
        case .wifi: path.isUnmeteredLocalNetwork
        case .all: path.isSatisfied && !path.isConstrained
        }
    }
}

/// Only one visible movie can play. Keep a poster in place when a creator
/// disallows playback and let the next visible card try. Leaving the viewport
/// permits a fresh attempt after a transient network error.
struct WatchPreviewCandidates {
    private var visible = Set<String>()
    private var unavailable = Set<String>()

    mutating func show(_ id: String, visible shown: Bool) {
        if shown { visible.insert(id) }
        else {
            visible.remove(id)
            unavailable.remove(id)
        }
    }

    mutating func skip(_ id: String) {
        if visible.contains(id) { unavailable.insert(id) }
    }

    func target(in rows: [WatchVideo], skipping: (WatchVideo) -> Bool) -> String? {
        rows.first { visible.contains($0.id) && !unavailable.contains($0.id) && !$0.identifiedShort && !skipping($0) }?.id
    }

    func preparationOrder(in rows: [WatchVideo], first: String?, columns: Int = 1, skipping: (WatchVideo) -> Bool) -> [String] {
        var items = rows.filter { visible.contains($0.id) && !unavailable.contains($0.id) &&
            !$0.identifiedShort && !skipping($0) }.map(\.id)
        if let first, let index = items.firstIndex(of: first) { items.insert(items.remove(at: index), at: 0) }
        return Array(items.prefix(columns == 3 ? 3 : 2))
    }
}

struct WatchSelection: Identifiable {
    let video: WatchVideo
    var collection: [WatchVideo] = []
    var start: Double?
    var comments = false
    var isQueue = false
    var isPlaylist = false
    var nextShortPage = 0
    var offerRestart = false
    var id: String { video.id }

    /// The tapped Short is the start of a session, even halfway through a shelf.
    var initialShorts: [WatchVideo] {
        let clips = collection.filter(\.identifiedShort)
        guard let first = clips.firstIndex(where: { $0.id == id }) else { return [video] + clips }
        return Array(clips[first...])
    }

    func followsList(_ queue: [WatchVideo]) -> Bool {
        isPlaylist || isQueue || queue.contains { $0.id != id }
    }

    /// A deliberate queue wins. Reaching the end of a list never switches
    /// the viewer to a stream of suggested videos.
    func nextForAutoplay(queue: [WatchVideo], suggestions: [WatchVideo], played: Set<String>) -> Self? {
        if let next = queue.first(where: { $0.id != id }) {
            return Self(video: next, collection: queue, isQueue: true)
        }
        if isPlaylist, let index = collection.firstIndex(where: { $0.id == id }),
           collection.indices.contains(index + 1) {
            return Self(video: collection[index + 1], collection: collection, isPlaylist: true)
        }
        guard !isQueue, !isPlaylist, !video.identifiedShort,
              let next = suggestions.first(where: { !$0.identifiedShort && $0.id != id && !played.contains($0.id) })
        else { return nil }
        return Self(video: next, collection: suggestions)
    }
}

struct WatchBrowseRequest: Equatable {
    var section: WatchSection
    var search: String
    var topic: WatchTopic?
    var shorts: Bool
    var personalized: Bool
    var hideFinished: Bool
    var owner: String?
    var available = WatchTopic.allCases
    var includeSubscriptions = true
    var filters = WatchSearchFilters()
    var recommendationFeed: Bool { section == .discover && search.isEmpty }
}

@MainActor
final class WatchBrowser: ObservableObject {
    @Published private(set) var videos = [WatchVideo]()
    @Published private(set) var searchPage = WatchSearchPage()
    @Published private(set) var latest = [WatchVideo]()
    @Published private(set) var loading = false
    @Published private(set) var refreshing = false
    @Published private(set) var more = false
    @Published private(set) var message: String?
    private var request: WatchBrowseRequest?
    private var generation = UUID()
    private var page = 0
    private var cursor: String?
    private var round = WatchBrowser.liveFeed ? 0 : Int.random(in: 0..<500_000)
    private var loaded = false
    private var subscriptions = [WatchVideo]()
    private var subscriptionsOwner: String?

    func isOpening(_ input: WatchBrowseRequest) -> Bool {
        input != request || (!loaded && loading && message == nil)
    }

    func results(for input: WatchBrowseRequest) -> [WatchVideo] {
        request == input ? videos : []
    }

    func load(_ input: WatchBrowseRequest, model: IllucetAppModel, refresh: Bool = false, next: Bool = false) async {
        guard !Task.isCancelled else { return }
        let changed = input != request
        if next && (changed || loading || !more) { return }
        if !refresh && !next && !changed && (loaded || loading) { return }
        let id = UUID()
        generation = id
        refreshing = refresh
        defer { if id == generation { refreshing = false } }
        let previous = refresh && !changed ? Set(videos.map(\.id)) : []
        request = input
        if changed {
            videos = []; searchPage = .init(); latest = []; page = 0; cursor = nil; more = false; loaded = false
        }
        if input.owner != subscriptionsOwner {
            subscriptions = []
            subscriptionsOwner = input.owner
        }
        message = nil
        guard input.section == .discover || input.section == .subscriptions && input.owner != nil else {
            loading = false
            return
        }
        if !input.search.isEmpty && !WatchSearchTerm.allowed(input.search) {
            message = "Enter a YouTube video link or a shorter search."
            loading = false
            return
        }
        if refresh { round += 1 }
        loading = true
        defer { if id == generation { loading = false } }
        let target = next ? page + 1 : 0
        let existing = next ? videos : []
        let library = model.watchLibrary
        let history = input.personalized ? library.history : []
        let mix = WatchFeed(topic: input.topic, round: round + target, history: history, previous: previous,
                            available: input.available, watched: input.personalized ? library.watchedIDs : [],
                            finished: library.finishedIDs)
        do {
            let result: SubscriptionPage
            var canLoadMore = false
            if input.section == .subscriptions, let owner = input.owner {
                let token = try await model.watchAccount.accessToken(for: owner)
                result = try await model.watchAccount.api.subscriptions(token: token, page: next ? cursor : nil)
                canLoadMore = result.next != nil
            } else if model.fixtureMode && !Self.liveFeed && !(Self.liveSearch && !input.search.isEmpty) {
                #if DEBUG
                if Self.liveSample && input.search == "YE7VzlLtp-4" {
                    let rows = try await model.runtime.searchYouTube(input.search, page: 0)
                    result = .init(videos: rows.filter { $0.id == input.search }, next: nil)
                } else {
                    var rows = Self.fixtureRows(round: round, search: input.search, changed: refresh)
                    if !input.search.isEmpty {
                        searchPage = .init()
                        if input.search.lowercased() == "blender", input.filters.kind != "shorts" {
                            searchPage.channels = [.init(id: "UC0123456789012345678901", name: "Blender", handle: "@Blender")]
                        }
                        if let kind = input.filters.kind {
                            rows = rows.filter { kind == "shorts" ? $0.identifiedShort : kind == "videos" && !$0.identifiedShort }
                        }
                    }
                    if input.recommendationFeed, !next, !refresh,
                       ProcessInfo.processInfo.arguments.contains("--ui-watch-feed-stages") {
                        try await Task.sleep(for: .seconds(7))
                        try publishFirstPage(Array(rows.prefix(1)), generation: id, input: input, model: model)
                        try await Task.sleep(for: .seconds(4))
                    }
                    result = .init(videos: rows, next: nil)
                }
                #else
                throw YouTubeError.unavailable
                #endif
            } else if !input.search.isEmpty {
                let found = try await model.runtime.watchResults(input.search, filters: input.filters, page: target)
                try Task.checkCancellation()
                guard id == generation, input.owner == model.watchAccount.channel?.id else { return }
                let before = next ? searchPage.count : 0
                if !next { searchPage = .init(); latest = [] }
                var pageInfo = searchPage
                for channel in found.channels where !pageInfo.channels.contains(where: { $0.id == channel.id }) {
                    pageInfo.channels.append(channel)
                }
                for playlist in found.playlists where !pageInfo.playlists.contains(where: { $0.id == playlist.id }) {
                    pageInfo.playlists.append(playlist)
                }
                searchPage = pageInfo
                var items = found.videos
                if !next, !input.filters.active {
                    try publishFirstPage(WatchVideo.unique(items, showShorts: input.shorts), generation: id, input: input, model: model)
                    loaded = true
                    items = try await enrichSearch(input, rows: items, model: model, generation: id)
                }
                result = .init(videos: items, next: nil)
                canLoadMore = target < 4 && found.count >= 20 && (pageInfo.count > before ||
                    items.contains { item in !existing.contains { $0.id == item.id } })
            } else {
                let rows = try await discover(input, model: model, mix: mix, batch: target, existing: existing,
                    feedback: library.feedback, refresh: refresh, generation: id)
                result = .init(videos: rows, next: nil)
                canLoadMore = target < 19 && !rows.isEmpty
            }
            try Task.checkCancellation()
            guard generation == id, input.owner == model.watchAccount.channel?.id else { return }
            var rows = WatchVideo.unique(existing + result.videos, showShorts: input.shorts)
            if input.section == .subscriptions {
                rows.sort { ($0.publishedAt ?? "") > ($1.publishedAt ?? "") }
            }
            videos = rows
            page = target
            cursor = result.next
            more = canLoadMore && (!input.search.isEmpty || rows.count > existing.count || result.next != nil)
            loaded = true
        } catch {
            guard generation == id, !Task.isCancelled else { return }
            message = (error as? YouTubeError ?? .unavailable).localizedDescription
        }
    }

    /// Render the first results immediately. Only a matching creator may
    /// supply "Latest videos" or take precedence over the public Shorts shelf.
    private func enrichSearch(_ input: WatchBrowseRequest, rows: [WatchVideo], model: IllucetAppModel,
                              generation id: UUID) async throws -> [WatchVideo] {
        var clips = [WatchVideo]()
        let index = searchPage.channels.firstIndex { $0.matches(input.search) }
        if let index {
            let owner = searchPage.channels[index]
            if owner.matches(input.search, exactly: true),
               let page = try? await model.runtime.watchChannel(owner.id, tab: .videos) {
                try Task.checkCancellation()
                guard id == generation else { throw CancellationError() }
                latest = Array(page.items.filter { !$0.identifiedShort }.prefix(10))
                searchPage.channels[index].videoCount = page.profile?.videoCount ?? owner.videoCount
            }
            if input.shorts, !Task.isCancelled, id == generation,
               let page = try? await model.runtime.watchChannel(owner.id, tab: .shorts) {
                try Task.checkCancellation()
                guard id == generation else { throw CancellationError() }
                clips = page.items
                if let count = page.profile?.videoCount { searchPage.channels[index].videoCount = count }
            }
        }
        if input.shorts, !Task.isCancelled, id == generation, clips.count + rows.filter(\.identifiedShort).count < 8 {
            var filters = WatchSearchFilters()
            filters.choose(.type, "shorts")
            let related = try? await model.runtime.watchResults(input.search, filters: filters, page: 0)
            return clips + rows + (related?.videos ?? [])
        }
        return clips + rows
    }

    private func publishFirstPage(_ rows: [WatchVideo], generation id: UUID,
                                  input: WatchBrowseRequest, model: IllucetAppModel) throws {
        try Task.checkCancellation()
        guard generation == id, input.owner == model.watchAccount.channel?.id else { throw CancellationError() }
        if !rows.isEmpty, videos != rows { videos = rows }
    }

    private func firstSubscriptions(owner: String?, model: IllucetAppModel) async -> [WatchVideo]? {
        guard let owner, let token = try? await model.watchAccount.accessToken(for: owner),
              !Task.isCancelled, model.watchAccount.channel?.id == owner else { return nil }
        return try? await model.watchAccount.api.subscriptions(token: token, page: nil).videos
    }

    private func discover(_ input: WatchBrowseRequest, model: IllucetAppModel, mix: WatchFeed, batch: Int,
                          existing: [WatchVideo], feedback: WatchFeedback, refresh: Bool,
                          generation id: UUID) async throws -> [WatchVideo] {
        let opening = batch == 0 && videos.isEmpty
        #if DEBUG
        let start = ContinuousClock.now
        defer {
            if Self.liveFeed, opening { print("Home discovery finished after \(start.duration(to: .now))") }
        }
        #endif
        let include = input.topic == nil && input.includeSubscriptions
        let update = include && batch == 0 && (subscriptions.isEmpty || refresh)
        // Account reads can overlap public extraction. Don't delay the first tile for them.
        async let newSubscriptions = firstSubscriptions(owner: update ? input.owner : nil, model: model)
        let excluded = Set(existing.map(\.id))
        let topics = mix.topics
        let number = (batch / 4) % 5
        var groups = [[WatchVideo]]()
        var firstID: String?
        // Python serializes extraction. Reveal one fresh card after the first topic and
        // the rest of the leading row before starting the separate Shorts request.
        for (index, topic) in topics.enumerated() {
            try Task.checkCancellation()
            guard generation == id else { throw CancellationError() }
            if let rows = try? await model.runtime.searchYouTube(topic.query(mix.round + index), page: number) {
                groups.append(rows.filter(feedback.includes).map { item in
                    var item = item; item.topic = topic.rawValue; return item
                })
                if opening, firstID == nil, index + 1 < topics.count || update && input.owner != nil,
                   let first = mix.mix(groups: groups, subscriptions: [], shorts: [], excluding: excluded,
                                       hideFinished: input.hideFinished).first, !mix.watched.contains(first.id) {
                    firstID = first.id
                    try publishFirstPage([first], generation: id, input: input, model: model)
                    #if DEBUG
                    if Self.liveFeed { print("Home first result published after \(start.duration(to: .now))") }
                    #endif
                }
            }
        }
        let updated = await newSubscriptions
        try Task.checkCancellation()
        guard generation == id, input.owner == model.watchAccount.channel?.id else { throw CancellationError() }
        if let updated { subscriptions = updated }
        let following = include ? subscriptions.filter(feedback.includes) : []
        guard !groups.isEmpty || !following.isEmpty else { throw YouTubeError.unavailable }
        func ranked(_ clips: [WatchVideo]) -> [WatchVideo] {
            mix.mix(groups: groups, subscriptions: following, shorts: clips, excluding: excluded,
                    hideFinished: input.hideFinished, keepingFirst: firstID)
        }
        guard input.shorts else { return ranked([]) }
        if opening {
            try publishFirstPage(Array(ranked([]).filter { !$0.identifiedShort }.prefix(3)),
                                 generation: id, input: input, model: model)
        }
        let vertical = try? await model.runtime.searchYouTube(mix.shortsTopic.tag, page: batch % 5, shorts: true)
        let clips = (vertical ?? []).filter(feedback.includes).map { item in
            var item = item; item.topic = mix.shortsTopic.rawValue; return item
        }
        return ranked(clips)
    }

    static var liveSample: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["ILLUCET_WATCH_LIVE"] == "1"
        #else
        false
        #endif
    }

    static var liveSearch: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["ILLUCET_SEARCH_LIVE"] == "1"
        #else
        false
        #endif
    }

    static var liveFeed: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["ILLUCET_FEED_LIVE"] == "1"
        #else
        false
        #endif
    }

    /// Unmuted playback and discussion use a tighter opt-in than public
    /// search, artwork and muted feed previews in simulator tests.
    static func useFixture(for video: WatchVideo, model: IllucetAppModel) -> Bool {
        guard model.fixtureMode else { return false }
        #if DEBUG
        if (liveFeed || liveSample) && video.id == "YE7VzlLtp-4" { return false }
        if liveFeed && video.id == "NhM-Y89s8yo" { return false }
        #endif
        return true
    }

    func shortPage(_ index: Int, model: IllucetAppModel, personalized: Bool, hideFinished: Bool) async throws -> [WatchVideo] {
        if model.fixtureMode && !Self.liveFeed {
            #if DEBUG
            return Self.fixtureRows(round: round, search: "", changed: false).filter(\.identifiedShort)
            #else
            throw YouTubeError.unavailable
            #endif
        }
        let library = model.watchLibrary
        let profile = library.profile
        let mix = WatchFeed(topic: nil, round: round + index, history: personalized ? library.history : [],
                            available: library.topics, watched: personalized ? library.watchedIDs : [],
                            finished: library.finishedIDs)
        let source = mix.shortsTopic
        let clips = try await model.runtime.searchYouTube(source.tag, page: (index / library.topics.count) % 5, shorts: true)
        try Task.checkCancellation()
        guard profile == library.profile else { throw CancellationError() }
        return mix.mix(groups: [], subscriptions: [], shorts: clips.filter(library.feedback.includes),
                       excluding: [], hideFinished: hideFinished).map {
            var row = $0
            row.topic = source.rawValue
            return row
        }
    }

    #if DEBUG
    private static func fixtureRows(round: Int, search: String, changed: Bool) -> [WatchVideo] {
        let films: [WatchVideo] = [
            .init(id: "YE7VzlLtp-4", title: "Big Buck Bunny", creator: "Blender Foundation", duration: 596,
                  channelID: "UC0123456789012345678901"),
            .init(id: "sampleFilm1", title: "A walk by the water", creator: "Field Notes", duration: 773, views: 38420,
                  channelID: "UC0123456789012345678902"),
            .init(id: "sampleFilm2", title: "The science of a perfect wave", creator: "Coast", duration: 418, views: 19400),
            .init(id: "sampleFilm3", title: "How paper becomes a forest", creator: "Studio", duration: 1285, views: 284000),
        ]
        let clips: [WatchVideo] = ["Sketchbook in motion", "The sound of light", "Into the forest", "Golden hour",
                                   "Under the surface", "Flying with the wind", "A quiet city", "Where stars begin"]
            .enumerated().map { index, title in
                WatchVideo(id: index == 0 ? "sampleShort" : "shortClip0\(index)", title: title, creator: "Short films",
                           duration: 52, isShort: true, views: Int64(10234 + index * 162), channelID: "UC0123456789012345678903")
            }
        if !search.isEmpty {
            return (films + clips).filter { $0.title.localizedCaseInsensitiveContains(search) || $0.creator?.localizedCaseInsensitiveContains(search) == true }
        }
        if changed { return Array(films.reversed()) + Array(clips.reversed()) }
        return films + clips
    }
    #endif
}
