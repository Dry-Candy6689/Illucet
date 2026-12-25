import AVFoundation
import SwiftUI

struct WatchUpcomingVideo: PreferenceKey {
    static let defaultValue: [WatchVideo] = []
    static func reduce(value: inout [WatchVideo], nextValue: () -> [WatchVideo]) {
        let next = nextValue()
        if !next.isEmpty { value = next }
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
    @State private var pausedForChannel = false
    @State private var viewingID = UUID()
    @State private var pausedForBreak = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme
    @StateObject private var playback = YouTubePlayback()
    @StateObject private var movie = WatchMovieSession()
    @State var video: WatchVideo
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
    let upcomingShorts: [WatchVideo]
    let previous: (() -> Void)?
    let nextVideo: ([WatchVideo]) -> WatchSelection?
    let advance: (WatchSelection) -> Void
    let close: () -> Void
    @Binding var showingComments: Bool
    @Binding var minimized: Bool
    @AppStorage("watch.showUpNext") private var showUpNext = true
    @AppStorage("watch.twoFingerPause") private var twoFinger = false
    @AppStorage("watch.pip") private var pip = true
    @AppStorage("watch.automaticPiP") private var automaticPiP = true
    @AppStorage("watch.backgroundAudio") private var backgroundAudio = false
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
    @State private var related = [WatchVideo]()
    @State private var estimatedDislikes: Int64?
    @State private var shortOptions = false
    @State private var pendingShortAction: (() -> Void)?
    @State private var clearShort = false
    var shortLayout = WatchShortLayout()
    @AppStorage("watch.shortCaptions") private var shortCaptions = false
    @AppStorage("watch.movieCaptions") private var movieCaptions = false
    @AppStorage("watch.captionsAtZero") private var captionsAtZero = false
    private var preferCaptions: Bool { video.identifiedShort ? shortCaptions : movieCaptions }
    @State private var embedded = false
    @State private var nativeStart: Double?
    @State private var shortInfo = false
    @State private var resolved = false
    @State private var embedStart: Double?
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
    private var background: Color { scheme == .dark ? .black : .white }
    private var backgroundPolicy: WatchBackgroundPolicy {
        WatchBackgroundPolicy(pip: pip, automatic: automaticPiP, audio: backgroundAudio)
    }

    private var isWatching: Bool {
        model.selectedTab == .watch && (phase == .active || movie.inPicture) && playback.playing && playback.hasPlayed &&
            !playback.buffering && scrubbing == nil && !playback.ended && playback.error == nil
    }

    private var candidate: WatchSelection? {
        nextVideo(showUpNext && breaks.status != .hidden
            ? library.recommendations(suggestions + related, excluding: video.id) : [])
    }

    private var upcomingVideo: [WatchVideo] {
        guard playback.hasPlayed, !playback.buffering, !embedded, !minimized,
              actions.sheet == nil, !showingComments, !shortInfo, !shortOptions else { return [] }
        return video.identifiedShort ? upcomingShorts : candidate.map { [$0.video] } ?? []
    }

    var body: some View {
        Group {
            if video.identifiedShort { shortPage } else { longPage }
        }
        .preference(key: WatchUpcomingVideo.self, value: upcomingVideo)
        .task(id: embedded) { await startPlayback() }
        .task(id: resolved) {
            guard resolved, page.waitingForInitialDiscussion else { return }
            await page.load(video, model: model)
            if !Task.isCancelled, let details, page.order == .top, !page.expanded {
                navigation.playback.discussion(details)
            }
        }
        .onChange(of: page.value, initial: true) { _, update in
            guard let update, update.video.id == video.id else { return }
            video = update.enriched(video)
            chapterData = update.chapters
        }
        .onAppear { if initialProfile == nil { initialProfile = library.profile } }
        .sheet(item: $panel) { choice in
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
            WatchShortOptions(playback: playback, video: video, embedded: embedded,
                              inFeed: inShortsFeed, describe: describeShort, clear: { clearShort = true }, close: close) { action in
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
        .onChange(of: minimized) { _, small in
            if small && embedded && !video.identifiedShort { switchToNative() }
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
            if playing && (navigation.channelInFront || breaks.status == .reminder) { playback.pause() }
            else if playing { skipIfNeeded() } else { remember() }
        }
        .task(id: playback.hasPlayed) {
            guard playback.hasPlayed, offerRestart, !offeredRestart, !minimized, !video.identifiedShort else { return }
            offeredRestart = true
            showRestart = true
            try? await Task.sleep(for: .seconds(2))
            showRestart = false
        }
        .onChange(of: playback.hasPlayed) { _, started in
            if started, library.queue.contains(where: { $0.id == video.id }) { library.dequeue(video) }
        }
        .onChange(of: playback.ended) { _, ended in
            guard ended, panel == nil, !shortOptions, !breaks.blocksAutoplay else { return }
            remember()
            if video.identifiedShort, inShortsFeed, settings.shortEnd == .replay, phase == .active, actions.sheet == nil {
                replaying = nil
                playback.seek(0)
                playback.playPause()
            } else {
                // A discussion or description belongs to the current Short.
                // Autoscroll must not replace it while someone is reading.
                if video.identifiedShort && (shortInfo || showingComments) { return }
                let candidates = showUpNext && !video.identifiedShort && phase == .active
                    ? library.recommendations(suggestions + related, excluding: video.id) : []
                finished(candidates)
            }
        }
        .onChange(of: navigation.channelInFront) { _, showing in
            if showing {
                pausedForChannel = playback.playing
                playback.pause()
            } else if pausedForChannel {
                pausedForChannel = false
                if phase == .active && model.selectedTab == .watch && !playback.playing && !breaks.blocksAutoplay {
                    playback.playPause()
                }
            }
        }
        .onChange(of: (fullScreen && !keepBar) || showingComments, initial: true) { _, hidden in
            navigation.hidesBar = !video.identifiedShort && hidden
        }
        .onChange(of: !video.identifiedShort, initial: true) { _, supported in
            navigation.canMinimize = supported
        }
        .modifier(WatchMovieLifecycle(movie: movie, playback: playback, video: video, policy: backgroundPolicy,
                                      minimized: $minimized, embedded: embedded, save: remember))
        .onChange(of: isWatching, initial: true) { _, active in
            breaks.watching(viewingID, active: active)
        }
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

    private var shortMenu: some View {
        Button { shortOptions = true } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.72), radius: 2, y: 1)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Short options")
        .accessibilityIdentifier("watch.shortOptions")
        .padding(.trailing, 6)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func describeShort() {
        guard actions.sheet == nil, !shortOptions else { return }
        playback.hold(false)
        shortInfo = true
    }

    private var longPage: some View {
        GeometryReader { bounds in
            let wide = bounds.size.width > bounds.size.height && bounds.size.width >= 640
            let expanded = fullScreen
            let presentation = Binding(get: { expanded }, set: { setFullScreen($0, wide: wide) })
            // Keep the live layer in the first column during rotation, PiP and scene changes.
            let sidebar = UIDevice.current.userInterfaceIdiom == .pad && wide && !expanded && !minimized
                && bounds.size.width >= 880 && bounds.size.height >= 540 && (showUpNext || !library.queue.isEmpty)
            let rail = sidebar ? min(440, max(310, bounds.size.width * 0.315)) : 0
            let movieWidth = bounds.size.width - rail
            let movieHeight = min(movieWidth * 9 / 16, bounds.size.height * (sidebar ? 0.62 : wide ? 0.54 : 0.64))
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 0) {
                    if embedded {
                        HStack(spacing: 0) {
                            Button("Back to Flow", systemImage: "chevron.down", action: minimizeEmbedded)
                                .frame(width: 44, height: 44).accessibilityIdentifier("watch.close")
                            Spacer()
                            segmentPrompt
                            Button { actions.sheet = .queue } label: { WatchGlyph.queue }
                                .accessibilityLabel("Play queue").frame(width: 44, height: 44)
                                .accessibilityIdentifier("watch.playerQueue").accessibilityValue("\(library.queue.count)")
                            Button("Player settings", systemImage: "gearshape") { panel = .options }
                                .frame(width: 44, height: 44).accessibilityIdentifier("watch.options")
                        }.font(.title3).labelStyle(.iconOnly).buttonStyle(.plain)
                            .padding(.horizontal, 7)
                        streamWithPoster.frame(height: !expanded ? max(200, movieHeight - 44) : nil)
                            .contentShape(Rectangle())
                            .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { drag in
                                let delta = drag.translation
                                if !playback.held && delta.height > max(54, abs(delta.width) * 1.3) { minimizeEmbedded() }
                            })
                        if playback.ready { scrubber(compact: true) }
                    } else {
                        WatchVideoSurface(playback: playback, video: video, fixture: preview,
                            chapters: chapters, markers: markers, fullScreen: presentation, minimized: $minimized, scrubbing: $scrubbing,
                            autoplay: $autoplay, followsList: followsList,
                            previous: previous, advance: candidate.map { item in { advance(item) } },
                            close: close, queue: { actions.sheet = .queue }, options: { panel = .options },
                            next: expanded && showUpNext && breaks.status != .hidden ? library.recommendations(suggestions + related, excluding: video.id).first : nil,
                            moreVideos: { panel = .moreVideos },
                            contents: { panel = .chapters }, seek: { seek(to: $0); skipIfNeeded() }) {
                                segmentPrompt
                            }
                            .frame(height: expanded || minimized ? bounds.size.height - (expanded && keepBar ? barHeight : 0) :
                                   movieHeight)
                            .zIndex(1)
                    }
                    if !expanded {
                        information(sidebar: sidebar)
                            .opacity((showingComments && !sidebar) ? 0 : 1)
                            .accessibilityHidden(showingComments && !sidebar)
                            .allowsHitTesting(!showingComments || sidebar)
                            .overlay {
                                if showingComments && !sidebar {
                                    WatchDiscussionView(page: page, video: video) { showingComments = false }
                                        .transition(.move(edge: .bottom))
                                }
                            }
                            .clipped()
                            .animation(.easeOut(duration: 0.2), value: (showingComments && !sidebar))
                            .frame(height: minimized ? 0 : nil)
                            .opacity(minimized ? 0 : 1)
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
                        .opacity(showingComments ? 0 : 1)
                        .accessibilityHidden(showingComments)
                        .allowsHitTesting(!showingComments)
                        if showingComments {
                            WatchDiscussionView(page: page, video: video) { showingComments = false }
                                .transition(.move(edge: .trailing))
                        }
                    }
                    .frame(width: rail)
                    .clipped()
                    .animation(.easeOut(duration: 0.2), value: showingComments)
                }
            }
            .onAppear {
                guard mode == nil else { return }
                mode = movieMode
                if fullScreen { requestOrientation(expanded: true, wide: wide) }
            }
            .onChange(of: wide) { _, turned in
                if !turned, UIDevice.current.userInterfaceIdiom == .phone { mode = .inline }
            }
        }
        .background((fullScreen ? Color.black : background).ignoresSafeArea())
        .statusBarHidden(fullScreen)
        .persistentSystemOverlays(fullScreen ? .hidden : .automatic)
    }

