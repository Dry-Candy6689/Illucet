import SwiftUI

/// Shared by the player, the sheet and Watch settings. Each item has its
/// own default so adding a control doesn't change anyone's saved layout.
struct WatchShortLayout: DynamicProperty {
    @AppStorage("watch.short.like") var like = true
    @AppStorage("watch.short.comments") var comments = true
    @AppStorage("watch.short.save") var save = true
    @AppStorage("watch.short.share") var share = true
    @AppStorage("watch.short.sound") var sound = false
    @AppStorage("watch.short.captions") var captions = false
    @AppStorage("watch.short.speed") var speed = false
    @AppStorage("watch.short.channel") var channel = true
    @AppStorage("watch.short.subscribe") var subscribe = true
    @AppStorage("watch.short.title") var title = true
    @AppStorage("watch.short.timeline") var timeline = true

    var hasByline: Bool { channel || subscribe || title }
}

struct WatchShortControlsView: View {
    var layout = WatchShortLayout()
    @AppStorage("watch.shortCaptions") private var showCaptions = false

    var body: some View {
        Form {
            Section {
                option("Like", layout.$like, "like")
                option("Comments", layout.$comments, "comments")
                option("Save", layout.$save, "save")
                option("Share", layout.$share, "share")
                option("Sound", layout.$sound, "sound")
                option("Captions", layout.$captions, "captions")
                option("Playback speed", layout.$speed, "speed")
            } header: { Text("Right side") }
            Section("Bottom of the screen") {
                option("Channel", layout.$channel, "channel")
                option("Subscribe", layout.$subscribe, "subscribe")
                option("Title", layout.$title, "title")
                option("Progress bar", layout.$timeline, "timeline")
            }
            Section {
                Toggle("Show captions when available", isOn: $showCaptions)
                    .accessibilityIdentifier("watch.shortCaptionsDefault")
            } header: { Text("Playback") }
        }
        .navigationTitle("Shorts controls").navigationBarTitleDisplayMode(.inline)
    }

    private func option(_ title: String, _ value: Binding<Bool>, _ key: String) -> some View {
        Toggle(title, isOn: value).accessibilityIdentifier("watch.shortControl.\(key)")
    }
}

struct WatchShortSpeed: View {
    @ObservedObject var playback: YouTubePlayback
    var compact = false

    var body: some View {
        Menu {
            Picker("Playback speed", selection: Binding(get: { playback.rate }, set: playback.chooseSpeed)) {
                ForEach(playback.rates, id: \.self) { rate in Text(WatchTimeline.speedLabel(rate)).tag(rate) }
            }
        } label: {
            if compact {
                Text(WatchTimeline.speedLabel(playback.rate)).font(.subheadline.monospacedDigit().bold())
                    .frame(minWidth: 52, minHeight: 38)
                    .background(.black.opacity(0.32), in: Capsule())
                    .frame(minHeight: 44).contentShape(Rectangle())
            } else {
                Label {
                    HStack(spacing: 4) {
                        Text("Playback speed")
                        Text("· \(playback.rate == 1 ? "Normal" : WatchTimeline.speedLabel(playback.rate))")
                            .foregroundStyle(.secondary)
                    }
                } icon: { Image(systemName: "speedometer") }
            }
        }
        .accessibilityIdentifier("watch.rate").accessibilityLabel("Playback speed")
        .accessibilityValue(WatchTimeline.speedLabel(playback.rate))
    }
}

/// The label owns the whole touch area, including the space after its text.
private struct ShortOptionLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 16) {
            configuration.icon.font(.system(size: 21)).frame(width: 26)
            configuration.title
            Spacer(minLength: 0)
        }
        .frame(minHeight: 47)
        .contentShape(Rectangle())
    }
}

