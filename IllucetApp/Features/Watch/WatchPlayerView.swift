import AVFoundation
import SwiftUI

extension EnvironmentValues {
    @Entry var movieObscured = false
    @Entry var discoveryBrowser: WatchBrowser?
    @Entry var prepareCommentPictures = false
    @Entry var shortPictureFraction: CGFloat = 1
    @Entry var shortOutput: Binding<AVPlayer?>?
    @Entry var flowHasPlayer = false
    @Entry var shortDismissal: Binding<CGFloat> = .constant(0)
}

struct WatchUpcomingVideo: PreferenceKey {
    struct Window: Equatable {
        var owner: String?
        var rows = [WatchVideo]()
        var visible = Set<String>()
    }
    static let defaultValue = Window()
    static func reduce(value: inout Window, nextValue: () -> Window) {
        let next = nextValue()
        if next.owner != nil { value = next }
    }
}

struct WatchPlayerView: View {
    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var actions: WatchActions
    @EnvironmentObject private var page: WatchVideoPage
    @EnvironmentObject private var breaks: WatchBreakSession
    @EnvironmentObject private var navigation: WatchPresentation
    @Environment(\.illucetFloatingBarHeight) private var barHeight
    @Environment(\.movieObscured) private var obscured
    @Environment(\.prepareCommentPictures) private var prepareCommentPictures
    @Environment(\.shortDismissal) private var shortDismissal
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.movieDetailsOpacity) private var pageOpacity
    @GestureState private var embeddedPull: CGFloat = 0
    @State private var viewingID = UUID()
    @State private var pausedForBreak = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme
    @StateObject private var playback = YouTubePlayback()
    @StateObject private var movie = WatchMovieSession()
    @State var video: WatchVideo
    @State private var moviePictures: WatchArtworkLoader.MoviePictures?
    @State private var listingTitle: String?
    @State private var showListingTitle = false
    let resumeAt: Double
    let offerRestart: Bool
    @State private var showRestart = false
    @State private var offeredRestart = false
    let suggestions: [WatchVideo]
    let inShortsFeed: Bool
    let followsList: Bool
    @Binding var autoplay: Bool
    let choose: (WatchSelection) -> Void
    let finished: ([WatchVideo]) -> Void
    let shortNeighbors: WatchShortRemote.Neighbors?
    let stepShort: (String) -> Void
    @AppStorage("watch.short.mediaKeys") private var mediaKeys = false
    @State private var shortRemote: WatchShortRemote?
    let upcomingShorts: [WatchVideo]
    let shortResolved: (String) -> Void
    @State private var waitingForNextShort = false
    let previous: (() -> Void)?
    let nextVideo: ([WatchVideo]) -> WatchSelection?
    let advance: (WatchSelection) -> Void
    let close: () -> Void
    @Binding var showingComments: Bool
    @State private var showingDescription = false
    @State private var descriptionAtTop = true
    @GestureState(resetTransaction: Transaction(animation: .easeOut(duration: 0.16))) private var descriptionPull: CGFloat = 0
    private var hasInformationPanel: Bool { showingComments || showingDescription }
    @Binding var minimized: Bool
    @Binding var shortInfo: Bool
    @AppStorage("watch.showUpNext") private var showUpNext = true
    @AppStorage("watch.twoFingerPause") private var twoFinger = false
    @AppStorage("watch.pip") private var pip = true
    private var media = WatchMoviePreferences()
    @State private var chapterData: [ExtractedChapter] = []
    @State private var segments: [SponsorBlockSegment] = []
    @State private var markers: [WatchSegment] = []
    @State private var sponsorNote: String?
    @State private var undoSkip: WatchSegment?
    @State private var undoPosition = 0.0
    @State private var replaying: WatchSegment?
    @State private var initialProfile: String?
    @State private var lastSaved = -1.0
    @State private var scrubbing: Double?
    @State private var panel: Panel?
    @AppStorage("watch.openFullScreen") private var openFullScreen = false
    @AppStorage("watch.autoFullScreenBar") private var showAutomaticBar = false
    private enum MovieMode { case inline, automatic, manual }
    @State private var mode: MovieMode?
    private var movieMode: MovieMode {
        mode ?? (openFullScreen && !showingComments ? .automatic : .inline)
    }
    private var fullScreen: Bool { movieMode != .inline && !minimized }
    private var keepBar: Bool { movieMode == .automatic && showAutomaticBar }
    @Environment(\.discoveryBrowser) private var browser
    @State private var pages = WatchSuggestionPages()
    @State private var order = WatchLibrary.MovieOrder()
    @State private var watchNext = [WatchVideo]()
    @State private var requestedPage = 0
    @State private var rotation = WatchSuggestionMemory()
    @State private var recommendationTime = Date.now
    @State private var shortOptions = false
    @State private var pendingShortAction: (() -> Void)?
    @State private var clearShort = false
    var shortLayout = WatchShortLayout()
    @AppStorage("watch.shortCaptions") private var shortCaptions = false
    @AppStorage("watch.movieCaptions") private var movieCaptions = false
    @AppStorage("watch.captionsAtZero") private var captionsAtZero = false
    private var preferCaptions: Bool { video.identifiedShort ? shortCaptions : movieCaptions }
    @State private var embedded = false
    @State private var allowsEmbedding = true
    @State private var nativeUnavailable = false
    @State private var playbackAttempt = 0
    @State private var nativeRefusal: WatchPlaybackBuffer.Refusal?
    @State private var nativeStart: Double?
    @Environment(\.shortPictureFraction) private var pictureFraction
    @Environment(\.shortOutput) private var shortOutput
    @State private var resolved = false
    @State private var waitingForShort = false
    @State private var embedStart: Double?
    @State private var embedGeneration = 0
    private enum Panel: String, Identifiable {
        case options, chapters, moreVideos
        var id: Self { self }
    }

    private var settings: WatchPlaybackSettings { library.playback }
    private var speed: Double { library.speed(short: video.identifiedShort) }
    private var holdSpeed: Double { settings.holdSpeed }
    private var length: Double { playback.duration > 0 ? playback.duration : video.duration ?? 0 }
    private var position: Double { scrubbing ?? playback.position }
    private var chapters: [ExtractedChapter] { WatchTimeline.chapters(chapterData, duration: length) }
    private var playingChapter: ExtractedChapter? { chapters.last { $0.startTimeSeconds <= position } }
    private var preview: Bool {
        WatchBrowser.useFixture(for: video, model: model)
    }
    private var details: WatchDetails? { page.value?.video.id == video.id ? page.value : nil }
    private var discussionReady: Bool {
        resolved && (playback.hasPlayed || preview || showingComments || nativeUnavailable || embedded)
    }
    private var upcomingComments: String? {
        guard playback.hasPlayed, !playback.buffering, !obscured, prepareCommentPictures,
              !preview, !nativeUnavailable else { return nil }
        return page.nextTop
    }
    private var background: Color { scheme == .dark ? .black : .white }
    private var isWatching: Bool {
        model.selectedTab == .watch && (phase == .active || movie.inPicture) && playback.playing && playback.hasPlayed &&
            !playback.buffering && scrubbing == nil && !playback.ended && playback.error == nil
    }

    private var recommendations: [WatchVideo] {
        guard !video.identifiedShort, breaks.status != .hidden, showUpNext || autoplay || panel == .moreVideos else { return [] }
        return order.suggestions(in: library, page: pages.all.isEmpty ? suggestions : pages.all,
                                 excluding: video.id, rotation: rotation, now: recommendationTime)
    }

    private var candidate: WatchSelection? { nextVideo(recommendations) }

    private var relatedQuery: String? {
        guard !video.identifiedShort, resolved, video.title != "YouTube video",
              breaks.status != .hidden, showUpNext || autoplay || panel == .moreVideos,
              !model.fixtureMode || (WatchBrowser.liveFeed && video.id == "YE7VzlLtp-4") || WatchBrowser.pagedFixture
        else { return nil }
        let title = video.accountMetadata == true ? details?.video.title : video.title
        guard let title, title != "YouTube video", WatchSearchTerm.allowed(String(title.prefix(110))) else { return nil }
        return String(title.prefix(110))
    }

    @State private var visibleSuggestions = [WatchVideo]()

    private var upcomingVideo: [WatchVideo] {
        guard !embedded, !minimized, !playback.covered else { return [] }
        // The vertical pager owns its prediction window throughout a swipe,
        // including the interval before the new player has a stream.
        if video.identifiedShort { return [] }
        guard actions.sheet == nil, !showingComments else { return [] }
        // Retain the screen during a rebuffer. The scheduler gives the
        // active player the bandwidth until its buffer has recovered.
        guard playback.hasPlayed else { return [] }
        if !model.fixtureMode {
            let rows = recommendations
            let head = nextVideo(rows).map { [$0.video] } ?? []
            return head + visibleSuggestions + Array(rows.prefix(AdaptivePlaybackEngine.expandedOpenings))
        }
        return candidate.map { [$0.video] } ?? []
    }

    private var upcomingWindow: WatchUpcomingVideo.Window {
        guard !inShortsFeed else { return .init() }
        let rows = upcomingVideo
        let visible = rows.isEmpty ? [] : visibleSuggestions.prefix(WatchRequestQueue.homeLimit).map(\.id)
        return .init(owner: video.id, rows: rows, visible: Set(visible))
    }

    private var loadedPage: some View {
        Group {
            if video.identifiedShort { shortPage } else { longPage }
        }
        .onChange(of: video, initial: true) { _, current in
            moviePictures = WatchArtwork.loader.retainMovie(current)
        }
        .onPreferenceChange(WatchVisibleSuggestions.self) { visibleSuggestions = $0 }
        .preference(key: WatchUpcomingVideo.self, value: upcomingWindow)
        .preference(key: WatchEmbeddedMovie.self, value: embedded && !video.identifiedShort)
        .task(id: embedded ? -1 : playbackAttempt) { await startPlayback() }
        #if DEBUG && targetEnvironment(simulator)
        .onChange(of: phase) { _, phase in
            // Exercise the real player and resolver without changing network
            // settings or waiting for a CDN connection to expire by chance.
            guard phase == .background, WatchBrowser.liveShelf,
                  !video.identifiedShort, playback.hasPlayed, !playback.playing,
                  let item = playback.native?.currentItem else { return }
            let remote = ProcessInfo.processInfo.arguments.contains("--ui-watch-resume-remote")
            guard remote || ProcessInfo.processInfo.arguments.contains("--ui-watch-resume-loss") else { return }
            let error: Error = remote
                ? NSError(domain: AVFoundationErrorDomain, code: AVError.Code.mediaServicesWereReset.rawValue)
                : URLError(.networkConnectionLost)
            NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: item,
                userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: error])
            if remote {
                Task { @MainActor [weak active = playback, weak session = movie, weak item] in
                    do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
                    guard let active, let item, active.native?.currentItem === item, !active.playing else { return }
                    session?.handleRemote(.play)
                }
            }
        }
        #endif
        .task(id: nativeRefusal) {
            guard let refusal = nativeRefusal else { return }
            do { try await Task.sleep(until: refusal.until, clock: .continuous) } catch { return }
            if nativeRefusal == refusal {
                page.endedPause(refusal)
                nativeRefusal = nil
            }
        }
        .task(id: relatedQuery.map { "\($0)\n\(requestedPage)\n\(library.profile)" }) {
            guard let query = relatedQuery, navigation.playback.canSpeculate() else { return }
            await extendSuggestions(query)
        }
        .onChange(of: resolved, initial: true) { _, ready in
            // Page after resolving playback, even when the discussion cannot load.
            if ready && inShortsFeed && video.identifiedShort { shortResolved(video.id) }
        }
        .task(id: discussionReady) {
            guard discussionReady, page.waitingForInitialDiscussion else { return }
            await page.load(video, model: model)
        }
        .task(id: upcomingComments, priority: .utility) {
            guard let after = upcomingComments, WatchMemory.canPrepare(),
                  navigation.playback.canSpeculate() else { return }
            let id = video.id
            await page.readAhead(id, after: after) {
                try await model.runtime.watchMoreTop(for: id, after: after)
            }
        }
        .task(id: playback.hasPlayed && prepareCommentPictures && !obscured && details?.commentsAvailable == true ? video.id : nil) {
            guard playback.hasPlayed, prepareCommentPictures, !obscured, let details, details.commentsAvailable else { return }
            await WatchArtwork.loader.prepareComments(details, pictures: page.pictures, count: 12)
            navigation.playback.discussions.trim()
        }
        .onChange(of: playback.embeddedListing) { _, metadata in
            guard embedded, let metadata, metadata.id == video.id else { return }
            // The iframe may have the only public title for a pasted link.
            if video.title == "YouTube video" { video.title = metadata.title }
            if video.creator == nil && video.channelID == nil { video.creator = metadata.creator }
        }
        .onChange(of: page.value, initial: true) { _, update in
            guard let update, update.video.id == video.id else { return }
            if listingTitle == nil { listingTitle = update.listingTitle(for: video) }
            video = update.enriched(video)
            chapterData = update.chapters
        }
        .onAppear { if initialProfile == nil { initialProfile = library.profile } }
        .onChange(of: library.profile, initial: true) { _, _ in
            rotation = library.suggestionMemory
            recommendationTime = .now
            if pages.owner != nil && pages.owner != library.profile { pages = .init(); requestedPage = 0 }
        }
    }

    var body: some View {
        loadedPage
        .sheet(item: $panel, onDismiss: movie.startRequestedPicture) { choice in
            NavigationStack {
                Group {
                    switch choice {
                    case .chapters: chapterList
                    case .options: playerOptions
                    case .moreVideos:
                        ScrollView {
                            LazyVStack(spacing: 14) { recommendedVideos(sidebar: false) }
                        }.navigationTitle("More videos")
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { panel = nil } }
                }
            }
            .scrollContentBackground(.hidden)
            .presentationBackground {
                Color.clear.glassEffect(.regular, in: .rect(cornerRadius: 28))
            }
            .presentationDetents(choice == .moreVideos ? [.large] : [.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $shortOptions, onDismiss: {
            let action = pendingShortAction
            pendingShortAction = nil
            if breaks.status != .reminder { action?() }
        }) {
            WatchShortOptions(playback: playback, video: video,
                              describe: describeShort, clear: { clearShort = true }) { action in
                pendingShortAction = action
                shortOptions = false
            }
        }
        .onChange(of: [preferCaptions, captionsAtZero]) { _, _ in
            if !embedded { playback.configureCaptions(preferred: preferCaptions, atZero: captionsAtZero) }
        }
        .onChange(of: playback.minimizeRequest) { _, _ in
            if embedded && !video.identifiedShort { minimizeEmbedded() }
        }
        .onChange(of: playback.shortDescriptionRequest) { _, _ in describeShort() }
        .onChange(of: speed) { _, value in
            if playback.ready && !playback.held && playback.rate != value { playback.setRate(value) }
        }
        .onChange(of: holdSpeed) { _, value in playback.holdRate = value }
        .task(id: settings.sponsors) { await loadSegments() }
        .onChange(of: length) { _, _ in updateMarkers() }
        .onChange(of: playback.position) { _, time in
            if abs(time - lastSaved) >= 5 || time >= length { remember() }
            skipIfNeeded()
        }
        .onChange(of: playback.playing) { _, playing in
            if playing && (playback.covered || breaks.status == .reminder) { playback.pause() }
            else if playing { skipIfNeeded() } else { playback.prepareSkips([]); remember() }
        }
        .task(id: playback.hasPlayed) {
            guard playback.hasPlayed, offerRestart, !offeredRestart, !minimized, !video.identifiedShort else { return }
            offeredRestart = true
            showRestart = true
            try? await Task.sleep(for: .seconds(2))
            showRestart = false
        }
        .onChange(of: playback.hasPlayed) { _, started in
            #if DEBUG
            if started && video.identifiedShort && (WatchBrowser.liveShelf || WatchBrowser.liveSwipes) {
                WatchSwipeTrial.shelfMark("playing")
                if let previous = WatchSwipeTrial.interruptedAt {
                    let close = abs(previous - playback.position) <= 1
                    WatchSwipeTrial.note(video.id, close ? "recovered" : "positionLost")
                    WatchSwipeTrial.interruptedAt = nil
                }
            }
            if started && video.identifiedShort && WatchBrowser.liveSwipes {
                swipeSample = "Turn \(WatchSwipeTrial.turn) \(WatchSwipeTrial.snapshot), playing \(WatchSwipeTrial.elapsed)"
            }
            #endif
            if started, library.queue.contains(where: { $0.id == video.id }) { library.dequeue(video) }
        }
        .onChange(of: shouldQueueReplay, initial: true) { _, enabled in
            playback.setShortReplay(enabled)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            playback.discardReplay(retry: false)
        }
        .onChange(of: playback.completedLoops) { _, _ in
            replaying = nil
            remember(completed: true)
        }
        .onChange(of: playback.ended) { _, ended in
            waitingForNextShort = false
            guard ended, !playback.covered, panel == nil, !shortOptions, !breaks.blocksAutoplay else { return }
            remember()
            if video.identifiedShort && inShortsFeed {
                guard phase == .active, actions.sheet == nil else { return }
                switch settings.shortEnd {
                case .replay:
                    replaying = nil
                    playback.restartFromBeginning()
                case .next:
                    guard !shortInfo, !showingComments else { return }
                    if upcomingShorts.isEmpty { waitingForNextShort = true }
                    else { finished([]) }
                case .stop: break
                }
                return
            }
            if video.identifiedShort && (shortInfo || showingComments) { return }
            finished(phase == .active ? recommendations : [])
        }
        .onChange(of: upcomingShorts.first?.id) { _, next in
            guard waitingForNextShort, next != nil else { return }
            waitingForNextShort = false
            // A late page may complete after a gesture, a replay or a switch to comments.
            guard playback.ended, !playback.covered, phase == .active, settings.shortEnd == .next,
                  !shortInfo, !showingComments, !shortOptions, panel == nil else { return }
            finished([])
        }
        .onChange(of: (video.identifiedShort && navigation.channelInFront) || obscured || (playback.covered && phase != .active), initial: true) { _, covered in
            playback.setCovered(covered)
        }
        .onChange(of: showingComments) { _, showing in
            if showing { showingDescription = false }
        }
        .onChange(of: minimized) { _, small in
            if small && !video.identifiedShort { showingDescription = false; showingComments = false }
        }
        .onChange(of: (fullScreen && !keepBar) || hasInformationPanel, initial: true) { _, hidden in
            if !inShortsFeed { navigation.hidesBar = !video.identifiedShort && hidden }
        }
        .onChange(of: !video.identifiedShort, initial: true) { _, supported in
            if !inShortsFeed { navigation.canMinimize = supported }
        }
        .modifier(WatchMovieLifecycle(movie: movie, playback: playback, video: video, policy: media.policy,
                                      minimized: $minimized, embedded: embedded, save: { remember() }))
        .onChange(of: isWatching, initial: true) { _, active in
            breaks.watching(viewingID, active: active)
        }
        .modifier(PersonalWatchHistory(video: video.id, active: isWatching && !embedded && !preview &&
                                       initialProfile == library.profile, playback: playback))
        .onChange(of: breaks.status == .reminder && phase == .active, initial: true) { _, presented in
            if presented {
                pendingShortAction = nil
                shortOptions = false
                panel = nil
                actions.sheet = nil
                pausedForBreak = playback.playing
                playback.pause()
            } else if pausedForBreak && breaks.status != .reminder {
                pausedForBreak = false
                if model.selectedTab == .watch && phase == .active && !playback.playing { playback.playPause() }
            }
        }
        .onDisappear {
            breaks.watching(viewingID, active: false)
            playback.pause()
            remember()
            movie.finish()
        }
        .task(id: undoSkip) {
            guard undoSkip != nil else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            undoSkip = nil
        }
    }

    private var shortMenu: some View { WatchShortMenuButton { shortOptions = true } }

    private func describeShort() {
        guard actions.sheet == nil, !shortOptions else { return }
        playback.hold(false)
        shortInfo = true
    }

    @ViewBuilder private var embeddedToolbar: some View {
        Button("Back to Flow", systemImage: "chevron.down", action: minimizeEmbedded)
            .frame(width: 44, height: 44).accessibilityIdentifier("watch.close")
        Spacer()
        segmentPrompt
        WatchAutoplaySwitch(autoplay: $autoplay, followsList: followsList)
        Button("Flow settings", systemImage: "slider.horizontal.3") { panel = .options }
            .frame(width: 44, height: 44).accessibilityIdentifier("watch.options")
            #if DEBUG
            .accessibilityValue(WatchBrowser.liveSample && playback.hasPlayed ? String(Int(playback.position)) : "")
            #endif
    }

    private var longPage: some View {
        GeometryReader { bounds in
            let wide = bounds.size.width > bounds.size.height
            let expanded = fullScreen
            let presentation = Binding(get: { expanded }, set: { setFullScreen($0, wide: wide) })
            // Keep the live layer in the first column during rotation, PiP and scene changes.
            let sidebar = wide && !expanded && !minimized
                && bounds.size.width >= 820 && bounds.size.height >= 540 && (showUpNext || !library.queue.isEmpty)
            let rail = sidebar ? min(440, max(310, bounds.size.width * 0.315)) : 0
            let movieWidth = bounds.size.width - rail
            let movieHeight = min(movieWidth * 9 / 16, bounds.size.height * (sidebar ? 0.62 : wide ? 0.54 : 0.64))
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 0) {
                    if embedded {
                        HStack(spacing: 0) {
                            if minimized {
                                Button("Expand video", systemImage: "arrow.up.left.and.arrow.down.right") { minimized = false }
                                    .frame(width: 44, height: 44).accessibilityIdentifier("watch.mini")
                                Spacer()
                                Button("Close video", systemImage: "xmark", action: close)
                                    .frame(width: 44, height: 44).accessibilityIdentifier("watch.miniClose")
                            } else {
                                embeddedToolbar
                            }
                        }.font(.title3).labelStyle(.iconOnly).buttonStyle(.plain)
                            .frame(height: 44).padding(.horizontal, 7)
                        // Let the iframe own its picture, controls and timeline.
                        // The app navigation row sits outside its full viewport.
                        streamWithPoster.frame(height: minimized ? max(0, bounds.size.height - 44) :
                                                    !expanded ? max(200, movieHeight) : nil)
                            .contentShape(Rectangle())
                            .preference(key: WatchMoviePull.self, value: embeddedPull)
                            .simultaneousGesture(DragGesture(minimumDistance: 12, coordinateSpace: .global)
                                .updating($embeddedPull) { drag, value, _ in
                                    let delta = drag.translation
                                    if !minimized && !expanded && !reduceMotion && delta.height > abs(delta.width) * 1.3 {
                                        value = delta.height
                                    }
                                }.onEnded { drag in
                                let delta = drag.translation
                                if !minimized && !playback.held && delta.height > max(54, abs(delta.width) * 1.3) { minimizeEmbedded() }
                            })
                    } else {
                        WatchVideoSurface(playback: playback, video: video, fixture: preview, unavailable: nativeUnavailable,
                            chapters: chapters, markers: markers, fullScreen: presentation, minimized: $minimized, scrubbing: $scrubbing,
                            autoplay: $autoplay, followsList: followsList,
                            previous: previous, advance: candidate.map { item in { advance(item) } },
                            close: close, options: { panel = .options },
                            next: expanded && showUpNext ? recommendations.first : nil,
                            moreVideos: { panel = .moreVideos },
                            contents: { panel = .chapters }, seek: { seek(to: $0); skipIfNeeded() }) {
                                segmentPrompt
                            }
                            .frame(height: expanded || minimized ? bounds.size.height - (expanded && keepBar ? barHeight : 0) :
                                   movieHeight)
                            .overlay { if nativeUnavailable && !minimized { movieFailure } }
                            .zIndex(1)
                    }
                    if !expanded {
                        information(sidebar: sidebar)
                            .opacity((hasInformationPanel && !sidebar) ? 0 : 1)
                            .accessibilityHidden(hasInformationPanel && !sidebar)
                            .allowsHitTesting(!hasInformationPanel || sidebar)
                            .overlay {
                                if hasInformationPanel && !sidebar {
                                    informationPanel.transition(.move(edge: .bottom))
                                }
                            }
                            .clipped()
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: (hasInformationPanel && !sidebar))
                            .frame(height: minimized ? 0 : nil)
                            .opacity(minimized ? 0 : pageOpacity)
                    } else if playback.error != nil { errorMessage }
                }
                .frame(width: movieWidth, height: bounds.size.height, alignment: .top)
                if sidebar {
                    ZStack(alignment: .top) {
                        ScrollView {
                            LazyVStack(spacing: 17) {
                                if library.queue.contains(where: { $0.id != video.id }) {
                                    WatchQueuePanel(currentID: video.id, choose: choose)
                                }
                                if showUpNext { suggestionsFeed(sidebar: true) }
                            }.padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 96)
                        }
                        .scrollIndicators(.hidden)
                        .accessibilityIdentifier("watch.recommendationRail")
                        .opacity(hasInformationPanel ? 0 : 1)
                        .accessibilityHidden(hasInformationPanel)
                        .allowsHitTesting(!hasInformationPanel)
                        if hasInformationPanel {
                            informationPanel.transition(.move(edge: .trailing))
                        }
                    }
                    .frame(width: rail)
                    .opacity(pageOpacity)
                    .clipped()
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: hasInformationPanel)
                }
            }
            .onAppear {
                guard mode == nil else { return }
                mode = movieMode
                if fullScreen { WatchMoviePreferences.requestOrientation(expanded: true, wide: wide) }
            }
            .onChange(of: wide) { _, turned in
                if !turned, UIDevice.current.userInterfaceIdiom == .phone { mode = .inline }
            }
        }
        .background((fullScreen ? Color.black : background).opacity(pageOpacity).ignoresSafeArea())
        .statusBarHidden(fullScreen)
        .persistentSystemOverlays(fullScreen ? .hidden : .automatic)
    }

    private func startPlayback() async {
        guard !Task.isCancelled else { return }
        if video.identifiedShort {
            #if DEBUG
            if WatchBrowser.liveSwipes {
                if WatchSwipeTrial.trialID != video.id { WatchSwipeTrial.shelfOpened(video.id) }
                WatchSwipeTrial.mark("attach")
            }
            #endif
            navigation.playback.beginShort(video.id)
            navigation.activateShort(playback)
        }
        let opening = !embedded && library.playbackLog?.enabled == true ? navigation.playback.takeOpening(video.id) : nil
        playback.useSession(library, short: video.identifiedShort, opening: opening)
        page.attach(playback, for: video.id, discussions: navigation.playback.discussions)
        guard !embedded else { return }
        playback.clearStartIssue()
        nativeUnavailable = false
        let id = video.id
        if !resolved { page.begin(video) }
        #if DEBUG
        if preview {
            if ProcessInfo.processInfo.arguments.contains("--ui-watch-loading") { return }
            let limitedShort = video.identifiedShort && ProcessInfo.processInfo.arguments.contains("--ui-watch-limited-short")
            let externalMovie = !video.identifiedShort && ProcessInfo.processInfo.arguments.contains("--ui-watch-external-movie")
            if playbackAttempt == 0, limitedShort || externalMovie {
                let buffer = navigation.playback
                buffer.suspendLookup(id, limitedShort ? .limited : .externalOnly)
                nativeRefusal = buffer.refusal(for: id)
                page.stopInitialRequest(for: id, refusal: nativeRefusal)
                resolved = true
                presentPlaybackFailure()
                return
            }
            if !video.identifiedShort, playbackAttempt == 0,
               ProcessInfo.processInfo.arguments.contains("--ui-watch-failed-movie") {
                resolved = true
                nativeStart = 67
                presentPlaybackFailure()
                return
            }
            if video.identifiedShort, playbackAttempt == 0,
               ProcessInfo.processInfo.arguments.contains("--ui-watch-failed-short") {
                resolved = true
                presentPlaybackFailure()
                return
            }
            resolved = true
            playback.showFixture(duration: length > 0 ? length : 596, start: nativeStart ?? resumeAt, speed: speed,
                                 hold: holdSpeed, captions: preferCaptions)
            if id == "shortClip07", ProcessInfo.processInfo.arguments.contains("--ui-watch-late-shorts") {
                playback.endFixture()
            }
            return
        }
        #endif
        let buffer = navigation.playback
        let epoch = buffer.epoch
        buffer.follow(playback, short: video.identifiedShort, page: page)
        if video.identifiedShort { page.supplyShortCounts(buffer.preparedListing(video)) }
        buffer.prioritize(id, upcoming: upcomingShorts)
        await model.runtime.watchRequests.promote(id, to: .playback)
        guard !Task.isCancelled else { return }
        let handoff = video.identifiedShort ? nil : navigation.takePreview(for: id)
        if let choice = handoff?.manualCaptions ?? buffer.previousCaptions(for: id) { playback.setCaptions(choice) }
        let previewSource = handoff?.source
        let returning = video.identifiedShort ? nil : movie.takeNativeReturn(for: id)
        let reused = returning != nil || buffer.recent(id) != nil || previewSource != nil
        // If AVFoundation rejects the quick stream before playback starts,
        // one public catalog lookup may offer a different route.
        var failed: WatchPlaybackStart?
        var recovery = WatchRecoveryBudget()
        var initial = true
        var mayExpand = true
        // Each interruption gets at most one fresh lookup and one catalog
        // expansion. Only the initial open may adopt a handoff.
        attempts: while !Task.isCancelled {
            let first = initial
            initial = false
            let item: WatchPlaybackStart?
            if first, let returning, buffer.refusal(for: id) == nil {
                item = returning
            } else if first && previewSource != nil {
                item = buffer.recent(id)
            } else {
                item = await buffer.resolve(id, playback: true, afterFailure: failed) { catalog in
                    try await model.runtime.watchPlayback(for: id, catalog: catalog,
                                                          counts: video.identifiedShort ? buffer.countUpdate(for: id) : nil)
                }
            }
            guard !Task.isCancelled else { return }
            #if DEBUG
            WatchSwipeTrial.note(id, "sources \(item?.sources.count ?? -1)")
            #endif
            if let refusal = buffer.refusal(for: id), item == nil, previewSource == nil || !first {
                nativeRefusal = refusal
                playback.record(WatchStartIssue.refused(refusal.reason).logEvent)
                page.stopInitialRequest(for: id, refusal: refusal)
                resolved = true
                break
            }
            if let related = item?.related, !related.isEmpty { watchNext = related }
            if !resolved || (video.identifiedShort && (playbackAttempt > 0 || !first)) {
                page.received(item?.summary ?? buffer.summary(for: id), for: id,
                              deferThreads: video.identifiedShort && !showingComments && !prepareCommentPictures)
                resolved = true
            }
            var sources = item?.sources ?? []
            if first, let previewSource {
                sources.removeAll { $0.sameMedia(as: previewSource) }
                sources.insert(previewSource, at: 0)
            }
            if sources.contains(where: { $0.allowsEmbedding == false }) { allowsEmbedding = false }
            if sources.isEmpty { playback.record(.noStream) }
            var index = 0
            var rebuilding = false
            while index < sources.count {
                guard !Task.isCancelled else { return }
                let source = sources[index]
                if rebuilding { playback.record(.rebuild) }
                else if index > 0 { playback.record(.alternate) }
                let hasBackup = source.hasReadyBackup(in: sources.dropFirst(index + 1))
                let transferred = first && !rebuilding && previewSource?.sameMedia(as: source) == true ? handoff?.player : nil
                var start = playback.hasPlayed ? playback.position : nativeStart ?? resumeAt
                if let current = transferred?.currentTime().seconds, current.isFinite, current > 0 { start = current }
                // Keep the playing stream and one untried alternative on both
                // return paths. Never restore a route that already failed.
                let route = WatchPlaybackStart(id: id, sources: Array(sources[index...].prefix(2)),
                                               canExpand: item?.canExpand)
                if !video.identifiedShort { movie.usingNativeRoute(route) }
                await playback.playNative(source, start: start, speed: speed,
                                          hold: holdSpeed, presentation: video.identifiedShort ? .short : .movie,
                                          preferCaptions: preferCaptions, captionsAtZero: captionsAtZero,
                                          hasBackup: hasBackup, prepared: rebuilding ? nil : transferred ?? buffer.takeNext(id, source: source),
                                          building: !rebuilding && transferred == nil ? buffer.takePair(id, source: source) : nil,
                                          captionLoader: WatchCaptions.loader(for: source, id: id, runtime: model.runtime)) { player, choice in
                    // A retained player should never pin an evicted comment page.
                    var start = route
                    start.summary = item?.summary?.commentsAvailable == true ? nil : item?.summary
                    start.related = item?.related ?? []
                    if !video.identifiedShort { return buffer.retainMovie(start, player: player, choice: choice) }
                    return buffer.retainShort(start, player: player, choice: choice, epoch: epoch)
                }
                guard !Task.isCancelled else { return }
                #if DEBUG
                WatchSwipeTrial.note(id, playback.startIssue.map { String(describing: $0) } ?? "ended")
                #endif
                if let refusal = buffer.recordNativeRefusal(for: id, issue: playback.startIssue) {
                    nativeRefusal = refusal
                    break
                }
                if playback.startIssue == .interrupted { break }
                if playback.startIssue == .mediaReset && !playback.hasPlayed { break attempts }
                if playback.hasPlayed {
                    guard let position = playback.recoveryPosition, nativeRefusal == nil,
                          await playback.canStartPlayback(), !playback.covered, !playback.ended,
                          breaks.status != .reminder,
                          recovery.allow(short: video.identifiedShort, resumed: playback.resumedMovie,
                                         advanced: playback.advancedSeconds) else { break }
                    nativeStart = position
                    failed = nil
                    mayExpand = true
                    playback.record(.reconnect)
                    playback.resetForPlayerChange(reconnecting: true)
                    // iOS invalidated the player, not the stream. On an
                    // explicit resume, rebuild this exact source from scratch.
                    if playback.startIssue == .mediaReset {
                        rebuilding = true
                        continue
                    }
                    // Try the unplayed route at this position before spending
                    // another request resolving the same movie or Short.
                    if !hasBackup {
                        buffer.discard(id)
                        continue attempts
                    }
                }
                rebuilding = false
                index += 1
            }
            guard !Task.isCancelled else { return }
            buffer.discard(id)
            guard mayExpand, !playback.hasPlayed, nativeRefusal == nil,
                  !sources.isEmpty, playback.startIssue != .interrupted else { break }
            mayExpand = false
            if item?.canExpand == true { failed = item }
            else if !first || !reused { break }
        }
        if await playback.canStartPlayback() { presentPlaybackFailure() }
    }

    private func presentPlaybackFailure() {
        playback.record(.gaveUp)
        nativeUnavailable = true
        if playback.hasPlayed { nativeStart = playback.position }
        if video.identifiedShort { clearShort = false }
    }

    private func retryNative() {
        guard !embedded, nativeUnavailable, nativeRefusal == nil else { return }
        playback.record(.retry)
        navigation.playback.discard(video.id)
        playback.resetForPlayerChange()
        if page.failed { resolved = false }
        nativeUnavailable = false
        playbackAttempt &+= 1
    }

    /// Ask iOS to turn just this phone scene. The same AVPlayer and layer
    /// stay mounted, including in a window where iOS declines rotation.
    private func setFullScreen(_ enabled: Bool, wide: Bool) {
        mode = enabled ? .manual : .inline
        WatchMoviePreferences.requestOrientation(expanded: enabled, wide: wide)
    }

    private var canOfferEmbed: Bool {
        !video.identifiedShort && allowsEmbedding && nativeRefusal?.reason != .externalOnly
    }

    private func switchToEmbed() {
        guard canOfferEmbed else { return }
        embedStart = playback.ready || playback.hasPlayed ? playback.position : nativeStart ?? resumeAt
        movie.switchToWeb(working: playback.ready && playback.hasPlayed && !nativeUnavailable &&
                          playback.startIssue == nil && playback.native?.currentItem?.status == .readyToPlay)
        playback.resetForPlayerChange()
        mode = .inline
        nativeUnavailable = false
        embedded = true
        panel = nil
    }

    private func reloadEmbeddedPlayer() {
        guard embedded, playback.canReloadEmbed else { return }
        if playback.hasPlayed { embedStart = playback.position }
        playback.resetForPlayerChange()
        embedGeneration &+= 1
    }

    private func switchToNative() {
        guard embedded, nativeRefusal == nil else { return }
        // A healthy return uses the movie session. Drop any stale
        // prediction so returning from an error always gets a fresh try.
        navigation.playback.discard(video.id)
        nativeUnavailable = false
        nativeStart = playback.hasPlayed ? playback.position : embedStart
        playback.resetForPlayerChange()
        embedded = false
        panel = nil
    }

    private func minimizeEmbedded() {
        guard embedded, !minimized else { return }
        navigation.leaveChannel()
        if pip {
            showingComments = false
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { minimized = true }
        } else {
            close()
        }
    }

    private var nativeIssueMessage: String {
        switch nativeRefusal?.reason {
        case .verification: "YouTube requested verification. Open in YouTube to continue."
        case .limited: "YouTube temporarily limited this stream. You can retry in a minute."
        case .restricted: "YouTube restricted this video."
        case .externalOnly: "This video can’t play outside YouTube."
        case nil: playback.startIssue?.message ?? "No compatible stream was found."
        }
    }

    private var movieFailure: some View {
        VStack(spacing: 6) {
            Text(nativeIssueMessage)
                .font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
                .accessibilityIdentifier("watch.movieIssue")
            HStack(spacing: 14) {
                if nativeRefusal == nil {
                    Button("Retry", systemImage: "arrow.clockwise", action: retryNative)
                        .labelStyle(.titleAndIcon).buttonStyle(.borderedProminent)
                        .tint(.white).foregroundStyle(.black)
                        .accessibilityIdentifier("watch.retryNative")
                }
                if !canOfferEmbed, let url = video.url {
                    Link("Open on YouTube", destination: url)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("watch.openExternal")
                } else if !preview, canOfferEmbed {
                    Button("YouTube player", action: switchToEmbed)
                        .frame(minHeight: 44).buttonStyle(.plain)
                        .accessibilityIdentifier("watch.chooseEmbedded")
                }
            }.font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .foregroundStyle(.white).frame(maxWidth: 310)
        .background(.black.opacity(0.83), in: .rect(cornerRadius: 18))
        .padding(.horizontal, 12)
    }

    private func information(sidebar: Bool) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: sidebar ? 7 : 12) {
                    if playback.error != nil { errorMessage }
                    HStack(alignment: .top, spacing: 4) {
                        title(sidebar: sidebar)
                        if let listingTitle, listingTitle != video.title {
                            Button {
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { showListingTitle.toggle() }
                            } label: {
                                VStack(spacing: 3) {
                                    Image(systemName: "arrow.left.arrow.right")
                                    Text("Other title").font(.caption2).lineLimit(1)
                                }
                                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(showListingTitle ? "Show playback title" : "Show listing title")
                            .accessibilityValue(showListingTitle ? listingTitle : video.title)
                            .accessibilityIdentifier("watch.otherTitle")
                        }
                    }
                    if sidebar { tabletActions } else { actionRow }
                    WatchCommentPreview(page: page) { showingComments = true }
                }
                .padding(.horizontal, 13).padding(.top, sidebar ? 9 : 14)
                if showUpNext && !sidebar { suggestionsFeed(sidebar: false) }
            }
            .padding(.bottom, 105)
        }
        .accessibilityIdentifier("watch.information")
    }

    @ViewBuilder private func suggestionsFeed(sidebar: Bool) -> some View {
        if breaks.status == .hidden {
            Button {
                breaks.restart()
            } label: {
                Label("Show recommendations", systemImage: "arrow.uturn.backward")
                    .font(.subheadline.weight(.semibold)).padding(.horizontal, 6)
            }
            .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
            .frame(maxWidth: .infinity, minHeight: 178)
            .accessibilityIdentifier("watch.restoreRecommendations")
        } else {
            recommendedVideos(sidebar: sidebar)
        }
    }

    // Run only when entering a movie or reaching the visible tail. In
    // particular, the playback clock must never rerank or move rows.
    private func extendSuggestions(_ query: String) async {
        let profile = library.profile
        let index = requestedPage
        guard index == pages.next, pages.hasMore else { return }
        let sources = browser?.discoverySources(for: model.watchAccount.channel?.id)
        let following = sources?.following ?? []
        let mix = library.recommendationFeed(at: recommendationTime)
        let topic = mix.discoveryQuery(for: video, following: following, page: index)
        let broad = topic.query(mix.round + index)
        #if DEBUG
        if model.fixtureMode && WatchBrowser.pagedFixture {
            let hits = WatchBrowser.fixtureRecommendations(page: index, related: true)
            let discoveries = WatchBrowser.fixtureRecommendations(page: index, related: false)
            pages.append(current: video, related: hits, discovery: discoveries, home: [], following: [],
                         profile: profile, feed: mix)
            return
        }
        #endif
        let shown = Set(pages.all.map(\.id)).union([video.id])
        let known = WatchVideo.unique((sources?.home ?? []) + suggestions, showShorts: false)
        let local = Array(known.lazy.filter { !shown.contains($0.id) && self.library.feedback.includes($0) }.prefix(12))
        let supplied = index == 0 ? watchNext.filter { !$0.identifiedShort && library.feedback.includes($0) } : []
        if pages.seed(current: video, related: supplied, home: local, following: following, profile: profile, feed: mix) {
            return
        }
        let related = try? await model.runtime.searchYouTube(query, page: pages.searchPage)
        guard !Task.isCancelled, profile == library.profile, index == pages.next else { return }
        // Home often has enough alternatives. For a direct link or a
        // narrow collection, look up one nearby topic without sending
        // history or personal search terms. A new query starts on page 0.
        let independent = Set(local.filter { topic.matches($0) }.map(WatchFeed.author))
        let discoveries = independent.count < 4 && broad != query && navigation.playback.canSpeculate()
            ? try? await model.runtime.searchYouTube(broad, page: index / 4) : nil
        guard !Task.isCancelled, profile == library.profile, index == pages.next else { return }
        pages.append(current: video, related: supplied + (related ?? []), discovery: (discoveries ?? []).map { row in
            var candidate = row
            candidate.topic = topic.rawValue
            return candidate
        }, home: local, following: following, profile: profile, feed: mix)
    }

    private func recommendedVideos(sidebar: Bool) -> some View {
        let visible = !minimized && !fullScreen && !obscured && !hasInformationPanel && !navigation.channelInFront &&
            model.selectedTab == .watch && phase == .active && actions.sheet == nil && panel == nil
        return WatchRecommendations(related: pages.related, video: video, suggestions: recommendations, sidebar: sidebar,
                             rotation: rotation, asOf: recommendationTime, visible: visible,
                             more: pages.hasMore && pages.next > 0, loadingPage: requestedPage == pages.next,
                             loadPage: { requestedPage = pages.next }) { next in
            panel = nil
            choose(next)
        }
    }

    @ViewBuilder private var informationPanel: some View {
        if showingComments {
            WatchDiscussionView(page: page, video: video) { showingComments = false }
        } else if showingDescription {
            WatchDescriptionPanel(page: page, video: video, close: { showingDescription = false },
                                  atTopChanged: { descriptionAtTop = $0 })
                .overlay(alignment: .top) {
                    Capsule().fill(.secondary.opacity(0.6)).frame(width: 42, height: 5)
                        .padding(.top, 9).allowsHitTesting(false)
                }
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 16, topTrailingRadius: 16))
                // Measure the drag in the fixed panel slot. Moving the gesture's
                // own coordinate space can cancel out the finger's travel.
                .offset(y: reduceMotion ? 0 : descriptionPull)
                .contentShape(Rectangle())
                .simultaneousGesture(DragGesture(minimumDistance: 12, coordinateSpace: .local)
                    .updating($descriptionPull) { gesture, pull, _ in
                        let y = gesture.translation.height
                        guard y > abs(gesture.translation.width), gesture.startLocation.y < 75 || descriptionAtTop else { return }
                        pull = y
                    }
                    .onEnded { gesture in
                        let y = gesture.translation.height
                        guard y > abs(gesture.translation.width), gesture.startLocation.y < 75 || descriptionAtTop,
                              y + max(0, gesture.predictedEndTranslation.height - y) * 0.25 > 68 else { return }
                        showingDescription = false
                    })
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("watch.movieDescriptionPanel")
        }
    }

    private func title(sidebar: Bool) -> some View {
        Button {
            showingComments = false
            descriptionAtTop = true
            showingDescription = true
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(showListingTitle ? listingTitle ?? video.title : video.title)
                    .font(.system(.title3, weight: .bold)).lineLimit(listingTitle == nil ? 2 : 3).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 7) {
                    if !sidebar { Text(video.byline).fontWeight(.semibold).layoutPriority(1) }
                    let stats = [video.views.map { "\(WatchFormat.compact($0)) views" },
                                 sidebar ? nil : details?.likes.map { "\(WatchFormat.compact($0)) likes" },
                                 WatchFormat.age(video.publishedAt)].compactMap { $0 }
                    Text(stats.joined(separator: "  ")).foregroundStyle(.secondary).minimumScaleFactor(0.85)
                    Text("more").fontWeight(.semibold).layoutPriority(2)
                }.font(.footnote).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.buttonStyle(.plain).accessibilityIdentifier("watch.description")
    }

    @ViewBuilder private var tabletActions: some View {
        HStack(spacing: 8) {
            WatchChannelButton(video: video, size: 35)
            Button(video.creator ?? video.byline) { navigation.showChannel(video) }
                .font(.subheadline.weight(.semibold)).lineLimit(1).buttonStyle(.plain)
            Spacer()
            WatchSubscribeButton(video: video)
        }
        ScrollView(.horizontal) {
            HStack(spacing: 9) {
                HStack(spacing: 0) {
                    WatchRatingButton(video: video, iconSize: 18)
                    if let likes = details?.likes {
                        Text(WatchFormat.compact(likes)).padding(.trailing, 12)
                    }
                    Divider().frame(height: 17)
                    WatchRatingButton(video: video, rating: .dislike, iconSize: 18)
                }.background(.primary.opacity(0.095), in: Capsule())
                WatchPlayerShare(video: video, position: position) {
                    HStack(spacing: 7) { WatchGlyph.share.sized(18); Text("Share") }
                        .padding(.horizontal, 15).frame(height: 44)
                        .background(.primary.opacity(0.095), in: Capsule())
                }
                WatchSaveButton(video: video, iconSize: 18, labeled: true)
                    .background(.primary.opacity(0.095), in: Capsule())
                WatchDownloadButton(video: video, labeled: true)
                queueButton(labeled: true).background(.primary.opacity(0.095), in: Capsule())
                WatchMoreButton(video: video, playerActions: true, iconSize: 20)
                    .background(.primary.opacity(0.095), in: Circle())
            }
            .font(.subheadline.weight(.semibold)).buttonStyle(.plain)
        }.scrollIndicators(.hidden)
    }

    private var actionRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) {
                channel
                Spacer(minLength: 4)
                ratingActions
            }
            VStack(alignment: .leading, spacing: 4) {
                channel
                ratingActions
            }
        }
    }

    private var channel: some View {
        HStack(spacing: 9) {
            WatchChannelButton(video: video)
            WatchSubscribeButton(video: video)
        }
    }

    private func queueButton(labeled: Bool) -> some View {
        Button { actions.sheet = .queue } label: {
            HStack(spacing: 6) {
                WatchGlyph.queue.sized(labeled ? 18 : 22)
                if labeled { Text("Queue") }
            }
            .padding(.horizontal, labeled ? 14 : 0)
            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Play queue").accessibilityIdentifier("watch.playerQueue")
        .accessibilityValue("\(library.queue.count)")
    }

    private var ratingActions: some View {
        HStack(spacing: 1) {
            WatchRatingButton(video: video)
            WatchRatingButton(video: video, rating: .dislike)
            share
            WatchSaveButton(video: video)
            WatchDownloadButton(video: video)
            queueButton(labeled: false)
            WatchMoreButton(video: video, playerActions: true, iconSize: 22)
        }.font(.system(size: 21, weight: .medium)).buttonStyle(.plain)
    }

    @ViewBuilder private var share: some View {
        WatchPlayerShare(video: video, position: position) {
            (video.identifiedShort ? WatchGlyph.shortShare : .share)
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
    }

    private var shortPage: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let beside = WatchDescriptionPanel.besideVideo(in: size)
            let sideWidth = min(390, max(280, size.width * 0.34))
            let inline = beside && shortInfo
            // Size the video independently. The first frame of a side card
            // must have the same bounds as the last, even as details arrive.
            shortContent(beside: beside)
                .overlay {
                    if inline {
                        Color.clear.contentShape(Rectangle()).onTapGesture { shortInfo = false }
                    }
                }
                .padding(.trailing, inline ? sideWidth : 0)
                .frame(width: size.width, height: size.height)
                .overlay(alignment: .trailing) {
                    if inline {
                        WatchDescriptionPanel(page: page, video: video, close: { shortInfo = false })
                            .frame(width: sideWidth - 12, height: min(454, max(1, size.height - 28)))
                            .clipShape(.rect(cornerRadius: 24))
                            .glassEffect(.regular, in: .rect(cornerRadius: 24))
                            .padding(.trailing, 12)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("watch.shortDescriptionCard")
                            .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: inline)
        }
    }

    private var controlledShort: AVPlayer? {
        guard mediaKeys, shortNeighbors != nil, phase == .active, model.selectedTab == .watch,
              playback.ready, playback.hasPlayed, !playback.covered, !obscured, !navigation.channelInFront,
              !shortInfo, !showingComments, !shortOptions, panel == nil, actions.sheet == nil,
              !breaks.blocksAutoplay else { return nil }
        return playback.native
    }

    private func shortContent(beside: Bool) -> some View {
        nativeShort(beside: beside)
            .environment(\.colorScheme, .dark)
            .preference(key: WatchShortCleared.self, value: clearShort)
            .onChange(of: controlledShort, initial: true) { _, player in
                shortRemote?.stop()
                shortRemote = nil
                if let player, let shortNeighbors {
                    shortRemote = WatchShortRemote(playback: playback, player: player,
                                                  neighbors: shortNeighbors, slide: stepShort)
                }
            }
            .onChange(of: shortNeighbors) { _, choices in
                if let choices { shortRemote?.update(choices) }
            }
            .onDisappear { shortRemote?.stop(); shortRemote = nil }
            #if DEBUG && targetEnvironment(simulator)
            // The simulator can't pair AirPods. Only in the opt-in guest
            // exercise, feed both commands to the current session's handler.
            .overlay(alignment: .topLeading) {
                if WatchBrowser.liveSwipes, let shortRemote {
                    HStack {
                        ForEach([true, false], id: \.self) { forward in
                            Button(forward ? "Next" : "Previous") {
                                WatchSwipeTrial.previousMediaSession = shortRemote.isActive ? "Active" : "Inactive"
                                shortRemote.handle(forward ? .next : .previous)
                            }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier(forward ? "trial.next" : "trial.previous")
                            .accessibilityValue(WatchSwipeTrial.previousMediaSession)
                        }
                    }.padding(.top, 72)
                } else if WatchBrowser.liveShelf, ProcessInfo.processInfo.arguments.contains("--ui-interrupt-short") {
                    Button("Interrupt stream") {
                        guard playback.playing, let item = playback.native?.currentItem else { return }
                        WatchSwipeTrial.interruptedAt = playback.position
                        WatchSwipeTrial.note(video.id, "interrupt")
                        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification,
                            object: item, userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: AVError(.unknown)])
                    }.padding(.top, 72).accessibilityIdentifier("trial.stopStream")
                }
            }
            #endif
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("watch.short.\(video.id)")
            #if DEBUG
            .onChange(of: (details?.likes ?? video.rankingLikes) != nil && (details?.commentCount ?? video.listingComments) != nil, initial: true) { _, available in
                if available && (WatchBrowser.liveShelf || WatchBrowser.liveSwipes) { WatchSwipeTrial.shelfMark("counts") }
            }
            #endif
            .task(id: shortWaitDelay) {
                waitingForShort = false
                guard let delay = shortWaitDelay else { return }
                do { try await Task.sleep(for: delay) } catch { return }
                guard !Task.isCancelled, shortWaitDelay == delay,
                      playback.native?.timeControlStatus != .playing else { return }
                waitingForShort = true
                #if DEBUG
                if WatchBrowser.liveShelf, playback.hasPlayed { WatchSwipeTrial.note(video.id, "rebuffer") }
                #endif
            }
            .accessibilityAction(.escape, close)
    }

    private var shortWaitDelay: Duration? {
        guard !nativeUnavailable, !playback.ready || playback.buffering else { return nil }
        // The picture is still valid during a buffered resume. Allow the
        // decoder to start without flashing a spinner over a moving frame.
        return playback.hasPlayed && playback.bufferedUntil > playback.position + 0.25
            ? .milliseconds(350) : .milliseconds(150)
    }

    private var shortFailure: some View {
        VStack(spacing: 10) {
            Text(shortFailureMessage)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("watch.liveShortIssue")
                #if DEBUG
                .accessibilityValue(WatchBrowser.liveShelf || WatchBrowser.liveSwipes ? WatchSwipeTrial.shelfSample : "")
                #endif
            if nativeRefusal == nil {
                Button("Retry", systemImage: "arrow.clockwise", action: retryNative)
                    .buttonStyle(.borderedProminent)
                    .tint(.white).foregroundStyle(.black)
                    .accessibilityIdentifier("watch.retryShort")
            }
            if let url = video.url {
                Link("Open in YouTube", destination: url)
                    .font(.footnote.weight(.medium)).foregroundStyle(.white)
                    .frame(minHeight: 40)
            }
        }
        .padding(16)
        .frame(maxWidth: 252)
        .background(.black.opacity(0.8), in: .rect(cornerRadius: 20))
        .padding(.horizontal, 56)
        .frame(maxHeight: .infinity)
    }

    private var shortFailureMessage: String {
        switch nativeRefusal?.reason {
        case .verification: "YouTube requested verification. Open in YouTube to continue."
        case .limited: "YouTube temporarily limited playback. Try again in a minute."
        case .restricted: "YouTube restricted this Short."
        case .externalOnly: "This Short can’t play outside YouTube."
        case nil:
            switch playback.startIssue {
            case .stopped: "Playback stopped."
            case .connectionLost: "The video lost its connection."
            case .timedOut: "The video took too long to load."
            case .interrupted: "Playback was interrupted."
            default: "Couldn’t play this Short."
            }
        }
    }

    private func nativeShort(beside: Bool) -> some View {
        GeometryReader { bounds in
            // Keep the same decoder and clock while making room for the description.
            let describing = shortInfo
            let height = bounds.size.height * (beside ? 1 : pictureFraction)
            ZStack(alignment: .top) {
                // The pager keeps the picture mounted from preroll through
                // playback. Only this active page owns audio and gestures.
                Color.clear
                .onChange(of: playback.native, initial: true) { _, player in
                    shortOutput?.wrappedValue = player
                }
                .frame(width: bounds.size.width, height: height)
                .allowsHitTesting(false)
                .accessibilityElement(children: .ignore).accessibilityLabel("Short video")
                .accessibilityIdentifier("watch.shortPicture")
                .accessibilityHidden(describing && !beside)
                if !describing {
                    if playback.ready { shortTapTarget(height: height) }
                    if !clearShort { shortControls }
                    if playback.held || playback.speedNotice != nil {
                        WatchSpeedFeedback(playback: playback).padding(.top, 68)
                    }
                    if nativeUnavailable {
                        shortFailure
                    } else if waitingForShort && (!playback.ready || playback.buffering) {
                        ProgressView().tint(.white).frame(maxHeight: .infinity).allowsHitTesting(false)
                            .accessibilityIdentifier("watch.shortWaiting")
                    }
                }
            }
            .frame(width: bounds.size.width, height: bounds.size.height, alignment: .top)
            .clipped()
            .contentShape(Rectangle())
            // The page owns dismissal from first touch, even before a stream exists.
            .gesture(WatchPageBackSwipe(translation: shortDismissal, reduceMotion: reduceMotion, allowLeft: true,
                                        close: close, enabled: !describing && !showingComments))
        }
    }

    private var shortControls: some View {
        WatchShortOverlay(menu: { shortMenu }, actions: { shortActions }, byline: { shortByline }, captions: {
            if !playback.held {
                segmentPrompt
                WatchCaptionLine(playback: playback)
            }
        }, timeline: {
            if playback.ready && !nativeUnavailable { scrubber(compact: true) }
        })
    }

    #if DEBUG
    @State private var swipeSample: String?
    #endif

    private var shortPlayValue: String {
        #if DEBUG
        if WatchBrowser.liveShelf { return WatchSwipeTrial.shelfSample }
        if let swipeSample { return swipeSample + ", " + WatchSwipeTrial.shelfSample }
        #endif
        return WatchTimeline.speedLabel(playback.rate)
    }

    private func shortTapTarget(height: CGFloat) -> some View {
        Color.clear
            .overlay {
                if !clearShort && !playback.playing && !playback.buffering {
                    Image(systemName: "play.fill").font(.title)
                        .foregroundStyle(.white).frame(width: 64, height: 64)
                        .background(.black.opacity(0.45), in: Circle())
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if clearShort { clearShort = false } else { playback.playPause() }
            }
            .gesture(WatchTwoFingerTap(enabled: twoFinger, action: playback.playPause))
            .gesture(WatchHoldForSpeed(playback: playback, midpoint: height * 0.7, describe: describeShort))
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(clearShort ? "Show controls" : (playback.playing ? "Pause" : "Play"))
            .accessibilityIdentifier("watch.playPause")
            .accessibilityValue(shortPlayValue)
            .accessibilityAction {
                if clearShort { clearShort = false } else { playback.playPause() }
            }
            .accessibilityAction(named: "Description", describeShort)
    }

    private var shortActions: some View {
        WatchShortRail(video: video, likes: details?.likes, comments: details?.commentCount, position: position,
                       discuss: {
                           #if DEBUG
                           if WatchBrowser.liveShelf { WatchSwipeTrial.shelfMark("comments") }
                           #endif
                           showingComments = true
                       }) {
            if playback.ready {
                if shortLayout.sound {
                    Button { playback.setMuted(!playback.muted) } label: {
                        (playback.muted ? WatchGlyph.muted : .sound).sized(25)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel(playback.muted ? "Unmute" : "Mute").accessibilityIdentifier("watch.shortSound")
                }
                if shortLayout.captions, let enabled = playback.captions {
                    Button { playback.setCaptions(!enabled) } label: {
                        (enabled ? WatchGlyph.captioned : .captions).sized(26)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Captions").accessibilityValue(enabled ? "On" : "Off")
                    .accessibilityIdentifier("watch.captions")
                }
            }
            if shortLayout.speed && playback.ready { WatchShortSpeed(playback: playback, compact: true) }
        }
    }

    private var shortByline: some View {
        let listing = page.playerListing.map { video.fillingOwner(from: $0) } ?? video
        return WatchShortByline(video: listing, describe: describeShort)
    }

    private var errorMessage: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(playback.error ?? "Playback unavailable", systemImage: "exclamationmark.triangle")
                .font(.subheadline)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { recoveryActions }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 10) { recoveryActions }
            }
        }
    }

    @ViewBuilder private var recoveryActions: some View {
        if embedded && nativeRefusal == nil {
            Button("Back to Illucet player", action: switchToNative)
                .accessibilityIdentifier("watch.returnToNative")
        }
        if embedded && playback.canReloadEmbed {
            Button("Reload player", action: reloadEmbeddedPlayer)
                .accessibilityIdentifier("watch.reloadEmbedded")
        }
        if let url = video.url {
            Link("Open on YouTube", destination: url)
        }
    }

    private var streamWithPoster: some View {
        ZStack {
            if !playback.ready { WatchArtwork(video: video, fixture: false) }
            YouTubePlayer(playback: playback, id: video.id, start: embedStart ?? resumeAt, speed: speed, hold: holdSpeed,
                          captionsOn: playback.manualCaptions ??
                            (preferCaptions || (captionsAtZero && AVAudioSession.sharedInstance().outputVolume == 0)))
                .id(embedGeneration)
                .opacity(playback.ready || playback.error != nil ? 1 : 0)
                .allowsHitTesting(playback.ready || playback.error != nil)
                .gesture(WatchTwoFingerTap(enabled: twoFinger, action: playback.playPause))
        }
    }

    private func scrubber(compact: Bool) -> some View {
        let height: CGFloat = compact ? 24 : 38
        return GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            WatchSeekTrack(style: settings.seek, position: position, duration: length, bufferedUntil: playback.bufferedUntil, compact: compact,
                           dragging: scrubbing != nil, chapterStarts: chapters.map(\.startTimeSeconds), marks: markers)
            .frame(height: height).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { scrubbing = min(1, max(0, $0.location.x / width)) * length }
                .onEnded { _ in
                    if let target = scrubbing { seek(to: target) }
                    scrubbing = nil
                    skipIfNeeded()
                })
            .overlay(alignment: .bottom) {
                if compact, scrubbing != nil {
                    Text(WatchTimeline.timeLabel(position)).font(.caption.monospacedDigit().bold())
                        .padding(7).background(.black.opacity(0.83), in: Capsule()).offset(y: -21)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Video position")
            .accessibilityValue("\(WatchTimeline.timeLabel(position)) of \(WatchTimeline.timeLabel(length))")
            .accessibilityAdjustableAction { direction in
                seek(to: position + Double(settings.jump) * (direction == .increment ? 1 : -1))
            }
            .accessibilityIdentifier("watch.timeline")
        }.frame(height: height)
    }

    @ViewBuilder private var segmentPrompt: some View {
        if showRestart {
            Button {
                showRestart = false
                undoSkip = nil
                replaying = nil
                playback.restartFromBeginning()
                remember()
            } label: {
                Label("Start over", systemImage: "arrow.counterclockwise")
                    .font(.subheadline.weight(.semibold)).padding(.horizontal, 13).padding(.vertical, 8)
                    .foregroundStyle(.white).background(.black.opacity(0.76), in: Capsule())
                    .frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("watch.startOver")
        } else if let skipped = undoSkip {
            segmentButton("Undo · \(skipped.category.watchTitle)", skipped, id: "watch.undoSkip") {
                seek(to: undoPosition, replay: skipped)
            }
        } else if let prompt = markers.last(where: { $0.rule.mode == .ask && $0.contains(position) }),
                  replaying?.id != prompt.id {
            segmentButton("Skip \(prompt.category.watchTitle)", prompt, id: "watch.skipSegment") { skip(prompt) }
        }
    }

    private func segmentButton(_ title: String, _ marker: WatchSegment, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Circle().fill(marker.rule.color.watchColor).frame(width: 8, height: 8)
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .foregroundStyle(.white).background(.black.opacity(0.7), in: Capsule())
            .frame(minHeight: 44).contentShape(Rectangle())
        }.accessibilityIdentifier(id)
    }

    @ViewBuilder private var segmentName: some View {
        if let active = markers.last(where: { $0.contains(position) }) {
            HStack(spacing: 5) {
                Circle().fill(active.rule.color.watchColor).frame(width: 8, height: 8)
                Text(active.category.watchTitle).lineLimit(1)
            }
        } else if !video.identifiedShort, let title = playingChapter?.title {
            Text(title).fontWeight(.semibold).lineLimit(1)
        }
    }

    private var playerOptions: some View {
        List {
            Section {
                if playback.ready {
                    WatchMovieSpeedPicker(playback: playback)
                    if !embedded, playback.movieHeights.count > 1 {
                        Picker(selection: Binding(get: { playback.movieQuality }, set: playback.selectMovieQuality)) {
                            Text("Auto").tag(Int?.none)
                            ForEach(playback.movieHeights.reversed(), id: \.self) { height in
                                Text(verbatim: "\(height)p").tag(Optional(height))
                            }
                        } label: { Label("Maximum quality", systemImage: "display") }
                        .accessibilityIdentifier("watch.movieQuality")
                        .accessibilityValue(playback.movieQuality.map { "\($0)p" } ?? "Auto")
                    }
                    if let dimensions = playback.displayedDimensions {
                        LabeledContent {
                            Text(verbatim: dimensions)
                        } label: {
                            Label("Playing now", systemImage: "film")
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("Current resolution")
                        .accessibilityValue(Text(verbatim: dimensions))
                        .accessibilityIdentifier("watch.resolution")
                    }
                    if !chapters.isEmpty || !markers.isEmpty {
                        NavigationLink {
                            chapterList
                        } label: {
                            Label(chapters.isEmpty ? "Segments" : "Chapters", systemImage: "list.bullet.rectangle")
                        }.accessibilityIdentifier("watch.showChapters")
                    }
                }
                Toggle(isOn: $library.playback.sponsors.enabled) {
                    Label("SponsorBlock", systemImage: "shield.lefthalf.filled")
                }.accessibilityIdentifier("watch.sponsor")
            } footer: {
                if settings.sponsors.enabled, let sponsorNote { Text(sponsorNote) }
            }
            if !embedded && !preview && media.systemPiP && movie.canStart {
                Button {
                    movie.preparePicture()
                    panel = nil
                } label: {
                    Label("Picture in Picture", systemImage: "pip.enter")
                }.accessibilityIdentifier("watch.startPicture")
            }
            if embedded {
                Button(action: switchToNative) {
                    Label("Back to Illucet player", systemImage: "arrow.uturn.backward")
                }.disabled(nativeRefusal != nil).accessibilityIdentifier("watch.native")
                if nativeRefusal != nil { Text(nativeIssueMessage).font(.footnote).foregroundStyle(.secondary) }
            } else if !preview && canOfferEmbed {
                Button(action: switchToEmbed) {
                    Label("Use YouTube player", systemImage: "play.rectangle")
                }.accessibilityIdentifier("watch.embedded")
            }
        }.scrollContentBackground(.hidden).navigationTitle("Player settings")
    }

    private var chapterList: some View {
        List {
            if !chapters.isEmpty {
                Section("Chapters") {
                    ForEach(chapters, id: \.startTimeSeconds) { chapter in
                        Button {
                            seek(to: chapter.startTimeSeconds)
                            panel = nil
                        } label: {
                            HStack(spacing: 10) {
                                Text(WatchTimeline.timeLabel(chapter.startTimeSeconds)).monospacedDigit()
                                    .font(.footnote).foregroundStyle(.secondary)
                                Text(chapter.title ?? "Chapter").multilineTextAlignment(.leading)
                                Spacer()
                                if playingChapter == chapter { Image(systemName: "speaker.wave.2.fill") }
                            }.frame(minHeight: 36).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        .accessibilityIdentifier("watch.chapter.\(Int(chapter.startTimeSeconds))")
                    }
                }
            }
            if !markers.isEmpty {
                Section("SponsorBlock") {
                    ForEach(markers) { item in
                        Button {
                            seek(to: item.start, replay: item)
                            panel = nil
                        } label: {
                            HStack(spacing: 10) {
                                Circle().fill(item.rule.color.watchColor).frame(width: 10, height: 10)
                                Text(WatchTimeline.timeLabel(item.start)).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                                Text(item.category.watchTitle).multilineTextAlignment(.leading)
                                Spacer()
                                Text(item.rule.mode.rawValue).font(.footnote).foregroundStyle(.secondary)
                            }.frame(minHeight: 36).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("watch.segment.\(item.id)")
                    }
                }
            }
        }.navigationTitle(chapters.isEmpty ? "Segments" : "Chapters")
    }

    private func loadSegments() async {
        undoSkip = nil
        replaying = nil
        markers = []
        playback.prepareSkips([])
        segments = []
        sponsorNote = nil
        let policy = settings.sponsors
        guard policy.enabled else { return }
        guard !policy.categories.isEmpty else { sponsorNote = "All categories are off."; return }
        if preview {
            sponsorNote = "Sample segments for this video."
            updateMarkers()
            return
        }
        sponsorNote = "Checking for segments…"
        do {
            let values = try await model.sponsorBlockService.segments(videoID: video.id, categories: policy.categories)
            guard !Task.isCancelled, settings.sponsors == policy else { return }
            segments = values
            sponsorNote = values.isEmpty ? "No segments reported." : nil
            updateMarkers()
        } catch {
            if !Task.isCancelled { sponsorNote = "SponsorBlock is unavailable. Playback will continue." }
        }
    }

    private func updateMarkers() {
        guard settings.sponsors.enabled else { markers = []; return }
        if preview {
            markers = WatchSponsorSettingsView.sample(settings: settings.sponsors, duration: length)
        } else {
            markers = WatchTimeline.markers(segments, duration: length, settings: settings.sponsors)
            if !segments.isEmpty {
                sponsorNote = markers.isEmpty ? "No segments match this video’s duration." : "Choose a segment to play it once without skipping."
            }
        }
        skipIfNeeded()
    }

    private func seek(to time: Double, replay: WatchSegment? = nil) {
        undoSkip = nil
        replaying = replay
        playback.seek(time)
    }

    private func skip(_ mark: WatchSegment) {
        undoPosition = playback.position
        undoSkip = mark
        playback.seek(mark.end, skipping: true)
    }

    private func skipIfNeeded() {
        guard settings.sponsors.enabled, playback.playing, !playback.buffering,
              playback.duration > 0, scrubbing == nil else { return }
        if let replaying {
            if replaying.contains(position) { playback.prepareSkips([]); return }
            self.replaying = nil
        }
        playback.prepareSkips(markers)
        if let mark = WatchTimeline.automaticSkip(at: position, in: markers) { skip(mark) }
    }

    private var shouldQueueReplay: Bool {
        video.identifiedShort && inShortsFeed && settings.shortEnd == .replay && phase == .active &&
            !playback.covered && panel == nil && !shortOptions && !breaks.blocksAutoplay && actions.sheet == nil
    }

    private func remember(completed: Bool = false) {
        let seconds = completed ? length : playback.position
        guard playback.hasPlayed, seconds > 0, initialProfile == library.profile else { return }
        video.duration = length
        lastSaved = seconds
        library.remember(details?.historyVideo(for: video) ?? video, seconds: lastSaved, related: watchNext)
    }
}

/// Edge-back for channel pages and Shorts. Only Shorts also dismiss with a
/// leftward swipe. Let the pager or list own vertical drags right up to the edge.
struct WatchPageBackSwipe: UIGestureRecognizerRepresentable {
    @Binding var translation: CGFloat
    let reduceMotion: Bool
    let allowLeft: Bool
    let close: () -> Void
    var enabled = true

    // A thumb can rest here before committing to Back. Reserve the same
    // strip for a slow drag as a quick flick, even on a wide iPad.
    static func startsAtEdge(_ touch: UITouch, in view: UIView?) -> Bool {
        guard let view else { return false }
        return touch.location(in: view).x - view.bounds.minX <= (view.bounds.width >= 620 ? 44 : 32)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let allowLeft: Bool
        private var atEdge = false
        private var initialTravel = CGPoint.zero

        init(allowLeft: Bool) { self.allowLeft = allowLeft }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            atEdge = WatchPageBackSwipe.startsAtEdge(touch, in: recognizer.view)
            return true
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let window = pan.view?.window
            return accepts(travel: pan.translation(in: window), velocity: pan.velocity(in: window), edge: atEdge)
        }

        // A quick flick can arrive in one event, with no velocity estimate.
        // UIKit can also zero the translation when the recognizer takes over.
        func accepts(travel: CGPoint, velocity: CGPoint, edge: Bool) -> Bool {
            initialTravel = travel
            let direction = travel == .zero ? velocity : travel
            return (direction.x < 0 ? allowLeft : edge) && abs(direction.x) > abs(direction.y) * 1.3
        }

        func movement(_ current: CGPoint, began: Bool) -> CGPoint {
            if began {
                initialTravel.x -= current.x
                initialTravel.y -= current.y
            }
            return CGPoint(x: initialTravel.x + current.x, y: initialTravel.y + current.y)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(allowLeft: allowLeft) }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        pan.isEnabled = enabled
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
        if pan.isEnabled != enabled { pan.isEnabled = enabled }
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let delta = context.coordinator.movement(pan.translation(in: pan.view?.window), began: pan.state == .began)
        let width = pan.view?.window?.bounds.width ?? pan.view?.bounds.width ?? 390
        switch pan.state {
        case .began, .changed: translation = allowLeft ? delta.x : max(0, delta.x)
        case .ended where (allowLeft || delta.x > 0) && abs(delta.x) > max(52, abs(delta.y)):
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                translation = delta.x > 0 ? width : -width
            } completion: {
                close()
                translation = 0
            }
        case .ended, .failed, .cancelled:
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { translation = 0 }
        default: break
        }
    }
}