    private func startPlayback() async {
        playback.useSession(library, short: video.identifiedShort)
        guard !embedded else { return }
        let id = video.id
        if !resolved { page.begin(video) }
        #if DEBUG
        if preview {
            if ProcessInfo.processInfo.arguments.contains("--ui-watch-loading") { return }
            resolved = true
            playback.showFixture(duration: length > 0 ? length : 596, start: nativeStart ?? resumeAt, speed: speed,
                                 hold: holdSpeed, captions: preferCaptions)
            return
        }
        #endif
        let buffer = navigation.playback
        let epoch = buffer.epoch
        buffer.prioritize(id)
        let handoff = video.identifiedShort ? nil : navigation.takePreview(for: id)
        if let choice = handoff?.manualCaptions ?? buffer.previousCaptions(for: id) { playback.setCaptions(choice) }
        let previewSource = handoff?.source
        let reused = buffer.recent(id) != nil || previewSource != nil
        // Resolve playback before submitting secondary work to the serial extractor.
        // An expired cached source gets one fresh attempt before the web player.
        for attempt in 0...(reused ? 1 : 0) {
            let item: WatchPlaybackStart?
            if attempt == 0 && previewSource != nil {
                item = buffer.recent(id)
            } else {
                item = await buffer.resolve(id) { try await model.runtime.watchPlayback(for: id) }
            }
            guard !Task.isCancelled else { return }
            if !resolved {
                page.received(item?.summary, for: id)
                resolved = true
            }
            var sources = item?.sources ?? []
            if attempt == 0, let previewSource {
                sources.removeAll { $0.url == previewSource.url }
                sources.insert(previewSource, at: 0)
            }
            for source in sources {
                guard !Task.isCancelled else { return }
                let transferred = attempt == 0 && source.url == previewSource?.url ? handoff?.player : nil
                var start = playback.hasPlayed ? playback.position : nativeStart ?? resumeAt
                if let current = transferred?.currentTime().seconds, current.isFinite { start = current }
                await playback.playNative(source, start: start, speed: speed,
                                          hold: holdSpeed, presentation: video.identifiedShort ? .short : .movie,
                                          preferCaptions: preferCaptions, captionsAtZero: captionsAtZero,
                                          prepared: transferred ?? buffer.takeNext(id, source: source)) { player, choice in
                    let start = WatchPlaybackStart(id: id, sources: [source], summary: item?.summary)
                    return buffer.retainShort(start, player: player, choice: choice, epoch: epoch)
                }
                if playback.hasPlayed { break }
            }
            guard !Task.isCancelled else { return }
            buffer.discard(id)
            if playback.hasPlayed { break }
        }
        if await YouTubePlayback.canStartPlayback() {
            if minimized { close() } else { switchToEmbed() }
        }
    }

