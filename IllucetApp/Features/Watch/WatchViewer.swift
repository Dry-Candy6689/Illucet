import AVFoundation
import SwiftUI

extension WatchSelection {
    func shortRows(startingAt firstShort: String?, feedback: WatchFeedback?) -> [WatchVideo] {
        let rows: [WatchVideo]
        if let firstShort, let first = collection.firstIndex(where: { $0.id == firstShort }) {
            rows = collection[first...].filter(\.identifiedShort)
        } else {
            rows = initialShorts
        }
        guard let feedback, !feedback.isEmpty else { return rows }
        let available = rows.filter { $0.id == id || feedback.includes($0) }
        // Blocking a channel can remove a separating page. Leave the current
        // clip and back-scroll history in place and only repair upcoming pages.
        guard available.count < rows.count, let index = available.firstIndex(where: { $0.id == id }) else {
            return available
        }
        let shown = Array(available[...index])
        return shown + WatchFeed.arranged(Array(available.dropFirst(index + 1)), short: true, after: shown)
    }

    func shortWindow(limit: Int, feedback: WatchFeedback, behind: Int = 0) -> [WatchVideo] {
        guard limit > 0, video.identifiedShort else { return [] }
        let rows = shortRows(startingAt: collection.first?.id, feedback: feedback)
        guard let current = rows.firstIndex(where: { $0.id == id }) else { return [] }
        let forward = rows.dropFirst(current + 1).prefix(limit)
        guard behind > 0 else { return Array(forward) }
        return Array(forward.prefix(2)) + rows[..<current].suffix(behind).reversed() + forward.dropFirst(2)
    }

    /// A drag may reverse. Commit after release once the new cell clearly
    /// occupies most of the screen, before the deceleration tail finishes.
    static func landingShort(offset: CGFloat, height: CGFloat, total: Int) -> Int? {
        guard height > 0, height.isFinite, total > 0 else { return nil }
        let page = offset / height
        guard page.isFinite, page >= 0, page < CGFloat(total),
              abs(page - page.rounded()) < 0.44, page.rounded() < CGFloat(total) else { return nil }
        return Int(page.rounded())
    }


    func shortPageToLoad(in rows: [WatchVideo], lead: Int = 0) -> Int? {
        guard video.identifiedShort, rows.suffix(5 + lead).contains(where: { $0.id == id }) else { return nil }
        return nextShortPage
    }
}

/// One active player. Recommendation taps replace the selection in place, and
/// adjacent Shorts may display their muted, preroll frame as you swipe.
struct WatchViewer: View {
    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var navigation: WatchPresentation
    @State var selection: WatchSelection
    @ObservedObject var account: YouTubeAuthorization
    var shortListings: [WatchVideo] = []
    var loadClips: ((Int, [WatchVideo]) async throws -> [WatchVideo])?
    var shortLead = 0
    var onSelection: ((WatchSelection) -> Void)?
    let close: () -> Void
    var minimized: Binding<Bool> = .constant(false)
    @StateObject private var actions = WatchActions()
    @StateObject private var details = WatchVideoPage()
    @State private var firstShort: String?
    @State private var playingShort: String?
    @State private var scrolling = false
    @State private var coasting = false
    @State private var advancingTo: String?
    @State private var requestedShortPage: Int?
    @State private var clipPosters = WatchArtworkLoader.Window()
    @Environment(\.scenePhase) private var phase
    @State private var handSwipe: (profile: String, record: WatchRecord)?
    @State private var shortInfo = false
    @State private var expandedInfo = false
    @State private var infoAtTop = true
    @GestureState private var infoPull: CGFloat = 0
    @Namespace private var descriptionSpace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("watch.remember") private var remember = true
    @AppStorage("watch.resume") private var resume = true
    @AppStorage("watch.showShorts") private var showShorts = true
    @AppStorage("watch.autoplayQueue") private var autoplayQueue = true
    @AppStorage("watch.autoplaySuggestions") private var autoplaySuggestions = false
    @State private var played = Set<String>()
    @State private var previousVideos = [WatchSelection]()
    @State private var forwardVideos = [WatchSelection]()
    private var followsList: Bool { selection.followsList(library.queue) }

