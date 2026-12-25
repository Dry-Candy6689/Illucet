import SwiftUI

/// One active player. Recommendation taps replace the selection in place, and
/// adjacent Short pages are posters until paging settles.
struct WatchViewer: View {
    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var navigation: WatchPresentation
    @State var selection: WatchSelection
    @ObservedObject var account: YouTubeAuthorization
    var loadClips: ((Int) async throws -> [WatchVideo])?
    var onSelection: ((WatchSelection) -> Void)?
    let close: () -> Void
    var minimized: Binding<Bool> = .constant(false)
    @StateObject private var actions = WatchActions()
    @StateObject private var details = WatchVideoPage()
    @State private var firstShort: String?
    @State private var playingShort: String?
    @State private var scrolling = false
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
        guard let firstShort, let first = selection.collection.firstIndex(where: { $0.id == firstShort }) else {
            return selection.initialShorts
        }
        return selection.collection[first...].filter(\.identifiedShort)
    }

    var body: some View {
        Group {
            if selection.video.identifiedShort {
                verticalPages
            } else {
                player(selection.video).id(selection.id)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .modifier(WatchActionPresenter(actions: actions, details: details, play: change))
        .environmentObject(details)
        .onChange(of: account.channel) { _, _ in actions.clearAccount() }
        .task(id: details.value?.video.id) {
            if details.value?.video.id == selection.id { await extendShorts() }
        }
        .task(id: (details.value?.video.id ?? "") + (account.channel?.id ?? "")) {
            guard details.value?.video.id == selection.id,
                  let video = details.value?.enriched(selection.video) else { return }
            await actions.loadStatus(for: video, account: account)
        }
    }

    private var verticalPages: some View {
        GeometryReader { geometry in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(shorts) { clip in
                        Group {
                            if clip.id == selection.id {
                                player(clip)
                            } else {
                                WatchArtwork(video: clip, fixture: model.fixtureMode && !WatchBrowser.liveFeed)
                                    .overlay(alignment: .bottomLeading) {
                                        Text(clip.title).font(.headline).foregroundStyle(.white)
                                            .lineLimit(2).padding(20).shadow(radius: 3)
                                    }.accessibilityHidden(true).allowsHitTesting(false)
                            }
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
            .clipped()
            .onScrollPhaseChange { _, phase in
                scrolling = phase != .idle
                if !scrolling { updatePage() }
            }
            .onAppear { firstShort = firstShort ?? selection.id; playingShort = selection.id }
            .onChange(of: playingShort) { _, value in
                if value != nil, !scrolling { updatePage() }
            }
            .onDisappear { navigation.playback.endShorts() }
            .accessibilityIdentifier("watch.shortPages")
            // Keep the discussion outside the paging scroll view. A drag on the
            // composer, a header or the end of a thread must stay in this Short.
            .allowsHitTesting(!selection.comments)
            .accessibilityHidden(selection.comments)
            .overlay {
                if selection.comments {
                    shortDiscussion(height: geometry.size.height)
                        .transition(.move(edge: .bottom))
                }
            }
            .animation(.easeOut(duration: 0.2), value: selection.comments)
        }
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

    private func updatePage() {
        let rows = shorts
        guard let id = playingShort, id != selection.id, let index = rows.firstIndex(where: { $0.id == id }) else { return }
        let adjacent = index > 0 && rows[index - 1].id == selection.id
        navigation.playback.movingToShort(id, fromPrevious: adjacent ? selection.id : nil)
        selection = WatchSelection(video: rows[index], collection: rows, isQueue: selection.isQueue, isPlaylist: selection.isPlaylist,
                                   nextShortPage: selection.nextShortPage)
        onSelection?(selection)
    }

    private func extendShorts() async {
        guard let loadClips, selection.video.identifiedShort, let current = shorts.firstIndex(where: { $0.id == selection.id }),
              shorts.count - current <= 5 else { return }
        let id = selection.id
        // A page may overlap the Home shelf. Bound retries when a topic
        // has no more unique clips, without disturbing the active player.
        for _ in 0..<3 {
            guard !Task.isCancelled, let rows = try? await loadClips(selection.nextShortPage),
                  !Task.isCancelled, selection.id == id else { return }
            selection.nextShortPage += 1
            let extended = WatchVideo.unique(shorts + rows, showShorts: true)
            if extended.count > shorts.count {
                selection.collection = extended
                onSelection?(selection)
                return
            }
        }
    }

    private var upcomingShorts: [WatchVideo] {
        guard selection.video.identifiedShort, !scrolling,
              let index = shorts.firstIndex(where: { $0.id == selection.id }) else { return [] }
        return Array(shorts.dropFirst(index + 1).prefix(3))
    }

    private func player(_ video: WatchVideo) -> some View {
        let resumePoint = selection.start ?? (remember && resume ? library.record(video.id)?.resumeAt ?? 0 : 0)
        let goBack: (() -> Void)? = previousVideos.isEmpty ? nil : { previous() }
        return WatchPlayerView(video: video, resumeAt: resumePoint, offerRestart: selection.offerRestart,
                        suggestions: suggestions, inShortsFeed: loadClips != nil, followsList: followsList,
                        autoplay: followsList ? $autoplayQueue : $autoplaySuggestions,
                        choose: change, finished: finished,
                        upcomingShorts: upcomingShorts, previous: goBack, nextVideo: nextVideo, advance: advance,
                        close: close, showingComments: $selection.comments, minimized: minimized)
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

    private func finished(_ recommendations: [WatchVideo]) {
        guard actions.sheet == nil, model.selectedTab == .watch, !model.watchBreaks.blocksAutoplay else { return }
        if loadClips != nil {
            guard library.playback.shortEnd == .next, !scrolling,
                  let index = shorts.firstIndex(where: { $0.id == selection.id }),
                  shorts.indices.contains(index + 1) else { return }
            playingShort = shorts[index + 1].id
            updatePage()
            return
        }
        guard followsList ? autoplayQueue : autoplaySuggestions else { return }
        if let next = nextVideo(recommendations) { advance(next) }
    }
}
