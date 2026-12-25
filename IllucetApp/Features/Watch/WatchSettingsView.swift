import SwiftUI

struct WatchSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var breaks: WatchBreakSession
    @ObservedObject var account: YouTubeAuthorization
    @AppStorage("watch.personalized") private var personalized = true
    @AppStorage("watch.inline") private var inline = WatchPreviewMode.wifi
    @AppStorage("watch.prepareQueue") private var prepareQueue = true
    @AppStorage("watch.prepareQueueCellular") private var cellularQueue = false
    @AppStorage("watch.shortsAhead") private var shortsAhead = 3
    @AppStorage("watch.searchPredictions") private var predictions = true
    @AppStorage("watch.searchHistory") private var searchHistory = true
    @AppStorage("watch.prepareUpcoming") private var prepareUpcoming = true
    @AppStorage("watch.prepareVideos") private var prepareVideos = true
    @AppStorage("watch.showShorts") private var showShorts = true
    @AppStorage("watch.hideFinished") private var hideFinished = true
    @AppStorage("watch.remember") private var remember = true
    @AppStorage("watch.includeSubscriptions") private var includeSubscriptions = true
    @AppStorage("watch.previewCaptions") private var previewCaptions = false
    @State private var connect = false
    @State private var confirmReset = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { connect = true } label: {
                        Label(account.channel?.title ?? "Connect YouTube", systemImage: "person.crop.circle")
                    }.accessibilityIdentifier("watch.settingsAccount")
                    NavigationLink {
                        WatchDownloadView(output: library.downloadOutput)
                    } label: {
                        LabeledContent("Download defaults", value: library.downloadOutput?.label ?? "Same as Download")
                    }.accessibilityIdentifier("watch.downloadDefaults")
                    NavigationLink {
                        Form {
                            Section {
                                Toggle("Original thumbnail", isOn: $library.offline.thumbnail)
                                Toggle("Video description", isOn: $library.offline.description)
                            }
                            Section {
                                Picker("Top comments", selection: $library.offline.top) {
                                    ForEach(WatchOfflineOptions.counts, id: \.self) { count in
                                        Text(count == 0 ? "Off" : String(count)).tag(count)
                                    }
                                }.accessibilityIdentifier("watch.offlineTop")
                                if library.offline.top > 0 {
                                    Picker("Replies per comment", selection: $library.offline.replies) {
                                        ForEach(WatchOfflineOptions.depths, id: \.self) { count in
                                            Text(count == 0 ? "None" : String(count)).tag(count)
                                        }
                                    }.accessibilityIdentifier("watch.offlineReplies")
                                }
                            } header: { Text("Offline discussion") } footer: {
                                Text("New Flow downloads save up to these limits when public comments are available. More replies use more data and can take longer.")
                            }
                        }.navigationTitle("Offline downloads")
                    } label: {
                        Label("Offline downloads", systemImage: "airplane")
                    }.accessibilityIdentifier("watch.offlineSettings")
                }
                Section {
                    NavigationLink {
                        List {
                            Section {
                                ForEach(WatchTopic.allCases, id: \.self) { item in
                                    Toggle(item.rawValue, isOn: Binding(
                                        get: { library.topics.contains(item) },
                                        set: { library.setTopic(item, enabled: $0) }
                                    )).disabled(library.topics.count == 1 && library.topics.contains(item))
                                }
                            } footer: { Text("Choose at least one topic. You can still search for anything or open a topic from the Flow menu.") }
                        }.navigationTitle("Feed topics").navigationBarTitleDisplayMode(.inline)
                    } label: {
                        LabeledContent("Feed topics", value: library.topics.count == WatchTopic.allCases.count ? "All" : String(library.topics.count))
                    }.accessibilityIdentifier("watch.feedTopics")
                    Toggle("Show Shorts", isOn: $showShorts).accessibilityIdentifier("watch.shorts")
                    if account.channel != nil { Toggle("Include subscriptions", isOn: $includeSubscriptions) }
                    Toggle("Hide finished videos", isOn: $hideFinished)
                        .disabled(!remember)
                        .accessibilityIdentifier("watch.hideFinished")
                    Toggle("Use history for recommendations", isOn: $personalized).disabled(!remember)
                    if !library.feedback.isEmpty {
                        Button("Reset hidden videos and channels") { confirmReset = true }
                    }
                    NavigationLink("Feed layout") { WatchFeedLayoutView() }.accessibilityIdentifier("watch.layout")
                } header: { Text("For you") } footer: {
                    Text("Hide finished videos keeps them out of Home and Shorts. You can still find them in Search and History.")
                }
                Section {
                    Toggle("Show estimated dislikes", isOn: $library.dislikeEstimates)
                        .accessibilityIdentifier("watch.dislikes")
                } footer: {
                    Text("Estimates appear only below the player. [Return YouTube Dislike](https://returnyoutubedislike.com) receives IDs for videos you open or download, including unlisted videos. Offline playback uses saved counts.")
                }
                Section {
                    Toggle("Prepare visible videos on Wi-Fi", isOn: $prepareVideos)
                        .accessibilityIdentifier("watch.prepareVideos")
                    Toggle("Buffer Shorts and suggestions on Wi-Fi", isOn: $prepareUpcoming)
                        .accessibilityIdentifier("watch.prepareUpcoming")
                    if prepareUpcoming {
                        Picker("Shorts ahead", selection: $shortsAhead) {
                            Text("One").tag(1)
                            Text("Up to two").tag(2)
                            Text("Up to three").tag(3)
                        }
                    }
                    Toggle("Buffer next queued video on Wi-Fi", isOn: $prepareQueue)
                        .accessibilityIdentifier("watch.prepareQueue")
                    Toggle("Buffer next queued video on cellular", isOn: $cellularQueue)
                        .accessibilityIdentifier("watch.prepareQueueCellular")
                    Picker("Play in feed", selection: $inline) {
                        ForEach(WatchPreviewMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.accessibilityIdentifier("watch.previews")
                    if inline != .off {
                        Toggle("Preview captions", isOn: $previewCaptions)
                            .accessibilityIdentifier("watch.previewCaptionsDefault")
                    }
                } header: { Text("Previews") } footer: {
                    Text("Flow prepares links even with previews off. Previews start muted. Fast Wi-Fi can buffer the start of extra Shorts. Choose one to save power and data. Cellular buffering uses mobile data. Low Power and Low Data Mode pause preparation and previews.")
                }
                Section {
                    Toggle("Search suggestions", isOn: $predictions)
                    Toggle("Save recent searches", isOn: $searchHistory)
                    if !library.recentSearches.isEmpty {
                        Button("Clear search history", role: .destructive) { library.forgetSearch() }
                    }
                } header: { Text("Search") } footer: {
                    Text("Suggestions send search text to Google as you type. Recent searches stay on this device in your current Flow profile.")
                }
                Section("Player") {
                    NavigationLink {
                        WatchPlaybackView(settings: $library.playback)
                    } label: {
                        Label("Speed and playback", systemImage: "speedometer")
                    }.accessibilityIdentifier("watch.playback")
                    NavigationLink {
                        WatchSeekSettingsView(style: $library.playback.seek)
                    } label: {
                        HStack {
                            Label("Seek bar", systemImage: "slider.horizontal.3")
                            Spacer()
                            WatchSeekTrack(style: library.playback.seek, position: 42, duration: 100)
                                .frame(width: 68, height: 26).accessibilityHidden(true)
                        }
                    }.accessibilityIdentifier("watch.seekSettings")
                    NavigationLink {
                        WatchSponsorSettingsView(settings: $library.playback.sponsors)
                    } label: {
                        LabeledContent {
                            Text(library.playback.sponsors.enabled ? "On" : "Off")
                        } label: { Label("SponsorBlock", systemImage: "shield.lefthalf.filled") }
                    }.accessibilityIdentifier("watch.sponsorSettings")
                    NavigationLink {
                        WatchBreakSettingsView()
                    } label: {
                        LabeledContent {
                            Text(breaks.enabled ? WatchBreakSettingsView.label(breaks.minutes) : "Off")
                        } label: { Label("Take a break", systemImage: "cup.and.saucer") }
                    }.accessibilityIdentifier("watch.breakSettings")
                    NavigationLink {
                        WatchPlayerGesturesView()
                    } label: {
                        Label("Full screen and gestures", systemImage: "arrow.up.left.and.arrow.down.right")
                    }.accessibilityIdentifier("watch.gestures")
                    NavigationLink {
                        WatchShortControlsView()
                    } label: {
                        Label { Text("Shorts controls") } icon: { WatchShortsIcon(size: 21) }
                    }.accessibilityIdentifier("watch.shortControls")
                    NavigationLink {
                        WatchBackgroundView()
                    } label: {
                        Label("Picture in Picture and audio", systemImage: "pip")
                    }.accessibilityIdentifier("watch.background")
                }
                Section {
                    NavigationLink {
                        WatchHistorySettingsView(account: account)
                    } label: {
                        LabeledContent {
                            Text(remember ? library.watchedIDs.count.formatted() : "Off")
                        } label: { Label("History", systemImage: "clock.arrow.circlepath") }
                    }.accessibilityIdentifier("watch.historySettings")
                } footer: {
                    Text("Manage, export or import history for this Flow profile.")
                }
            }
            .navigationTitle("Flow settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $connect) { YouTubeConnectionView(account: account) }
            .confirmationDialog("Show hidden videos and channels again?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Reset", role: .destructive) { library.resetFeedback() }
            }
        }
    }
}

