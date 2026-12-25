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
    @StateObject private var actions = WatchActions()
    @StateObject private var details = WatchVideoPage()
    @AppStorage("watch.showShorts") private var showShorts = true
    @AppStorage("watch.hideFinished") private var hideFinished = true
    @AppStorage("watch.remember") private var remember = true
    @AppStorage("watch.personalized") private var personalized = true
    @AppStorage("watch.inline") private var inline = WatchPreviewMode.wifi
    @AppStorage("watch.resume") private var resumeQueued = true
    @AppStorage("watch.prepareQueue") private var prepareQueue = true
    @AppStorage("watch.prepareQueueCellular") private var cellularQueue = false
    @AppStorage("watch.prepareUpcoming") private var prepareUpcoming = true
    @State private var prediction = [WatchVideo]()
    @AppStorage("watch.shortsAhead") private var shortsAhead = 3
    @State private var thermal = ProcessInfo.processInfo.thermalState
    @AppStorage("watch.prepareVideos") private var prepareVideos = true
    @AppStorage("watch.topic") private var topic = ""
    @AppStorage("watch.section") private var section = WatchSection.discover
    @AppStorage("watch.includeSubscriptions") private var includeSubscriptions = true
    @State private var query = ""
    @State private var search = ""
    @State private var searching = false
    @State private var filters = WatchSearchFilters()
    @State private var draftFilters = WatchSearchFilters()
    @State private var filterSheet = false
    private var editingSearch: Bool { searching && (focused || search.isEmpty || query != search) }
    @State private var selected: WatchSelection?
    @State private var minimized = false
    @EnvironmentObject private var breaks: WatchBreakSession
    @StateObject private var navigation = WatchPresentation()
    @AppStorage("watch.pip") private var pictureInPicture = true
    private var coversFeed: Bool { (selected != nil && !minimized) || navigation.channelInFront }
    @State private var tab: WatchTab = .home
    @State private var profile: WatchChannelProfile?
    @State private var shortSelection: WatchSelection?
    @State private var shortOrigin: WatchTab = .home
    @State private var shortsFailed = false
    @State private var shortsAttempt = 0
    @State private var settings = false
    @State private var connect = false
    @State private var confirmClear = false
    @State private var scrolling = false
    @AppStorage("watch.showOffline") private var showOffline = true
    @State private var offline = false
    @State private var homeSize: CGSize = .zero
    private var columns: Int {
        guard UIDevice.current.userInterfaceIdiom == .pad, homeSize.width >= 660 else { return 1 }
        return homeSize.width >= 990 && homeSize.width > homeSize.height ? 3 : 2
    }
    @State private var previews = WatchPreviewCandidates()
    @State private var visibleCards = WatchPreviewCandidates()
    @State private var preview: String?
    @State private var path = NetworkPathSnapshot.unavailable
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @FocusState private var focused: Bool

    private var request: WatchBrowseRequest {
        WatchBrowseRequest(section: section, search: search, topic: WatchTopic(rawValue: topic), shorts: showShorts,
                           personalized: remember && personalized, hideFinished: remember && hideFinished,
                           owner: account.channel?.id, available: library.topics, includeSubscriptions: includeSubscriptions,
                           filters: search.isEmpty ? .init() : filters)
    }
    private var display: [WatchVideo] {
        if section == .recent { return library.history.map(\.video) }
        if section == .saved { return library.saved }
        let results = WatchVideo.unique(browser.results(for: request), showShorts: showShorts)
        return results.filter {
            (!request.recommendationFeed || library.feedback.includes($0)) &&
            (!request.hideFinished || !request.recommendationFeed || !library.finishedIDs.contains($0.id))
        }
    }

    private var feedIdle: Bool {
        !offline && tab == .home && (section == .discover || section == .subscriptions) && model.selectedTab == .watch &&
            scenePhase == .active && !settings && !connect && !searching && selected == nil && !navigation.channelInFront &&
            actions.sheet == nil && actions.failure == nil && !lowPower && !scrolling && !browser.refreshing &&
            breaks.status != .reminder
    }

    private var previewTarget: String? {
        guard feedIdle, search.isEmpty, inline.allows(path) else { return nil }
        return previews.target(in: display, skipping: previewMedia(for:))
    }

    private var queueHead: WatchVideo? {
        guard WatchQueueNetwork.allows(path, wifi: prepareQueue, cellular: cellularQueue),
              !offline, !model.fixtureMode, model.selectedTab == .watch, scenePhase == .active,
              !lowPower, !breaks.blocksAutoplay else { return nil }
        return library.queue.first
    }

    private var bufferTargets: [WatchVideo] {
        guard thermal != .serious && thermal != .critical else { return [] }
        if tab != .shorts, !library.queue.isEmpty { return queueHead.map { [$0] } ?? [] }
        guard prepareUpcoming, path.isUnmeteredLocalNetwork, !lowPower, !model.fixtureMode, !offline,
              !settings, !connect, !navigation.channelInFront, !breaks.blocksAutoplay,
              scenePhase == .active, model.selectedTab == .watch else { return [] }
        let limit = tab == .shorts && thermal == .nominal ? max(1, min(3, shortsAhead)) : 1
        return Array(prediction.prefix(limit))
    }

    private func prepareUpcomingItems() async {
        let buffer = navigation.playback
        let targets = bufferTargets
        let epoch = buffer.epoch
        // Keep the next player available during a swipe until the new page claims it.
        let delay = targets.isEmpty ? 650 : (tab == .shorts ? 150 : 400)
        do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
        guard !Task.isCancelled, buffer.epoch == epoch else { return }
        buffer.keepPrepared(Set(targets.map(\.id)))
        var limit = 1
        for (index, video) in targets.enumerated() {
            guard index < limit, !Task.isCancelled, buffer.epoch == epoch,
                  video.id != selected?.id, video.id != shortSelection?.id else { break }
            let position = remember && resumeQueued ? library.record(video.id)?.resumeAt ?? 0 : 0
            let speed = library.speed(short: video.identifiedShort)
            let began = ContinuousClock.now
            await buffer.prepareNext(video, resumeAt: position, speed: speed, distance: index + 1) {
                try await model.runtime.watchPlayback(for: video.id)
            }
            guard !Task.isCancelled, buffer.epoch == epoch else { return }
            if index == 0, targets.count > 1 {
                limit = await buffer.shortDepth(after: video.id, speed: speed, since: began)
                guard !Task.isCancelled, buffer.epoch == epoch else { return }
                buffer.keepPrepared(Set(targets.prefix(limit).map(\.id)))
            }
        }
        guard !targets.isEmpty else { return }
        do { try await Task.sleep(for: .seconds(900)) } catch { return }
        buffer.keepPrepared([])
    }

    private var prepareTargets: [String] {
        guard prepareVideos, feedIdle, !browser.isOpening(request), path.isUnmeteredLocalNetwork else { return [] }
        let queued = Set(library.queue.map(\.id))
        return visibleCards.preparationOrder(in: display, first: previewTarget, columns: columns,
                                            skipping: { queued.contains($0.id) || previewMedia(for: $0) })
    }

    var body: some View {
        ZStack {
            home
                .opacity(tab == .home ? 1 : 0)
                .allowsHitTesting(tab == .home && !coversFeed)
                .accessibilityHidden(tab != .home || coversFeed)
            if tab == .profile || (tab == .shorts && shortOrigin == .profile) {
                WatchProfileView(account: account, profile: profile, connect: { connect = true },
                                 settings: { settings = true }, search: {
                                     browse(.discover)
                                     startSearch()
                                 }, browse: browse, offline: openDownloads, play: open)
                    .opacity(tab == .profile ? 1 : 0)
                    .allowsHitTesting(tab == .profile && !coversFeed)
                    .accessibilityHidden(tab != .profile || coversFeed)
            }
            if tab == .shorts, selected == nil, model.selectedTab == .watch {
                shorts.padding(.bottom, barHeight > 0 && !clearedShort ? watchBarHeight : 0)
                    .background(Color.black.ignoresSafeArea())
                    .opacity(navigation.channelInFront ? 0 : 1)
                    .accessibilityHidden(navigation.channelInFront)
                    .allowsHitTesting(!navigation.channelInFront)
            }
        }
        .onChange(of: account.channel) { _, _ in
            profile = nil
            actions.clearAccount()
            shortSelection = nil
        }
        .onChange(of: library.profile) { _, _ in
            stopSearch()
            selected = nil
            navigation.clear()
            minimized = false
            shortSelection = nil
            if tab == .shorts { tab = .home }
        }
        .task(id: account.channel?.id) {
            guard let owner = account.channel?.id else { return }
            let fresh = try? await account.watchProfile(owner: owner)
            if !Task.isCancelled, account.channel?.id == owner { profile = fresh }
        }
        .onChange(of: showShorts) { _, enabled in
            if !enabled, tab == .shorts { tab = .home }
            if !enabled, filters.kind == "shorts" { filters.choose(.type, "") }
            shortSelection = nil
        }
        .onChange(of: library.topics) { _, _ in shortSelection = nil }
        .onChange(of: model.selectedTab) { _, target in
            guard target != .watch else { return }
            selected = nil
            minimized = false
            navigation.clear()
            settings = false
            connect = false
            actions.sheet = nil
            stopSearch()
            tab = .home
        }
        .fullScreenCover(isPresented: $offline) { WatchDownloadsView() }
        .sheet(isPresented: $filterSheet, onDismiss: {
            guard searching else { return }
            filters = draftFilters
            if !query.isEmpty && query != search { submit() }
        }) { WatchSearchOptions(filters: $draftFilters, showShorts: showShorts) }
        .sheet(isPresented: $settings) { WatchSettingsView(account: account) }
        .sheet(isPresented: $connect) { YouTubeConnectionView(account: account) }
        .modifier(WatchActionPresenter(actions: actions, details: details, play: open))
        .overlay(alignment: .bottom) { if minimized && !navigation.channelInFront { watchNavigation } }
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
                .accessibilityHidden(navigation.channelInFront)
                .allowsHitTesting(!navigation.channelInFront)
                .opacity(navigation.channelInFront ? 0 : 1)
            }
        }
        .overlay {
            if let video = navigation.channel {
                WatchChannelView(video: video, play: open, close: navigation.leaveChannel)
                    .id(video.channelID ?? video.id)
                    .environmentObject(actions)
                    .opacity(navigation.channelInFront ? 1 : 0)
                    .allowsHitTesting(navigation.channelInFront)
                    .accessibilityHidden(!navigation.channelInFront)
            }
        }
        .onPreferenceChange(WatchUpcomingVideo.self) { prediction = $0 }
        .onPreferenceChange(WatchShortCleared.self) { clearedShort = $0 }
        .scaleEffect(pageExpanded || reduceMotion ? 1 : Self.launcher.scale, anchor: Self.launcher.anchor)
        .overlay(alignment: .bottom) { if !clearedShort && (!minimized || navigation.channelInFront) { watchNavigation } }
        .environmentObject(navigation)
        .onAppear {
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { pageExpanded = true }
            #if DEBUG
            if model.fixtureMode, ProcessInfo.processInfo.environment["ILLUCET_CHANNEL_PAGES_LIVE"] == "1" {
                navigation.showChannel(.init(id: "KfODG5REyss", title: "YouTube video", creator: "Veritasium",
                                             channelID: "UCHnyfMqiRRG1u-2MsSQLbXA"))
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
        .task(id: bufferTargets.map(\.id) + [selected?.id ?? "", shortSelection?.id ?? ""]) {
            await prepareUpcomingItems()
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            thermal = ProcessInfo.processInfo.thermalState
            if thermal == .serious || thermal == .critical { navigation.playback.clear() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { breaks.update() }
            if phase == .background { navigation.clearPreview(); navigation.playback.clear() }
        }
        .onDisappear { navigation.playback.clear() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            navigation.playback.clear()
        }
    }

    @ViewBuilder private var watchNavigation: some View {
        if barHeight > 0, model.selectedTab == .watch,
           navigation.channelInFront || selected == nil || minimized || !navigation.hidesBar {
            IllucetFloatingTabBar(items: WatchTab.navigation(showShorts: showShorts), selected: tab,
                                   profileTab: .profile, picture: WatchProfilePicture(channel: account.channel, profile: profile, size: 27),
                                   iconsOnly: true, identifier: "watch.navigation", select: select)
                .frame(maxWidth: 540)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { watchBarHeight = $0 }
        }
    }

    @ViewBuilder private var shorts: some View {
        if let clip = shortSelection {
            WatchViewer(selection: clip, account: account, loadClips: loadClips, onSelection: open,
                        close: { tab = shortOrigin; navigation.returnToChannel() })
        } else if shortsFailed {
            ContentUnavailableView {
                Label { Text("No Shorts available") } icon: { WatchShortsIcon(size: 44) }
            } actions: {
                Button("Try again") { shortsFailed = false; shortsAttempt += 1 }
                    .buttonStyle(.borderedProminent)
            }.environment(\.colorScheme, .dark)
        } else {
            ProgressView("Loading Shorts…").tint(.white).foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .task(id: shortsAttempt) {
                    let rows = (try? await loadClips(shortsAttempt)) ?? []
                    guard !Task.isCancelled, tab == .shorts, shortSelection == nil else { return }
                    if let first = rows.first {
                        shortSelection = .init(video: first, collection: rows, nextShortPage: shortsAttempt + 1)
                    } else { shortsFailed = true }
                }
        }
    }

    private func loadClips(_ index: Int) async throws -> [WatchVideo] {
        try await browser.shortPage(index, model: model, personalized: remember && personalized,
                                    hideFinished: remember && hideFinished)
    }

    private func open(_ selection: WatchSelection) {
        var item = selection
        navigation.playback.prioritize(item.id)
        if item.start == nil { navigation.clearPreview() }
        else { item.offerRestart = navigation.claimPreview(for: item.id) }
        if navigation.channelInFront { navigation.channelInFront = false }
        focused = false
        minimized = false
        if showShorts, item.video.identifiedShort, !item.isQueue, !item.isPlaylist {
            selected = nil
            if tab != .shorts { shortOrigin = tab }
            shortSelection = item
            tab = .shorts
        } else {
            selected = item
        }
    }

    private func select(_ destination: WatchTab) {
        focused = false
        let fromChannel = navigation.channelInFront
        navigation.leaveChannel()
        if selected != nil, !minimized {
            if !fromChannel, pictureInPicture, navigation.canMinimize, destination == .home || destination == .profile {
                minimized = true
            } else {
                selected = nil
                navigation.clear()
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
            minimized = false
            selected = nil
            shortOrigin = tab
            shortsFailed = false
            if shortSelection == nil || shortSelection.map({ !library.feedback.includes($0.video) ||
                (request.hideFinished && library.finishedIDs.contains($0.id)) }) == true {
                let clips = display.filter { $0.identifiedShort && library.feedback.includes($0) }
                shortSelection = clips.first.map { .init(video: $0, collection: clips) }
            }
            tab = .shorts
        }
    }

    private func openDownloads() {
        focused = false
        selected = nil
        minimized = false
        navigation.clearPreview()
        navigation.playback.clear()
        offline = true
    }

    private func browse(_ target: WatchSection) {
        stopSearch()
        section = target
        topic = ""
        tab = .home
        model.selectTab(.watch)
    }

    private var home: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 15) {
                    if columns == 1 && !searching { header }
                    if editingSearch {
                        WatchSuggestions(query: query, fixture: model.fixtureMode && !WatchBrowser.liveSearch,
                            choose: { query = $0; submit() }, fill: { query = $0; focused = true })
                    } else if section == .subscriptions && account.channel == nil {
                        connectionPrompt.padding(.horizontal, 16)
                    } else {
                        sectionButtons
                        results
                    }
                }
                .padding(.vertical, 6)
                .frame(maxWidth: columns == 1 ? 720 : .infinity)
                .frame(maxWidth: .infinity)
            }
            .id(searching ? (editingSearch ? "editing" : "results-" + search + String(describing: filters)) : "home")
            .onGeometryChange(for: CGSize.self) { $0.size } action: { homeSize = $0 }
            .safeAreaInset(edge: .top, spacing: 0) {
                if columns > 1 || searching {
                    header.background((scheme == .dark ? Color.black : .white).ignoresSafeArea(edges: .top))
                }
            }
            .scrollIndicators(.hidden)
            .refreshable {
                if !editingSearch && (section == .discover || section == .subscriptions) {
                    // Updating the preview or the refresh indicator can cancel
                    // SwiftUI's refresh task before the extractor returns. Keep
                    // the request alive until the browser replaces its generation.
                    let refresh = Task { @MainActor [request] in
                        await browser.load(request, model: model, refresh: true)
                    }
                    await refresh.value
                    if tab != .shorts { shortSelection = nil }
                }
            }
            .onScrollPhaseChange { _, phase in scrolling = phase != .idle && phase != .tracking }
            .scrollDismissesKeyboard(.interactively)
            .tabRootScroll(.watch, model: model)
            .background((scheme == .dark ? Color(white: columns > 1 ? 0 : 0.035) : .white).ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .accessibilityHidden(tab != .home || coversFeed)
            .task(id: request) {
                if model.selectedTab == .watch { await browser.load(request, model: model) }
            }
            .task {
                let monitor = NetworkPathMonitorService()
                defer { withExtendedLifetime(monitor) {} }
                for await value in monitor.updates {
                    if Task.isCancelled { break }
                    path = value
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name.NSProcessInfoPowerStateDidChange)) { _ in
                lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                if lowPower { navigation.playback.clear() }
            }
            .task(id: prepareTargets) {
                let targets = prepareTargets
                guard !targets.isEmpty else { return }
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                // Resolve visible posters one at a time. No player, history
                // writes or comment requests until a preview or tap.
                for id in targets {
                    guard !Task.isCancelled, prepareTargets.contains(id) else { return }
                    await navigation.playback.prepareVisible(id) { try await model.runtime.watchPlayback(for: id) }
                }
            }
            .task(id: previewTarget) {
                preview = nil
                guard let target = previewTarget else { return }
                do { try await Task.sleep(for: .milliseconds(480)) } catch { return }
                if target == previewTarget { preview = target }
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
                Button(action: startSearch) { WatchGlyph.search.frame(width: 44, height: 44).contentShape(Rectangle()) }
                .accessibilityLabel("Search").accessibilityIdentifier("watch.showSearch")
                Button { actions.sheet = .queue } label: { WatchGlyph.queue }
                    .accessibilityLabel("Play queue")
                    .frame(width: 44, height: 44)
                    .overlay(alignment: .topTrailing) {
                        if !library.queue.isEmpty {
                            Text("\(library.queue.count)").font(.caption2.bold()).padding(4)
                                .background(theme.actionFill, in: Circle()).foregroundStyle(theme.actionText)
                                .allowsHitTesting(false)
                        }
                    }
                    .accessibilityIdentifier("watch.queue").accessibilityValue("\(library.queue.count)")
                if showOffline {
                    Button(action: openDownloads) {
                        Image(systemName: "airplane").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("Offline downloads").accessibilityIdentifier("watch.offline")
                }
            }
        }
        .font(.system(size: 21, weight: .medium))
        .labelStyle(.iconOnly).buttonStyle(.plain)
        .padding(.leading, 16).padding(.trailing, 8)
    }

    private var libraryMenu: some View {
        Menu {
            ForEach(WatchSection.allCases, id: \.self) { item in
                Button {
                    topic = ""
                    section = item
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
                    if section == .discover && topic.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            Text("Illucet Flow").fixedSize()
                            Text("Flow").minimumScaleFactor(0.75)
                        }
                    } else {
                        Text(section == .discover ? topic : section.label).minimumScaleFactor(0.7)
                    }
                }
                .font(.system(.title2, design: .rounded, weight: .bold))
                .lineLimit(1)
                Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(.secondary)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Flow library").accessibilityIdentifier("watch.sections")
    }

    private func switchIcon(_ item: WatchSection) -> String {
        switch item {
        case .discover: "house"
        case .subscriptions: "rectangle.stack.badge.play"
        case .recent: "clock"
        case .saved: "bookmark"
        }
    }

    @ViewBuilder private var sectionButtons: some View {
        if section == .subscriptions, let channel = account.channel {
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

    private var connectionPrompt: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "rectangle.stack.badge.play").font(.largeTitle).foregroundStyle(theme.foregroundAccent)
            Text("Your subscriptions").font(.title2.bold())
            Text("See new videos from channels you follow. Flow signs in separately from downloads and uploads.")
                .foregroundStyle(.secondary)
            Button("Connect YouTube") { connect = true }
                .buttonStyle(PrimaryActionButtonStyle()).accessibilityIdentifier("watch.connect")
        }.illucetCard()
    }

    @ViewBuilder private var results: some View {
        let canFetch = section == .discover || section == .subscriptions
        let opening = canFetch && browser.isOpening(request)
        let shelf = showShorts && request.recommendationFeed
        // Reserve the shelf's position so later cards never jump under a tap.
        let visible = display
        let rows = opening && shelf ? Array(visible.prefix(max(2, columns))) : visible
        let blocks = WatchFeed.blocks(rows, requireFour: request.recommendationFeed)
        let width = max(0, (homeSize.width - 32 - CGFloat(columns - 1) * 12) / CGFloat(columns))
        if !search.isEmpty {
            if !opening || !rows.isEmpty {
                WatchSearchResults(browser: browser, rows: rows, request: request, width: homeSize.width, open: open)
            }
        } else if columns > 1 {
            let groups = WatchTabletRow.rows(rows, columns: columns)
            let trigger = groups.dropLast().last?.id ?? groups.last?.id
            ForEach(groups) { group in
                Group {
                    if group.shelf {
                        WatchShortGrid(tabletTileWidth: (width - 16) / 2, entries: group.items,
                                       fixture: previewMedia(for: group.items[0])) { video in
                            open(WatchSelection(video: video, collection: rows))
                        }
                    } else {
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(group.items) { video in
                                movieCard(video, rows: rows).frame(width: width)
                            }
                            if opening && group.items.count < columns {
                                ForEach(group.items.count..<columns, id: \.self) { _ in
                                    WatchLoadingCard(tablet: true).frame(width: width)
                                }
                            }
                        }.padding(.horizontal, 16)
                    }
                }
                .onAppear { prefetch(group.id, trigger: trigger) }
            }
        } else {
            let trigger = blocks.indices.contains(blocks.count - 3) ? blocks[blocks.count - 3].id : nil
            ForEach(blocks) { block in
                switch block {
                case .video(let video):
                    movieCard(video, rows: rows)
                        .onAppear { prefetch(block.id, trigger: trigger) }
                case .shorts(let entries):
                    WatchShortGrid(entries: entries, fixture: previewMedia(for: entries[0])) { video in
                        open(WatchSelection(video: video, collection: rows))
                    }.onAppear { prefetch(block.id, trigger: trigger) }
                }
            }
        }
        if opening {
            WatchLoadingRows(columns: columns, width: width, shown: rows.count, shorts: shelf)
        } else if canFetch && browser.loading {
            if !browser.refreshing {
                ProgressView().accessibilityLabel("Loading more videos").frame(maxWidth: .infinity).padding()
            }
        } else if canFetch, let message = browser.message {
            VStack(spacing: 10) {
                Text(message).multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button("Try again") { Task { await browser.load(request, model: model, refresh: true) } }
            }.frame(maxWidth: .infinity).padding()
        } else if (columns > 1 ? rows.isEmpty : blocks.isEmpty) && (search.isEmpty || browser.searchPage.count == 0) {
            ContentUnavailableView(section == .saved ? "No saved videos" : section == .recent ? "No recent videos" : "No videos found",
                systemImage: section == .saved ? "bookmark" : section == .recent ? "clock" : "magnifyingglass",
                description: Text(section == .saved ? "Tap a bookmark to save a video in Illucet." :
                    section == .recent ? (remember ? "Your watch history appears here." : "Watch history is off.")
                    : "Try a different search or adjust the filters in Flow settings."))
        }
        if canFetch && !opening && browser.more && !browser.loading && browser.message == nil {
            Button("Load more") { Task { await browser.load(request, model: model, next: true) } }
                .frame(maxWidth: .infinity).padding(.vertical, 14)
        }
        if section == .recent, library.hasEarlierWatches {
            Button("Load earlier videos") { library.earlierWatches() }
                .frame(maxWidth: .infinity, minHeight: 44)
        }
    }

    private func movieCard(_ video: WatchVideo, rows: [WatchVideo]) -> some View {
        WatchVideoCard(video: video, fixture: previewMedia(for: video), tablet: columns > 1, inline: preview == video.id && previewTarget == video.id,
            visibility: { previews.show(video.id, visible: $0) },
            preparationVisibility: { visibleCards.show(video.id, visible: $0) },
            unavailable: { previews.skip(video.id); visibleCards.skip(video.id) }, open: { comments, start in
                open(WatchSelection(video: video, collection: rows, start: start, comments: comments))
            })
    }

    private func prefetch(_ block: String, trigger: String?) {
        guard block == trigger, section == .subscriptions || section == .discover,
              browser.more, !browser.loading, browser.message == nil, !coversFeed else { return }
        Task { await browser.load(request, model: model, next: true) }
    }

    private func previewMedia(for video: WatchVideo) -> Bool {
        model.fixtureMode && !WatchBrowser.liveFeed && !(WatchBrowser.liveSample && video.id == "YE7VzlLtp-4")
    }

    private func startSearch() {
        searching = true
        Task { @MainActor in await Task.yield(); focused = true }
    }

    private func stopSearch() {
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
        section = .discover
        query = term
        search = term
    }
}

enum WatchQueueNetwork {
    static func allows(_ path: NetworkPathSnapshot, wifi: Bool, cellular: Bool) -> Bool {
        guard path.isSatisfied, !path.isConstrained else { return false }
        return path.interface == .cellular ? cellular : wifi && path.isUnmeteredLocalNetwork
    }
}