    private var shorts: [WatchVideo] {
        selection.shortRows(startingAt: firstShort, feedback: loadClips != nil ? library.feedback : nil)
    }

    var body: some View {
        Group {
            if selection.video.identifiedShort {
                verticalPages
            } else {
                player(selection.video).id(selection.id)
            }
        }
        .background { if selection.video.identifiedShort { Color.black.ignoresSafeArea() } }
        .modifier(WatchActionPresenter(actions: actions, details: details, play: change))
        .environmentObject(details)
        .onDisappear { if loadClips == nil { navigation.playback.forgetMovieReturn() } }
        // When swiping faster than the player can resolve, start discovery
        // from the committed landing instead of waiting for a first frame.
        .onChange(of: shortLead > 0 ? selection.id : nil, initial: true) { _, id in
            if let id, loadClips != nil { shortResolved(id) }
        }
        // Keep a page request alive across swipes in this viewer. Leaving the
        // viewer still cancels it, including when the active profile changes.
        .task(id: requestedShortPage) {
            guard let page = requestedShortPage else { return }
            defer { if requestedShortPage == page { requestedShortPage = nil } }
            if !upcomingShorts.isEmpty {
                // Give the immediate next stream the extractor before discovery.
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            }
            await extendShorts(page)
        }
        .task(id: (details.value?.video.id ?? "") + (account.channel?.id ?? "")) {
            guard details.value?.video.id == selection.id,
                  let video = details.value?.enriched(selection.video) else { return }
            await actions.loadStatus(for: video, model: model)
        }
    }

