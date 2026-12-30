import SwiftUI
import UniformTypeIdentifiers

struct WatchSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var breaks: WatchBreakSession
    @ObservedObject var account: YouTubeAuthorization
    @AppStorage("watch.remember") private var remember = true
    @State private var connection: YouTubeConnectionView.Start?
    @State private var query = ""
    @FocusState private var editing: Bool
    @EnvironmentObject private var model: IllucetAppModel

    private var scope: WatchSettingsSearch.Scope {
        model.watchSessions.current.settingsScope
    }

    private var connectionTitle: String {
        if library.incognito { return "Incognito" }
        if scope.usesYouTubeHome {
            return account.channel.map { "\($0.title) + YouTubeKit" } ?? "YouTubeKit"
        }
        return account.channel?.title ?? "Connect YouTube"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchField
                Form {
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        menu
                    } else {
                        results
                    }
                }
                .contentMargins(.top, 16, for: .scrollContent)
                .scrollDismissesKeyboard(.immediately)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Flow settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $connection) { target in
                YouTubeConnectionView(account: account, startAt: target)
            }
        }
    }

    // Keep the field in place as the form changes size and scrolls to results.
    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search settings", text: $query)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.search).focused($editing).onSubmit { editing = false }
                .frame(minHeight: 44)
                .accessibilityIdentifier("watch.findSetting")
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Clear settings search")
                .accessibilityIdentifier("watch.clearSettingsSearch")
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 6)
        .padding(.vertical, 3)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
        .padding(.horizontal, 20).padding(.top, 12)
    }

    @ViewBuilder private var menu: some View {
        Section {
            Button { connection = .overview } label: {
                Label(connectionTitle, systemImage: "person.crop.circle")
            }.accessibilityIdentifier("watch.settingsAccount")
            if !library.incognito {
                link(.notifications, "bell", "alertSettings")
            }
        }
        Section {
            link(.feed, "rectangle.grid.1x2", "feedSettings")
            link(.player, "play.rectangle", "playerSettings")
            NavigationLink { WatchShortControlsView() } label: {
                Label { Text("Shorts controls") } icon: { WatchShortsIcon(size: 21) }
            }.accessibilityIdentifier("watch.shortControls")
            link(.sponsors, "shield.lefthalf.filled", "sponsorSettings",
                 value: library.playback.sponsors.enabled ? "On" : "Off")
            link(.downloads, "arrow.down.circle", "offlineSettings", value: library.downloadOutput.label)
        }
        Section {
            link(.search, "magnifyingglass", "searchSettings")
            if library.incognito {
                LabeledContent("History", value: "Paused in Incognito")
            } else {
                link(.history, "clock.arrow.circlepath", "historySettings",
                     value: remember ? library.watchedIDs.count.formatted() : "Off")
            }
            link(.breaks, "cup.and.saucer", "breakSettings",
                 value: breaks.enabled ? WatchBreakSettingsView.label(breaks.minutes) : "Off")
        }
        #if DEBUG
        if !library.incognito {
            Section { link(.log, "waveform.path.ecg", "playbackLog") }
        }
        #endif
    }

    private func link(_ page: WatchSettingsSearch.Page, _ symbol: String, _ key: String,
                      value: String? = nil) -> some View {
        NavigationLink { destination(page) } label: {
            if let value {
                LabeledContent { Text(value) } label: { Label(page.rawValue, systemImage: symbol) }
            } else {
                Label(page.rawValue, systemImage: symbol)
            }
        }.accessibilityIdentifier("watch." + key)
    }

    @ViewBuilder private var results: some View {
        let hits = WatchSettingsSearch.results(query, scope: scope, available: .init(
            hidden: !library.feedback.isEmpty, searches: !library.recentSearches.isEmpty,
            history: !library.watchedIDs.isEmpty, alerts: !library.alerts.entries.isEmpty,
            memory: !library.importedInterests.isEmpty))
        if hits.isEmpty {
            ContentUnavailableView.search(text: query).listRowBackground(Color.clear)
        } else {
            Section {
                ForEach(hits) { item in
                    if item.page == .account {
                        Button {
                            editing = false
                            connection = .init(rawValue: item.title) ?? .init(rawValue: item.section) ?? .overview
                        } label: { resultLabel(item) }
                    } else {
                        NavigationLink {
                            ScrollViewReader { reader in
                                destination(item.page)
                                    .onAppear {
                                        editing = false
                                        reader.scrollTo(item.anchor, anchor: .center)
                                    }
                            }
                        } label: { resultLabel(item) }
                    }
                }
            }
        }
    }

    private func resultLabel(_ item: WatchSettingsSearch.Match) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.title).foregroundStyle(.primary)
            Text(item.path).font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("watch.match." + item.id)
    }

    @ViewBuilder private func destination(_ page: WatchSettingsSearch.Page) -> some View {
        switch page {
        case .account: EmptyView() // Account uses its own sheet for sign-in.
        case .notifications: WatchNotificationSettings(alerts: library.alerts)
        case .feed: WatchFeedSettingsView(scope: scope)
        case .layout: WatchFeedLayoutView()
        case .shortcuts: WatchShortcutEditor()
        case .topics: WatchTopicSettingsView(title: scope.topicsTitle)
        case .player: WatchPlayerSettingsView()
        case .playback: WatchPlaybackView(settings: $library.playback)
        case .gestures: WatchPlayerGesturesView()
        case .seek: WatchSeekSettingsView(style: $library.playback.seek)
        case .background: WatchBackgroundView()
        case .shorts: WatchShortControlsView()
        case .sponsors: WatchSponsorSettingsView(settings: $library.playback.sponsors)
        case .downloads: WatchDownloadView()
        case .search: WatchSearchSettingsView(scope: scope)
        case .history: WatchHistorySettingsView(name: model.flowProfileTitle)
        case .preferences: WatchPreferencesView(name: model.flowProfileTitle)
        case .breaks: WatchBreakSettingsView()
        #if DEBUG
        case .log:
            if let log = library.playbackLog { WatchPlaybackLogView(log: log) }
        #endif
        }
    }


}

