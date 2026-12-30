import Combine
import SwiftUI

struct WatchView: View {
    // Only the page zooms in. Moving the bar during entry can put a
    // neighboring tab under a finger between touch-down and lift.
    private static var launcher: (scale: CGFloat, anchor: UnitPoint) {
        UIDevice.current.userInterfaceIdiom == .phone
            ? (0.52, UnitPoint(x: 0.13, y: 0.94))
            : (0.72, UnitPoint(x: 0.22, y: 0.06))
    }

    static var workspaceTransition: AnyTransition {
        let collapse = AnyTransition.scale(scale: launcher.scale, anchor: launcher.anchor)
        return .asymmetric(insertion: .opacity, removal: collapse.combined(with: .opacity))
    }

    static func entryScale(from tab: AppTab?, reduceMotion: Bool) -> CGFloat {
        tab == nil || reduceMotion ? 1 : launcher.scale
    }

    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var library: WatchLibrary
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var scheme
    @Environment(\.illucetPalette) private var theme
    @Environment(\.illucetFloatingBarHeight) private var barHeight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pageExpanded = false
    @State private var watchBarHeight: CGFloat = 68
    @State private var clearedShort = false
    @ObservedObject var account: YouTubeAuthorization
    @ObservedObject var browser: WatchBrowser
    @Binding var carryingMovie: Bool
    let launcherTab: AppTab?
    @AppStorage("watch.keepOnExit") private var keepOnExit = false
    @State private var playingDownload: WatchDownloadFile?
    @State private var inboxTarget: WatchAlerts.Entry?
    private var alertCheck: UUID? {
        guard inFlow, !offline, scenePhase == .active, account.channel != nil,
              library.alerts.enabled, library.alerts.hasRules else { return nil }
        return library.alerts.refreshID
    }
    @State private var shortDrag: CGFloat = 0
    @State private var headerVisible = true
    @State private var feedPosition = ScrollPosition(edge: .top)
    private var inFlow: Bool { model.selectedTab == .watch }
    private var browsing: Bool { inFlow && !offline }
    private var keepMovie: Bool {
        keepOnExit && pictureInPicture && selected != nil && navigation.canMinimize
    }
    private var shortsVisible: Bool { tab == .shorts && (selected == nil || minimized) }
    private var obscureMovie: Bool {
        shortsVisible || playingDownload != nil ||
            (navigation.channelInFront && !minimized && !(pictureInPicture && navigation.canMinimize))
    }
    @StateObject private var actions = WatchActions()
    @StateObject private var details = WatchVideoPage()
    @AppStorage("watch.showShorts") private var showShorts = true
    @AppStorage("watch.hideFinished") private var hideFinished = true
    @AppStorage("watch.remember") private var savesHistory = true
    private var remember: Bool { !library.incognito && savesHistory }
    @AppStorage("watch.personalized") private var personalized = true
    @AppStorage("watch.inline") private var inline = WatchPreviewMode.wifi
    @AppStorage("watch.resume") private var resumeQueued = true
    @State private var prediction = WatchUpcomingVideo.defaultValue
    @State private var homeCache = WatchHomeLayout.Cache()
    private var movieID: String? { selected == nil ? nil : prediction.owner ?? selected?.id }
    @State private var thermal = ProcessInfo.processInfo.thermalState
    @AppStorage("watch.topic") private var savedTopic = ""
    @AppStorage("watch.section") private var savedSection = WatchSection.discover
    @State private var temporaryTopic = ""
    @State private var temporarySection = WatchSection.discover
    private var topic: String {
        get { library.incognito ? temporaryTopic : savedTopic }
        nonmutating set {
            if library.incognito { temporaryTopic = newValue } else { savedTopic = newValue }
        }
    }
    private var section: WatchSection {
        get { library.incognito ? temporarySection : savedSection }
        nonmutating set {
            if library.incognito { temporarySection = newValue } else { savedSection = newValue }
        }
    }
    @AppStorage("watch.includeSubscriptions") private var includeSubscriptions = true
    @State private var query = ""
    @State private var search = ""
    @State private var submittedSearchAccount: UUID?
    @State private var searching = false
    @State private var filters = WatchSearchFilters()
    @State private var draftFilters = WatchSearchFilters()
    @State private var filterSheet = false
    private var editingSearch: Bool { searching && (focused || search.isEmpty || query != search) }
    @State private var selected: WatchSelection?
    @State private var minimized = false
    @EnvironmentObject private var breaks: WatchBreakSession
    @StateObject private var navigation: WatchPresentation
    @State private var pressurePause: UUID?
    @State private var playbackEpoch = 0

    init(account: YouTubeAuthorization, browser: WatchBrowser, carryingMovie: Binding<Bool>, launcherTab: AppTab?) {
        self.account = account
        self.browser = browser
        _path = State(initialValue: browser.launchPath)
        _carryingMovie = carryingMovie
        self.launcherTab = launcherTab
        _navigation = StateObject(wrappedValue: WatchPresentation(playback: browser.startupBuffer))
    }
    @AppStorage("watch.pip") private var pictureInPicture = true
    private var coversFeed: Bool { (selected != nil && !minimized) || navigation.channelInFront }
    @State private var tab: WatchTab = .home
    @State private var profile: WatchChannelProfile?
    @State private var shortSelection: WatchSelection?
    @State private var lastShortSwipe: ContinuousClock.Instant?
    @State private var rapidSwipes = false
    @State private var shortOrigin: WatchTab = .home
    @State private var shortsFailed = false
    @State private var shortsAttempt = 0
    @State private var settings = false
    @State private var connect = false
    @State private var confirmClear = false
    @State private var scrolling = false
    @AppStorage("watch.showOffline") private var showOffline = true
    @AppStorage("watch.showUpload") private var showUpload = false
    @State private var offline = false
    @State private var manageDownloads = false
    @State private var homeSize: CGSize = .zero
    @State private var sideStatusBar = false
    // The compact toolbar loses its buttons when moved between Duo displays.
    // A multi-column feed already has a pinned header with room for the actions.
    private var sideTools: Bool { sideStatusBar && columns == 1 && !searching }
    private var pinsHeader: Bool { UIDevice.current.userInterfaceIdiom == .pad || columns > 1 || searching || headerVisible }
    @ScaledMetric(relativeTo: .callout) private var minimumHomeCardWidth: CGFloat = 248
    private var columns: Int {
        guard homeSize.width >= 620, homeSize.height >= 520 else { return 1 }
        if homeSize.width >= 990 && homeSize.width > homeSize.height { return 3 }
        // Between four-Short shelves, use a row of three and a pair if
        // there is room for the text and controls at this type size.
        if UIDevice.current.userInterfaceIdiom == .pad, showShorts, section == .discover, search.isEmpty,
           library.shortcuts == nil || library.shortcuts == [.more],
           (homeSize.width - 56) / 3 >= max(248, minimumHomeCardWidth) { return 3 }
        return 2
    }
    @State private var previews = WatchPreviewCandidates()
    @State private var visibleCards = WatchPreviewCandidates()
    @State private var preview: String?
    @State private var path = NetworkPathSnapshot.unavailable
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @FocusState private var focused: Bool
    @State private var checkingBookmark: UUID?
    @State private var homeRefreshID = 0

    private var homeConnection: UUID? {
        model.youtubeHome.connection
    }

    private var searchAccount: UUID? {
        model.youtubeHome.searchConnection
    }

    private var subscriptionsSource: UUID? {
        model.youtubeHome.subscriptionsSource(google: account.channel?.id)
    }

    private var request: WatchBrowseRequest {
        WatchBrowseRequest(section: section, search: search, topic: WatchTopic(rawValue: topic), shorts: showShorts,
                           personalized: remember && personalized, hideFinished: remember && hideFinished,
                           owner: account.channel?.id, available: library.topics, includeSubscriptions: includeSubscriptions,
                           filters: search.isEmpty ? .init() : filters,
                           interests: search.isEmpty && remember && personalized ? library.importedInterests : .init(),
                           homeConnection: homeConnection,
                           searchConnection: !search.isEmpty && !filters.active && submittedSearchAccount == searchAccount
                               ? submittedSearchAccount : nil,
                           subscriptionsSource: section == .subscriptions ? subscriptionsSource : nil)
    }
    private var layout: WatchHomeLayout {
        let input = request
        let rows: [WatchVideo]
        switch section {
        case .youtubeResume: rows = remember ? library.continueFromYouTube : []
        case .recent: rows = library.history.map(\.video)
        case .saved: rows = library.saved
        case .discover, .subscriptions: rows = browser.results(for: input)
        }
        return homeCache.layout(rows, columns: columns, requireFour: input.recommendationFeed,
                                showShorts: !input.recommendationFeed || showShorts, feedback: library.feedback,
                                finished: input.recommendationFeed && input.hideFinished ? library.finishedIDs : [])
    }
    private var display: [WatchVideo] { layout.rows }