/// The adjacent page draws the same layout as the active Short. Only the
/// active page accepts touches or has a playback session.
struct WatchShortOverlay<Menu: View, Actions: View, Byline: View, Captions: View, Timeline: View>: View {
    private var shortLayout = WatchShortLayout()
    @ViewBuilder let menu: () -> Menu
    @ViewBuilder let actions: () -> Actions
    @ViewBuilder let byline: () -> Byline
    @ViewBuilder let captions: () -> Captions
    @ViewBuilder let timeline: () -> Timeline

    var body: some View {
        ZStack {
            LinearGradient(stops: [
                .init(color: .clear, location: 0.64),
                .init(color: .black.opacity(shortLayout.hasByline ? 0.58 : 0), location: 1)
            ], startPoint: .top, endPoint: .bottom).allowsHitTesting(false)
            VStack(spacing: 0) {
                menu()
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 0) {
                    VStack(spacing: 12) {
                        captions()
                        if shortLayout.hasByline { byline() }
                    }
                    .frame(maxWidth: .infinity)
                    actions().padding(.trailing, UIDevice.current.userInterfaceIdiom == .pad ? 24 : 6)
                }
                .shadow(color: .black.opacity(0.60), radius: 2, y: 1)
                .padding(.bottom, shortLayout.timeline ? 6 : 18)
                if shortLayout.timeline {
                    // The first frame can arrive between touch down and up.
                    // Keep the rail in place until seeking becomes available.
                    ZStack { timeline() }.frame(height: 24)
                }
            }
        }
    }
}