private struct WatchBackgroundView: View {
    @AppStorage("watch.pip") private var pip = true
    @AppStorage("watch.automaticPiP") private var automatic = true
    @AppStorage("watch.backgroundAudio") private var audio = false

    var body: some View {
        Form {
            Section {
                Toggle("Picture in Picture", isOn: $pip).accessibilityIdentifier("watch.pip")
                Toggle("Start when leaving Illucet", isOn: $automatic)
                    .disabled(!pip).accessibilityIdentifier("watch.automaticPiP")
            } footer: {
                Text("Swipe down on the video page or tap Home to keep watching in a movable player. iOS can also show the video over other apps if automatic Picture in Picture is enabled in iOS Settings.")
            }
            Section {
                Toggle("Keep playing audio when locked", isOn: $audio)
                    .accessibilityIdentifier("watch.backgroundAudio")
            } footer: {
                Text("Keep listening when your screen locks or you switch apps without Picture in Picture. This applies to videos in Illucet’s player. Shorts, feed previews and the embedded YouTube player pause in the background.")
            }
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
            } header: { Text("Opening a video") }
            Section {
                Toggle("Show title and channel", isOn: $title)
                    .disabled(minimal).accessibilityIdentifier("watch.fullScreenTitle")
                Toggle("Show More videos", isOn: $moreVideos)
                    .disabled(minimal).accessibilityIdentifier("watch.fullScreenMoreVideos")
                Toggle("Only playback buttons", isOn: $minimal)
                    .accessibilityIdentifier("watch.minimalControls")
            } header: { Text("Full screen") } footer: {
                Text("**Only playback buttons** shows previous, play or pause, and next when you tap the video.")
            }
            Section {
                Toggle("Two-finger tap to play or pause", isOn: $twoFinger)
                    .accessibilityIdentifier("watch.twoFingerPause")
            } header: { Text("Gestures") } footer: {
                Text("Swipe up on a video to enter full screen. Swipe down to exit full screen. Double-tap either side to jump. Hold to speed up.")
            }
        }.navigationTitle("Full screen and gestures").navigationBarTitleDisplayMode(.inline)
    }
}