    private var verticalPages: some View {
        GeometryReader { geometry in
            let rows = shorts
            let posters = shortLead > 0 ? selection.shortWindow(limit: shortLead, feedback: library.feedback, behind: 3) : []
            let portraitInfo = shortInfo && !WatchDescriptionPanel.besideVideo(in: geometry.size)
            let height = max(1, geometry.size.height)
            let resting: CGFloat = expandedInfo ? 0.94 : 0.64
            let fraction = portraitInfo ? min(0.94, max(0, resting - infoPull / height)) : 0
            ZStack(alignment: .bottom) {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { clip in
                            WatchShortCell(video: listing(clip), active: clip.id == selection.id,
                                           buffer: navigation.playback, describing: shortInfo && clip.id == selection.id,
                                           fixture: WatchBrowser.useFixture(for: clip, model: model)) {
                                player(clip, neighbors: .init(rows, current: clip.id))
                            }
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .id(clip.id)
                        }
                    }.scrollTargetLayout()
                }
                .contentMargins(.vertical, 0, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne, anchor: .top))
                .scrollIndicators(.hidden)
                .scrollPosition(id: $playingShort, anchor: .top)
                .task(id: posters) {
                    await WatchArtwork.loader.prefetch(posters, in: clipPosters)
                }
                .onDisappear { clipPosters.cancel() }
                .clipped()
                .onScrollGeometryChange(for: Int?.self) { metrics in
                    Self.landingIndex(metrics, total: rows.count)
                } action: { _, index in
                    if coasting, advancingTo == nil, let index, rows.indices.contains(index) {
                        updatePage(landing: rows[index].id)
                    }
                }
                .onScrollPhaseChange { _, scrollPhase, context in
                    scrolling = scrollPhase != .idle
                    coasting = scrollPhase == .decelerating
                    #if DEBUG
                    if WatchBrowser.liveSwipes && (coasting || scrollPhase == .idle && handSwipe != nil) {
                        WatchSwipeTrial.release = .now
                    }
                    #endif
                    if coasting, advancingTo == nil, let index = Self.landingIndex(context.geometry, total: rows.count) {
                        updatePage(landing: rows[index].id)
                    }
                    if scrollPhase == .tracking || scrollPhase == .interacting { advancingTo = nil }
                    // Snapshot the point where a real drag began, before the
                    // outgoing page and its player can be retired by lazy layout.
                    if scrollPhase == .interacting, phase == .active,
                       let playing = details.playback(for: selection.id), playing.hasPlayed, !playing.ended {
                        var clip = details.value?.enriched(selection.video) ?? selection.video
                        if playing.duration > 0 { clip.duration = playing.duration }
                        handSwipe = (library.profile, .init(video: clip, seconds: playing.position, watchedAt: .now))
                    }
                    if !scrolling && advancingTo == nil { updatePage() }
                    if !scrolling { handSwipe = nil }
                }
                .onChange(of: phase) { _, state in if state != .active { handSwipe = nil } }
                .onAppear { firstShort = firstShort ?? selection.id; playingShort = selection.id }
                .onChange(of: playingShort) { _, value in
                    if value != nil, !scrolling, advancingTo == nil { updatePage() }
                }
                .onDisappear {
                    handSwipe = nil
                    navigation.playback.leaveShorts(selection.id)
                }
                .accessibilityIdentifier("watch.shortPages")
                // Keep the discussion outside the paging scroll view. A drag on the
                // composer, a header or the end of a thread must stay in this Short.
                .allowsHitTesting(!selection.comments && !portraitInfo)
                .accessibilityHidden(selection.comments || portraitInfo)
                .overlay {
                    if selection.comments {
                        shortDiscussion(height: geometry.size.height)
                            .transition(.move(edge: .bottom))
                    }
                }
                .animation(.easeOut(duration: 0.2), value: selection.comments)
                .environment(\.shortPictureFraction, 1 - fraction)
                if portraitInfo {
                    // Explicitly stack the tap area and the panel. An implicit
                    // overlay stack can center the panel over the video's hit area.
                    VStack(spacing: 0) {
                        Button { shortInfo = false } label: {
                            Rectangle().fill(.black.opacity(0.06)).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .frame(height: height * (1 - fraction)).contentShape(Rectangle())
                        .accessibilityLabel("Back to Short")
                        .accessibilityIdentifier("watch.dismissDescription")
                        descriptionPanel(height: height * fraction, top: height * (1 - resting))
                    }
                    .frame(width: geometry.size.width, height: height)
                    .coordinateSpace(name: descriptionSpace)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                }
            }
            .clipped()
            .animation(reduceMotion ? nil : .smooth(duration: 0.23), value: portraitInfo)
            .animation(reduceMotion ? nil : .smooth(duration: 0.23), value: expandedInfo)
            .onChange(of: shortInfo) { _, showing in
                if !showing { expandedInfo = false; infoAtTop = true }
            }
        }
    }

    private func descriptionPanel(height: CGFloat, top: CGFloat) -> some View {
        let item = details.value?.enriched(selection.video) ?? selection.video
        return WatchDescriptionPanel(page: details, video: item, close: { shortInfo = false },
                                     atTopChanged: { infoAtTop = $0 })
            .frame(maxWidth: .infinity)
            .frame(height: height, alignment: .top)
            .background(Color(white: 0.062))
            .overlay(alignment: .top) {
                Capsule().fill(.secondary.opacity(0.6)).frame(width: 42, height: 5).padding(.top, 10)
                    .allowsHitTesting(false)
            }
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 20, topTrailingRadius: 20))
            .contentShape(Rectangle())
            // Measure against the fixed viewer. The panel moves with the
            // finger, so its own coordinates lose part of a slow pull.
            .simultaneousGesture(DragGesture(minimumDistance: 10, coordinateSpace: .named(descriptionSpace))
                .updating($infoPull) { drag, pull, _ in
                    let y = drag.translation.height
                    guard abs(y) > abs(drag.translation.width),
                          drag.startLocation.y < top + 92 || (infoAtTop && y > 0) else { return }
                    pull = y
                }
                .onEnded { drag in
                    let y = drag.translation.height
                    guard abs(y) > abs(drag.translation.width),
                          drag.startLocation.y < top + 92 || (infoAtTop && y > 0) else { return }
                    let motion = y + (drag.predictedEndTranslation.height - y) * 0.3
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) {
                        if motion > 62 {
                            if expandedInfo && motion < 245 { expandedInfo = false }
                            else { shortInfo = false }
                        } else if motion < -44 { expandedInfo = true }
                    }
                })
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { shortInfo = false }
    }

    private func shortDiscussion(height: CGFloat) -> some View {
        let video = details.value?.enriched(selection.video) ?? selection.video
        return VStack(spacing: 0) {
            Color.black.opacity(0.2).contentShape(Rectangle()).onTapGesture { selection.comments = false }
            WatchDiscussionView(page: details, video: video) { selection.comments = false }
                .environment(\.colorScheme, .dark)
                .frame(height: height * 0.63)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 18, topTrailingRadius: 18))
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { selection.comments = false }
    }

    private static func landingIndex(_ geometry: ScrollGeometry, total: Int) -> Int? {
        WatchSelection.landingShort(offset: geometry.contentOffset.y + geometry.contentInsets.top,
                                    height: geometry.containerSize.height, total: total)
    }

    private func updatePage(landing: String? = nil) {
        let rows = shorts
        guard let id = landing ?? playingShort, id != selection.id, let index = rows.firstIndex(where: { $0.id == id }) else { return }
        #if DEBUG
        if WatchBrowser.liveSwipes {
            let buffer = navigation.playback
            WatchSwipeTrial.landing(buffer.preparedListing(listing(rows[index])), player: buffer.still(for: id))
        }
        #endif
        let adjacent = index > 0 && rows[index - 1].id == selection.id
        if adjacent, loadClips != nil, !selection.isPlaylist, !selection.isQueue, phase == .active,
           model.selectedTab == .watch, let swiped = handSwipe, swiped.record.id == selection.id {
            library.movedPastShort(swiped.record, profile: swiped.profile)
        }
        handSwipe = nil
        navigation.silenceShort()
        let reversing = index + 1 < rows.count && rows[index + 1].id == selection.id
        let behind = shortLead > 0 ? Set(rows[..<index].suffix(3).map(\.id)) : []
        navigation.playback.movingToShort(id, fromPrevious: adjacent ? selection.id : nil,
                                          fromNext: reversing ? selection.id : nil, keepingBehind: behind)
        if phase == .active, model.selectedTab == .watch, loadClips != nil, !model.watchBreaks.blocksAutoplay,
           !navigation.channelInFront, actions.sheet == nil, !shortInfo, !selection.comments {
            let resumePrevious = remember && resume
            let offset = resumePrevious ? library.playbackRecord(id)?.resumeAt ?? 0 : 0
            navigation.playback.startLanding(id, at: offset, resumePrevious: resumePrevious, speed: library.speed(short: true))
        }
        selection = WatchSelection(video: rows[index], collection: rows, isQueue: selection.isQueue, isPlaylist: selection.isPlaylist,
                                   nextShortPage: selection.nextShortPage)
        onSelection?(selection)
    }

    private func shortResolved(_ id: String) {
        guard selection.id == id, requestedShortPage == nil else { return }
        requestedShortPage = selection.shortPageToLoad(in: shorts, lead: shortLead)
    }

    private func extendShorts(_ page: Int) async {
        guard let loadClips, selection.shortPageToLoad(in: shorts, lead: shortLead) == page else { return }
        let profile = library.profile
        // A page may overlap the Home shelf. Bound retries when a topic
        // has no more unique clips, without disturbing the active player.
        for index in page..<(page + 3) {
            guard !Task.isCancelled, let rows = try? await loadClips(index, shorts),
                  !Task.isCancelled, profile == library.profile, selection.nextShortPage == index else { return }
            selection.nextShortPage += 1
            let existing = shorts
            let fresh = WatchFeed.distinct(rows.filter(library.feedback.includes), excluding: existing)
            let added = WatchFeed.arranged(fresh, short: true, after: existing)
            if !added.isEmpty {
                selection.collection = existing + added
                onSelection?(selection)
                if shortLead > 0, selection.shortWindow(limit: shortLead, feedback: library.feedback).count < shortLead {
                    continue
                }
                return
            }
        }
    }

    private var upcomingShorts: [WatchVideo] {
        guard selection.video.identifiedShort,
              let index = shorts.firstIndex(where: { $0.id == selection.id }) else { return [] }
        return Array(shorts.dropFirst(index + 1).prefix(3))
    }

    private func listing(_ video: WatchVideo) -> WatchVideo {
        var initial = video
        if video.identifiedShort, let listing = shortListings.first(where: { $0.id == video.id }) {
            initial = initial.fillingOwner(from: listing)
            initial.rankingLikes = initial.rankingLikes ?? listing.rankingLikes
            initial.listingComments = initial.listingComments ?? listing.listingComments
        }
        return initial
    }

    private func player(_ video: WatchVideo, neighbors: WatchShortRemote.Neighbors? = nil) -> some View {
        let resumePoint = selection.start ?? (remember && resume ? library.playbackRecord(video.id)?.resumeAt ?? 0 : 0)
        let goBack: (() -> Void)? = previousVideos.isEmpty ? nil : { previous() }
        let initial = navigation.playback.preparedListing(listing(video))
        return WatchPlayerView(video: initial, resumeAt: resumePoint, offerRestart: selection.offerRestart,
                        suggestions: video.identifiedShort ? [] : suggestions, inShortsFeed: loadClips != nil, followsList: followsList,
                        autoplay: autoplayControl,
                        choose: change, finished: finished, shortNeighbors: neighbors,
                        stepShort: { target in slideShort(from: video.id, to: target) },
                        upcomingShorts: upcomingShorts, shortResolved: shortResolved, previous: goBack, nextVideo: nextVideo, advance: advance,
                        close: close, showingComments: $selection.comments, minimized: minimized, shortInfo: $shortInfo)
            .onChange(of: initial) { _, listing in details.supplyShortCounts(listing) }
    }

    // The player switch follows the session, including the point where
    // the last queued video becomes a regular video. Independently chosen
    // defaults still apply until the viewer explicitly moves the switch.
    private var autoplayControl: Binding<Bool> {
        Binding(get: { followsList ? autoplayQueue : autoplaySuggestions }, set: { value in
            autoplayQueue = value
            autoplaySuggestions = value
        })
    }

    private var suggestions: [WatchVideo] {
        let items = selection.collection.filter { $0.id != selection.id && library.feedback.includes($0) }
        return WatchVideo.unique(library.queue + items, showShorts: showShorts)
            .filter { $0.id != selection.id }
    }

    private func change(_ item: WatchSelection) {
        forwardVideos.removeAll()
        advance(item)
    }

    private func previous() {
        guard let prior = previousVideos.popLast() else { return }
        forwardVideos.append(selection)
        selection = prior
    }

    private func nextVideo(_ recommendations: [WatchVideo]) -> WatchSelection? {
        if let forward = forwardVideos.last, library.queue.allSatisfy({ $0.id == selection.id }) {
            return forward
        }
        return selection.nextForAutoplay(queue: library.queue, suggestions: recommendations, played: played)
    }

    private func advance(_ item: WatchSelection) {
        if item.id != selection.id, !selection.video.identifiedShort {
            if remember && resume && !item.video.identifiedShort {
                let player = details.playback(for: selection.id)
                navigation.playback.expectMovieReturn(player?.native)
                details.keepForReturn(to: selection.id)
            }
            var prior = selection
            prior.start = nil
            prior.offerRestart = false
            prior.comments = false
            previousVideos.append(prior)
            if previousVideos.count > 100 { previousVideos.removeFirst() }
            played.insert(selection.id)
        }
        if item.id == forwardVideos.last?.id { forwardVideos.removeLast() }
        else { forwardVideos.removeAll() }
        if item.video.identifiedShort { minimized.wrappedValue = false }
        if let onSelection { onSelection(item); return }
        selection = item
        firstShort = item.video.identifiedShort ? item.id : nil
        playingShort = item.video.identifiedShort ? item.id : nil
    }

    private func slideShort(from source: String, to target: String) {
        guard selection.id == source, selection.video.identifiedShort, phase == .active,
              model.selectedTab == .watch, !navigation.channelInFront, actions.sheet == nil,
              !selection.comments, !shortInfo, !model.watchBreaks.blocksAutoplay,
              !scrolling, advancingTo == nil else { return }
        let choices = WatchShortRemote.Neighbors(shorts, current: source)
        guard target == choices.next || target == choices.previous else { return }
        // Use the same landing and audio handoff as a swipe. Automatic and
        // remote moves are not evidence of a quick swipe past this creator.
        handSwipe = nil
        advancingTo = target
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.32), completionCriteria: .removed) {
            playingShort = target
        } completion: {
            guard advancingTo == target else { return }
            advancingTo = nil
            if !scrolling { updatePage() }
        }
    }

    private func finished(_ recommendations: [WatchVideo]) {
        guard actions.sheet == nil, model.selectedTab == .watch, !model.watchBreaks.blocksAutoplay else { return }
        if loadClips != nil {
            guard library.playback.shortEnd == .next, !scrolling,
                  let index = shorts.firstIndex(where: { $0.id == selection.id }),
                  shorts.indices.contains(index + 1) else { return }
            slideShort(from: selection.id, to: shorts[index + 1].id)
            return
        }
        guard followsList ? autoplayQueue : autoplaySuggestions else { return }
        if let next = nextVideo(recommendations) { advance(next) }
    }
}