struct WatchShortMenuButton: View {
    let open: (() -> Void)?
    var body: some View {
        let icon = Image(systemName: "ellipsis")
            .font(.system(size: 19, weight: .bold))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.72), radius: 2, y: 1)
            .frame(width: 44, height: 44).contentShape(Rectangle())
        Group {
            if let open {
                Button(action: open) { icon }.buttonStyle(.plain)
                    .accessibilityLabel("Short options")
                    .accessibilityIdentifier("watch.shortOptions")
            } else { icon }
        }
        .padding(.trailing, 6)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

struct WatchShortByline: View {
    let video: WatchVideo
    let describe: (() -> Void)?
    private var shortLayout = WatchShortLayout()
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let hasName = video.handle != nil || video.creator != nil
            if (shortLayout.channel && hasName) || (shortLayout.subscribe && video.channelID != nil) {
                HStack(spacing: 9) {
                    if shortLayout.channel && hasName {
                        if describe != nil { WatchChannelButton(video: video, size: 34) }
                        else {
                            WatchAvatar(avatarID: video.avatarID, source: video.channelPicture,
                                        channelID: video.channelID, size: 34).frame(width: 44, height: 44)
                        }
                        Text(video.byline).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.82)
                    }
                    if shortLayout.subscribe {
                        WatchSubscribeButton(video: video, preview: describe == nil)
                    }
                    Spacer(minLength: 0)
                }
            }
            if shortLayout.title {
                let title = Text(video.title).font(.subheadline).lineLimit(2)
                    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                if let describe {
                    Button(action: describe) { title }.buttonStyle(.plain).accessibilityIdentifier("watch.description")
                } else { title }
            }
        }.padding(.horizontal, 15)
    }
}

