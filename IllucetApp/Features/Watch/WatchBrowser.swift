import SwiftUI

enum WatchSection: String, CaseIterable {
    case discover = "Discover", subscriptions = "Subscriptions"
    case youtubeResume = "Continue from YouTube"
    case recent = "Recent", saved = "Saved"
    var label: String { self == .discover ? "For you" : rawValue }
}

/// Only one visible movie can play. Keep a poster in place when a creator
/// disallows playback and let the next visible card try. Leaving the viewport
/// permits a fresh attempt after a transient network error.
struct WatchPreviewCandidates {
    private(set) var visible = Set<String>()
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

    func preparationOrder(in rows: [WatchVideo], first: String?, columns: Int = 1, includeShortsTab: Bool = false,
                          skipping: (WatchVideo) -> Bool) -> [String] {
        let candidates = rows.filter { visible.contains($0.id) && !unavailable.contains($0.id) && !skipping($0) }
        var items = candidates.filter { !$0.identifiedShort }.map(\.id)
        if let first, let index = items.firstIndex(of: first) { items.insert(items.remove(at: index), at: 0) }
        let shorts = candidates.filter(\.identifiedShort).map(\.id)
        // A mixed viewport can show both a preview and a Shorts shelf.
        if let clip = shorts.first { items.insert(clip, at: min(items.count, 1)) }
        items.append(contentsOf: shorts.dropFirst())
        // The visible preview already has a player. Count the other cards
        // against the prediction budget, without exceeding three candidates.
        let previewing = first != nil && first == items.first
        let limit = columns == 3 || (includeShortsTab && previewing) ? 3 : 2
        // The Shorts tab opens the first clip even if its shelf starts just
        // below the fold. Use a spare Wi-Fi slot, never displace a visible row.
        if includeShortsTab, items.count < limit, shorts.isEmpty, !visible.isEmpty,
           let clip = rows.first(where: { $0.identifiedShort }), !unavailable.contains(clip.id), !skipping(clip) {
            items.append(clip.id)
        }
        return Array(items.prefix(limit))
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
        isPlaylist || queue.contains { $0.id != id }
    }

    /// Prefer explicit choices. A drained queue can return to suggestions,
    /// while a playlist ends at its last entry.
    func nextForAutoplay(queue: [WatchVideo], suggestions: [WatchVideo], played: Set<String>) -> Self? {
        if let next = queue.first(where: { $0.id != id }) {
            return Self(video: next, collection: suggestions, isQueue: true)
        }
        if isPlaylist, let index = collection.firstIndex(where: { $0.id == id }),
           collection.indices.contains(index + 1) {
            return Self(video: collection[index + 1], collection: collection, isPlaylist: true)
        }
        guard !isPlaylist, !video.identifiedShort,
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
    var interests = WatchInterests()
    var homeConnection: UUID?
    var searchConnection: UUID?
    var subscriptionsSource: UUID?
    var recommendationFeed: Bool { section == .discover && search.isEmpty }
}

/// Keep other pages available while rotating through subscriptions. Once we
/// reach the last page, drop any creators absent from the complete directory.
struct WatchSubscriptionWindow {
    private(set) var videos = [WatchVideo]()
    private(set) var cursor: String?
    private var pending = Set<String>()

    mutating func accept(_ page: SubscriptionPage, for requested: String?) {
        guard cursor == requested else { return }
        if requested == nil { pending = Set(videos.compactMap(\.channelID)) }
        let refreshed = Set(page.videos.compactMap(\.channelID))
        pending.subtract(refreshed)
        cursor = page.next == requested ? nil : page.next
        let older = videos.filter { video in
            guard let id = video.channelID else { return false }
            return !refreshed.contains(id) && (cursor != nil || !pending.contains(id))
        }
        videos = Array(WatchVideo.unique(page.videos + older, showShorts: true).prefix(240))
        if cursor == nil { pending.removeAll() }
    }
}

/// Only the fixed public topic queries used by Home. Keep raw listings for
/// one five-page hashtag rotation so a retry can reapply current feedback,
/// exclusions, interests and ranking without repeating Python work.
@MainActor
final class WatchHomeTopics {
    private struct Key: Hashable {
        let query: String
        let page: Int
        let shorts: Bool
    }
    private struct Pending {
        let task: Task<[WatchVideo], Error>
        var clients = Set<UUID>()
    }
    private var results = [(key: Key, rows: [WatchVideo], date: ContinuousClock.Instant)]()
    private var pending = [Key: Pending]()

    func clear() {
        for request in pending.values { request.task.cancel() }
        pending.removeAll()
        results.removeAll()
    }

    private func leave(_ key: Key, client: UUID) {
        guard pending[key]?.clients.remove(client) != nil, pending[key]?.clients.isEmpty == true else { return }
        pending.removeValue(forKey: key)?.task.cancel()
    }

    /// Overlap the independent topic reads without letting a fast secondary
    /// topic change the first result. A single failed topic costs only its
    /// own rows. The caller publishes the lead while the other read finishes.
    func listings(_ queries: [String], page: Int, shorts: Bool,
                  onArrival: (@MainActor ([WatchVideo]) -> Void)? = nil,
                  fetch: @escaping @MainActor (String) async throws -> [WatchVideo],
                  receive: (Int, [WatchVideo]) throws -> Void) async throws {
        @MainActor func listing(_ index: Int) async -> [WatchVideo]? {
            guard queries.indices.contains(index), !Task.isCancelled else { return nil }
            let query = queries[index]
            guard let items = try? await rows(query, page: page, shorts: shorts, fetch: { try await fetch(query) })
            else { return nil }
            // Start independent work on arrival, even if this is the second
            // topic. Only the ordered receive callback can publish cards.
            if index < 2, !Task.isCancelled { onArrival?(items) }
            return items
        }
        for i in stride(from: 0, to: queries.count, by: 2) {
            try Task.checkCancellation()
            async let second = listing(i + 1)
            let first = await listing(i)
            try Task.checkCancellation()
            if let first { try receive(i, first) }
            let next = await second
            try Task.checkCancellation()
            if let next { try receive(i + 1, next) }
        }
    }

    func rows(_ query: String, page: Int, shorts: Bool, now: ContinuousClock.Instant = .now,
              fetch: @escaping @MainActor () async throws -> [WatchVideo]) async throws -> [WatchVideo] {
        try Task.checkCancellation()
        let key = Key(query: query, page: page, shorts: shorts)
        results.removeAll { $0.date.duration(to: now) >= .seconds(120) }
        if let match = results.first(where: { $0.key == key }) { return match.rows }

        // Home and the Shorts tab can ask for the same topic during launch.
        // Keep one extractor turn until its last interested view goes away.
        let client = UUID()
        let task = pending[key]?.task ?? Task {
            try Task.checkCancellation()
            return try await fetch()
        }
        pending[key, default: Pending(task: task)].clients.insert(client)
        defer { leave(key, client: client) }
        let rows = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            Task { @MainActor [weak self] in self?.leave(key, client: client) }
        }
        try Task.checkCancellation()
        guard !task.isCancelled else { throw CancellationError() }
        if !rows.isEmpty, WatchMemory.canPrepare(), !results.contains(where: { $0.key == key }) {
            if results.count == 20 { results.removeFirst() }
            results.append((key, rows, now))
        }
        return rows
    }
}