/// A Short keeps one display layer while advancing from a muted preroll to
/// the active page. The surrounding controls arrive with the swipe. Never
/// mount a second live playback task, account action or interactive rail.
private struct WatchShortCell<Content: View>: View {
    let video: WatchVideo
    let active: Bool
    @ObservedObject var buffer: WatchPlaybackBuffer
    let describing: Bool
    let fixture: Bool
    @ViewBuilder let content: () -> Content
    @Environment(\.shortPictureFraction) private var fraction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var output: AVPlayer?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let beside = WatchDescriptionPanel.besideVideo(in: size)
            let right = describing && beside ? min(390, max(280, size.width * 0.34)) : 0
            let height = size.height * (describing && !beside ? fraction : 1)
            ZStack {
                ZStack(alignment: .topLeading) {
                    if describing && !beside {
                        WatchArtwork(video: video, fixture: fixture).blur(radius: 30)
                            .overlay(.black.opacity(0.63))
                    }
                    ZStack {
                        WatchArtwork(video: video, fixture: fixture)
                        WatchShortPicture(player: (active ? output : nil) ?? buffer.still(for: video.id),
                                          takingOver: active, backdrop: describing && !beside)
                    }
                    .frame(width: max(1, size.width - right), height: height)
                    .clipped()
                }
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: right)
                .accessibilityHidden(true).allowsHitTesting(false)
                if active {
                    content().environment(\.shortOutput, $output)
                } else {
                    let row = buffer.preparedListing(video)
                    WatchShortOverlay(menu: { WatchShortMenuButton(open: nil) }, actions: {
                        WatchShortRail(video: row, likes: row.rankingLikes, comments: row.listingComments,
                                       position: 0, discuss: nil) { EmptyView() }
                    }, byline: {
                        WatchShortByline(video: row, describe: nil)
                    }, captions: { EmptyView() }, timeline: {
                        Rectangle().fill(.white.opacity(0.35)).frame(height: 3).frame(height: 24)
                    })
                    .environment(\.colorScheme, .dark)
                    .accessibilityElement(children: .ignore)
                    .accessibilityHidden(true).allowsHitTesting(false)
                }
            }
            .frame(width: size.width, height: size.height)
            .background(.black)
            .clipped()
        }
        .onChange(of: active) { _, current in if !current { output = nil } }
        .onDisappear { output = nil }
    }
}