struct WatchShortRail<Extra: View>: View {
    @EnvironmentObject private var model: IllucetAppModel
    let video: WatchVideo
    let likes: Int64?
    let comments: Int64?
    let position: Double
    let discuss: (() -> Void)?
    @ViewBuilder let extra: () -> Extra
    private var shortLayout = WatchShortLayout()

    var body: some View {
        ViewThatFits(in: .vertical) {
            shortButtons.fixedSize(horizontal: false, vertical: true)
            ScrollView { shortButtons }.scrollIndicators(.hidden).frame(width: 56)
        }
    }

    private var shortButtons: some View {
        VStack(spacing: 9) {
            // Optional playback controls arrive with the player and captions.
            // Grow above the rail so existing actions stay under the finger.
            extra()
            // Neighbouring cells are pictures and labels only. In particular,
            // don't expose another play, save or comments target off screen.
            if shortLayout.like {
                let count = likes ?? video.rankingLikes
                if discuss != nil { WatchRatingButton(video: video, heart: true, count: count) }
                else {
                    let liked = model.watchLibrary.engagement.ratings[video.id] == .like
                    VStack(spacing: 3) {
                        (liked ? WatchGlyph.heartFilled : .heart).foregroundStyle(liked ? Color.accentColor : .primary)
                        if let count { Text(WatchFormat.compact(count)).font(.caption.weight(.medium)) }
                    }.frame(minWidth: 44, minHeight: 44)
                }
            }
            if shortLayout.comments {
                let count = comments ?? video.listingComments
                let label = VStack(spacing: 3) {
                    WatchGlyph.shortComment
                    Text(count.map(WatchFormat.compact) ?? " ")
                        .font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75)
                        .accessibilityHidden(count == nil)
                }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                if let discuss {
                    Button(action: discuss) { label }
                        .accessibilityLabel("Comments").accessibilityIdentifier("watch.shortComments")
                        .accessibilityValue(count.map(WatchFormat.compact) ?? "")
                } else { label }
            }
            if shortLayout.save {
                if discuss != nil { WatchSaveButton(video: video) }
                else {
                    let library = model.watchLibrary
                    let saved = library.contains(video.id, in: library.engagement.destination ?? .saved)
                    (saved ? WatchGlyph.shortSaved : .shortSave).frame(width: 44, height: 44)
                }
            }
            if shortLayout.download {
                if discuss != nil { WatchDownloadButton(video: video) }
                else { FlowDownloadIcon(status: model.flowDownloadStatus(video.id)).frame(width: 44, height: 44) }
            }
            if shortLayout.share {
                let label = VStack(spacing: 3) {
                    WatchGlyph.shortShare
                    Text("Share").font(.caption.weight(.medium))
                }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                if discuss != nil { WatchPlayerShare(video: video, position: position) { label } }
                else { label }
            }
        }
        .font(.system(size: 25, weight: .medium)).buttonStyle(.plain)
    }
}