private struct WatchFeedSettingsView: View {
    let scope: WatchSettingsSearch.Scope
    @EnvironmentObject private var library: WatchLibrary
    @AppStorage("watch.personalized") private var personalized = true
    @AppStorage("watch.inline") private var inline = WatchPreviewMode.wifi
    @AppStorage("watch.showShorts") private var showShorts = true
    @AppStorage("watch.showUpload") private var showUpload = false
    @AppStorage("watch.hideFinished") private var hideFinished = true
    @AppStorage("watch.remember") private var remember = true
    @AppStorage("watch.includeSubscriptions") private var includeSubscriptions = true
    @AppStorage("watch.previewCaptions") private var previewCaptions = false
    @State private var confirmReset = false

    var body: some View {
        Form {
            Section {
                NavigationLink("Feed layout") { WatchFeedLayoutView() }.accessibilityIdentifier("watch.layout")
                Toggle("Show Shorts", isOn: $showShorts).accessibilityIdentifier("watch.shorts")
                if !scope.incognito {
                    Toggle("Show Upload button", isOn: $showUpload)
                        .accessibilityIdentifier("watch.showUpload").id("Show Upload button")
                    Toggle("Hide finished videos", isOn: $hideFinished)
                        .disabled(!remember).accessibilityIdentifier("watch.hideFinished")
                }
                if !library.feedback.isEmpty {
                    Button("Reset hidden videos and channels") { confirmReset = true }
                }
            } header: { Text("Home") } footer: {
                if !scope.incognito && remember && hideFinished { Text(WatchSettingsSearch.finished) }
            }
            Section {
                Picker("Play in feed", selection: $inline) {
                    ForEach(WatchPreviewMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.accessibilityIdentifier("watch.previews")
                if inline != .off {
                    Toggle("Preview captions", isOn: $previewCaptions)
                        .accessibilityIdentifier("watch.previewCaptionsDefault")
                }
            } header: { Text("Previews") } footer: { Text(WatchSettingsSearch.previews) }
                .id("Previews")
            Section {
                NavigationLink { WatchTopicSettingsView(title: scope.topicsTitle) } label: {
                    LabeledContent(scope.topicsTitle, value: library.topics.count == WatchTopic.allCases.count ? "All" : String(library.topics.count))
                }.accessibilityIdentifier("watch.feedTopics")
                if scope.offersSubscriptions {
                    Toggle("Include subscriptions", isOn: $includeSubscriptions)
                        .accessibilityIdentifier("watch.includeSubscriptions")
                }
                if !scope.incognito {
                    Toggle(scope.personalizeTitle, isOn: $personalized)
                        .disabled(!remember).accessibilityIdentifier("watch.personalized")
                }
            } header: { Text(scope.recommendationTitle) } footer: {
                if scope.usesYouTubeHome {
                    Text("YouTube picks Home and Shorts. These choices shape Flow’s suggestions below the player.")
                }
            }
            .id(scope.recommendationTitle)
        }
        .navigationTitle("Feed").navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Show hidden videos and channels again?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) { library.resetFeedback() }
        }
    }
}