private struct WatchDownloadView: View {
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var model: IllucetAppModel
    @State private var follow: Bool
    @State private var options: WatchDownloadOptions

    init(output: WatchDownloadOptions?) {
        _follow = State(initialValue: output == nil)
        _options = State(initialValue: output ?? WatchDownloadOptions())
    }

    var body: some View {
        Form {
            Section {
                Toggle("Use Download defaults", isOn: $follow)
                    .accessibilityIdentifier("watch.followDownload")
                if follow {
                    LabeledContent("Current output", value: model.watchDownloadPreset.qualityLabel)
                }
            } footer: {
                if follow { Text("Turn this off to pick a quality and format just for Flow.") }
            }
            if !follow {
                Section {
                    if !options.audioOnly {
                        Picker("Quality", selection: $options.maximumResolution) {
                            Text("Best available").tag(Int?.none)
                            ForEach(WatchDownloadOptions.resolutions.reversed(), id: \.self) { height in
                                Text(String(height) + "p").tag(Int?.some(height))
                            }
                        }.accessibilityIdentifier("watch.quality")
                    }
                    Picker("Format", selection: $options.container) {
                        ForEach(WatchDownloadOptions.formats) { format in
                            Text(format.rawValue).tag(format)
                        }
                    }.accessibilityIdentifier("watch.format")
                } header: { Text("Flow downloads") } footer: {
                    let destination = options.configuration(using: model.settings.configuration()).destination
                    Text(options.audioOnly
                        ? "Audio only. Destination is \(destination.rawValue)."
                        : "Uses the best available quality up to your choice. Destination is \(destination.rawValue).")
                }
            }
            Section {
                Toggle("Remove skipped segments", isOn: $library.removeSkippedSegments)
                    .accessibilityIdentifier("watch.downloadSponsorBlock")
                if library.removeSkippedSegments {
                    let names = SponsorBlockCategory.allCases.filter { library.playback.sponsors[$0].mode == .skip }
                        .map(\.watchTitle)
                    Text(names.isEmpty ? "No categories set to Skip." : names.joined(separator: ", "))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } header: { Text("SponsorBlock") } footer: {
                Text("Only categories set to Skip in Flow’s SponsorBlock settings are cut from new files. Mark, Ask and Off leave the video intact. Cutting adds processing time.")
            }
        }
        .navigationTitle("Download defaults").navigationBarTitleDisplayMode(.inline)
        .onChange(of: follow) { _, value in library.setDownloadOutput(value ? nil : options) }
        .onChange(of: options) { _, value in if !follow { library.setDownloadOutput(value) } }
    }
}

private struct WatchFeedLayoutView: View {
    @AppStorage("watch.showOffline") private var showOffline = true
    @AppStorage("watch.showFeedActions") private var actions = true
    @AppStorage("watch.showFeedStats") private var stats = true
    @AppStorage("watch.showUpNext") private var upNext = true