    private var feedIdle: Bool {
        !offline && tab == .home && (section == .discover || section == .subscriptions) && model.selectedTab == .watch &&
            scenePhase == .active && !settings && !connect && !searching && selected == nil && !navigation.channelInFront &&
            actions.sheet == nil && actions.failure == nil && !lowPower && !browser.refreshing &&
            breaks.status != .reminder
    }

    private var presentedSuggestions: Set<String> {
        guard remember && personalized, request.recommendationFeed, !offline, tab == .home, inFlow,
              !coversFeed, scenePhase == .active, !settings, !connect, !searching, !scrolling,
              actions.sheet == nil, !browser.refreshing, breaks.status != .reminder else { return [] }
        return visibleCards.visible
    }

    private var previewTarget: String? {
        guard feedIdle, search.isEmpty, inline.allows(path) else { return nil }
        // A small drag should not tear down the still-visible player only
        // to extract and decode the same opening on finger-up.
        if scrolling { return preview.flatMap { previews.visible.contains($0) ? $0 : nil } }
        return previews.target(in: display, skipping: previewMedia(for:))
    }

    private var queueHead: WatchVideo? {
        guard path.isUnmeteredLocalNetwork,
              !offline, !model.fixtureMode, model.selectedTab == .watch, scenePhase == .active,
              !lowPower, !breaks.blocksAutoplay else { return nil }
        return library.queue.first
    }

    private var visibleTargets: [WatchVideo] {
        guard feedIdle, !scrolling, search.isEmpty, path.isUnmeteredLocalNetwork,
              !model.fixtureMode, thermal == .nominal || thermal == .fair else { return [] }
        let queued = Set(library.queue.map(\.id))
        let rows = display
        let ids = visibleCards.preparationOrder(in: rows, first: previewTarget, columns: columns,
                                               includeShortsTab: showShorts && shortSelection == nil && thermal == .nominal,
                                               skipping: { queued.contains($0.id) || previewMedia(for: $0) })
        return ids.compactMap { id in rows.first { $0.id == id } }
    }

    private var canWarmComments: Bool {
        path.isUnmeteredLocalNetwork && !lowPower && (thermal == .nominal || thermal == .fair) && scenePhase == .active
            && !offline && (!model.fixtureMode || WatchBrowser.liveShelf) && model.selectedTab == .watch && !settings && !connect
    }

    private var canRetain: Bool {
        thermal != .serious && thermal != .critical && !lowPower && browsing && !breaks.blocksAutoplay &&
            (!model.fixtureMode || WatchBrowser.liveShelf || (WatchBrowser.liveSwipes && shortsVisible)) &&
            scenePhase == .active
    }

    private var canPrepare: Bool {
        canRetain && !settings && !connect && !navigation.channelInFront
    }

    private var cellularHome: Bool {
        tab == .home && !coversFeed && !searching && search.isEmpty && section == .discover &&
            library.playback.allowsCellularHome(on: path)
    }

    private var adaptiveEnabled: Bool {
        canPrepare && pressurePause == nil && (path.isUnmeteredLocalNetwork || cellularHome) && !editingSearch &&
            (tab == .home || shortsVisible || selected != nil)
    }

    private var homeStartState: AdaptivePlaybackEngine.HomeStart.State {
        guard adaptiveEnabled, tab == .home, !coversFeed, !searching, search.isEmpty,
              section == .discover || section == .subscriptions, thermal == .nominal else { return .away }
        return browser.refreshing ? .refreshing : .visible
    }

    private var shortLead: Int {
        if adaptiveEnabled { return AdaptivePlaybackEngine.shortLead + (rapidSwipes ? 4 : 0) }
        return 0
    }

    private var aggressive: Bool {
        canRetain && pressurePause == nil && path.isUnmeteredLocalNetwork &&
            thermal == .nominal && library.playback.aggressivePreloading
    }

    private var standbyShorts: [WatchVideo] {
        guard showShorts, !shortsVisible else { return [] }
        var result = [WatchVideo]()
        if let clip = shortSelection, library.feedback.includes(clip.video),
           !request.hideFinished || !library.finishedIDs.contains(clip.id) {
            result = [clip.video] + clip.shortWindow(limit: AdaptivePlaybackEngine.standbyCount - 1,
                                                      feedback: library.feedback)
        }
        if result.count < AdaptivePlaybackEngine.standbyCount {
            for clip in homeCache.openingClips(in: layout) where !result.contains(where: { $0.id == clip.id }) {
                result.append(clip)
                if result.count == AdaptivePlaybackEngine.standbyCount { break }
            }
        }
        return result
    }

    private var bufferTargets: [WatchVideo] {
        guard canPrepare else { return [] }
        if adaptiveEnabled {
            // Until the preview mounts it is still a normal tappable poster.
            let playing = [movieID, shortsVisible ? shortSelection?.id : nil,
                           preview == previewTarget ? preview : nil].compactMap { $0 }
            let useHome = !model.fixtureMode || WatchBrowser.liveShelf
            let page = useHome ? layout : WatchHomeLayout([], columns: columns, requireFour: true)
            if cellularHome {
                return AdaptivePlaybackEngine.cellularTargets(page, visible: visibleCards.visible, excluding: Set(playing))
            }
            let clips = shortsVisible ? shortSelection?.shortWindow(limit: shortLead, feedback: library.feedback, behind: 3) ?? [] : []
            let queue = queueHead == nil ? [] : Array(library.queue.prefix(3))
            var upcoming = Array(clips.prefix(2)) + Array(queue.prefix(1))
            upcoming += clips.dropFirst(2)
            upcoming += prediction.rows.prefix(4)
            upcoming += queue.dropFirst()
            upcoming += prediction.rows.dropFirst(4)
            return AdaptivePlaybackEngine.targets(layout: page, visible: visibleCards.visible, upcoming: upcoming,
                excluding: Set(playing), homeFirst: !shortsVisible && !coversFeed,
                standby: useHome ? standbyShorts : [], aggressive: aggressive)
        }
        if tab == .shorts {
            guard shortsVisible else { return [] }
            let limit = WatchShortBuffer.limit(on: path, thermal: thermal)
            return shortSelection?.shortWindow(limit: limit, feedback: library.feedback) ?? []
        }
        // Never predict a later queue item. The visible posters are separate
        // candidates, and the playing preview already owns its own player.
        if !library.queue.isEmpty { return queueHead.map { [$0] } ?? [] }
        if selected != nil {
            guard path.isUnmeteredLocalNetwork else { return [] }
            return Array(prediction.rows.prefix(1))
        }
        let first = previewTarget
        return visibleTargets.filter { $0.id != first }
    }

    private var tappable: Set<String> {
        guard adaptiveEnabled, !shortsVisible else { return [] }
        if !coversFeed && tab == .home { return visibleCards.visible }
        return !minimized && selected != nil ? prediction.visible : []
    }

