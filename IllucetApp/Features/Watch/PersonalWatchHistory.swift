import AVFoundation
import SwiftUI

/// Only mounted on the interactive online player, never the Home preview,
/// prefetch pool, downloader, offline player or embedded YouTube fallback.
struct PersonalWatchHistory: ViewModifier {
    let video: String
    let active: Bool
    let playback: YouTubePlayback
    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var library: WatchLibrary
    @Environment(\.scenePhase) private var phase
    @AppStorage("watch.remember") private var remember = true
    @State private var viewing: YouTubeViewing?

    private var home: YouTubeHome { model.youtubeHome }
    private var source: UUID? {
        guard remember, !model.fixtureMode, !library.incognito, library === model.watchLibrary else { return nil }
        return home.historyConnection
    }
    private var watching: Bool {
        guard active, phase == .active, !playback.covered, playback.hasPlayed, playback.ready,
              let player = playback.native, player.timeControlStatus == .playing, player.rate > 0,
              let item = player.currentItem, item.status == .readyToPlay,
              item.duration.seconds.isFinite, item.duration.seconds > 0 else { return false }
        return true
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: source) { _, _ in viewing = nil }
            .onChange(of: video) { _, _ in finish(); viewing = nil }
            .onChange(of: active && phase == .active && playback.playing && !playback.covered) { _, running in
                if !running { finish() }
            }
            .onChange(of: playback.position) { _, _ in
                guard let source, watching, let player = playback.native else { finish(); return }
                if viewing?.source != source || viewing?.video != video {
                    viewing = YouTubeViewing(source: source, video: video, length: playback.duration)
                }
                guard let viewing else { return }
                // Read the real playhead rather than the optimistic seek-bar position.
                if let part = viewing.clock.sample(position: player.currentTime().seconds, speed: Double(player.rate),
                                                   at: ProcessInfo.processInfo.systemUptime) {
                    home.record(part, for: viewing)
                }
            }
            .onDisappear { finish() }
    }

    private func finish() {
        guard let viewing, let part = viewing.clock.stop(), source == viewing.source else { return }
        home.record(part, for: viewing)
    }
}

struct PersonalHistoryControl: View {
    let home: YouTubeHome
    @AppStorage("watch.remember") private var remember = true
    @State private var failure = false

    var body: some View {
        if home.connection != nil {
            Toggle("Sync watch progress with YouTube", isOn: Binding(
                get: { remember && home.historyConnection != nil },
                set: { enabled in
                    do { try home.savePlays(enabled); failure = false }
                    catch { failure = true }
                }))
                .disabled(!remember)
                .accessibilityIdentifier("watch.saveYouTubePlays")
            Text(note).font(.footnote).foregroundStyle(.secondary)
                .accessibilityIdentifier("watch.saveYouTubePlaysInfo")
        }
    }

    private var note: String {
        if failure { return "Couldn’t save this choice. Try again after unlocking the device." }
        guard remember else { return "Turn on Remember watched videos to sync progress." }
        if home.historyConnection != nil && home.history.status == .unavailable {
            return "YouTube couldn’t confirm the last play. Your position is saved locally."
        }
        if home.historyConnection != nil && home.history.readFailed {
            return "Couldn’t load recent YouTube progress. Local positions are still available."
        }
        let name = home.identity?.handle ?? home.identity?.channel.title ?? "your YouTubeKit account"
        return "Resume videos in Flow or YouTube with \(name). Find Continue from YouTube in the Flow menu. New plays can affect recommendations. Previews, offline videos and past local history stay on this device."
    }
}