private struct WatchTopicSettingsView: View {
    @EnvironmentObject private var library: WatchLibrary
    let title: String

    var body: some View {
        List {
            Section {
                ForEach(WatchTopic.allCases, id: \.self) { item in
                    Toggle(item.rawValue, isOn: Binding(
                        get: { library.topics.contains(item) },
                        set: { library.setTopic(item, enabled: $0) }
                    )).disabled(library.topics.count == 1 && library.topics.contains(item))
                }
            } footer: { Text(WatchSettingsSearch.topicsHelp) }
        }.navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }
}

private struct WatchSearchSettingsView: View {
    let scope: WatchSettingsSearch.Scope
    @AppStorage("watch.searchPredictions") private var predictions = true
    @AppStorage("watch.searchHistory") private var searchHistory = true
    @EnvironmentObject private var library: WatchLibrary

    var body: some View {
        Form {
            Section {
                Toggle("Search suggestions", isOn: $predictions)
                if !scope.incognito {
                    Toggle("Save recent searches", isOn: $searchHistory)
                    if !library.recentSearches.isEmpty {
                        Button("Clear search history", role: .destructive) { library.forgetSearch() }
                    }
                }
            } footer: { Text(scope.searchHelp) }
        }.navigationTitle("Search").navigationBarTitleDisplayMode(.inline)
    }
}

private struct WatchPlayerSettingsView: View {
    @EnvironmentObject private var library: WatchLibrary
    @AppStorage("watch.shareTime") private var shareTime = false

    var body: some View {
        Form {
            Section {
                NavigationLink { WatchPlaybackView(settings: $library.playback) } label: {
                    Label("Speed and playback", systemImage: "speedometer")
                }.accessibilityIdentifier("watch.playback")
                NavigationLink { WatchSeekSettingsView(style: $library.playback.seek) } label: {
                    HStack {
                        Label("Seek bar", systemImage: "slider.horizontal.3")
                        Spacer()
                        WatchSeekTrack(style: library.playback.seek, position: 42, duration: 100)
                            .frame(width: 68, height: 26).accessibilityHidden(true)
                    }
                }.accessibilityIdentifier("watch.seekSettings")
                NavigationLink { WatchPlayerGesturesView() } label: {
                    Label("Full screen and gestures", systemImage: "arrow.up.left.and.arrow.down.right")
                }.accessibilityIdentifier("watch.gestures")
                NavigationLink { WatchBackgroundView() } label: {
                    Label("Picture in Picture and audio", systemImage: "pip")
                }.accessibilityIdentifier("watch.background")
            }
            Section {
                Toggle("Share from current time", isOn: $shareTime).accessibilityIdentifier("watch.shareTime")
            } footer: { Text(WatchSettingsSearch.share) }.id("Share from current time")
        }.navigationTitle("Player").navigationBarTitleDisplayMode(.inline)
    }
}

