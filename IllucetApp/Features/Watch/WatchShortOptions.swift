import SwiftUI

/// Shared by the player, the sheet and Watch settings. Each item has its
/// own default so adding a control doesn't change anyone's saved layout.
struct WatchShortLayout: DynamicProperty {
    @AppStorage("watch.short.like") var like = true
    @AppStorage("watch.short.comments") var comments = true
    @AppStorage("watch.short.save") var save = true
    @AppStorage("watch.short.download") var download = false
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
    @AppStorage("watch.short.mediaKeys") private var mediaKeys = false
    @AppStorage("watch.shortCaptions") private var showCaptions = false

    var body: some View {
        Form {
            Section {
                option("Like", layout.$like, "like")
                option("Comments", layout.$comments, "comments")
                option("Save", layout.$save, "save")
                option("Share", layout.$share, "share")
                option("Download", layout.$download, "download")
                option("Sound", layout.$sound, "sound")
                option("Captions", layout.$captions, "captions")
                option("Playback speed", layout.$speed, "speed")
            } header: { Text("Right side") }.id("Right side")
            Section("Bottom of the screen") {
                option("Channel", layout.$channel, "channel")
                option("Subscribe", layout.$subscribe, "subscribe")
                option("Title", layout.$title, "title")
                option("Progress bar", layout.$timeline, "timeline")
            }.id("Bottom of the screen")
            Section {
                Toggle("Show captions when available", isOn: $showCaptions)
                    .accessibilityIdentifier("watch.shortCaptionsDefault")
                    .id("Show captions when available")
                option("AirPods and media controls", $mediaKeys, "mediaKeys")
            } header: { Text("Playback") } footer: {
                Text(WatchSettingsSearch.shortMediaKeys)
            }.id("Playback")
        }
        .navigationTitle("Shorts controls").navigationBarTitleDisplayMode(.inline)
    }

    private func option(_ title: String, _ value: Binding<Bool>, _ key: String) -> some View {
        Toggle(title, isOn: value).accessibilityIdentifier("watch.shortControl.\(key)").id(title)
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
    @EnvironmentObject private var actions: WatchActions
    @ObservedObject var playback: YouTubePlayback
    let video: WatchVideo
    let describe: () -> Void
    let clear: () -> Void
    let perform: (@escaping () -> Void) -> Void
    var layout = WatchShortLayout()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Button("Description", systemImage: "text.alignleft") {
                        perform(describe)
                    }.accessibilityIdentifier("watch.shortDescription")
                    Button("Clear screen", systemImage: "arrow.down.left.and.arrow.up.right") { perform(clear) }
                        .accessibilityIdentifier("watch.shortClear")
                    trackOptions
                    if playback.ready { WatchShortSpeed(playback: playback) }
                    NavigationLink {
                        WatchShortControlsView()
                    } label: {
                        Label("Customize buttons", systemImage: "slider.horizontal.3")
                    }.accessibilityIdentifier("watch.shortCustomize")
                    Divider().padding(.vertical, 6)
                    WatchMenuItems(video: video, shortMenu: true, showDownload: !layout.download,
                                   shortSharePosition: layout.share ? nil : playback.position, perform: perform)
                    if !layout.comments {
                        Button("Comments", systemImage: "text.bubble") {
                            perform { actions.sheet = .discussion(video) }
                        }
                    }
                    if !layout.like {
                        Button(model.watchLibrary.engagement.ratings[video.id] == .like ? "Remove like" : "Like on YouTube",
                               systemImage: "heart") {
                            perform { actions.rate(.like, video: video, model: model) }
                        }.disabled(actions.writing)
                    }
                }
                .padding(.horizontal, 20).padding(.top, 19).padding(.bottom, 12)
                .buttonStyle(.plain).labelStyle(ShortOptionLabel())
                .foregroundStyle(.primary)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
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

struct WatchShortCleared: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = nextValue() || value }
}