private struct WatchShortPicture: UIViewRepresentable {
    let player: AVPlayer?
    let takingOver: Bool
    let backdrop: Bool

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var picture: AVPlayerLayer { layer as! AVPlayerLayer }
        private var observation: NSKeyValueObservation?
        var backdrop = false
        #if DEBUG && targetEnvironment(simulator)
        private var trackPicture = false
        #endif

        func display(_ player: AVPlayer?, takingOver: Bool, backdrop: Bool) {
            self.backdrop = backdrop
            #if DEBUG && targetEnvironment(simulator)
            trackPicture = takingOver && WatchBrowser.liveShelf
            #endif
            // takeNext removes the slot before AVPlayer is bound to the
            // controls. Keep that exact layer alive through this interval.
            if player == nil, takingOver, picture.player?.currentItem != nil { return }
            if picture.player !== player {
                observation = nil
                picture.player = player
                if player != nil {
                    observation = picture.observe(\.isReadyForDisplay, options: [.new]) { [weak self] _, _ in
                        Task { @MainActor in self?.updateBackdrop() }
                    }
                }
            }
            updateBackdrop()
        }

        private func updateBackdrop() {
            backgroundColor = picture.isReadyForDisplay && !backdrop ? .black : .clear
            #if DEBUG && targetEnvironment(simulator)
            if trackPicture, picture.isReadyForDisplay { WatchSwipeTrial.shelfMark("picture") }
            #endif
        }
    }

    func makeUIView(context: Context) -> Surface {
        let surface = Surface()
        #if DEBUG
        if WatchBrowser.liveSwipes { WatchSwipeTrial.layers.add(surface.picture) }
        #endif
        surface.picture.videoGravity = .resizeAspect
        surface.backgroundColor = .clear
        return surface
    }

    func updateUIView(_ view: Surface, context: Context) {
        view.display(player, takingOver: takingOver, backdrop: backdrop)
    }

    static func dismantleUIView(_ view: Surface, coordinator: ()) {
        view.display(nil, takingOver: false, backdrop: false)
    }
}