    private func prepareUpcomingItems(_ candidates: [WatchVideo], visible: Set<String>) async {
        let buffer = navigation.playback
        let epoch = buffer.epoch
        guard !Task.isCancelled else { return }
        let home = homeStartState
        // Reserve the initial group from the cards actually displayed. The
        // regular plan also contains saved queue items and earlier Shorts.
        var screen = [WatchVideo]()
        if home == .visible {
            let page = layout
            let first = page.offsets(of: visibleCards.visible).first ?? 0
            let start = first < max(2, page.columns) ? 0 : first
            screen = Array(page.ordered.dropFirst(start).prefix(WatchRequestQueue.homeLimit))
        }
        buffer.homeStart.update(home, rows: screen, columns: columns)
        let unmetered = path.isUnmeteredLocalNetwork
        let denied = path.isConstrained || (path.interface == .cellular && !library.playback.preloadOnCellular)
        if !unmetered && denied {
            // Retire speculative Home work immediately on a network change.
            // Keep any item that is in the middle of a handoff to playback.
            let handoff = shortsVisible ? shortSelection?.id : (movieID ?? preview)
            buffer.keepPrepared(Set(candidates.map(\.id)), transferring: handoff)
        }
        guard home != .refreshing else { return }
        if home == .visible, !screen.isEmpty {
            // Give the visible cells and their thumbnail requests the first
            // turn. A slow or missing image never gates a stream.
            await Task.yield()
            guard !Task.isCancelled, epoch == buffer.epoch else { return }
        }
        let targets = buffer.homeStart.prioritized(candidates, visible: visible)
        if adaptiveEnabled || aggressive {
            let current = shortsVisible ? shortSelection?.id : (movieID ?? preview)
            // A tap gets the first extractor turn. Reordering a busy screen
            // keeps the same paused players and jobs in the new window.
            if cellularHome && scrolling {
                // A flick through multiple screens must not start a stream per card.
                do { try await Task.sleep(for: .milliseconds(230)) } catch { return }
            } else if current != nil { await Task.yield() }
            else if scrolling {
                do { try await Task.sleep(for: .milliseconds(visible.isEmpty ? 140 : 45)) } catch { return }
            }
            guard !Task.isCancelled, epoch == buffer.epoch else { return }
            let resume = remember && resumeQueued
            let inline = canWarmComments && feedIdle ? preview : nil
            var discussions = canWarmComments ? AdaptivePlaybackEngine.discussionWindow(
                targets, inShorts: shortsVisible, watchingMovie: !shortsVisible && selected != nil && !minimized,
                columns: columns
            ).map(\.id) : []
            if let inline, !discussions.contains(inline) { discussions.insert(inline, at: 0) }
            let (updates, arrivals) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
            async let filling: Void = AdaptivePlaybackEngine.fill(targets, transferring: current, buffer: buffer,
                library: library, resume: resume, runtime: model.runtime, aggressive: aggressive,
                visible: visible, cellular: cellularHome, arrivals: arrivals)
            guard !discussions.isEmpty else { await filling; return }
            // A URL can arrive well before the opening bytes. Revisit the
            // queue when a player buffers or the visible preview starts.
            let opening = buffer.openingBuffered.sink { _ in arrivals.yield(()) }
            defer { opening.cancel() }
            // A slow author photo must not hold up the next Short's text.
            // Queue only IDs so pressure can still evict a page and its images.
            let (pictures, authors) = AsyncStream.makeStream(of: String.self, bufferingPolicy: .bufferingNewest(discussions.count))
            async let artwork: Void = buffer.discussions.preparePictures(pictures)
            defer { authors.finish() }
            // Look at retained items now and revisit as openings arrive. One
            // speculative discussion at a time, using the engine's delivery checks.
            arrivals.yield(())
            for await _ in updates {
                guard !Task.isCancelled, buffer.epoch == epoch else { return }
                while let index = discussions.firstIndex(where: { buffer.preparedForDiscussion($0, preview: $0 == inline) }) {
                    guard buffer.delivery().hasSpareBandwidth else { break }
                    let next = discussions.remove(at: index)
                    if await prepareDiscussion(next, epoch: epoch, visible: true) != nil { authors.yield(next) }
                    guard !Task.isCancelled, buffer.epoch == epoch else { return }
                }
                if discussions.isEmpty { break }
            }
            authors.finish()
            await artwork
            await filling
            return
        }
        buffer.endWindow()
        // A short grace period protects a tap during the feed-to-player handoff.
        if targets.isEmpty || tab != .shorts {
            do { try await Task.sleep(for: .milliseconds(targets.isEmpty ? 650 : 180)) } catch { return }
        }
        guard !Task.isCancelled, buffer.epoch == epoch else { return }
        buffer.discussions.trim()
        guard WatchMemory.canPrepare() else {
            buffer.keepPrepared([])
            buffer.endShorts()
            return
        }
        let current = shortsVisible ? shortSelection?.id : nil
        buffer.keepPrepared(Set(targets.map(\.id)), transferring: current)
        if tab == .shorts {
            let clips = targets.filter { $0.id != shortSelection?.id && $0.id != selected?.id }
            await buffer.prepareShorts(clips, current: current, speed: library.speed(short: true), resume: { clip in
                remember && resumeQueued ? library.playbackRecord(clip.id)?.resumeAt ?? 0 : 0
            }) { id, catalog in
                try await buffer.opening(id, catalog: catalog, runtime: model.runtime, short: true)
            }
        } else {
            for (index, video) in targets.enumerated() {
                guard buffer.canSpeculate(), !Task.isCancelled, buffer.epoch == epoch, video.id != selected?.id else { break }
                let position = remember && resumeQueued ? library.playbackRecord(video.id)?.resumeAt ?? 0 : 0
                let speed = library.speed(short: video.identifiedShort)
                await buffer.prepareNext(video, resumeAt: position, speed: speed, distance: index + 1,
                                         waitForReady: index + 1 == targets.count) { catalog in
                    try await buffer.opening(video.id, catalog: catalog, runtime: model.runtime, short: video.identifiedShort)
                }
            }
        }
        guard !Task.isCancelled, buffer.epoch == epoch else { return }
        guard let next = targets.first else { return }
        // Playback gets first use of the extractor. Warm one public discussion
        // only once the player is ready and the user has settled on this page.
        if buffer.canSpeculate(), canWarmComments, shortsVisible || selected != nil && !minimized, buffer.preparedForDiscussion(next.id) {
            if !shortsVisible {
                do { try await Task.sleep(for: .milliseconds(440)) } catch { return }
            }
            guard !Task.isCancelled, epoch == buffer.epoch else { return }
            if let entry = await prepareDiscussion(next.id, epoch: epoch) {
                await WatchArtwork.loader.prepareComments(entry.page, pictures: entry.pictures, count: 3)
                buffer.discussions.trim()
            }
        }
        do { try await Task.sleep(for: .seconds(900)) } catch { return }
        buffer.keepPrepared([])
    }

    private func prepareDiscussion(_ id: String, epoch: Int, visible: Bool = false) async -> WatchDiscussionCache.Entry? {
        let buffer = navigation.playback
        let entry = await buffer.discussions.prepare(id) {
            try await model.runtime.watchDetails(for: id, prefetch: true, firstPage: visible)
        }
        guard !Task.isCancelled, epoch == buffer.epoch else { return nil }
        if entry != nil { browser.updateHomeCredit(for: id) }
        return entry
    }

    private func shortVisibility(_ id: String, visible: Bool) {
        visibleCards.show(id, visible: visible)
    }