#if DEBUG
extension WatchPlaybackLog {
    func copy(to pasteboard: UIPasteboard) {
        guard !isEmpty else { return }
        pasteboard.setItems([[UTType.utf8PlainText.identifier: report]], options: [.localOnly: true])
    }
}

private struct WatchPlaybackLogView: View {
    @ObservedObject var log: WatchPlaybackLog
    @State private var copied = false

    var body: some View {
        Form {
            Section {
                Toggle("Record playback issues", isOn: Binding(get: { log.enabled }, set: log.setEnabled))
                    .accessibilityIdentifier("watch.recordPlayback")
            } footer: {
                Text(WatchSettingsSearch.logHelp)
            }
            if log.enabled {
                Section {
                    if log.isEmpty {
                        Text("Play a video to start the log.").foregroundStyle(.secondary)
                    } else {
                        Button {
                            log.copy(to: .general)
                            copied = true
                        } label: {
                            Label(copied ? "Copied" : "Copy log", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }.accessibilityIdentifier("watch.copyPlaybackLog")
                        Button("Clear log", role: .destructive) { log.clear() }
                            .accessibilityIdentifier("watch.clearPlaybackLog")
                    }
                } footer: {
                    Text("Nothing is sent automatically.")
                }
                if !log.isEmpty {
                    Section("Preview") {
                        Text(log.report).font(.system(.caption, design: .monospaced))
                            .accessibilityIdentifier("watch.playbackReport")
                    }
                }
            }
        }
        .navigationTitle("Playback log")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: log.isEmpty) { _, _ in copied = false }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
    }
}

#endif

private struct WatchBackgroundView: View {
    @AppStorage("watch.pip") private var pip = true
    @AppStorage("watch.keepOnExit") private var keepOnExit = false
    @AppStorage("watch.lockScreen") private var lockScreen = true
    @AppStorage("watch.systemPiP") private var systemPiP = true
    @AppStorage("watch.automaticPiP") private var automatic = true
    @AppStorage("watch.backgroundAudio") private var audio = false

    var body: some View {
        Form {
            Section {
                Toggle("Mini player", isOn: $pip).accessibilityIdentifier("watch.pip")
                Toggle("Keep playing outside Flow", isOn: $keepOnExit)
                    .disabled(!pip).accessibilityIdentifier("watch.keepOnExit")
            } header: {
                Text("Inside Illucet")
            } footer: {
                Text(WatchSettingsSearch.mini)
            }.id("Inside Illucet")
            Section {
                Toggle("Picture in Picture", isOn: $systemPiP).accessibilityIdentifier("watch.systemPiP")
                Toggle("Start when leaving Illucet", isOn: $automatic)
                    .disabled(!systemPiP).accessibilityIdentifier("watch.automaticPiP")
                Toggle("Play audio in the background", isOn: $audio)
                    .accessibilityIdentifier("watch.backgroundAudio")
                Toggle("Show on Lock Screen", isOn: $lockScreen).accessibilityIdentifier("watch.lockScreen")
            } header: {
                Text("Outside Illucet")
            } footer: {
                Text(WatchSettingsSearch.background)
            }.id("Outside Illucet")
        }.navigationTitle("Picture in Picture and audio").navigationBarTitleDisplayMode(.inline)
    }
}

private struct WatchPlayerGesturesView: View {
    @AppStorage("watch.openFullScreen") private var openFullScreen = false
    @AppStorage("watch.autoFullScreenBar") private var showBar = false
    @AppStorage("watch.fullScreenTitle") private var title = true
    @AppStorage("watch.fullScreenMoreVideos") private var moreVideos = true
    @AppStorage("watch.minimalControls") private var minimal = false
    @AppStorage("watch.twoFingerPause") private var twoFinger = false