#if DEBUG
/// The guest-only simulator test observes the actual picture layer and a
/// player's first .playing sample, without retaining media or URLs.
@MainActor
enum WatchSwipeTrial {
    static let layers = NSHashTable<AVPlayerLayer>.weakObjects()
    static var release: ContinuousClock.Instant?
    static var turn = 0
    static var snapshot = "opening"
    static var previousMediaSession = "None"
    static var interruptedAt: Double?

    // Simulator only. Use app events rather than the time XCUITest takes
    // to find a button, wait for an animation and capture a screenshot.
    static var shelf = [String: ContinuousClock.Instant]()
    static var trialID: String?
    static var events: [String] = []
    private static var beforeTap = [String: [(String, ContinuousClock.Instant)]]()
    static func shelfOpened(_ id: String) {
        shelf = ["tap": .now]
        trialID = id
        events = []
        for (stage, instant) in beforeTap.removeValue(forKey: id) ?? [] { note(id, stage, at: instant) }
    }
    static func note(_ id: String, _ stage: String, at instant: ContinuousClock.Instant = .now) {
        guard let time = shelf["tap"], trialID == id else {
            if WatchBrowser.liveShelf || WatchBrowser.liveSwipes, beforeTap[id, default: []].count < 8 {
                beforeTap[id, default: []].append((stage, instant))
            }
            return
        }
        guard events.count < 24 else { return }
        let d = time.duration(to: instant).components
        events.append(stage + " " + String(d.seconds * 1000 + d.attoseconds / 1_000_000_000_000_000))
    }
    static func shelfMark(_ name: String) {
        if shelf[name] == nil { shelf[name] = .now }
    }
    static var shelfSample: String {
        func time(_ key: String, since: String = "tap") -> String {
            guard let anchor = shelf[since], let value = shelf[key] else { return "pending" }
            let d = anchor.duration(to: value).components
            return "\(d.seconds * 1000 + d.attoseconds / 1_000_000_000_000_000)ms"
        }
        let loop = shelf["queued"] == nil ? "" : ", queued \(time("queued")), primed \(time("primed")), loop \(time("loop"))"
            + ", running \(time("running", since: "loop")), advanced \(time("advanced", since: "loop"))"
        return "counts \(time("counts")), playing \(time("playing")), picture \(time("picture")), thread \(time("row", since: "comments")), " + events.joined(separator: " ") + loop
    }
    static func mark(_ step: String) {
        if turn != 0 { snapshot += ", " + step + " " + elapsed }
    }
    static func landing(_ row: WatchVideo, player: AVPlayer?) {
        turn += 1
        let picture = player != nil && layers.allObjects.contains { $0.player === player && $0.isReadyForDisplay }
        let counts = row.rankingLikes != nil && row.listingComments != nil
        snapshot = "picture \(picture), counts \(counts), commit \(elapsed)"
    }
    static var elapsed: String {
        guard let release else { return "n/a" }
        let duration = release.duration(to: .now).components
        return "\(duration.seconds * 1000 + duration.attoseconds / 1_000_000_000_000_000) ms"
    }
}
#endif