    var body: some View {
        Form {
            Section {
                Toggle("Show offline button", isOn: $showOffline).accessibilityIdentifier("watch.showOffline")
                Toggle("View counts and dates", isOn: $stats)
                Toggle("Like, comment and save buttons", isOn: $actions)
                    .accessibilityIdentifier("watch.feedActions")
            } header: { Text("Video cards") } footer: {
                Text("The three-dot menu stays available on every video.")
            }
            Section("While watching") {
                Toggle("Show Up next", isOn: $upNext)
            }
        }.navigationTitle("Feed layout").navigationBarTitleDisplayMode(.inline)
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
                Text("Speeds you pick while watching carry over to the next video of that type. Reopening Illucet after quitting restores these defaults.")
            }
            Section {
                speedPicker("Press and hold", $settings.holdSpeed).accessibilityIdentifier("watch.holdSpeed")
                Toggle("Slide down to lock speed", isOn: $speedLock)
                    .accessibilityIdentifier("watch.speedLock")
                    .onChange(of: speedLock) { _, enabled in if !enabled { library.unlockSpeeds() } }
                Toggle("Show lock and unlock messages", isOn: $speedNotice)
                    .disabled(!speedLock).accessibilityIdentifier("watch.speedLockNoticeSetting")
            } header: { Text("Hold for speed") } footer: {
                Text("Hold, slide down and let go to lock or unlock. Slide back up before lifting to cancel. On Shorts, hold the top half.")
            }
            Section("Controls") {
                Picker("Double tap", selection: $settings.jump) {
                    ForEach(WatchPlaybackSettings.jumpIntervals, id: \.self) { value in
                        Text("\(value) seconds").tag(value)
                    }
                }.accessibilityIdentifier("watch.jumpSeconds")
                Toggle("Resume from history", isOn: $resume)
            }
            Section {
                Toggle("Show captions on long videos", isOn: $movieCaptions)
                    .accessibilityIdentifier("watch.movieCaptions")
                Toggle("Turn on at zero device volume", isOn: $captionsAtZero)
                    .accessibilityIdentifier("watch.captionsAtZero")
            } header: { Text("Captions") } footer: {
                Text("At zero volume, videos, Shorts and previews use available captions. Turning the volume up restores your previous choice.")
            }
            Section {
                Picker("After a Short", selection: $settings.shortEnd) {
                    ForEach(WatchShortEnd.allCases, id: \.self) { action in Text(action.rawValue).tag(action) }
                }.accessibilityIdentifier("watch.shortEnd")
                Toggle("Autoplay queue and playlists", isOn: $autoplayQueue)
                Toggle("Autoplay suggested videos", isOn: $autoplaySuggestions)
                    .accessibilityIdentifier("watch.autoplaySuggestions")
            } header: { Text("When a video ends") } footer: {
                Text("The full-screen switch follows your queue or playlist when one is active. Otherwise it controls suggested videos. Suggestions stop when Up next is hidden.")
            }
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
                    .accessibilityIdentifier("watch.seekColor")
                sizeControl("Thumb size", $style.diameter, 0...24, id: "watch.seekThumb")
                sizeControl("Bar thickness", $style.thickness, 2...8, id: "watch.seekThickness")
                Toggle("Chapter breaks", isOn: $style.chapters).accessibilityIdentifier("watch.seekChapters")
            } footer: {
                Text("Choose zero to hide the round handle. The touch area stays the same. Previews and Shorts use a thinner bar.")
            }
            Button("Restore seek bar defaults") { style = WatchSeekStyle() }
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
        }.padding(.vertical, 5)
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
                Text("When enabled, Flow sends the first four characters of the video ID hash to SponsorBlock. These rules apply to videos and Shorts. Downloads have separate rules.")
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
                    }
                }
            } header: { Text("Category colors and actions") } footer: {
                Text("Mark adds a colored range and chapter. Ask also offers a skip button. Skip jumps ahead automatically with Undo. Highlights mark a single moment.")
            }
            Button("Restore category defaults") { settings.resetRules() }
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