    var body: some View {
        Form {
            Section {
                Toggle("Open videos in full screen", isOn: $openFullScreen)
                    .accessibilityIdentifier("watch.openFullScreen")
                if openFullScreen {
                    Toggle("Show Flow bar when opening", isOn: $showBar)
                        .accessibilityIdentifier("watch.autoFullScreenBar")
                }
            } header: { Text("Opening a video") }.id("Opening a video")
            Section {
                Toggle("Show title and channel", isOn: $title)
                    .disabled(minimal).accessibilityIdentifier("watch.fullScreenTitle")
                Toggle("Show More videos", isOn: $moreVideos)
                    .disabled(minimal).accessibilityIdentifier("watch.fullScreenMoreVideos")
                Toggle("Only playback buttons", isOn: $minimal)
                    .accessibilityIdentifier("watch.minimalControls")
            } header: { Text("Full screen") } footer: {
                Text("**Only playback buttons** shows previous, play or pause, and next when you tap the video.")
            }.id("Full screen")
            Section {
                Toggle("Two-finger tap to play or pause", isOn: $twoFinger)
                    .accessibilityIdentifier("watch.twoFingerPause")
            } header: { Text("Gestures") } footer: {
                Text(WatchSettingsSearch.gestures)
            }.id("Gestures")
        }.navigationTitle("Full screen and gestures").navigationBarTitleDisplayMode(.inline)
    }
}

private struct WatchDownloadView: View {
    @EnvironmentObject private var library: WatchLibrary

    private var output: Binding<WatchDownloadOptions> {
        Binding(get: { library.downloadOutput }, set: library.setDownloadOutput)
    }

    var body: some View {
        Form {
            Section {
                if !library.downloadOutput.audioOnly {
                    Picker("Quality", selection: output.maximumResolution) {
                        Text("Best available").tag(Int?.none)
                        ForEach(WatchDownloadOptions.resolutions.reversed(), id: \.self) { height in
                            Text(String(height) + "p").tag(Int?.some(height))
                        }
                    }.accessibilityIdentifier("watch.quality")
                }
                Picker("Format", selection: output.container) {
                    ForEach(WatchDownloadOptions.formats) { format in
                        Text(format.rawValue).tag(format)
                    }
                }.accessibilityIdentifier("watch.format")
            } footer: {
                if library.downloadOutput.audioOnly { Text("Saves audio only.") }
            }
            Section {
                Toggle("Save description and comments", isOn: $library.saveOfflineDetails)
                    .accessibilityIdentifier("watch.saveOfflineDetails")
            } footer: { Text(WatchSettingsSearch.details) }.id("Save description and comments")
            Section {
                Toggle("SponsorBlock", isOn: $library.removeSkippedSegments)
                    .accessibilityIdentifier("watch.downloadSponsorBlock")
            } footer: {
                if library.removeSkippedSegments {
                    let names = library.playback.sponsors.downloadCuts.map(\.watchTitle)
                    Text(names.isEmpty ? "No categories set to Skip." : names.joined(separator: ", "))
                        .accessibilityIdentifier("watch.downloadCuts")
                }
            }.id("SponsorBlock")
        }.navigationTitle("Offline downloads").navigationBarTitleDisplayMode(.inline)
    }
}

private struct WatchFeedLayoutView: View {
    @AppStorage("watch.showOffline") private var showOffline = true
    @AppStorage("watch.showFeedStats") private var stats = true
    @AppStorage("watch.showUpNext") private var upNext = true

    var body: some View {
        Form {
            Section {
                Toggle("Show offline button", isOn: $showOffline).accessibilityIdentifier("watch.showOffline")
                Toggle("View counts and dates", isOn: $stats)
                NavigationLink {
                    WatchShortcutEditor()
                } label: {
                    Label("Thumbnail shortcuts", systemImage: "slider.horizontal.3")
                }.accessibilityIdentifier("watch.feedActions")
            } header: { Text("Home feed") }.id("Home feed")
            Section("While watching") {
                Toggle("Show Up next", isOn: $upNext)
            }.id("While watching")
        }.navigationTitle("Feed layout").navigationBarTitleDisplayMode(.inline)
    }
}

private struct WatchShortcutEditor: View {
    @EnvironmentObject private var library: WatchLibrary
    private var selected: [WatchCardShortcut] {
        library.shortcuts ?? (UIDevice.current.userInterfaceIdiom == .pad ? [.more] : WatchCardShortcut.standard)
    }