    var body: some View {
        let targets = bufferTargets
        let visible = tappable
        let plan = targets.map(\.id) + ["visible"] + visible.sorted() + [movieID ?? "", shortSelection?.id ?? "", preview ?? "", String(minimized), String(aggressive),
                                        String(canWarmComments), String(adaptiveEnabled), String(cellularHome), String(playbackEpoch),
                                        String(path.isConstrained), homeStartState.rawValue]
        return pages
            .scaleEffect(pageExpanded ? 1 : Self.entryScale(from: launcherTab, reduceMotion: reduceMotion),
                         anchor: Self.launcher.anchor)
            .overlay(alignment: .bottom) { if !(shortsVisible && clearedShort) && (!minimized || shortsVisible) { watchNavigation } }
            .task(id: pressurePause) {
                guard let pause = pressurePause else { return }
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                if pressurePause == pause { pressurePause = nil }
            }
            .environmentObject(navigation)
            .environment(\.prepareCommentPictures, canWarmComments)
            .environment(\.flowHasPlayer, selected != nil || shortsVisible)
            .onAppear {
                // Mark even a direct entry complete. A minimized movie can keep
                // this same view mounted while the user visits the other tabs.
                withAnimation(launcherTab == nil || reduceMotion ? nil : .smooth(duration: 0.35)) {
                    pageExpanded = true
                }
                #if DEBUG
                if model.fixtureMode, ProcessInfo.processInfo.environment["ILLUCET_CHANNEL_PAGES_LIVE"] == "1" {
                    if ProcessInfo.processInfo.arguments.contains("--ui-featured-creator") {
                        navigation.showChannel(WatchSearchPage.Channel(id: "UCBJycsmduvYEL83R_U4JriQ",
                                                                       name: "Marques Brownlee").destination)
                    } else {
                        navigation.showChannel(.init(id: "KfODG5REyss", title: "YouTube video", creator: "Veritasium",
                                                     channelID: "UCHnyfMqiRRG1u-2MsSQLbXA"))
                    }
                }
                #endif
            }
            .accessibilityHidden(breaks.status == .reminder)
            .allowsHitTesting(breaks.status != .reminder)
            .overlay {
                if breaks.status == .reminder { WatchBreakView() }
            }
            .onChange(of: breaks.status) { _, status in
                if status == .reminder {
                    settings = false
                    connect = false
                    actions.sheet = nil
                    focused = false
                }
            }
            // An account, scene or memory reset can invalidate the buffer
            // without changing a single visible video ID.
            .onReceive(navigation.playback.$epoch.removeDuplicates()) { playbackEpoch = $0 }
            .onReceive(navigation.playback.openingBuffered) { browser.updateHomeCredit(for: $0) }
            .task(id: plan) { await prepareUpcomingItems(targets, visible: visible) }
            #if DEBUG && targetEnvironment(simulator)
            .task(id: browser.videos.isEmpty) {
                // Skip XCUITests' wait for the scroll view to become idle.
                guard WatchBrowser.liveShelf, WatchSwipeTrial.trialID == nil,
                      let delay = Int(ProcessInfo.processInfo.environment["ILLUCET_SHELF_TAP_MS"] ?? ""),
                      (0...3000).contains(delay),
                      let id = ProcessInfo.processInfo.environment["ILLUCET_SHELF_SHORT_ID"],
                      let fourth = layout.ordered.filter(\.identifiedShort).dropFirst(3).first, fourth.id == id else { return }
                if delay > 0 {
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                }
                guard !Task.isCancelled, tab == .home else { return }
                open(.init(video: fourth, collection: display))
            }
            #endif
            .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
                thermal = ProcessInfo.processInfo.thermalState
                if thermal == .serious || thermal == .critical { navigation.playback.clear(keepingPlayback: true) }
            }
            .task(id: alertCheck) {
                guard alertCheck != nil else { return }
                while !Task.isCancelled {
                    await library.alerts.refresh(model: model)
                    do { try await Task.sleep(for: .seconds(5 * 60)) } catch { return }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { breaks.update() }
                if phase == .background { navigation.clearPreview(); navigation.playback.enterBackground() }
            }
            .onDisappear { navigation.playback.clear() }
            .onChange(of: remember && personalized) { _, enabled in
                if !enabled {
                    library.releaseSuggestions()
                    library.homeOpening?.clear()
                }
            }
            .task(id: browsing ? homeConnection : nil) {
                guard browsing, homeConnection != nil else { return }
                let home = model.youtubeHome
                await home.refreshIdentity()
                guard let identity = home.identity, !Task.isCancelled else { return }
                await home.portrait.refresh(from: identity.profile) { url in
                    await WatchArtwork.loader.avatar(url, cache: false)
                }
            }
            .task(id: browsing && remember && scenePhase == .active ? model.youtubeHome.historyConnection.map {
                $0.uuidString + "." + String(homeRefreshID)
            } : nil) {
                let home = model.youtubeHome
                guard browsing, remember, scenePhase == .active, let source = home.historyConnection else { return }
                let prior = home.history.recent.rows.first
                await home.refreshProgress(force: true)
                guard let prior, !Task.isCancelled, source == home.historyConnection else { return }
                let check = UUID()
                defer { if checkingBookmark == check { checkingBookmark = nil } }
                // A paused browser tab can briefly omit the timestamp even
                // when the video is still present. Retry off the play path.
                for attempt in 0..<2 {
                    guard !home.history.readFailed else { return }
                    let change = home.history.recent.change(since: prior)
                    guard let delay = change.retryDelay(attempt: attempt, viewingContinue: showsYouTubeResume) else { return }
                    if change == .missingTimestamp { checkingBookmark = check }
                    do { try await Task.sleep(for: delay) } catch { return }
                    guard !Task.isCancelled, source == home.historyConnection, scenePhase == .active,
                          remember, browsing, tab != .shorts, selected == nil || minimized,
                          home.history.recent.change(since: prior).retryDelay(attempt: attempt, viewingContinue: showsYouTubeResume) != nil
                    else { return }
                    await home.refreshProgress(force: true)
                }
            }
            .onChange(of: sections, initial: true) { _, available in
                if !available.contains(section) { section = .discover }
            }
            .onChange(of: remember) { _, enabled in
                if !enabled { model.youtubeHome.history.cancel() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                pressurePause = UUID()
                browser.releaseHome()
                model.youtubeHome.discardPages()
                library.releaseSuggestions()
                WatchArtwork.loader.releaseMemory()
                navigation.playback.clear(keepingPlayback: true)
            }
    }

    private var pages: some View {
        ZStack {
            home
                #if compiler(>=6.4.1)
                // Only move actions out of the header when a side inset has
                // room for the system's vertical toolbar (in either direction).
                .onGeometryChange(for: Bool.self) { proxy in
                    guard #available(iOS 27.1, *) else { return false }
                    let edges = proxy.safeAreaInsets
                    return abs(edges.leading - edges.trailing) >= 44 && proxy.size.height >= 400
                } action: { sideStatusBar = $0 }
                #endif
                .opacity(tab == .home || (shortDrag != 0 && shortOrigin == .home) ? 1 : 0)
                .allowsHitTesting(tab == .home && !coversFeed)
                .accessibilityHidden(tab != .home || coversFeed)
            if tab == .profile || (tab == .shorts && shortOrigin == .profile) {
                WatchProfileView(account: account, profile: profile, connect: { connect = true },
                                 settings: { settings = true }, search: {
                                     browse(.discover)
                                     startSearch()
                                 }, browse: browse, offline: { openDownloads(manage: true) }, play: open)
                    .opacity(tab == .profile || (shortDrag != 0 && shortOrigin == .profile) ? 1 : 0)
                    .allowsHitTesting(tab == .profile && !coversFeed)
                    .accessibilityHidden(tab != .profile || coversFeed)
            }
            if shortsVisible, inFlow {
                shorts.padding(.bottom, barHeight > 0 && !clearedShort ? watchBarHeight : 0)
                    .background(Color.black.ignoresSafeArea())
                    .environment(\.shortDismissal, $shortDrag)
                    .scaleEffect(reduceMotion ? 1 : 1 - min(0.16, abs(shortDrag) / max(homeSize.width, 300) * 0.32))
                    .offset(x: reduceMotion ? 0 : shortDrag)
                    .opacity(navigation.channelInFront ? 0 : 1)
                    .accessibilityHidden(navigation.channelInFront)
                    .allowsHitTesting(!navigation.channelInFront)
            }
        }
        .environment(\.watchBrowsing, browsing)
        .onChange(of: browsing) { _, active in
            if !active { browser.suspendBrowsing() }
        }
        .opacity(inFlow ? 1 : 0)
        .allowsHitTesting(browsing)
        .accessibilityHidden(!inFlow || offline)
        .onChange(of: keepMovie, initial: true) { _, value in carryingMovie = value }
        .onChange(of: navigation.channelInFront) { _, visible in
            if visible, selected != nil, !shortsVisible, pictureInPicture, navigation.canMinimize {
                minimized = true
            }
        }
        .onChange(of: minimized) { _, small in
            if !small, selected != nil {
                navigation.channelInFront = false
                offline = false
                if !inFlow { model.selectTab(.watch) }
            }
        }
        .onChange(of: tab) { _, value in
            if value != .shorts {
                shortDrag = 0
                clearedShort = false
                navigation.silenceShort()
            }
        }
        .onChange(of: account.channel) { _, _ in
            browser.clearPreviousAccount(owner: account.channel?.id, connection: homeConnection)
            profile = nil
            shortSelection = nil
        }
        .onChange(of: homeConnection) { _, _ in
            browser.clearPreviousAccount(owner: account.channel?.id, connection: homeConnection)
            if !search.isEmpty { stopSearch() }
            shortSelection = nil
            if tab == .shorts { returnFromShorts() }
            feedPosition.scrollTo(edge: .top)
        }
        .onChange(of: searchAccount) { _, _ in submittedSearchAccount = nil }
        .onChange(of: library.profile) { _, _ in
            stopSearch()
            inboxTarget = nil
            selected = nil
            navigation.clear()
            minimized = false
            shortSelection = nil
            if tab == .shorts { tab = .home }
        }
        .task(id: browsing ? account.channel?.id : nil) {
            guard browsing, let owner = account.channel?.id else { return }
            if profile?.channel.id != owner {
                guard let fresh = try? await account.watchProfile(owner: owner),
                      !Task.isCancelled, account.channel?.id == owner else { return }
                profile = fresh
            }
            if let profile, profile.channel.id == owner {
                await account.portrait?.refresh(from: profile) { url in
                    await WatchArtwork.loader.avatar(url, cache: false)
                }
            }
        }
        .onChange(of: showShorts) { _, enabled in
            if !enabled, tab == .shorts { returnFromShorts() }
            if !enabled, filters.kind == "shorts" { filters.choose(.type, "") }
            shortSelection = nil
        }
        .onChange(of: library.topics) { _, _ in if tab != .shorts { shortSelection = nil } }
        .onChange(of: model.selectedTab) { _, target in
            guard target != .watch else { return }
            if keepMovie {
                minimized = true
                navigation.leaveChannel()
                navigation.clearPreview()
                navigation.playback.clear(keepingPlayback: true)
            } else {
                selected = nil
                minimized = false
                navigation.clear()
                carryingMovie = false
            }
            playingDownload = nil
            offline = false
            settings = false
            connect = false
            actions.sheet = nil
            stopSearch()
            tab = .home
        }
        .overlay {
            if offline {
                WatchDownloadsView(selected: $playingDownload, managing: manageDownloads) {
                    playingDownload = nil
                    offline = false
                }
                .accessibilityAddTraits(.isModal)
            }
        }
        .sheet(isPresented: Binding(get: { library.alerts.openInbox && inFlow && library.alerts.enabled },
                                    set: { library.alerts.openInbox = $0 }), onDismiss: {
            guard let entry = inboxTarget else { return }
            inboxTarget = nil
            if let video = entry.video {
                open(.init(video: video, collection: []))
            } else {
                navigation.showChannel(.init(id: entry.channel, title: entry.name, creator: entry.name, channelID: entry.channel),
                                       post: entry.post)
            }
        }) {
            WatchInbox(alerts: library.alerts) { inboxTarget = $0 }
        }
        .sheet(isPresented: $filterSheet, onDismiss: {
            guard searching else { return }
            filters = draftFilters
            if !query.isEmpty && query != search { submit() }
        }) { WatchSearchOptions(filters: $draftFilters, showShorts: showShorts) }
        .sheet(isPresented: $settings) { WatchSettingsView(account: account) }
        .sheet(isPresented: $connect) { YouTubeConnectionView(account: account) }
        .modifier(WatchActionPresenter(actions: actions, details: details, play: open))
        .overlay {
            if let video = navigation.channel {
                NavigationStack(path: $navigation.linkedChannels) {
                    WatchChannelView(video: video, play: open, close: navigation.leaveChannel, openPost: navigation.post)
                        .navigationDestination(for: WatchSearchPage.Channel.self) { link in
                            WatchChannelView(video: link.destination, play: open, close: navigation.backFromChannel)
                        }
                }
                .id((video.channelID ?? video.id) + (navigation.post ?? ""))
                .environmentObject(actions)
                .opacity(navigation.channelInFront ? 1 : 0)
                .allowsHitTesting(navigation.channelInFront)
                .accessibilityHidden(!navigation.channelInFront)
            }
        }
        .overlay(alignment: .bottom) { if minimized && !shortsVisible { watchNavigation } }
        .overlay {
            if let choice = selected {
                WatchFloatingPlayer(minimized: minimized, bottomInset: barHeight > 0 ? watchBarHeight : 0) {
                    WatchViewer(selection: choice, account: account, close: {
                        selected = nil
                        minimized = false
                        navigation.returnToChannel()
                    }, minimized: $minimized)
                        .contentMargins(.bottom, 0)
                }
                .id(choice.id)
                // A keyboard in a presented comment composer can make the
                // movie page wider than tall and move its presentation anchor
                // into the sidebar. Only a floating player should move for it.
                .ignoresSafeArea(.keyboard, edges: minimized ? [] : .bottom)
                .environment(\.movieObscured, obscureMovie)
                .environment(\.discoveryBrowser, browser)
                .accessibilityHidden(obscureMovie)
                .allowsHitTesting(!obscureMovie)
                .opacity(obscureMovie ? 0 : 1)
            }
        }
        .onPreferenceChange(WatchUpcomingVideo.self) { prediction = $0 }
        .onPreferenceChange(WatchShortCleared.self) { clearedShort = $0 }
    }

    @ViewBuilder private var watchNavigation: some View {
        if !offline, barHeight > 0, model.selectedTab == .watch,
           navigation.channelInFront || selected == nil || minimized || !navigation.hidesBar {
            IllucetFloatingTabBar(items: WatchTab.navigation(showShorts: showShorts), selected: tab,
                                   profileTab: .profile, picture: WatchProfilePicture(account: account, size: 27, incognito: library.incognito),
                                   iconsOnly: true, identifier: "watch.navigation", select: select)
                .frame(maxWidth: 540)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { watchBarHeight = $0 }
        }
    }

    private var openingShorts: WatchSelection? {
        guard !WatchBrowser.liveSwipes else { return nil }
        let ordered = homeCache.openingClips(in: layout)
        return ordered.first.map { .init(video: $0, collection: ordered) }
    }

    @ViewBuilder private var shorts: some View {
        if let clip = shortSelection {
            // Paging and extending this same feed aren't new Home taps.
            // Reopening it here would cancel the next clip's pending lookup
            // before the new player can inherit it.
            WatchViewer(selection: clip, account: account, shortListings: browser.results(for: request),
                        loadClips: loadClips, shortLead: shortLead, onSelection: { page in
                if page.id != shortSelection?.id {
                    let now = ContinuousClock.now
                    rapidSwipes = lastShortSwipe.map { $0.duration(to: now) < .milliseconds(1_100) } ?? false
                    lastShortSwipe = now
                }
                if tab == .shorts { shortSelection = page }
            }, close: returnFromShorts)
        } else {
            openingShortsView
                .contentShape(Rectangle())
                .gesture(WatchPageBackSwipe(translation: $shortDrag, reduceMotion: reduceMotion,
                                            allowLeft: true, close: returnFromShorts))
        }
    }

    @ViewBuilder private var openingShortsView: some View {
        if shortsFailed {
            ContentUnavailableView {
                Label { Text("No Shorts available") } icon: { WatchShortsIcon(size: 44) }
            } actions: {
                Button("Try again") { shortsFailed = false; shortsAttempt += 1 }
                    .buttonStyle(.borderedProminent)
            }.environment(\.colorScheme, .dark)
        } else {
            ProgressView("Loading Shorts…").tint(.white).foregroundStyle(.white)
                .accessibilityIdentifier("watch.loadingShorts")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onChange(of: browser.videos, initial: true) { _, _ in
                    // The Home shelf can finish while this tab is opening.
                    // Accept the first result and cancel the redundant page.
                    guard tab == .shorts, shortSelection == nil, request.recommendationFeed,
                          let first = openingShorts else { return }
                    shortSelection = first
                }
                .task(id: shortsAttempt) {
                    let rows = (try? await loadClips(shortsAttempt, [])) ?? []
                    guard !Task.isCancelled, tab == .shorts, shortSelection == nil else { return }
                    if let first = rows.first {
                        shortSelection = .init(video: first, collection: rows, nextShortPage: shortsAttempt + 1)
                    } else { shortsFailed = true }
                }
        }
    }

    private func returnFromShorts() {
        guard tab == .shorts else { return }
        navigation.silenceShort()
        tab = shortOrigin
        navigation.returnToChannel()
    }

    private func parkMovie() {
        guard selected != nil else { return }
        if pictureInPicture && navigation.canMinimize {
            minimized = true
        } else {
            selected = nil
            minimized = false
            navigation.hidesBar = false
        }
    }

    private func loadClips(_ index: Int, _ existing: [WatchVideo]) async throws -> [WatchVideo] {
        try await browser.shortPage(index, excluding: existing, model: model, personalized: remember && personalized,
                                    hideFinished: remember && hideFinished, includeSubscriptions: includeSubscriptions)
    }

    private func open(_ selection: WatchSelection) {
        let selectedAt = ContinuousClock.now
        #if DEBUG
        if WatchBrowser.liveShelf { WatchSwipeTrial.shelfOpened(selection.id) }
        #endif
        var item = selection
        let upcoming = item.video.identifiedShort ? item.shortWindow(limit: max(3, shortLead), feedback: library.feedback) : []
        let id = item.id, runtime = model.runtime, buffer = navigation.playback
        let begin: (@Sendable () async throws -> WatchPlaybackStart)?
        if item.start == nil, !offline, scenePhase == .active, !WatchBrowser.useFixture(for: item.video, model: model) {
            let counts = item.video.identifiedShort ? buffer.countUpdate(for: id) : nil
            begin = { try await runtime.watchPlayback(for: id, counts: counts) }
        } else { begin = nil }
        buffer.select(id, requests: runtime.watchRequests, logging: library.playbackLog?.enabled == true,
                      upcoming: upcoming, now: selectedAt, begin: begin)
        if item.start == nil { navigation.clearPreview() }
        else { item.offerRestart = navigation.claimPreview(for: item.id) }
        if navigation.channelInFront { navigation.channelInFront = false }
        focused = false
        if showShorts, item.video.identifiedShort, !item.isQueue, !item.isPlaylist {
            parkMovie()
            if tab != .shorts { shortOrigin = tab }
            shortSelection = item
            tab = .shorts
        } else {
            if tab == .shorts { tab = shortOrigin }
            minimized = false
            selected = item
        }
    }

    private func select(_ destination: WatchTab) {
        focused = false
        if tab == .shorts && destination != .shorts { navigation.silenceShort() }
        if destination == .home, tab == .home, !coversFeed {
            headerVisible = true
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { feedPosition.scrollTo(edge: .top) }
        }
        let fromChannel = navigation.channelInFront
        navigation.leaveChannel()
        if selected != nil, !minimized {
            if destination == .exit && !keepMovie {
                selected = nil
                navigation.clear()
            } else {
                parkMovie()
            }
        }
        switch destination {
        case .exit:
            model.selectTab(.download)
        case .home:
            if fromChannel || tab == .home || section != .discover || searching { browse(.discover) }
            else { tab = .home }
        case .profile:
            tab = .profile
        case .shorts:
            guard showShorts, tab != .shorts else { return }
            shortOrigin = tab
            shortsFailed = false
            if shortSelection == nil || shortSelection.map({ !library.feedback.includes($0.video) ||
                (request.hideFinished && library.finishedIDs.contains($0.id)) }) == true {
                shortSelection = openingShorts
            }
            tab = .shorts
        }
    }

    private func openDownloads(manage: Bool = false) {
        manageDownloads = manage
        focused = false
        parkMovie()
        navigation.clearPreview()
        navigation.playback.clear(keepingPlayback: true)
        offline = true
    }

    private func browse(_ target: WatchSection) {
        stopSearch()
        section = target
        topic = ""
        tab = .home
        model.selectTab(.watch)
    }

    private var canLoadAhead: Bool {
        browsing && !lowPower && !settings && !connect && !searching && search.isEmpty &&
            scenePhase == .active && tab == .home && !coversFeed &&
            actions.sheet == nil && actions.failure == nil && breaks.status != .reminder &&
            (section == .discover || section == .subscriptions) && path.isSatisfied && !path.isConstrained &&
            (thermal == .nominal || thermal == .fair) && (!model.fixtureMode || WatchBrowser.liveFeed || WatchBrowser.pagedHomeFixture)
    }

    private func reload() async {
        guard browsing, !editingSearch else { return }
        if remember && !searching && section == .youtubeResume {
            await model.youtubeHome.refreshProgress(force: true)
            return
        }
        guard section == .discover || section == .subscriptions else { return }
        let input = request
        let refresh = browser.requestPage(input, model: model)
        await refresh.value
        guard !refresh.isCancelled, browsing, request == input else { return }
        library.alerts.requestRefresh()
        if tab != .shorts { shortSelection = nil }
        // Refresh progress independently. A slow history read must never
        // hold the Home refresh indicator or delay the new opening window.
        if remember && input.recommendationFeed { homeRefreshID &+= 1 }
    }

    private var home: some View {
        let layout = self.layout
        let rows = layout.rows
        let enabled = canLoadAhead
        let target = aggressive ? AdaptivePlaybackEngine.expandedOpenings : AdaptivePlaybackEngine.maxOpenings
        let openings = adaptiveEnabled && WatchMemory.available > AdaptivePlaybackEngine.reserve ? target : 0
        let window = enabled ? layout.ahead(of: visibleCards.visible, path: path, openings: openings) : WatchHomeLayout.Window()
        let openingPosters = enabled && visibleCards.visible.isEmpty && !scrolling
        let posters = openingPosters
            ? WatchFeed.openingPosters(rows, columns: columns, requireFour: section == .discover)
            : window.posters
        let shelf = showShorts && request.recommendationFeed ? window.missingShelf : 0
        let next = (window.nextPage || shelf > browser.checkedShelf) && browser.more && !browser.loading && browser.message == nil
        return NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 15) {
                    if editingSearch {
                        WatchSuggestions(query: query,
                            known: browser.suggestedChannels(for: query, current: selected?.video, library: library, history: remember),
                            openChannel: { video in
                                focused = false
                                navigation.showChannel(video)
                            }, fixture: model.fixtureMode && !WatchBrowser.liveSearch,
                            choose: { query = $0; submit() }, fill: { query = $0; focused = true })
                    } else if section == .subscriptions && account.channel == nil && subscriptionsSource == nil {
                        connectionPrompt.padding(.horizontal, 16)
                    } else if showsYouTubeResume && rows.isEmpty {
                        resumePlaceholder
                    } else {
                        sectionButtons
                        results(rows, layout: layout)
                    }
                }
                .padding(.vertical, 6)
                .frame(maxWidth: columns == 1 ? 720 : .infinity)
                .frame(maxWidth: .infinity)
            }
            .scrollPosition($feedPosition)
            .id(searching ? (editingSearch ? "editing" : "results-" + search + String(describing: filters)) : "home")
            .onGeometryChange(for: CGSize.self) { $0.size } action: { homeSize = $0 }
            .safeAreaInset(edge: .top, spacing: 0) {
                // Keep the scroll origin fixed as the controls slide away. Hidden
                // buttons must also leave the hit-testing and accessibility trees.
                Color.clear.frame(height: 44).allowsHitTesting(false)
                    .overlay {
                        if pinsHeader {
                            header.background((scheme == .dark ? Color.black : .white).ignoresSafeArea(edges: .top))
                                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                        }
                    }
            }
            .onScrollGeometryChange(for: Int.self) { geometry in
                let y = min(geometry.contentSize.height - geometry.containerSize.height + geometry.contentInsets.bottom,
                            geometry.contentOffset.y)
                return Int(max(0, y + geometry.contentInsets.top) / 10)
            } action: { old, new in
                guard UIDevice.current.userInterfaceIdiom != .pad, columns == 1, !searching, tab == .home else { return }
                let visible = new <= 5 || new < old
                if headerVisible != visible {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { headerVisible = visible }
                }
            }
            .onChange(of: searching) { _, _ in headerVisible = true }
            .scrollIndicators(.hidden)
            .refreshable { await reload() }
            .onScrollPhaseChange { _, phase in scrolling = phase != .idle && phase != .tracking }
            .scrollDismissesKeyboard(.interactively)
            .tabRootScroll(.watch, model: model)
            .background((scheme == .dark ? Color(white: columns > 1 ? 0 : 0.035) : .white).ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(sideTools ? .visible : .hidden, for: .navigationBar)
            .toolbar {
                #if compiler(>=6.4.1)
                if #available(iOS 27.1, *), sideTools {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        homeTools
                    }.axisBehavior(.verticalPreferred)
                }
                #endif
            }
            .accessibilityHidden(tab != .home || coversFeed)
            .task(id: browsing && scenePhase == .active) {
                #if DEBUG && targetEnvironment(simulator)
                if WatchBrowser.liveShelf || WatchBrowser.liveSwipes { WatchRequestQueue.probe = WatchSwipeTrial.note }
                #endif
                if browsing && scenePhase == .active && (!model.fixtureMode || WatchBrowser.liveShelf) {
                    await AdaptivePlaybackEngine.prime(model.runtime)
                }
            }
            .task(id: browsing ? request : nil) {
                if browsing { await browser.load(request, model: model) }
                if browsing && remember && section == .youtubeResume && !Task.isCancelled {
                    await model.youtubeHome.refreshProgress()
                }
            }
            .task(id: posters, priority: .userInitiated) {
                let count = openingPosters && path.isUnmeteredLocalNetwork && adaptiveEnabled
                    ? WatchRequestQueue.homeLimit : 0
                await WatchArtwork.loader.prefetch(posters, in: browser.posterWindow, visibleCount: count)
            }
            .onChange(of: next, initial: true) { _, ahead in
                if ahead && WatchMemory.canPrepare() {
                    browser.requestPage(request, model: model, next: true, automatic: true, shelf: shelf)
                }
            }
            .onChange(of: enabled) { _, allowed in
                if !allowed { browser.stopPagingAhead() }
            }
            .onDisappear {
                browser.posterWindow.cancel()
                browser.stopPagingAhead()
            }
            .task {
                let monitor = browser.takePathMonitor()
                defer { withExtendedLifetime(monitor) {} }
                for await value in monitor.updates {
                    if Task.isCancelled { break }
                    path = value
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name.NSProcessInfoPowerStateDidChange)) { _ in
                lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                if lowPower { navigation.playback.clear(keepingPlayback: true) }
            }
            .task(id: presentedSuggestions) {
                let ids = presentedSuggestions
                let profile = library.profile
                guard !ids.isEmpty else { return }
                do { try await Task.sleep(for: .milliseconds(1_200)) } catch { return }
                guard !Task.isCancelled, ids == presentedSuggestions else { return }
                library.sawSuggestions(ids, profile: profile)
            }
            .task(id: previewTarget) {
                guard !adaptiveEnabled, let id = previewTarget, path.isUnmeteredLocalNetwork,
                      !model.fixtureMode, thermal == .nominal || thermal == .fair else { return }
                do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                guard previewTarget == id else { return }
                await navigation.playback.prepareVisible(id) { catalog in
                    try await navigation.playback.opening(id, catalog: catalog, runtime: model.runtime)
                }
            }
            .task(id: previewTarget) {
                preview = nil
                guard let target = previewTarget else { return }
                do { try await Task.sleep(for: .milliseconds(340)) } catch { return }
                // Do not mark all visible previews unavailable during a service pause.
                while let until = navigation.playback.resumeLookupsAt {
                    do { try await Task.sleep(until: until, clock: .continuous) } catch { return }
                }
                if !Task.isCancelled, target == previewTarget { preview = target }
            }
            .confirmationDialog("Clear watch history on this device?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Clear history", role: .destructive) { library.clearHistory() }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 3) {
            if searching {
                Button("Back", systemImage: "chevron.left") { stopSearch() }
                    .frame(width: 40, height: 44).accessibilityIdentifier("watch.leaveSearch")
                HStack(spacing: 0) {
                    TextField("Search YouTube or paste a link", text: $query)
                        .font(.body).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .focused($focused).submitLabel(.search).onSubmit { submit() }
                        .accessibilityIdentifier("watch.search")
                        .padding(.leading, 16).frame(height: 44)
                    if !query.isEmpty {
                        Button { query = ""; focused = true } label: {
                            Image(systemName: "xmark").font(.body).frame(width: 44, height: 44).contentShape(Rectangle())
                        }.accessibilityLabel("Clear search").accessibilityIdentifier("watch.clearSearch")
                    }
                }.background(.primary.opacity(0.09), in: Capsule())
                Button {
                    focused = false
                    draftFilters = filters
                    filterSheet = true
                } label: {
                    Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44).contentShape(Rectangle())
                        .background(.primary.opacity(filters.active ? 0.16 : 0), in: Circle())
                }.accessibilityLabel("Search filters").accessibilityIdentifier("watch.filters")
            } else {
                libraryMenu
                Spacer(minLength: 2)
                if !sideTools { homeTools }
            }
        }
        .font(.system(size: 21, weight: .medium))
        .labelStyle(.iconOnly).buttonStyle(.plain)
        .padding(.leading, 16).padding(.trailing, 8)
    }

    @ViewBuilder private var homeTools: some View {
        if showUpload && !library.incognito {
            Button { model.presentsUpload = true } label: {
                Image(systemName: "arrow.up.circle").frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("Upload to YouTube").accessibilityIdentifier("watch.upload")
        }
        if !library.incognito && library.alerts.enabled {
            Button { library.alerts.openInbox = true } label: {
                Image(systemName: "bell").frame(width: 44, height: 44).contentShape(Rectangle())
                    .overlay(alignment: .topTrailing) {
                        if let badge = library.alerts.badge {
                            Text(badge).font(.system(size: 10, weight: .bold)).monospacedDigit()
                                .padding(.horizontal, 4).frame(minWidth: 17, minHeight: 17)
                                .background(.red, in: Capsule()).foregroundStyle(.white)
                                .allowsHitTesting(false)
                        }
                    }
            }
            .accessibilityLabel("Notifications").accessibilityIdentifier("watch.alerts")
            .accessibilityValue("\(library.alerts.unread) unread")
        }
        Button(action: startSearch) { WatchGlyph.search.frame(width: 44, height: 44).contentShape(Rectangle()) }
        .accessibilityLabel("Search").accessibilityIdentifier("watch.showSearch")
        Button { actions.sheet = .queue } label: {
            WatchGlyph.queue.frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Play queue")
        .overlay(alignment: .topTrailing) {
            if !library.queue.isEmpty {
                Text("\(library.queue.count)").font(.caption2.bold()).padding(4)
                    .background(theme.actionFill, in: Circle()).foregroundStyle(theme.actionText)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityIdentifier("watch.queue").accessibilityValue("\(library.queue.count)")
        if showOffline {
            Button(action: { openDownloads() }) {
                Image(systemName: "airplane").frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("Offline downloads").accessibilityIdentifier("watch.offline")
        }
    }

    private var sections: [WatchSection] {
        if library.incognito { return [.discover, .saved] }
        if !remember || model.youtubeHome.historyConnection == nil {
            return WatchSection.allCases.filter { $0 != .youtubeResume }
        }
        return WatchSection.allCases
    }

    private var showsYouTubeResume: Bool {
        section == .youtubeResume
    }

    @ViewBuilder private var resumePlaceholder: some View {
        let sync = model.youtubeHome.history
        if sync.reading || checkingBookmark != nil {
            ProgressView("Checking YouTube progress…").frame(maxWidth: .infinity).padding()
        } else if sync.readFailed {
            ContentUnavailableView("Couldn’t load YouTube progress", systemImage: "arrow.clockwise",
                                   description: Text("Pull down to try again."))
        } else {
            ContentUnavailableView("Nothing to continue", systemImage: "play.circle",
                                   description: Text("Recent videos you’ve started on YouTube appear here."))
        }
    }

    private var libraryMenu: some View {
        Menu {
            ForEach(sections, id: \.self) { item in
                Button {
                    topic = ""
                    section = item
                    feedPosition.scrollTo(edge: .top)
                } label: {
                    Label(item.label, systemImage: switchIcon(item))
                }.accessibilityIdentifier("watch.section.\(item.rawValue)")
            }
            Button("Playlists", systemImage: "rectangle.stack") { actions.sheet = .playlists(nil) }
            Divider()
            Menu("Topics", systemImage: "square.grid.2x2") {
                ForEach(WatchTopic.allCases, id: \.self) { item in
                    Button(item.rawValue) { section = .discover; topic = item.rawValue }
                }
            }
        } label: {
            HStack(spacing: 7) {
                Group {
                    if library.incognito && section == .discover && topic.isEmpty {
                        Label("Incognito", systemImage: "eyeglasses").minimumScaleFactor(0.7)
                    } else if section == .discover && topic.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            Text("Illucet Flow").fixedSize()
                            Text("Flow").minimumScaleFactor(0.75)
                        }
                    } else {
                        ViewThatFits(in: .horizontal) {
                            Text(section == .discover ? topic : section.label).fixedSize()
                            if section == .youtubeResume { Text("Continue").minimumScaleFactor(0.7) }
                            Text(section == .discover ? topic : section.label).minimumScaleFactor(0.7)
                        }
                    }
                }
                .font(.system(.title2, design: .rounded, weight: .bold))
                .lineLimit(1)
                Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(.secondary)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(library.incognito ? "Incognito, Flow library" : "Flow library")
        .accessibilityIdentifier("watch.sections")
    }

    private func switchIcon(_ item: WatchSection) -> String {
        switch item {
        case .discover: "house"
        case .subscriptions: "rectangle.stack.badge.play"
        case .youtubeResume: "play.circle"
        case .recent: "clock"
        case .saved: "bookmark"
        }
    }

    @ViewBuilder private var sectionButtons: some View {
        if showsYouTubeResume && checkingBookmark != nil {
            Text("Checking for a recent video. YouTube may save your spot when you leave its player.")
                .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 16)
        }
        if request.recommendationFeed, request.topic == nil, let issue = model.youtubeHome.problem {
            Button { connect = true } label: {
                Label(homeConnection == nil || !browser.usingYouTubeHome
                      ? "Using Flow recommendations. \(issue.localizedDescription)"
                      : issue.localizedDescription, systemImage: "exclamationmark.circle")
                    .multilineTextAlignment(.leading).font(.footnote).padding(.horizontal, 16)
            }.accessibilityIdentifier("watch.youtubeHomeNotice")
        }
        if section == .subscriptions, let channel = subscriptionsChannel {
            Label(channel.title, systemImage: "person.crop.circle").font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary).padding(.horizontal, 16)
        } else if section == .recent && !library.history.isEmpty {
            Button("Clear watch history", role: .destructive) { confirmClear = true }
                .font(.subheadline).padding(.horizontal, 16)
        } else if section == .saved {
            Button { actions.sheet = .playlists(nil) } label: {
                HStack {
                    Label("Playlists", systemImage: "rectangle.stack").font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right")
                }.padding(16).background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 15))
            }.buttonStyle(.plain).padding(.horizontal, 15).accessibilityIdentifier("watch.playlists")
        }
    }

    private var subscriptionsChannel: YouTubeChannel? {
        account.channel ?? model.youtubeHome.identity?.channel
    }

    private var connectionPrompt: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "rectangle.stack.badge.play").font(.largeTitle).foregroundStyle(theme.foregroundAccent)
            Text("Your subscriptions").font(.title2.bold())
            Text("Connect an account to see new videos from channels you follow.")
                .foregroundStyle(.secondary)
            Button("Connect YouTube") { connect = true }
                .buttonStyle(PrimaryActionButtonStyle()).accessibilityIdentifier("watch.connect")
        }.illucetCard()
    }

    static func hasOpeningShelf(_ rows: [WatchVideo]) -> Bool {
        rows.lazy.filter(\.identifiedShort).prefix(4).count == 4
    }

    @ViewBuilder private func results(_ rows: [WatchVideo], layout: WatchHomeLayout) -> some View {
        let canFetch = section == .discover || section == .subscriptions
        let shelf = showShorts && request.recommendationFeed
        let opening = canFetch && browser.isOpening(request) && !(shelf && Self.hasOpeningShelf(rows))
        // Leave room for the first shelf without hiding ready movies below it.
        let reserve = opening && shelf && rows.count >= WatchFeed.firstShelf
        let blocks = layout.blocks
        let width = max(0, (homeSize.width - 32 - CGFloat(columns - 1) * 12) / CGFloat(columns))
        if !search.isEmpty {
            if !opening || !rows.isEmpty {
                if searchAccount != nil, !rows.isEmpty || browser.searchPage.count > 0 {
                    Text(browser.usingYouTubeSearch ? "YouTubeKit results" :
                         (filters.active ? "Guest results with filters" : "Guest results"))
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 16).frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("watch.searchSource")
                }
                WatchSearchResults(browser: browser, rows: rows, request: request, width: homeSize.width, open: open)
            }
        } else if columns > 1 {
            ForEach(layout.groups) { group in
                Group {
                    if group.shelf {
                        WatchShortGrid(tabletTileWidth: shelf ? max(0, (homeSize.width - 68) / 4) : (width - 16) / 2,
                                       fourAcross: shelf, home: section == .discover || section == .subscriptions, entries: group.items,
                                       fixture: previewMedia(for: group.items[0]), visibility: shortVisibility) { video in
                            open(WatchSelection(video: video, collection: rows))
                        }
                    } else {
                        let slots = group.movieColumns ?? columns
                        let itemWidth = slots <= 2 ? max(0, (homeSize.width - 44) / 2) : width
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(group.items) { video in
                                movieCard(video, rows: rows, compact: itemWidth < 310).frame(width: itemWidth)
                            }
                            if opening && group.items.count < slots {
                                ForEach(group.items.count..<slots, id: \.self) { _ in
                                    WatchLoadingCard(tablet: true).frame(width: itemWidth)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: slots == 1 ? .center : .leading)
                        .padding(.horizontal, 16)
                    }
                }
                if reserve && group.id == layout.groups.first?.id {
                    WatchLoadingRows(columns: columns, width: width, shown: rows.count, shorts: true, shelfOnly: true)
                }
            }
        } else {
            ForEach(blocks) { block in
                switch block {
                case .video(let video):
                    movieCard(video, rows: rows)
                    if reserve && block.id == blocks.dropFirst().first?.id {
                        WatchLoadingRows(columns: 1, width: width, shown: rows.count, shorts: true, shelfOnly: true)
                    }
                case .shorts(let entries):
                    WatchShortGrid(home: section == .discover || section == .subscriptions, entries: entries, fixture: previewMedia(for: entries[0]), visibility: shortVisibility) { video in
                        open(WatchSelection(video: video, collection: rows))
                    }
                }
            }
        }
        if opening {
            if !reserve { WatchLoadingRows(columns: columns, width: width, shown: rows.count, shorts: shelf) }
        } else if canFetch && browser.loading {
            if !browser.refreshing {
                ProgressView().accessibilityLabel("Loading more videos").frame(maxWidth: .infinity).padding()
            }
        } else if canFetch, let message = browser.message {
            VStack(spacing: 10) {
                Text(message).multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button("Try again") { browser.requestPage(request, model: model) }
            }.frame(maxWidth: .infinity).padding()
        } else if section == .subscriptions && rows.isEmpty && !browser.more {
            ContentUnavailableView("No subscription videos", systemImage: "rectangle.stack.badge.play",
                                   description: Text("New videos from channels you follow will appear here."))
        } else if (columns > 1 || !search.isEmpty ? rows.isEmpty : blocks.isEmpty) &&
                    (search.isEmpty || browser.searchPage.count == 0) {
            ContentUnavailableView(section == .saved ? "No saved videos" : section == .recent ? "No recent videos" : "No videos found",
                systemImage: section == .saved ? "bookmark" : section == .recent ? "clock" : "magnifyingglass",
                description: Text(section == .saved ? "Tap a bookmark to save a video in Illucet." :
                    section == .recent ? (remember ? "Your watch history appears here." : "Watch history is off.")
                    : "Try a different search or adjust the filters in Flow settings."))
        }
        if canFetch && !opening && browser.more && !browser.loading && browser.message == nil {
            Button("Load more") { browser.requestPage(request, model: model, next: true) }
                .frame(maxWidth: .infinity).padding(.vertical, 14)
        }
        if section == .recent, library.hasEarlierWatches {
            Button("Load earlier videos") { library.earlierWatches() }
                .frame(maxWidth: .infinity, minHeight: 44)
        }
    }

    private func movieCard(_ video: WatchVideo, rows: [WatchVideo], compact: Bool = false) -> some View {
        WatchVideoCard(video: video, fixture: previewMedia(for: video), tablet: columns > 1, compact: compact,
            inline: preview == video.id && previewTarget == video.id,
            visibility: { previews.show(video.id, visible: $0) },
            preparationVisibility: { visibleCards.show(video.id, visible: $0) },
            unavailable: { previews.skip(video.id); visibleCards.skip(video.id) }, open: { comments, start in
                var selection = WatchSelection(video: video, collection: rows, start: start, comments: comments)
                if section == .youtubeResume, remember, start == nil {
                    selection.start = library.playbackRecord(video.id)?.resumeAt
                }
                open(selection)
            })
    }

    private func previewMedia(for video: WatchVideo) -> Bool {
        model.fixtureMode && !WatchBrowser.liveFeed && !WatchBrowser.liveShelf && !(WatchBrowser.liveSample && video.id == "YE7VzlLtp-4")
    }

    private func startSearch() {
        searching = true
        Task { @MainActor in await Task.yield(); focused = true }
    }

    private func stopSearch() {
        submittedSearchAccount = nil
        query = ""; search = ""; searching = false; focused = false; filters = .init()
    }

    private func submit() {
        focused = false
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let video = WatchVideo.link(term) {
            open(WatchSelection(video: video, collection: display))
            // A corrected link has no results page of its own. Never put the
            // rejected input or its error back behind the mini player.
            if !search.isEmpty && !WatchSearchTerm.allowed(search) { stopSearch() }
            else { query = search }
            return
        }
        guard !term.isEmpty else { query = ""; focused = true; return }
        library.recordSearch(term)
        submittedSearchAccount = filters.active ? nil : searchAccount
        section = .discover
        query = term
        search = term
    }
}