    /// Ask iOS to turn just this phone scene. The same AVPlayer and layer
    /// stay mounted, including in a window where iOS declines rotation.
    private func setFullScreen(_ enabled: Bool, wide: Bool) {
        mode = enabled ? .manual : .inline
        requestOrientation(expanded: enabled, wide: wide)
    }

    private func requestOrientation(expanded enabled: Bool, wide: Bool) {
        guard UIDevice.current.userInterfaceIdiom == .phone, enabled != wide,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive && $0.keyWindow != nil }) else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: enabled ? .landscape : .portrait)) { _ in }
    }

    private func switchToEmbed() {
        minimized = false
        embedStart = playback.ready || playback.hasPlayed ? playback.position : nativeStart ?? resumeAt
        playback.resetForPlayerChange()
        mode = .inline
        embedded = true
        panel = nil
    }

    private func switchToNative() {
        guard embedded else { return }
        nativeStart = playback.ready || playback.hasPlayed ? playback.position : embedStart
        playback.resetForPlayerChange()
        embedded = false
        panel = nil
    }

    private func minimizeEmbedded() {
        guard embedded else { return }
        navigation.leaveChannel()
        if pip {
            // Only the native surface supports the in-app mini player.
            switchToNative()
            minimized = true
        } else { close() }
    }

    private func information(sidebar: Bool) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: sidebar ? 7 : 12) {
                    if playback.error != nil { errorMessage }
                    title(sidebar: sidebar)
                    if sidebar { tabletActions } else { actionRow }
                    WatchCommentPreview(page: page) { showingComments = true }
                }
                .padding(.horizontal, 13).padding(.top, sidebar ? 9 : 14)
                if showUpNext && !sidebar { suggestionsFeed(sidebar: false) }
            }
            .padding(.bottom, 105)
        }
        .accessibilityIdentifier("watch.information")
        .task(id: library.dislikeEstimates && !minimized ? video.id : nil) {
            estimatedDislikes = nil
            guard library.dislikeEstimates, !minimized else { return }
            if model.fixtureMode {
                #if DEBUG
                estimatedDislikes = 127
                #endif
                return
            }
            let id = video.id
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            let count = await WatchDislikes.shared.count(id)
            guard !Task.isCancelled, video.id == id, library.dislikeEstimates else { return }
            estimatedDislikes = count
        }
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

    private func recommendedVideos(sidebar: Bool) -> some View {
        WatchRecommendations(related: $related, video: video, suggestions: suggestions, sidebar: sidebar, resolved: resolved) { next in
            panel = nil
            choose(next)
        }
    }

    private func title(sidebar: Bool) -> some View {
        Button { actions.sheet = .description(video) } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(video.title).font(.system(.title3, weight: .bold)).lineLimit(2).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 7) {
                    if !sidebar { Text(video.byline).fontWeight(.semibold).layoutPriority(1) }
                    let stats = [video.views.map { "\(WatchFormat.compact($0)) views" },
                                 sidebar ? nil : details?.likes.map { "\(WatchFormat.compact($0)) likes" },
                                 WatchFormat.age(video.publishedAt)].compactMap { $0 }
                    Text(stats.joined(separator: "  ")).foregroundStyle(.secondary).minimumScaleFactor(0.85)
                    if !sidebar, library.dislikeEstimates, let estimatedDislikes {
                        Label(WatchFormat.compact(estimatedDislikes), systemImage: "hand.thumbsdown")
                            .accessibilityLabel("Estimated dislikes, \(estimatedDislikes)")
                    }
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
                    if library.dislikeEstimates, let estimatedDislikes {
                        Text(WatchFormat.compact(estimatedDislikes)).padding(.trailing, 9)
                            .accessibilityLabel("Estimated dislikes, \(estimatedDislikes)")
                    }
                }.background(.primary.opacity(0.095), in: Capsule())
                if let url = video.url {
                    ShareLink(item: url) {
                        HStack(spacing: 7) { WatchGlyph.share.sized(18); Text("Share") }
                            .padding(.horizontal, 15).frame(height: 44)
                            .background(.primary.opacity(0.095), in: Capsule())
                    }.accessibilityIdentifier("watch.share")
                }
                WatchSaveButton(video: video, iconSize: 18, labeled: true)
                    .background(.primary.opacity(0.095), in: Capsule())
                Button { actions.download(video, model: model) } label: {
                    Label("Download", systemImage: "arrow.down.to.line")
                        .padding(.horizontal, 15).frame(height: 44)
                        .background(.primary.opacity(0.095), in: Capsule())
                }
                .disabled(library.downloading.contains(video.id))
                .accessibilityIdentifier("watch.downloadVideo")
                WatchMoreButton(video: video, iconSize: 20)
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

    private var ratingActions: some View {
        HStack(spacing: 1) {
            WatchRatingButton(video: video)
            WatchRatingButton(video: video, rating: .dislike)
            share
            WatchSaveButton(video: video)
            WatchMoreButton(video: video, iconSize: 22)
        }.font(.system(size: 21, weight: .medium)).buttonStyle(.plain)
    }

    @ViewBuilder private var share: some View {
        if let url = video.url {
            ShareLink(item: url) {
                (video.identifiedShort ? WatchGlyph.shortShare : .share)
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }.accessibilityLabel("Share video").accessibilityIdentifier("watch.share")
        }
    }

    private var shortPage: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let beside = size.width > size.height && size.width >= 600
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
                .background(.black)
                .overlay(alignment: .trailing) {
                    if inline {
                        WatchShortDescription(page: page, video: video, close: { shortInfo = false })
                            .frame(width: sideWidth - 12, height: min(454, max(1, size.height - 28)))
                            .clipShape(.rect(cornerRadius: 24))
                            .glassEffect(.regular, in: .rect(cornerRadius: 24))
                            .padding(.trailing, 12)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("watch.shortDescriptionCard")
                            .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.15), value: inline)
                .background {
                    if !beside {
                        Color.clear.sheet(isPresented: $shortInfo) {
                            WatchShortDescription(page: page, video: video)
                                .presentationDetents([.fraction(0.64), .large])
                                .presentationDragIndicator(.visible)
                                .presentationCornerRadius(20)
                                .presentationBackground(Color(white: 0.062))
                        }
                    }
                }
        }
    }

    private func shortContent(beside: Bool) -> some View {
        Group {
            if embedded {
                // Preserve the embedded player's own controls and tappable bounds.
                VStack(spacing: 0) {
                    shortMenu
                    HStack(alignment: .bottom, spacing: 0) {
                        streamWithPoster
                        shortActions
                    }
                    if playback.error != nil { errorMessage.padding(.horizontal) }
                    if shortLayout.hasByline { shortByline.padding(.top, 8) }
                    if shortLayout.timeline { scrubber(compact: true) }
                }
            } else {
                nativeShort(beside: beside)
            }
        }
        .background(.black)
        .environment(\.colorScheme, .dark)
        .preference(key: WatchShortCleared.self, value: clearShort && !embedded)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("watch.short.\(video.id)")
        .accessibilityAction(.escape, close)
    }

    private func nativeShort(beside: Bool) -> some View {
        GeometryReader { bounds in
            // Keep the same decoder and clock while making room for the description.
            let describing = shortInfo
            let height = describing && !beside ? bounds.size.height * 0.37 : bounds.size.height
            ZStack(alignment: .top) {
                if describing && !beside {
                    WatchArtwork(video: video, fixture: preview).blur(radius: 30)
                        .overlay(.black.opacity(0.63)).accessibilityHidden(true)
                }
                ZStack {
                    if let player = playback.native {
                        MovieLayer(player: player, showsBackdrop: describing && !beside).accessibilityHidden(true)
                    }
                    if !playback.hasPlayed || preview {
                        WatchArtwork(video: video, fixture: preview).accessibilityHidden(true)
                    }
                }
                .frame(width: bounds.size.width, height: height)
                .allowsHitTesting(false)
                .accessibilityElement(children: .ignore).accessibilityLabel("Short video")
                .accessibilityIdentifier("watch.shortPicture")
                if !describing {
                    if playback.ready { shortTapTarget(height: height) }
                    if !clearShort { shortControls }
                    if playback.held || playback.speedNotice != nil {
                        WatchSpeedFeedback(playback: playback).padding(.top, 68)
                    }
                    if !playback.ready || playback.buffering {
                        ProgressView().tint(.white).frame(maxHeight: .infinity).allowsHitTesting(false)
                    }
                }
            }
            .frame(width: bounds.size.width, height: bounds.size.height, alignment: .top)
            .clipped()
            .animation(.easeOut(duration: 0.22), value: describing)
        }
    }

    private var shortControls: some View {
        ZStack {
            LinearGradient(stops: [
                .init(color: .clear, location: 0.64),
                .init(color: .black.opacity(shortLayout.hasByline ? 0.58 : 0), location: 1)
            ], startPoint: .top, endPoint: .bottom).allowsHitTesting(false)
            VStack(spacing: 0) {
                shortMenu
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 0) {
                    VStack(spacing: 12) {
                        if !playback.held {
                            segmentPrompt
                            WatchCaptionLine(playback: playback)
                        }
                        if shortLayout.hasByline { shortByline }
                    }
                    .frame(maxWidth: .infinity)
                    shortActions.padding(.trailing, UIDevice.current.userInterfaceIdiom == .pad ? 24 : 6)
                }
                .shadow(color: .black.opacity(0.60), radius: 2, y: 1)
                .padding(.bottom, shortLayout.timeline ? 6 : 18)
                if shortLayout.timeline { scrubber(compact: true) }
            }
        }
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
            .gesture(WatchHoldForSpeed(playback: playback, midpoint: height / 2, describe: describeShort))
            .gesture(WatchShortBack(close: close))
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(clearShort ? "Show controls" : (playback.playing ? "Pause" : "Play"))
            .accessibilityIdentifier("watch.playPause")
            .accessibilityValue(WatchTimeline.speedLabel(playback.rate))
            .accessibilityAction {
                if clearShort { clearShort = false } else { playback.playPause() }
            }
            .accessibilityAction(named: "Description", describeShort)
    }

    private var shortActions: some View {
        VStack(spacing: 9) {
            if shortLayout.like { WatchRatingButton(video: video, heart: true, count: details?.likes) }
            if shortLayout.comments {
                Button { showingComments = true } label: {
                    VStack(spacing: 3) {
                        WatchGlyph.shortComment
                        if let count = details?.commentCount {
                            Text(WatchFormat.compact(count)).font(.caption.weight(.medium))
                        }
                    }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }.accessibilityLabel("Comments").accessibilityIdentifier("watch.shortComments")
            }
            if shortLayout.save { WatchSaveButton(video: video) }
            if shortLayout.share, let url = video.url {
                ShareLink(item: url) {
                    VStack(spacing: 3) {
                        WatchGlyph.shortShare
                        Text("Share").font(.caption.weight(.medium))
                    }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }.accessibilityLabel("Share video").accessibilityIdentifier("watch.share")
            }
            if !embedded && playback.ready {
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
        .font(.system(size: 25, weight: .medium)).buttonStyle(.plain)
    }

    private var shortByline: some View {
        VStack(alignment: .leading, spacing: 8) {
            if shortLayout.channel || (shortLayout.subscribe && video.channelID != nil) {
                HStack(spacing: 9) {
                    if shortLayout.channel {
                        WatchChannelButton(video: video, size: 34)
                        Text(video.byline).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.82)
                    }
                    if shortLayout.subscribe { WatchSubscribeButton(video: video) }
                    Spacer(minLength: 0)
                }
            }
            if shortLayout.title {
                Button(action: describeShort) {
                    Text(video.title).font(.subheadline).lineLimit(2)
                        .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("watch.description")
            }
        }.padding(.horizontal, 15)
    }

    private var errorMessage: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(playback.error ?? "Playback unavailable", systemImage: "exclamationmark.triangle")
                .font(.subheadline)
            if let url = video.url { Link("Open on YouTube", destination: url) }
        }
    }

    private var streamWithPoster: some View {
        ZStack {
            if !playback.ready { WatchArtwork(video: video, fixture: false) }
            YouTubePlayer(playback: playback, id: video.id, start: embedStart ?? resumeAt, speed: speed, hold: holdSpeed,
                          captionsOn: playback.manualCaptions ??
                            (preferCaptions || (captionsAtZero && AVAudioSession.sharedInstance().outputVolume == 0)))
                .opacity(playback.ready || playback.error != nil ? 1 : 0)
                .allowsHitTesting(playback.ready || playback.error != nil)
                .gesture(WatchTwoFingerTap(enabled: twoFinger, action: playback.playPause))
        }
    }

    private func scrubber(compact: Bool) -> some View {
        let height: CGFloat = compact ? 24 : 38
        return GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            WatchSeekTrack(style: settings.seek, position: position, duration: length, compact: compact,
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
                    Picker(selection: Binding(get: { playback.rate }, set: playback.chooseSpeed)) {
                        ForEach(playback.rates, id: \.self) { rate in
                            Text(WatchTimeline.speedLabel(rate)).tag(rate)
                        }
                    } label: { Label("Playback speed", systemImage: "speedometer") }
                        .accessibilityIdentifier("watch.rate")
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
            if !embedded && !preview && pip && movie.canStart {
                Button {
                    panel = nil
                    movie.startPicture()
                } label: {
                    Label("Picture in Picture", systemImage: "pip.enter")
                }.accessibilityIdentifier("watch.startPicture")
            }
            if embedded {
                Button(action: switchToNative) {
                    Label("Back to Illucet player", systemImage: "arrow.uturn.backward")
                }.accessibilityIdentifier("watch.native")
            } else if !preview {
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
        playback.seek(mark.end)
    }

    private func skipIfNeeded() {
        guard settings.sponsors.enabled, playback.playing, playback.duration > 0, scrubbing == nil else { return }
        if let replaying {
            if replaying.contains(position) { return }
            self.replaying = nil
        }
        if let mark = WatchTimeline.automaticSkip(at: position, in: markers) { skip(mark) }
    }

    private func remember() {
        guard playback.hasPlayed, playback.position > 0, initialProfile == library.profile else { return }
        video.duration = length
        lastSaved = playback.position
        library.remember(video, seconds: lastSaved)
    }
}

/// Only a rightward drag that starts at the leading edge should leave Shorts.
/// Let the pager own vertical drags, including ones close to the edge.
private struct WatchShortBack: UIGestureRecognizerRepresentable {
    let close: () -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            touch.location(in: recognizer.view).x <= 24
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return velocity.x > abs(velocity.y)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        guard pan.state == .ended else { return }
        let delta = pan.translation(in: pan.view)
        if delta.x > max(52, abs(delta.y)) { close() }
    }
}