struct WatchShortOptions: View {
    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var actions: WatchActions
    @ObservedObject var playback: YouTubePlayback
    let video: WatchVideo
    let embedded: Bool
    let inFeed: Bool
    let describe: () -> Void
    let clear: () -> Void
    let close: () -> Void
    let perform: (@escaping () -> Void) -> Void
    @AppStorage("watch.shortReplayBeforeAutoscroll") private var resumeReplay = false
    var layout = WatchShortLayout()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Button("Description", systemImage: "text.alignleft") {
                        perform(describe)
                    }.accessibilityIdentifier("watch.shortDescription")
                    if !embedded {
                        Button("Clear screen", systemImage: "arrow.down.left.and.arrow.up.right") { perform(clear) }
                            .accessibilityIdentifier("watch.shortClear")
                    }
                    if inFeed {
                        Toggle(isOn: Binding(
                            get: { library.playback.shortEnd == .next },
                            set: { enabled in
                                if enabled { resumeReplay = library.playback.shortEnd == .replay }
                                library.playback.shortEnd = enabled ? .next : resumeReplay ? .replay : .stop
                            }
                        )) { Label("Autoscroll", systemImage: "play.circle") }
                        .accessibilityIdentifier("watch.shortAutoscroll")
                    }
                    if !embedded {
                        trackOptions
                    }
                    if playback.ready { WatchShortSpeed(playback: playback) }
                    NavigationLink {
                        WatchShortControlsView()
                    } label: {
                        Label("Customize buttons", systemImage: "slider.horizontal.3")
                    }.accessibilityIdentifier("watch.shortCustomize")
                    Button("Back to Flow", systemImage: "chevron.backward") { perform(close) }
                        .accessibilityIdentifier("watch.close")
                    Divider().padding(.vertical, 6)
                    WatchMenuItems(video: video, feedbackFirst: true, perform: perform)
                    Button("Play queue", systemImage: "text.line.first.and.arrowtriangle.forward") {
                        perform { actions.sheet = .queue }
                    }.accessibilityIdentifier("watch.playerQueue")
                    if !layout.comments {
                        Button("Comments", systemImage: "text.bubble") {
                            perform { actions.sheet = .discussion(video) }
                        }
                    }
                    if !layout.like {
                        Button(actions.ratings[video.id] == .like ? "Remove like" : "Like on YouTube",
                               systemImage: "heart") {
                            perform { actions.rate(.like, video: video, account: model.watchAccount) }
                        }.disabled(actions.writing)
                    }
                }
                .padding(.horizontal, 20).padding(.top, 19).padding(.bottom, 12)
                .buttonStyle(.plain).labelStyle(ShortOptionLabel())
                .foregroundStyle(.primary)
            }
            .scrollIndicators(.hidden)
            .toolbar(.hidden, for: .navigationBar)
        }
        .presentationDetents([.fraction(0.72), .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(22)
        .presentationBackground(Color(white: 0.13))
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var trackOptions: some View {
        Button {
            if let enabled = playback.captions {
                playback.setCaptions(!enabled)
            }
        } label: {
            valueRow("Captions", icon: playback.captions == true ? "captions.bubble.fill" : "captions.bubble",
                     value: playback.captions.map { $0 ? "On" : "Off" } ?? "Unavailable")
        }
        .disabled(playback.captions == nil)
        .accessibilityLabel("Captions").accessibilityIdentifier("watch.captions")
        .accessibilityValue(playback.captions.map { $0 ? "On" : "Off" } ?? "Unavailable")
        Button { playback.setMuted(!playback.muted) } label: {
            valueRow("Sound", icon: playback.muted ? "speaker.slash" : "speaker.wave.2", value: playback.muted ? "Off" : "On")
        }.disabled(!playback.ready)
        .accessibilityLabel(playback.muted ? "Unmute" : "Mute").accessibilityIdentifier("watch.shortSound")
        if playback.shortAudioTracks.count > 1 {
            Menu {
                ForEach(Array(playback.shortAudioTracks.enumerated()), id: \.offset) { index, name in
                    Button { playback.selectShortAudio(index) } label: {
                        if playback.shortAudioIndex == index { Label(name, systemImage: "checkmark") }
                        else { Text(name) }
                    }
                }
            } label: { Label("Audio track", systemImage: "waveform") }
        }
        if let maximum = playback.shortMaximum {
            Menu {
                Picker("Maximum quality", selection: Binding(get: { playback.shortQuality }, set: playback.selectShortQuality)) {
                    Text("Auto").tag(nil as Int?)
                    ForEach([360, 480, 720, 1080].filter { $0 <= maximum }, id: \.self) { size in
                        Text("Up to \(size)p").tag(Optional(size))
                    }
                }
            } label: {
                let current = playback.shortResolution.map { " (\($0)p)" } ?? ""
                valueRow("Quality", icon: "gearshape", value: playback.shortQuality.map { "Up to \($0)p" } ?? "Auto" + current)
            }.accessibilityIdentifier("watch.shortQuality")
        } else if let current = playback.shortResolution {
            valueRow("Quality", icon: "gearshape", value: "\(current)p")
        }
    }

    private func valueRow(_ title: String, icon: String, value: String) -> some View {
        Label {
            HStack(spacing: 4) {
                Text(title)
                Text("· \(value)").foregroundStyle(.secondary)
            }
        } icon: { Image(systemName: icon) }
    }
}

struct WatchShortDescription: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var navigation: WatchPresentation
    @ObservedObject var page: WatchVideoPage
    let video: WatchVideo
    var close: (() -> Void)?

    private func closePanel() {
        if let close { close() } else { dismiss() }
    }
    @State private var expanded = false
    @State private var fullTextHeight: CGFloat = 0
    @State private var shownTextHeight: CGFloat = 0

    private var details: WatchDetails? { page.value?.video.id == video.id ? page.value : nil }
    private var clip: WatchVideo { details?.enriched(video) ?? video }
    private var date: String? { WatchFormat.uploadDate(clip.publishedAt, format: .dateTime.month(.abbreviated).day()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                Text(clip.title).font(.title3.bold()).lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("watch.shortDescriptionTitle")
                Button {
                    closePanel()
                } label: {
                    Image(systemName: "xmark").font(.system(size: 21, weight: .regular))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Close description").accessibilityIdentifier("watch.closeDescription")
                .padding(.trailing, -10).padding(.top, -9)
            }
            .padding(.horizontal, 16).padding(.top, 28)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Button {
                        closePanel()
                        navigation.showChannel(clip)
                    } label: {
                        HStack(spacing: 9) {
                            WatchAvatar(name: clip.byline, avatarID: clip.avatarID, source: clip.channelPicture, size: 26)
                            Text(clip.creator ?? clip.byline).font(.subheadline.weight(.medium))
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.accessibilityIdentifier("watch.descriptionChannel")
                    if details?.likes != nil || clip.views != nil || date != nil {
                        HStack(spacing: 6) {
                            if let count = details?.likes { statistic(WatchFormat.compact(count), caption: "Likes") }
                            if let count = clip.views { statistic(WatchFormat.compact(count), caption: "Views") }
                            if let date, let year = WatchFormat.uploadDate(clip.publishedAt, format: .dateTime.year()) {
                                statistic(date, caption: year)
                            }
                        }
                    }
                    if let text = details?.description, !text.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            let description = Text(verbatim: text)
                            description.lineLimit(expanded ? nil : 6)
                                .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownTextHeight = $0 }
                                .background {
                                    description.fixedSize(horizontal: false, vertical: true)
                                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullTextHeight = $0 }
                                        .hidden().accessibilityHidden(true)
                                }
                            if expanded || fullTextHeight > shownTextHeight + 0.5 {
                                Button(expanded ? "Show less" : "More") { expanded.toggle() }
                                    .fontWeight(.bold).accessibilityIdentifier("watch.expandDescription")
                            }
                        }
                        .font(.body)
                        .padding(14).background(.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 15))
                    } else if page.loading {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        Text("No description available.").foregroundStyle(.secondary)
                    }
                    if let url = clip.url {
                        Link(destination: url) { Label("Open in YouTube", systemImage: "arrow.up.right.square") }
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
            }
        }
        .buttonStyle(.plain)
        .environment(\.colorScheme, .dark)
    }

    private func statistic(_ value: String, caption: String) -> some View {
        VStack(spacing: 3) {
            Text(value).font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.72)
            Text(caption).font(.subheadline).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity)
    }
}

struct WatchShortCleared: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = nextValue() || value }
}