@MainActor
final class WatchBrowser: ObservableObject {
    let startupBuffer = WatchPlaybackBuffer()
    private var launchMonitor: NetworkPathMonitorService?
    private var launchOpening: Task<Void, Never>?
    var launchPath: NetworkPathSnapshot { launchMonitor?.latest ?? .unavailable }

    func beginPathObservation() {
        if launchMonitor == nil { launchMonitor = NetworkPathMonitorService() }
    }

    func takePathMonitor() -> NetworkPathMonitorService {
        defer { endLaunch() }
        return launchMonitor ?? NetworkPathMonitorService()
    }

    func endLaunch() {
        launchOpening?.cancel()
        launchOpening = nil
        launchMonitor = nil
    }

    /// A quick reopen can restore its first cards while the launch artwork
    /// is still visible. Use the same buffer, pending lookups and admission
    /// limits the mounted feed will adopt. Never wait for this work to show UI.
    private func prepareRestoredOpening(_ cards: [WatchVideo], input: WatchBrowseRequest, model: IllucetAppModel) {
        guard !cards.isEmpty, let monitor = launchMonitor, model.selectedTab == .watch,
              !model.fixtureMode, !model.watchBreaks.blocksAutoplay,
              UIApplication.shared.applicationState == .active,
              !ProcessInfo.processInfo.isLowPowerModeEnabled, ProcessInfo.processInfo.thermalState == .nominal,
              WatchMemory.available > AdaptivePlaybackEngine.reserve else { return }
        let path = monitor.latest
        let library = model.watchLibrary
        let cellular = library.playback.allowsCellularHome(on: path)
        guard path.isUnmeteredLocalNetwork || cellular else { return }
        let first = cellular ? Array(cards.prefix(2)) : cards
        let resume = input.personalized && (model.watchPreferences.object(forKey: "watch.resume") as? Bool ?? true)
        let aggressive = !cellular && library.playback.aggressivePreloading
        let runtime = model.runtime
        let buffer = startupBuffer
        buffer.homeStart.update(.visible, rows: first)
        launchOpening?.cancel()
        launchOpening = Task(priority: .userInitiated) { [weak self, weak model] in
            await AdaptivePlaybackEngine.fill(first, transferring: nil, buffer: buffer, library: library,
                resume: resume, runtime: runtime, aggressive: aggressive, cellular: cellular,
                duringLaunch: { [weak self, weak model] in
                    self?.launchMonitor === monitor && self?.request == input && monitor.latest == path &&
                        model?.selectedTab == .watch && UIApplication.shared.applicationState == .active
                })
        }
    }

    @Published private(set) var videos = [WatchVideo]()
    @Published private(set) var searchPage = WatchSearchPage()
    @Published private(set) var latest = [WatchVideo]()
    @Published private(set) var loading = false
    @Published private(set) var refreshing = false
    @Published private(set) var more = false
    @Published private(set) var message: String?
    @Published private(set) var usingYouTubeHome = false
    @Published private(set) var usingYouTubeSearch = false
    private var searchCursor: YouTubeHomePage.Cursor?
    private var subscriptionCursor: YouTubeHomePage.Cursor?
    private var statsBatches = [UUID: (ids: Set<String>, task: Task<Void, Never>)]()
    private var request: WatchBrowseRequest?
    // Keep one loaded Home page while search or another source is in front.
    // An explicit refresh, account change or different filter starts fresh.
    private var home: (input: WatchBrowseRequest, rows: [WatchVideo], page: Int, more: Bool, round: Int)?

    let posterWindow = WatchArtworkLoader.Window()
    private let homeTopics = WatchHomeTopics()

    func releaseHome() {
        for batch in statsBatches.values { batch.task.cancel() }
        statsBatches.removeAll()
        home = nil
        homeTopics.clear()
        posterWindow.cancel()
        stopPagingAhead()
    }

    func clearPreviousAccount(owner: String?, connection: UUID?) {
        guard let prior = request, prior.owner != owner || prior.homeConnection != connection else { return }
        startupBuffer.clear(keepingPlayback: true)
        suspendBrowsing()
        releaseHome()
        request = nil
        loaded = false
        videos = []
        latest = []
        more = false
        message = nil
        searchPage = .init()
        cursor = nil
        if subscriptionsOwner != owner {
            subscriptions = .init()
            subscriptionsOwner = nil
            subscribedShorts.removeAll()
            chart = nil
        }
        subscriptionCursor = nil
        searchCursor = nil
        usingYouTubeSearch = false
        usingYouTubeHome = false
    }

    /// Snapshot the current account's public listings as the viewer opens.
    /// A search result or a single-channel collection is not the Home feed.
    func discoverySources(for owner: String?) -> (home: [WatchVideo], following: [WatchVideo]) {
        guard let request, request.owner == owner else { return ([], []) }
        let source = request.recommendationFeed ? videos : (home?.rows ?? [])
        let following = request.includeSubscriptions && owner != nil && subscriptionsOwner == owner
            ? subscriptions.videos : []
        return (Array(source.prefix(48)), following)
    }
    private var generation = UUID()
    private var page = 0
    // At most one extra continuation per approaching shelf. A movies-only
    // response must never trigger an unbounded run of automatic page reads.
    private(set) var checkedShelf = 0
    private var cursor: String?
    private var round = WatchBrowser.liveFeed ? 0 : Int.random(in: 0..<500_000)
    private var loaded = false
    private var subscriptions = WatchSubscriptionWindow()
    func suggestedChannels(for query: String, current: WatchVideo?, library: WatchLibrary, history: Bool) -> [WatchSearchPage.Channel] {
        guard WatchSearchTerm.allowed(query), WatchSearchTerm.normalized(query).count >= 3 else { return [] }
        let local = (history ? library.history.map(\.video) : []) + library.saved.prefix(40)
        let recent = [current].compactMap { $0 } + Array(local)
        let visible = Array(videos.prefix(60)) + Array(subscriptions.videos.prefix(80))
        return WatchSearchPage.Channel.matching(query, channels: searchPage.channels, videos: recent + visible)
    }

    private var subscriptionsOwner: String?
    private var chart: (date: Date, videos: [WatchVideo])?
    private struct CreatorClips {
        var items = [WatchVideo]()
        var next: Int? = 0
    }
    private var subscribedShorts = [String: CreatorClips]()
    private var fetching = [String: Task<SubscriptionPage?, Never>]()
    private var additionalPage: (id: UUID, input: WatchBrowseRequest, automatic: Bool, task: Task<Void, Never>)?

    // A pull to refresh outlives the transient SwiftUI refresh indicator.
    // Retain that work here so entering Downloads can still cancel it, along
    // with automatic pagination. Keep completed pages and their scroll position.
    @discardableResult
    func requestPage(_ input: WatchBrowseRequest, model: IllucetAppModel, next: Bool = false,
                     automatic: Bool = false, initial: Bool = false, shelf: Int = 0) -> Task<Void, Never> {
        if next || initial, let additionalPage, additionalPage.input == input { return additionalPage.task }
        additionalPage?.task.cancel()
        let id = UUID()
        let task = Task {
            defer { if additionalPage?.id == id { additionalPage = nil } }
            if next && automatic && shelf > 0 { checkedShelf = max(shelf, checkedShelf) }
            await load(input, model: model, refresh: !next && !initial, next: next, neededClips: shelf)
        }
        additionalPage = (id, input, automatic, task)
        return task
    }

    func stopPagingAhead() {
        guard additionalPage?.automatic == true else { return }
        additionalPage?.task.cancel()
        additionalPage = nil
    }