    private func remove(_ item: WatchCardShortcut) {
        library.setShortcuts(selected.filter { $0 != item })
    }

    var body: some View {
        List {
            Section {
                if selected.isEmpty { Text("No shortcuts").foregroundStyle(.secondary) }
                ForEach(selected) { item in
                    HStack(spacing: 14) {
                        Button { remove(item) } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                                .font(.title3).frame(width: 36, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless).accessibilityLabel("Remove \(item.label)")
                        .accessibilityIdentifier("watch.shortcut.remove.\(item.rawValue)")
                        Label(item.label, systemImage: item.symbol).foregroundStyle(.primary)
                        Spacer(minLength: 0)
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("watch.shortcut.row.\(item.rawValue)")
                }
                .onMove { from, to in
                    var order = selected
                    order.move(fromOffsets: from, toOffset: to)
                    library.setShortcuts(order)
                }
            } header: {
                Text("On each video · \(selected.count) of \(WatchCardShortcut.maximum)")
            } footer: {
                Text("Drag to reorder. Hold a video card for its full menu.")
            }
            Section("Available") {
                ForEach(WatchCardShortcut.allCases.filter { !selected.contains($0) }) { item in
                    if selected.count < WatchCardShortcut.maximum {
                        Button {
                            library.setShortcuts(selected + [item])
                        } label: {
                            shortcut(item, accessory: "plus.circle.fill")
                        }.accessibilityIdentifier("watch.shortcut.add.\(item.rawValue)")
                    } else {
                        Menu {
                            ForEach(selected) { prior in
                                Button("Replace \(prior.label)", systemImage: prior.symbol) {
                                    library.setShortcuts(selected.map { $0 == prior ? item : $0 })
                                }
                            }
                        } label: { shortcut(item, accessory: "arrow.left.arrow.right.circle") }
                        .accessibilityIdentifier("watch.shortcut.replace.\(item.rawValue)")
                    }
                }
            }
            Section {
                Button("Restore defaults") { library.setShortcuts(nil) }
                    .accessibilityIdentifier("watch.shortcut.reset")
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Thumbnail shortcuts").navigationBarTitleDisplayMode(.inline)
    }

    private func shortcut(_ item: WatchCardShortcut, accessory: String) -> some View {
        HStack {
            Label(item.label, systemImage: item.symbol).foregroundStyle(.primary)
            Spacer()
            Image(systemName: accessory).font(.title3).foregroundStyle(Color.accentColor)
        }.frame(minHeight: 36).contentShape(Rectangle())
    }
}

private struct WatchPlaybackView: View {
    @AppStorage("watch.movieCaptions") private var movieCaptions = false
    @AppStorage("watch.captionsAtZero") private var captionsAtZero = false
    @Binding var settings: WatchPlaybackSettings
    @EnvironmentObject private var library: WatchLibrary
    @AppStorage("watch.speedLock") private var speedLock = true
    @AppStorage("watch.speedLockNotice") private var speedNotice = true
    @AppStorage("watch.autoplayQueue") private var autoplayQueue = true
    @AppStorage("watch.autoplaySuggestions") private var autoplaySuggestions = false
    @AppStorage("watch.resume") private var resume = true

    var body: some View {
        Form {
            Section {
                speedPicker("Videos", $settings.videoSpeed).accessibilityIdentifier("watch.videoSpeed")
                speedPicker("Shorts", $settings.shortSpeed).accessibilityIdentifier("watch.shortSpeed")
            } header: { Text("Default speeds") } footer: {
                Text(WatchSettingsSearch.speeds)
            }.id("Default speeds")
            Section {
                speedPicker("Press and hold", $settings.holdSpeed).accessibilityIdentifier("watch.holdSpeed")
                Toggle("Slide down to lock speed", isOn: $speedLock)
                    .accessibilityIdentifier("watch.speedLock")
                    .onChange(of: speedLock) { _, enabled in if !enabled { library.unlockSpeeds() } }
                Toggle("Show lock and unlock messages", isOn: $speedNotice)
                    .disabled(!speedLock).accessibilityIdentifier("watch.speedLockNoticeSetting")
            } header: { Text("Hold for speed") } footer: {
                Text(WatchSettingsSearch.hold)
            }.id("Hold for speed")
            Section("Controls") {
                Picker("Double tap", selection: $settings.jump) {
                    ForEach(WatchPlaybackSettings.jumpIntervals, id: \.self) { value in
                        Text("\(value) seconds").tag(value)
                    }
                }.accessibilityIdentifier("watch.jumpSeconds")
                Toggle("Resume from history", isOn: $resume)
            }.id("Controls")
            Section {
                Toggle("Show captions on long videos", isOn: $movieCaptions)
                    .accessibilityIdentifier("watch.movieCaptions")
                Toggle("Turn on at zero device volume", isOn: $captionsAtZero)
                    .accessibilityIdentifier("watch.captionsAtZero")
            } header: { Text("Captions") } footer: {
                Text(WatchSettingsSearch.captions)
            }.id("Captions")
            Section {
                Toggle("Aggressive preloading", isOn: $settings.aggressivePreloading)
                    .accessibilityIdentifier("watch.aggressivePreloading")
            } footer: {
                Text(WatchSettingsSearch.preloading)
            }.id("Aggressive preloading")
            Section {
                Toggle("Preload on cellular", isOn: $settings.preloadOnCellular)
                    .accessibilityIdentifier("watch.preloadOnCellular")
            } footer: {
                Text(WatchSettingsSearch.cellular)
            }.id("Preload on cellular")
            Section {
                Picker("After a Short", selection: $settings.shortEnd) {
                    ForEach(WatchShortEnd.allCases, id: \.self) { action in Text(action.rawValue).tag(action) }
                }.accessibilityIdentifier("watch.shortEnd")
                    .accessibilityValue(settings.shortEnd.rawValue)
                Toggle("Autoplay queue and playlists", isOn: $autoplayQueue)
                Toggle("Autoplay suggested videos", isOn: $autoplaySuggestions)
                    .accessibilityIdentifier("watch.autoplaySuggestions")
            } header: { Text("When a video ends") } footer: {
                Text(WatchSettingsSearch.autoplay)
            }.id("When a video ends")
        }
        .navigationTitle("Speed and playback").navigationBarTitleDisplayMode(.inline)
    }

    private func speedPicker(_ label: String, _ value: Binding<Double>) -> some View {
        Picker(label, selection: value) {
            ForEach(WatchTimeline.rates, id: \.self) { Text(WatchTimeline.speedLabel($0)).tag($0) }
        }
    }
}

private extension Binding where Value == AppAccentColor {
    var watchPickerColor: Binding<Color> {
        Binding<Color>(get: { wrappedValue.watchColor }, set: { color in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) else { return }
            func channel(_ value: CGFloat) -> Double { Double(Swift.min(1, Swift.max(0, value))) }
            wrappedValue = .init(red: channel(r), green: channel(g), blue: channel(b))
        })
    }
}

private struct WatchSeekSettingsView: View {
    @Binding var style: WatchSeekStyle
    @State private var time: Double = 82

    var body: some View {
        Form {
            Section {
                VStack(spacing: 0) {
                    HStack {
                        Text(WatchTimeline.timeLabel(time))
                        Spacer()
                        Text("3:00")
                    }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    GeometryReader { frame in
                        WatchSeekTrack(style: style, position: time, duration: 180, chapterStarts: [34, 87, 139])
                            .contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 0).onChanged {
                                time = 180 * min(1, max(0, $0.location.x / max(1, frame.size.width)))
                            })
                    }.frame(height: 44)
                }
                .padding(.top, 8)
                .accessibilityElement(children: .ignore).accessibilityLabel("Seek bar preview")
                .accessibilityValue(WatchTimeline.timeLabel(time))
                .accessibilityAdjustableAction { direction in time = min(180, max(0, time + (direction == .increment ? 10 : -10))) }
            } header: { Text("Try it here") }
            Section {
                ColorPicker("Played color", selection: $style.color.watchPickerColor, supportsOpacity: false)
                    .accessibilityIdentifier("watch.seekColor").id("Played color")
                sizeControl("Thumb size", $style.diameter, 0...24, id: "watch.seekThumb")
                sizeControl("Bar thickness", $style.thickness, 2...8, id: "watch.seekThickness")
                Toggle("Chapter breaks", isOn: $style.chapters).accessibilityIdentifier("watch.seekChapters")
                    .id("Chapter breaks")
            } footer: {
                Text(WatchSettingsSearch.seek)
            }
            Button("Restore seek bar defaults") { style = WatchSeekStyle() }.id("Restore seek bar defaults")
        }.navigationTitle("Seek bar").navigationBarTitleDisplayMode(.inline)
    }