    func suspendBrowsing() {
        endLaunch()
        generation = UUID()
        posterWindow.cancel()
        additionalPage?.task.cancel()
        additionalPage = nil
        for task in fetching.values { task.cancel() }
        fetching.removeAll()
        loading = false
        refreshing = false
    }

    /// Some Home cards have a poster but no channel. Reuse the public
    /// metadata for this exact video, independent of which account supplied Home.
    func updateHomeCredit(for id: String) {
        guard request?.recommendationFeed == true,
              let index = videos.firstIndex(where: { $0.id == id }), !videos[index].identifiedShort else { return }
        let updated = startupBuffer.preparedListing(videos[index])
        if videos[index] != updated { videos[index] = updated }
    }

    func isOpening(_ input: WatchBrowseRequest) -> Bool {
        if input != request { return input != home?.input }
        return !loaded && loading && message == nil
    }

    func results(for input: WatchBrowseRequest) -> [WatchVideo] {
        if request == input { return videos }
        if let home, home.input == input { return home.rows }
        return []
    }

    func load(_ input: WatchBrowseRequest, model: IllucetAppModel, refresh: Bool = false, next: Bool = false,
              neededClips: Int = 0) async {
        guard !Task.isCancelled else { return }
        let changed = input != request
        if next && (changed || loading || !more) { return }
        if !refresh && !next && !changed && (loaded || loading) { return }
        let id = UUID()
        generation = id
        refreshing = refresh
        defer { if id == generation { refreshing = false } }
        let previous = refresh && !changed ? Set(videos.map(\.id)) : []
        if input.owner != request?.owner || (refresh && input.recommendationFeed) { homeTopics.clear() }
        if changed {
            if additionalPage?.input != input { stopPagingAhead() }
            if input.owner != request?.owner || input.homeConnection != request?.homeConnection { home = nil }
            else if let request, request.recommendationFeed, !input.recommendationFeed, loaded, !videos.isEmpty {
                home = (request, videos, page, more, round)
            }
            request = input
            searchCursor = nil
            subscriptionCursor = nil
            usingYouTubeSearch = false
            if home == nil { usingYouTubeHome = false }
            searchPage = .init(); latest = []; cursor = nil
            if input.recommendationFeed {
                defer { home = nil }
                if let home, home.input == input, !refresh {
                    videos = home.rows
                    page = home.page
                    more = home.more
                    round = home.round
                    loaded = true
                    loading = false
                    message = nil
                    return
                }
            }
            videos = []; page = 0; more = false; loaded = false
        }
        if input.owner != subscriptionsOwner {
            subscriptions = .init()
            subscriptionsOwner = input.owner
            chart = nil
            subscribedShorts.removeAll()
            for task in fetching.values { task.cancel() }
            fetching.removeAll()
        }
        message = nil
        guard input.section == .discover || input.section == .subscriptions && (input.owner != nil || input.subscriptionsSource != nil) else {
            loading = false
            return
        }
        if !input.search.isEmpty && !WatchSearchTerm.allowed(input.search) {
            message = "Enter a YouTube video link or a shorter search."
            loading = false
            return
        }
        if !next { checkedShelf = 0 }
        if refresh { round += 1 }
        loading = true
        defer { if id == generation { loading = false } }
        let target = next ? page + 1 : 0
        var existing = next ? videos : []
        let library = model.watchLibrary
        let viewer = model.watchSessions.current
        let opening = library.homeOpening
        let version = opening?.revision
        let profile = library.profile
        let scope = next || opening == nil ? nil : WatchHomeOpening.Scope(
            input: input, profile: profile, incognito: library.incognito,
            storageAvailable: !viewer.storageUnavailable && !library.historyUnavailable)
        if let opening, let scope, !refresh, videos.isEmpty {
            let cards = await opening.restore(scope)
            guard generation == id, !Task.isCancelled, viewer === model.watchSessions.current else { return }
            if version == opening.revision, profile == library.profile, !cards.isEmpty {
                existing = WatchHomeOpening.opening(cards.filter {
                    library.feedback.includes($0) && (!input.hideFinished || !library.finishedIDs.contains($0.id))
                }, shorts: input.shorts)
                videos = existing
                prepareRestoredOpening(existing, input: input, model: model)
                usingYouTubeHome = input.homeConnection != nil && !existing.isEmpty
            }
        }
        defer {
            // Only network results start a new lifetime. Restoring an opening
            // and appending its tail must not keep it alive indefinitely.
            if let opening, let scope, existing.isEmpty, !videos.isEmpty, loaded, message == nil,
               generation == id, !Task.isCancelled, viewer === model.watchSessions.current,
               version == opening.revision, profile == library.profile, !viewer.storageUnavailable {
                if usingYouTubeHome == (input.homeConnection != nil) {
                    opening.remember(videos, scope: scope)
                }
            }
        }
        if input.section == .subscriptions, let source = input.subscriptionsSource, !next || subscriptionCursor != nil {
            do {
                let result = try await model.youtubeHome.subscriptionFeed(source: source, cursor: next ? subscriptionCursor : nil)
                try Task.checkCancellation()
                guard generation == id, input.owner == model.watchAccount.channel?.id,
                      source == model.youtubeHome.subscriptionsSource(google: input.owner) else { return }
                videos = WatchVideo.unique(existing + result.videos, showShorts: input.shorts)
                subscriptionCursor = result.next
                cursor = nil
                page = target
                more = result.next != nil
                loaded = true
                return
            } catch is CancellationError { return }
            catch {
                guard generation == id, !Task.isCancelled, input.owner == model.watchAccount.channel?.id,
                      source == model.youtubeHome.subscriptionsSource(google: input.owner) else { return }
                // Only a confirmed matching channel may supply a fresh Google
                // page. Continuations always stay with their original source.
                guard !next, input.owner != nil else {
                    message = "Couldn’t load YouTube subscriptions. Try again."
                    return
                }
            }
        }
        if let connection = input.homeConnection, input.recommendationFeed, input.topic == nil,
           !next || usingYouTubeHome {
            do {
                let page = try await model.youtubeHome.recommendations(
                    source: connection, start: target, after: existing, feedback: library.feedback,
                    hidden: input.hideFinished ? library.finishedIDs : [], showShorts: input.shorts, refresh: refresh,
                    replacing: refresh && !changed ? videos : [], neededClips: neededClips)
                try Task.checkCancellation()
                guard generation == id, input.owner == model.watchAccount.channel?.id,
                      connection == model.youtubeHome.connection else { return }
                videos = existing + page.rows
                self.page = page.next.map { $0 - 1 } ?? target
                more = page.next != nil
                usingYouTubeHome = true
                loaded = true
                prepareHomeCounts(next ? page.rows : videos, source: connection, model: model)
                return
            } catch is CancellationError { return }
            catch {
                guard generation == id, !Task.isCancelled, input.owner == model.watchAccount.channel?.id,
                      connection == model.youtubeHome.connection else { return }
                // A failed continuation cannot append unrelated local results
                // to a YouTube page. Retry it without losing the visible rows.
                if next || (usingYouTubeHome && !videos.isEmpty) {
                    message = "Couldn’t refresh YouTube recommendations. Try again."
                    return
                }
                // On first load, fall through to Flow and show the source change.
                usingYouTubeHome = false
            }
        }
        let history = input.personalized ? library.recommendationHistory : []
        let mix = WatchFeed(topic: input.topic, round: round + target, history: history, previous: previous,
                            available: input.available, watched: input.personalized ? library.watchedIDs : [],
                            finished: library.finishedIDs, seed: input.personalized ? input.interests : .init(),
                            suggestions: input.personalized ? library.suggestionMemory : .init())
        do {
            let result: SubscriptionPage
            var canLoadMore = false
            if input.section == .subscriptions, let owner = input.owner {
                let token = try await model.watchAccount.accessToken(for: owner)
                result = try await model.watchAccount.api.subscriptions(token: token, page: next ? cursor : nil, ranking: true)
                canLoadMore = result.next != nil
            } else if input.section == .subscriptions {
                throw YouTubeError.signIn
            } else if model.fixtureMode && !Self.liveFeed && !(Self.liveSearch && !input.search.isEmpty) {
                #if DEBUG
                if Self.liveSample && input.search == "YE7VzlLtp-4" {
                    let rows = try await model.runtime.searchYouTube(input.search, page: 0)
                    result = .init(videos: rows.filter { $0.id == input.search }, next: nil)
                } else {
                    var rows = Self.liveShelf && input.search.isEmpty ? Self.shelf
                        : Self.fixtureRows(round: round, search: input.search, changed: refresh)
                    if !input.search.isEmpty {
                        searchPage = .init()
                        if input.search.lowercased() == "blender", input.filters.kind != "shorts" {
                            searchPage.channels = [.init(id: "UC0123456789012345678901", name: "Blender", handle: "@Blender")]
                        }
                        if let kind = input.filters.kind {
                            rows = rows.filter { kind == "shorts" ? $0.identifiedShort : kind == "videos" && !$0.identifiedShort }
                        }
                    }
                    if Self.pagedHomeFixture, input.recommendationFeed {
                        if next {
                            rows = [.init(id: "nextPage001", title: "Next page", creator: "Another channel", duration: 380)]
                        } else {
                            rows = rows.filter { !$0.identifiedShort } + (10..<34).map { index in
                                WatchVideo(id: "guestPage\(index)", title: "Movie \(index)", creator: "Channel \(index)", duration: 350)
                            }
                            canLoadMore = true
                        }
                    }
                    if input.recommendationFeed, !next, !refresh,
                       ProcessInfo.processInfo.arguments.contains("--ui-watch-feed-stages") {
                        try await Task.sleep(for: .seconds(7))
                        try publishPartialPage(Array(rows.prefix(1)), generation: id, input: input, model: model)
                        try await Task.sleep(for: .seconds(4))
                    }
                    if input.recommendationFeed, !next, !refresh,
                       ProcessInfo.processInfo.arguments.contains("--ui-watch-delayed-shelf") {
                        try publishPartialPage(rows.filter { !$0.identifiedShort }, generation: id, input: input, model: model)
                        let scrollPast = ProcessInfo.processInfo.arguments.contains("--ui-watch-scroll-past-shelf")
                        try await Task.sleep(for: .seconds(scrollPast ? 14 : 9))
                    }
                    result = .init(videos: rows, next: nil)
                }
                #else
                throw YouTubeError.unavailable
                #endif
            } else if !input.search.isEmpty {
                var firstPage: WatchSearchPage?
                var nextAvailable: Bool?
                if let source = input.searchConnection, source == input.homeConnection,
                   !input.filters.active, !next || searchCursor != nil {
                    do {
                        let results = try await model.youtubeHome.search(input.search, cursor: next ? searchCursor : nil,
                                                                        source: source)
                        try Task.checkCancellation()
                        guard generation == id, source == model.youtubeHome.searchConnection else { return }
                        if results.page.count > 0 || next {
                            firstPage = results.page
                            nextAvailable = results.next != nil
                            searchCursor = results.next
                        } else { searchCursor = nil }
                    } catch {
                        // Never jump to a different order halfway through results,
                        // or retry a denied request under a different identity.
                        guard !next, generation == id, source == model.youtubeHome.searchConnection,
                              !(error is CancellationError), error as? YouTubeError != .denied,
                              error as? YouTubeError != .quota else { throw error }
                        searchCursor = nil
                    }
                }
                let found: WatchSearchPage
                if let firstPage { found = firstPage }
                else { found = try await model.runtime.watchResults(input.search, filters: input.filters, page: target) }
                try Task.checkCancellation()
                guard id == generation, input.owner == model.watchAccount.channel?.id else { return }
                if !next { usingYouTubeSearch = firstPage != nil }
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
                    try publishPartialPage(items, generation: id, input: input, model: model)
                    loaded = true
                    items = try await enrichSearch(input, rows: items, model: model, generation: id)
                }
                result = .init(videos: items, next: nil)
                canLoadMore = target < 4 && (nextAvailable ?? (found.count >= 20)) && (pageInfo.count > before ||
                    items.contains { item in !existing.contains { $0.id == item.id } })
            } else {
                let rows = try await discover(input, model: model, mix: mix, batch: target, existing: existing,
                    feedback: library.feedback, refresh: refresh, generation: id)
                result = .init(videos: rows, next: nil)
                canLoadMore = target < 19 && !rows.isEmpty
            }
            try Task.checkCancellation()
            guard generation == id, input.owner == model.watchAccount.channel?.id else { return }
            if input.recommendationFeed {
                videos = WatchFeed.appending(result.videos, after: existing, showShorts: input.shorts)
            } else {
                var rows = WatchVideo.unique(existing + result.videos, showShorts: input.shorts)
                if input.section == .subscriptions {
                    rows.sort { ($0.publishedAt ?? "") > ($1.publishedAt ?? "") }
                }
                videos = rows
            }
            page = target
            cursor = result.next
            if input.section == .subscriptions { subscriptionCursor = nil }
            more = canLoadMore && (!input.search.isEmpty || videos.count > existing.count || result.next != nil)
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
        var matches = WatchSearchPage.Channel.matching(input.search, channels: searchPage.channels, videos: rows)
        if matches.isEmpty, WatchSearchTerm.normalized(input.search).count >= 3,
           input.search.split(whereSeparator: { $0.isWhitespace }).count <= 3 {
            var filters = WatchSearchFilters()
            filters.choose(.type, "channels")
            if let fallback = try? await model.runtime.watchResults(input.search, filters: filters, page: 0) {
                matches = WatchSearchPage.Channel.matching(input.search, channels: fallback.channels, videos: [])
            }
        }
        try Task.checkCancellation()
        guard id == generation, input.owner == model.watchAccount.channel?.id else { throw CancellationError() }
        if !matches.isEmpty {
            let ids = Set(matches.map(\.id))
            searchPage.channels = matches + searchPage.channels.filter { !ids.contains($0.id) }
        }
        let index = searchPage.channels.firstIndex { $0.matches(input.search) }
        if let index {
            let owner = searchPage.channels[index]
            if owner.matches(input.search, exactly: true),
               let page = try? await model.runtime.watchChannel(owner.id, tab: .videos) {
                try Task.checkCancellation()
                guard id == generation else { throw CancellationError() }
                latest = Array(page.items.filter { !$0.identifiedShort }.prefix(10))
                searchPage.channels[index].videoCount = page.profile?.videoCount ?? owner.videoCount
                searchPage.channels[index].followers = page.profile?.followers ?? owner.followers
                searchPage.channels[index].avatarID = page.profile?.avatarID ?? owner.avatarID
            }
            if input.shorts, !Task.isCancelled, id == generation,
               let page = try? await model.runtime.watchChannel(owner.id, tab: .shorts) {
                try Task.checkCancellation()
                guard id == generation else { throw CancellationError() }
                clips = page.items
                if let count = page.profile?.videoCount { searchPage.channels[index].videoCount = count }
                if let count = page.profile?.followers { searchPage.channels[index].followers = count }
                if let avatar = page.profile?.avatarID { searchPage.channels[index].avatarID = avatar }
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

    private func publishPartialPage(_ rows: [WatchVideo], after existing: [WatchVideo] = [],
                                    generation id: UUID, input: WatchBrowseRequest, model: IllucetAppModel) throws {
        try Task.checkCancellation()
        guard generation == id, input.owner == model.watchAccount.channel?.id else { throw CancellationError() }
        let valid = existing.isEmpty ? WatchVideo.unique(rows, showShorts: input.shorts)
            : WatchFeed.appending(rows, after: existing, showShorts: input.shorts)
        if valid.count > existing.count, videos != valid { videos = valid }
    }

    private func subscriptionVideos(owner: String, model: IllucetAppModel, refresh: Bool = false,
                                    next: Bool = false) async -> [WatchVideo] {
        guard subscriptionsOwner == owner, owner == model.watchAccount.channel?.id else { return [] }
        // On refresh, continue through the subscription directory instead
        // of repeatedly starting with the eight most active subscriptions.
        let cursor = subscriptions.cursor
        guard refresh || subscriptions.videos.isEmpty || (next && cursor != nil) else { return subscriptions.videos }
        let key = cursor ?? ""
        let task: Task<SubscriptionPage?, Never>
        if let pending = fetching[key] {
            task = pending
        } else {
            task = Task {
                guard let token = try? await model.watchAccount.accessToken(for: owner),
                      !Task.isCancelled, model.watchAccount.channel?.id == owner else { return nil }
                return try? await model.watchAccount.api.subscriptions(token: token, page: cursor, ranking: true)
            }
            fetching[key] = task
        }
        let page = await task.value
        guard !Task.isCancelled, owner == model.watchAccount.channel?.id,
              subscriptionsOwner == owner, !task.isCancelled else { return [] }
        fetching[key] = nil
        if let page {
            subscriptions.accept(page, for: cursor)
            let active = Set(subscriptions.videos.compactMap(\.channelID))
            subscribedShorts = subscribedShorts.filter { active.contains($0.key) }
        }
        return subscriptions.videos
    }

    /// Only use public Shorts tabs for creators returned by the opted-in
    /// subscriptions source. Never submit local watch IDs or search history.
    private func creatorShorts(_ following: [WatchVideo], turn: Int, owner: String?,
                               excluding existing: [WatchVideo], model: IllucetAppModel) async throws -> [WatchVideo] {
        guard let owner else { return [] }
        var seen = Set<String>()
        let ids = following.compactMap(\.channelID).filter { seen.insert($0).inserted }
        guard !ids.isEmpty else { return [] }
        var channels = [[WatchVideo]]()
        for offset in 0..<min(2, ids.count) {
            let channel = ids[(2 * turn + offset) % ids.count]
            try Task.checkCancellation()
            guard subscriptionsOwner == owner, model.watchAccount.channel?.id == owner else { throw CancellationError() }
            var source = subscribedShorts[channel] ?? CreatorClips()
            var candidates = WatchFeed.distinct(source.items, excluding: existing)
            if candidates.count < 8, let page = source.next {
                let result = try? await model.runtime.watchChannel(channel, tab: .shorts, page: page)
                try Task.checkCancellation()
                guard subscriptionsOwner == owner, model.watchAccount.channel?.id == owner else { throw CancellationError() }
                if let result {
                    let items = result.items.filter { $0.identifiedShort && ($0.channelID == nil || $0.channelID == channel) }
                    let sourceChannel = following.first { $0.channelID == channel }
                    source.items = WatchFeed.distinct(source.items + items.map { row in
                        var item = row
                        item.channelID = channel
                        item.creator = item.creator ?? sourceChannel?.creator
                        item.avatarID = item.avatarID ?? sourceChannel?.avatarID
                        return item
                    })
                    source.next = result.more && page < 4 ? page + 1 : nil
                    subscribedShorts[channel] = source
                    candidates = WatchFeed.distinct(source.items, excluding: existing)
                }
            }
            channels.append(candidates)
        }
        return (0..<(channels.map(\.count).max() ?? 0)).flatMap { index in
            channels.compactMap { $0.indices.contains(index) ? $0[index] : nil }
        }
    }

    /// Prefer a subscription and a related subject over a general chart.
    /// The public chart can be missing or unrelated to this viewer.
    private func recentChart(for owner: String?, model: IllucetAppModel) async -> [WatchVideo] {
        guard let owner, subscriptionsOwner == owner, owner == model.watchAccount.channel?.id else { return [] }
        if let chart, Date.now.timeIntervalSince(chart.date) < 3_600 { return chart.videos }
        guard let token = try? await model.watchAccount.accessToken(for: owner),
              !Task.isCancelled, owner == model.watchAccount.channel?.id,
              let rows = try? await model.watchAccount.api.popularUploads(token: token),
              !Task.isCancelled, subscriptionsOwner == owner, model.watchAccount.channel?.id == owner else { return [] }
        let illustrated = await model.watchAccount.api.withChannelPictures(rows, token: token)
        guard !Task.isCancelled, subscriptionsOwner == owner, model.watchAccount.channel?.id == owner else { return [] }
        chart = (.now, illustrated)
        return illustrated
    }

    private func shortSources(for mix: WatchFeed, model: IllucetAppModel, batch: Int,
                              following: [WatchVideo], owner: String?, existing: [WatchVideo],
                              discovery: [[WatchVideo]] = [], opening: [WatchVideo] = [], nearby: [WatchVideo] = [],
                              homeGeneration: UUID? = nil,
                              counts: ([WatchVideo]) throws -> Void = { _ in }) async throws -> [WatchVideo] {
        // Overlap the public guest feed with hashtag discovery, and never
        // give the guest endpoint an account or a personal watch record.
        async let publicClips = YouTubeAPI.live.recentPublicShorts(from: owner == nil ? discovery : [], turn: mix.round)
        var clips = try await creatorShorts(following, turn: mix.round, owner: owner, excluding: existing, model: model)
        // Fetch outside the two selected channels even when they already
        // have enough results. Never send watch IDs or private queries.
        let topics = mix.discoveryTopics(subscriptions: following, short: true)
        try await homeTopics.listings(topics.map(\.tag), page: batch % 5, shorts: true) { query in
            try await model.runtime.searchYouTube(query, page: batch % 5, shorts: true, homeTopic: true)
        } receive: { index, rows in
            if let homeGeneration, generation != homeGeneration { throw CancellationError() }
            clips += rows.map { row in
                var row = row
                row.topic = topics[index].rawValue
                return row
            }
        }
        try Task.checkCancellation()
        let related = await publicClips
        try Task.checkCancellation()
        if let homeGeneration, generation != homeGeneration { throw CancellationError() }
        let fresh = mix.shortCandidates(opening: opening + related, clips: clips, following: following,
                                        nearby: nearby, excluding: existing, feedback: model.watchLibrary.feedback)
        func eligible(_ rows: [WatchVideo]) -> [WatchVideo] {
            WatchFeed.distinct(rows.filter(model.watchLibrary.feedback.includes), excluding: existing)
        }
        let results = try await shortListings(fresh, following: following, owner: owner, model: model) {
            try counts(eligible($0))
        }
        return eligible(results)
    }

    /// Only public channel and discovery rows belong here. A single
    /// statistics call fills the counters even for the fast Atom shelf,
    /// which can skip the channel/search step altogether.
    private func shortListings(_ rows: [WatchVideo], following: [WatchVideo], owner: String?,
                               model: IllucetAppModel, counts: ([WatchVideo]) throws -> Void = { _ in }) async throws -> [WatchVideo] {
        guard let owner, !rows.isEmpty else { return rows }
        let results = WatchVideo.withKnownOwners(rows, from: following)
        let batch = Self.shortStatsBatch(results)
        guard !batch.isEmpty else { return results }
        guard let token = try? await model.watchAccount.accessToken(for: owner),
              !Task.isCancelled, subscriptionsOwner == owner, model.watchAccount.channel?.id == owner,
              let enriched = try? await model.watchAccount.api.uploadStats(token: token, videos: batch) else {
            try Task.checkCancellation()
            guard subscriptionsOwner == owner, model.watchAccount.channel?.id == owner else { throw CancellationError() }
            return results
        }
        try Task.checkCancellation()
        guard subscriptionsOwner == owner, model.watchAccount.channel?.id == owner else { throw CancellationError() }
        let illustrated = try await Self.illustrate(results, enriched: WatchVideo.withKnownOwners(enriched, from: following),
                                                   counts: counts) {
            await model.watchAccount.api.withChannelPictures($0, token: token)
        }
        try Task.checkCancellation()
        guard subscriptionsOwner == owner, model.watchAccount.channel?.id == owner else { throw CancellationError() }
        return illustrated
    }

    /// Keep the rank and any rows outside the statistics batch. A slow channel
    /// picture should never hold up a shelf whose counters are already known.
    static func illustrate(_ rows: [WatchVideo], enriched: [WatchVideo], counts: ([WatchVideo]) throws -> Void,
                           pictures: ([WatchVideo]) async -> [WatchVideo]) async throws -> [WatchVideo] {
        func merge(_ updates: [WatchVideo], into rows: [WatchVideo]) -> [WatchVideo] {
            let indexed = Dictionary(uniqueKeysWithValues: updates.map { ($0.id, $0) })
            return rows.map { indexed[$0.id] ?? $0 }
        }
        let counted = merge(enriched, into: rows)
        try counts(counted)
        try Task.checkCancellation()
        return merge(await pictures(enriched), into: counted)
    }

    // These are new recommendations from this connection only. Never send
    // guest or local history, or one account's feed to another account.
    static func homeStatsBatch(_ rows: [WatchVideo], owner: String?, homeChannel: String?,
                               pending: Set<String>, buffer: WatchPlaybackBuffer) -> [WatchVideo] {
        guard let owner, YouTubeIdentity.isChannel(owner), owner == homeChannel else { return [] }
        let clips = rows.filter { $0.identifiedShort && !pending.contains($0.id) }
        return shortStatsBatch(clips.map { buffer.preparedListing($0) })
    }

    private func prepareHomeCounts(_ rows: [WatchVideo], source: UUID, model: IllucetAppModel) {
        guard !model.fixtureMode, let owner = model.watchAccount.channel?.id,
              model.youtubeHome.connection == source, statsBatches.count < 2 else { return }
        let batch = Self.homeStatsBatch(rows, owner: owner, homeChannel: model.youtubeHome.identity?.channel.id,
                                       pending: Set(statsBatches.values.flatMap(\.ids)), buffer: startupBuffer)
        guard !batch.isEmpty else { return }
        let ticket = UUID(), epoch = startupBuffer.epoch
        // Publish the shelf first. One existing Data API call can fill up
        // to 50 rails, including a clip tapped while the batch was loading.
        let task = Task(priority: .utility) { [weak self, weak model] in
            defer { self?.statsBatches[ticket] = nil }
            // First publish the feed, enqueue artwork, and give the public
            // openings a chance to supply these counts at no extra cost.
            await Task.yield()
            guard let model, !Task.isCancelled, self?.startupBuffer.epoch == epoch,
                  let token = try? await model.watchAccount.accessToken(for: owner),
                  !Task.isCancelled, model.watchAccount.channel?.id == owner,
                  model.youtubeHome.subscriptionsSource(google: owner) == source,
                  let buffer = self?.startupBuffer, buffer.epoch == epoch else { return }
            let missing = Self.homeStatsBatch(batch, owner: owner, homeChannel: model.youtubeHome.identity?.channel.id,
                                              pending: [], buffer: buffer)
            guard !missing.isEmpty,
                  let results = try? await model.watchAccount.api.uploadStats(token: token, videos: missing),
                  !Task.isCancelled, let self, self.startupBuffer.epoch == epoch,
                  model.watchAccount.channel?.id == owner,
                  model.youtubeHome.subscriptionsSource(google: owner) == source else { return }
            for row in results {
                self.startupBuffer.countUpdate(for: row.id)(row.rankingLikes, row.listingComments)
            }
            // Some signed-in shelves supply only a title and poster. Reuse
            // the owner from this same response, without reordering the feed
            // or copying account dates and statistics into public history.
            guard self.usingYouTubeHome, self.request?.homeConnection == source,
                  self.request?.recommendationFeed == true else { return }
            let indexed = Dictionary(results.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let updated = self.videos.map { row in
                guard row.identifiedShort, let extra = indexed[row.id] else { return row }
                return row.fillingOwner(from: extra)
            }
            if updated != self.videos { self.videos = updated }
        }
        statsBatches[ticket] = (Set(batch.map(\.id)), task)
    }

    static func shortStatsBatch(_ rows: [WatchVideo]) -> [WatchVideo] {
        let missing = WatchVideo.unique(rows, showShorts: true).filter {
            $0.identifiedShort && ($0.rankingLikes == nil || $0.listingComments == nil)
        }
        guard missing.count > 50 else { return missing }
        // Leave at least half the batch for known creators when discovery
        // returns anonymous entries. No separate request per Short.
        let known = missing.filter { $0.channelID != nil }
        let anonymous = missing.filter { $0.channelID == nil }.prefix(max(25, 50 - known.count))
        return Array(known.prefix(50 - anonymous.count)) + anonymous
    }

    private func discover(_ input: WatchBrowseRequest, model: IllucetAppModel, mix: WatchFeed, batch: Int,
                          existing: [WatchVideo], feedback: WatchFeedback, refresh: Bool,
                          generation id: UUID) async throws -> [WatchVideo] {
        let opening = batch == 0 && videos.isEmpty
        // Keep refresh atomic. For a continuation the visible prefix is fixed,
        // so the first new movies can appear while we retrieve the next shelf.
        let incremental = opening || batch > 0 || !existing.isEmpty
        #if DEBUG
        let start = ContinuousClock.now
        defer {
            if Self.liveFeed, opening { print("Home discovery finished after \(start.duration(to: .now))") }
        }
        #endif
        let includedOwner = input.topic == nil && input.includeSubscriptions ? input.owner : nil
        let nearby = input.personalized && input.topic == nil ? model.watchLibrary.publicSuggestions() : []
        let excluded = Set(existing.map(\.id))
        // Independent of the subscription directory. A simultaneous token
        // refresh is already shared by the account.
        async let popular = recentChart(for: includedOwner, model: model)
        var following = [WatchVideo]()
        if let includedOwner {
            following = await subscriptionVideos(owner: includedOwner, model: model, refresh: refresh, next: batch > 0)
                .filter(feedback.includes)
            try Task.checkCancellation()
            guard generation == id else { throw CancellationError() }
        }
        var leading = [String]()
        if opening && !following.isEmpty {
            let first = mix.mix(groups: [], subscriptions: following, shorts: [], excluding: excluded,
                                hideFinished: input.hideFinished, awaitingShorts: input.shorts)
                .filter { !$0.identifiedShort }.prefix(3)
            leading = first.map(\.id)
            try publishPartialPage(Array(first), generation: id, input: input, model: model)
        }
        let topics = mix.discoveryTopics(subscriptions: following)
        let number = (batch / 4) % 5
        var groups = [[WatchVideo]]()
        let queries = topics.enumerated().map { $0.element.query(mix.round + $0.offset) }
        let wantShelf = input.shorts && batch == 0
        let shelfSubscriptions = wantShelf ? following : []
        var openingReads = YouTubeAPI.OpeningShorts()
        defer { openingReads.cancel() }
        if !shelfSubscriptions.isEmpty {
            openingReads.start(api: .live, topic: [], following: shelfSubscriptions, turn: mix.round)
        }
        try await homeTopics.listings(queries, page: number, shorts: false, onArrival: { [weak self] rows in
            guard wantShelf, self?.generation == id else { return }
            openingReads.start(api: .live, topic: rows.filter(feedback.includes),
                               following: shelfSubscriptions, turn: mix.round)
        }) { query in
            try await model.runtime.searchYouTube(query, page: number, homeTopic: true)
        } receive: { index, rows in
            guard generation == id else { throw CancellationError() }
            let topic = topics[index]
            groups.append(rows.filter(feedback.includes).map { item in
                var item = item
                item.topic = topic.rawValue
                return item
            })
            if incremental, leading.count < 6, index + 1 < topics.count || includedOwner != nil {
                let next = mix.mix(groups: groups, subscriptions: following, shorts: [], excluding: excluded,
                                   hideFinished: input.hideFinished, leadingIDs: leading, existing: existing,
                                   related: nearby, awaitingShorts: input.shorts)
                    .filter { !$0.identifiedShort && (!mix.watched.contains($0.id) || leading.contains($0.id)) }
                    .prefix(6)
                if next.count > leading.count {
                    leading = next.map(\.id)
                    try publishPartialPage(Array(next), after: existing, generation: id, input: input, model: model)
                    #if DEBUG
                    if Self.liveFeed { print("Home first result published after \(start.duration(to: .now))") }
                    #endif
                }
            }
        }

        let shelfGroups = wantShelf ? groups : []
        let prepared = openingReads
        async let openingShelf = YouTubeAPI.live.recentPublicShorts(from: shelfGroups, turn: mix.round,
                                                                    following: shelfSubscriptions, opening: prepared)
        let rising = await popular.filter { item in
            feedback.includes(item) && topics.contains(where: { $0.matches(item) })
        }
        if !rising.isEmpty { groups.append(rising) }
        try Task.checkCancellation()
        guard generation == id else { throw CancellationError() }
        guard !groups.isEmpty || !following.isEmpty || !nearby.isEmpty else { throw YouTubeError.unavailable }
        var pinnedClips = [String]()
        func ranked(_ clips: [WatchVideo], awaitingShorts: Bool = false) -> [WatchVideo] {
            let ranked = mix.mix(groups: groups, subscriptions: following, shorts: clips, excluding: excluded,
                                 hideFinished: input.hideFinished, leadingIDs: leading, existing: existing, related: nearby,
                                 awaitingShorts: awaitingShorts, leadingClips: pinnedClips)
            return WatchVideo.withKnownOwners(ranked, from: following + existing.suffix(48))
        }
        guard input.shorts else { return ranked([]).filter { !$0.identifiedShort } }
        if incremental {
            let movies = ranked([], awaitingShorts: true).filter { !$0.identifiedShort }
            leading = movies.map(\.id)
            try publishPartialPage(movies, after: existing, generation: id, input: input, model: model)
        }
        var recent = [WatchVideo]()
        if batch == 0 {
            // Show an early public shelf immediately. Only finish early
            // when there are enough clips for all the movies on this page.
            recent = await openingShelf.filter(feedback.includes)
            try Task.checkCancellation()
            guard generation == id else { throw CancellationError() }
            let early = ranked(recent)
            let shelf = early.filter(\.identifiedShort).prefix(4)
            let followed = Set(following.compactMap(\.channelID))
            let creators = Set(shelf.compactMap(\.channelID))
            if creators.count == 4 && followed.intersection(creators).count == min(2, followed.count) {
                if opening || (refresh && early.lazy.filter({ !$0.identifiedShort }).prefix(2).count == 2) {
                    // On pull, swap the opening together, then let Home warm
                    // the new videos while the following shelves finish.
                    try publishPartialPage(early, generation: id, input: input, model: model)
                    pinnedClips = shelf.map(\.id)
                    if refresh {
                        leading = early.filter { !$0.identifiedShort }.map(\.id)
                        refreshing = false
                    }
                }
                let movies = early.filter { !$0.identifiedShort }
                let clips = early.filter(\.identifiedShort)
                if clips.count >= WatchFeed.homeClipCount(movies: movies.count) {
                    let updated = try await shortListings(clips, following: following,
                                                          owner: includedOwner, model: model) { counted in
                        if opening { try publishPartialPage(movies + counted, generation: id, input: input, model: model) }
                    }
                    return movies + updated
                }
            }
        }
        let clips = try await shortSources(for: mix, model: model, batch: batch, following: following,
                                          owner: includedOwner, existing: existing, discovery: batch == 0 ? [] : groups,
                                          opening: recent, nearby: nearby, homeGeneration: id) { counted in
            guard incremental else { return }
            let available = ranked(counted)
            if available.lazy.filter(\.identifiedShort).prefix(4).count == 4 {
                try publishPartialPage(available, after: existing, generation: id, input: input, model: model)
            }
        }
        return ranked(clips)
    }

    static var liveShelf: Bool {
        #if DEBUG && targetEnvironment(simulator)
        ProcessInfo.processInfo.arguments.contains("--ui-testing") &&
            ProcessInfo.processInfo.environment["ILLUCET_SHELF_LIVE"] == "1"
        #else
        false
        #endif
    }

    #if DEBUG
    // Only the order and card titles are fixed. No counters, streams,
    // comments or profile data are supplied to this guest test.
    private static let shelf = ProcessInfo.processInfo.arguments.contains("--ui-watch-resume") ? [
        WatchVideo(id: "IObVISRDfvM", title: "9to5Mac", duration: 502)
    ] : [
        WatchVideo(id: "YE7VzlLtp-4", title: "Big Buck Bunny", duration: 596),
        WatchVideo(id: "IObVISRDfvM", title: "9to5Mac"),
        WatchVideo(id: "_9Jn2j6tcO0", title: "MKBHD", isShort: true),
        WatchVideo(id: "zHRSYjrXkb4", title: "Better Stack", isShort: true),
        WatchVideo(id: "NhM-Y89s8yo", title: "National Geographic", isShort: true),
        WatchVideo(id: ProcessInfo.processInfo.environment["ILLUCET_SHELF_SHORT_ID"] ?? "E-LHnS-93Do",
                   title: ProcessInfo.processInfo.environment["ILLUCET_SHELF_SHORT_ID"] == nil ? "10Gbps!" : "Fourth Short",
                   isShort: true)
    ]
    #endif

    static var liveSwipes: Bool {
        #if DEBUG && targetEnvironment(simulator)
        ProcessInfo.processInfo.arguments.contains("--ui-testing") &&
            ProcessInfo.processInfo.environment["ILLUCET_SWIPE_LIVE"] == "1"
        #else
        false
        #endif
    }

    #if DEBUG
    private static var swipeIDs = Set<String>()
    #endif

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

    static var pagedHomeFixture: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--ui-watch-docked-paging")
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
        if liveSwipes && swipeIDs.contains(video.id) { return false }
        if liveShelf && shelf.contains(where: { $0.id == video.id }) { return false }
        #endif
        return true
    }

    func shortPage(_ index: Int, excluding existing: [WatchVideo], model: IllucetAppModel, personalized: Bool, hideFinished: Bool,
                   includeSubscriptions: Bool) async throws -> [WatchVideo] {
        if model.fixtureMode && !Self.liveFeed {
            #if DEBUG
            if Self.liveShelf { return existing.isEmpty && index == 0 ? Self.shelf.filter(\.identifiedShort) : [] }
            if Self.liveSwipes {
                guard index == 0, existing.isEmpty, model.watchAccount.channel == nil else { return [] }
                let channel = "UCBJycsmduvYEL83R_U4JriQ"
                let page = try await model.runtime.watchChannel(channel, tab: .shorts)
                let clips = Array(page.items.filter {
                    $0.identifiedShort && ($0.channelID == nil || $0.channelID == channel)
                }.prefix(3))
                Self.swipeIDs = Set(clips.map(\.id))
                return clips
            }
            if existing.isEmpty, ProcessInfo.processInfo.arguments.contains("--ui-watch-delayed-shelf") {
                // The Home shelf must win over a slower parallel Shorts page.
                try await Task.sleep(for: .seconds(30))
            }
            if ProcessInfo.processInfo.arguments.contains("--ui-watch-late-shorts") {
                try await Task.sleep(for: .seconds(1))
            }
            return Self.fixtureRows(round: round, search: "", changed: false).filter(\.identifiedShort)
            #else
            throw YouTubeError.unavailable
            #endif
        }
        let library = model.watchLibrary
        let profile = library.profile
        if let source = model.youtubeHome.connection {
            do {
                let page = try await model.youtubeHome.recommendations(
                    source: source, start: 0, after: existing, feedback: library.feedback,
                    hidden: hideFinished ? library.finishedIDs : [], showShorts: true, clipsOnly: true)
                try Task.checkCancellation()
                guard source == model.youtubeHome.connection, library.profile == profile else { throw CancellationError() }
                prepareHomeCounts(page.rows, source: source, model: model)
                return page.rows
            } catch is CancellationError { throw CancellationError() }
            catch {
                guard existing.isEmpty, source == model.youtubeHome.connection, library.profile == profile else { return [] }
            }
        }
        let mix = WatchFeed(topic: nil, round: round + index, history: personalized ? library.recommendationHistory : [],
                            available: library.topics, watched: personalized ? library.watchedIDs : [],
                            finished: library.finishedIDs, seed: personalized ? library.importedInterests : .init(),
                            suggestions: personalized ? library.suggestionMemory : .init())
        let owner = includeSubscriptions ? model.watchAccount.channel?.id : nil
        var following = [WatchVideo]()
        if let owner {
            following = await subscriptionVideos(owner: owner, model: model, next: index > 0).filter(library.feedback.includes)
        }
        let nearby = personalized ? library.publicSuggestions() : []
        let fresh = try await shortSources(for: mix, model: model, batch: index, following: following,
                                           owner: owner, existing: existing, nearby: nearby)
        guard profile == library.profile else { throw CancellationError() }
        return mix.mix(groups: [], subscriptions: following, shorts: fresh,
                       excluding: Set(existing.map(\.id)), hideFinished: hideFinished, existing: existing,
                       related: nearby).filter(\.identifiedShort)
    }

    static var pagedFixture: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--ui-watch-recommendations")
        #else
        false
        #endif
    }

    #if DEBUG
    static func fixtureRecommendations(page: Int, related: Bool) -> [WatchVideo] {
        guard (0..<2).contains(page) else { return [] }
        return (0..<5).map { offset in
            let index = page * 10 + offset * 2 + (related ? 0 : 1)
            return WatchVideo(id: String(format: "row%08d", index),
                              title: related ? "Behind the film \(index)" : "Science of light \(index)",
                              creator: "Creator \(index)", channelID: "UC" + String(format: "%022d", index),
                              topic: (related ? WatchTopic.film : .science).rawValue)
        }
    }

    private static func fixtureRows(round: Int, search: String, changed: Bool) -> [WatchVideo] {
        let longName = ProcessInfo.processInfo.arguments.contains("--ui-flow-long-byline")
        let films: [WatchVideo] = [
            .init(id: "YE7VzlLtp-4", title: "Big Buck Bunny",
                  creator: longName ? "The Infographics Show" : "Blender Foundation", duration: 596,
                  publishedAt: Date.now.addingTimeInterval(-10 * 3_600).ISO8601Format(), views: 1_104_700,
                  channelID: "UC0123456789012345678901"),
            .init(id: "sampleFilm1", title: "A walk by the water", creator: "Field Notes", duration: 773,
                  publishedAt: Date.now.addingTimeInterval(-16 * 3_600).ISO8601Format(), views: 38420,
                  channelID: "UC0123456789012345678902"),
            .init(id: "sampleFilm2", title: "The science of a perfect wave", creator: "Coast", duration: 418, views: 19400),
            .init(id: "sampleFilm3", title: "How paper becomes a forest", creator: "Studio", duration: 1285, views: 284000),
        ]
        let today = Calendar.current.startOfDay(for: .now)
        let creators = ["Short films", "Sound Studio", "Field Sketches", "Sunrise"]
        let counters = ProcessInfo.processInfo.arguments.contains {
            $0 == "--ui-watch-loading" || $0 == "--ui-watch-limited-short"
        }
        let clips: [WatchVideo] = ["Sketchbook in motion", "The sound of light", "Into the forest", "Golden hour",
                                   "Under the surface", "Flying with the wind", "A quiet city", "Where stars begin"]
            .enumerated().map { index, title in
                WatchVideo(id: index == 0 ? "sampleShort" : "shortClip0\(index)", title: title, creator: creators[index % creators.count],
                           duration: 52, isShort: true,
                           publishedAt: Calendar.current.date(byAdding: .day, value: -index, to: today)?.ISO8601Format(),
                           views: Int64(10234 + index * 162), channelID: "UC012345678901234567890\(3 + index % creators.count)",
                           rankingLikes: counters ? Int64(731 + index) : nil, listingComments: counters ? Int64(49 + index) : nil)
            }
        if !search.isEmpty {
            return (films + clips).filter { $0.title.localizedCaseInsensitiveContains(search) || $0.creator?.localizedCaseInsensitiveContains(search) == true }
        }
        if ProcessInfo.processInfo.arguments.contains("--ui-watch-repeated-shelves") {
            let moreFilms = (4...11).map { index in
                WatchVideo(id: String(format: "film%07d", index), title: "Film \(index)",
                           creator: "Channel \(index)", duration: 425)
            }
            let moreShorts = (8...11).map { index in
                WatchVideo(id: String(format: "clip%07d", index), title: "Clip \(index)",
                           creator: creators[index % creators.count], duration: 43, isShort: true)
            }
            return films + moreFilms + clips + moreShorts
        }
        if changed { return Array(films.reversed()) + Array(clips.reversed()) }
        return films + clips
    }
    #endif
}