    private func sizeControl(_ label: String, _ value: Binding<Double>, _ limits: ClosedRange<Double>, id: String) -> some View {
        VStack(spacing: 4) {
            LabeledContent(label, value: value.wrappedValue == 0 ? "Hidden" : "\(Int(value.wrappedValue)) pt")
            Slider(value: value, in: limits, step: 1)
                .tint(style.color.watchColor)
                .accessibilityLabel(label)
                .accessibilityValue("\(Int(value.wrappedValue)) points")
                .accessibilityIdentifier(id)
        }.padding(.vertical, 5).id(label)
    }
}

struct WatchSponsorSettingsView: View {
    @Binding var settings: WatchSponsorSettings
    @EnvironmentObject private var library: WatchLibrary

    private var example: [WatchSegment] {
        var preview = settings
        preview.enabled = true
        return Self.sample(settings: preview, duration: 100)
    }

    var body: some View {
        Form {
            Section {
                Toggle("SponsorBlock", isOn: $settings.enabled).accessibilityIdentifier("watch.sponsorDefault")
                WatchSeekTrack(style: library.playback.seek, position: 22, duration: 100, marks: example)
                    .frame(height: 30).accessibilityElement(children: .ignore).accessibilityLabel("Example segment colors")
            } footer: {
                Text(WatchSettingsSearch.sponsorHelp)
            }
            Section {
                ForEach(SponsorBlockCategory.allCases) { category in
                    HStack(spacing: 12) {
                        ColorPicker("\(category.watchTitle) color", selection: $settings[category].color.watchPickerColor,
                                    supportsOpacity: false)
                            .labelsHidden().accessibilityLabel("\(category.watchTitle) color")
                            .accessibilityIdentifier("watch.color.\(category.rawValue)")
                        Picker(category.watchTitle, selection: $settings[category].mode) {
                            ForEach(category.watchModes, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                        }
                        .accessibilityIdentifier("watch.rule.\(category.rawValue)")
                    }.id(category.watchTitle)
                }
            } header: { Text("Category colors and actions") } footer: {
                Text(WatchSettingsSearch.categoryHelp)
            }.id("Category colors and actions")
            Button("Restore category defaults") { settings.resetRules() }.id("Restore category defaults")
        }.navigationTitle("SponsorBlock").navigationBarTitleDisplayMode(.inline)
    }

    /// The interactive example and offline player use the same timings and validation.
    static func sample(settings: WatchSponsorSettings, duration: Double) -> [WatchSegment] {
        let values: [(SponsorBlockCategory, Double, Double)] = [
            (.hook, 0.5, 3.5), (.intro, 5, 10), (.sponsor, 18, 29), (.preview, 31, 37),
            (.highlight, 44, 44), (.interaction, 52, 56), (.filler, 63, 69), (.selfPromotion, 77, 84), (.outro, 90, 97)
        ]
        let segments = values.map { category, start, end in
            SponsorBlockSegment(segmentID: category.rawValue, category: category, startSeconds: duration * start / 100,
                endSeconds: duration * end / 100, description: nil, submittedVideoDuration: duration,
                serverAction: category == .highlight ? .pointOfInterest : .skip, votes: 1, isLocked: false)
        }
        return WatchTimeline.markers(segments, duration: duration, settings: settings)
    }
}
