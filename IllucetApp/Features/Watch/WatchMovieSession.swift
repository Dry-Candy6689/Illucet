import AVKit
import Combine
import MediaPlayer
import SwiftUI

/// Only used by an opened long-form movie. Shorts, posters, feed previews and
/// the embedded player never acquire a background audio session.
struct WatchBackgroundPolicy: Equatable {
    var pip = true
    var automatic = true
    var audio = false

    var automaticPicture: Bool { pip && automatic }

    func playerPolicy(pictureActive: Bool) -> AVPlayerAudiovisualBackgroundPlaybackPolicy {
        if audio { return .continuesIfPossible }
        if pip && (automatic || pictureActive) { return .automatic }
        return .pauses
    }

    func canContinue(pictureActive: Bool) -> Bool { audio || (pip && pictureActive) }
}

/// Coalesce rapid play, pause and next-video transitions. A stale dismissal
/// cannot deactivate the next movie's audio session. The iOS 26 synchronous
/// calls and the category change both run off the UI actor.
@MainActor
final class WatchMovieAudio {
    static let shared = WatchMovieAudio()
    private var owner: UUID?
    private var active = false
    private var changing = false
    private let setActive: @Sendable (Bool) async throws -> Void

    init(setActive: @escaping @Sendable (Bool) async throws -> Void = apply) {
        self.setActive = setActive
    }

    func request(_ id: UUID, playing: Bool) {
        if playing { owner = id }
        else if owner == id { owner = nil }
        guard !changing, active != (owner != nil) else { return }
        changing = true
        Task {
            defer { changing = false }
            while active != (owner != nil) {
                let requested = owner
                do {
                    try await setActive(requested != nil)
                    active = requested != nil
                } catch {
                    // Don't loop after an interruption. Retry on the next
                    // playback request, including a newer pending movie.
                    active = false
                    if requested == owner { break }
                }
            }
        }
    }

    @concurrent private nonisolated static func apply(_ enabled: Bool) async throws {
        let session = AVAudioSession.sharedInstance()
        if enabled { try session.setCategory(.playback, mode: .moviePlayback) }
        if #available(iOS 27.0, *) {
            if enabled { _ = try await session.activate(options: []) }
            else { _ = try await session.deactivate(options: [.notifyOthersOnDeactivation]) }
        } else {
            try session.setActive(enabled, options: enabled ? [] : [.notifyOthersOnDeactivation])
        }
    }
}

/// One session accompanies one native movie through inline, landscape, docked
/// and system Picture in Picture. It never owns the player after dismissal.
@MainActor
final class WatchMovieSession: NSObject, ObservableObject, @MainActor AVPictureInPictureControllerDelegate {
    @Published private(set) var canStart = false
    @Published private(set) var inPicture = false
    @Published private(set) var restoreCount = 0
    private weak var layer: AVPlayerLayer?
    private weak var playback: YouTubePlayback?
    private var controller: AVPictureInPictureController?
    private var observation: NSKeyValueObservation?
    private var nowPlaying: MPNowPlayingSession?
    private var commands = [(MPRemoteCommand, Any)]()
    private let audioOwner = UUID()
    private var policy = WatchBackgroundPolicy()
    private var title = ""
    private var artist = ""
    private var background = false
    private var starting = false
    private var restoring = false
    private var manualPicture = false
    private var returningToApp = false
    private var grace: Task<Void, Never>?

    func attach(_ movie: AVPlayerLayer) {
        guard layer !== movie else { return }
        layer = movie
        applyPolicy()
    }

    func detach(_ movie: AVPlayerLayer) {
        guard layer === movie else { return }
        finish()
        layer = nil
    }

    func configure(_ policy: WatchBackgroundPolicy, playback: YouTubePlayback, video: WatchVideo) {
        self.playback = playback
        self.policy = policy
        title = video.title
        artist = video.byline
        applyPolicy()
        updateAudio(playing: playback.playing)
    }

    private func applyPolicy() {
        guard let layer, let player = layer.player else { return }
        player.audiovisualBackgroundPlaybackPolicy = policy.playerPolicy(pictureActive: inPicture || starting)
        if !policy.pip {
            releasePicture()
        } else if controller == nil, AVPictureInPictureController.isPictureInPictureSupported(),
                  let pip = AVPictureInPictureController(playerLayer: layer) {
            controller = pip
            pip.delegate = self
            observation = pip.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    canStart = controller?.isPictureInPicturePossible == true
                }
            }
        }
        controller?.canStartPictureInPictureAutomaticallyFromInline = policy.automaticPicture
    }

    func updateAudio(playing: Bool) {
        guard let player = layer?.player else { return }
        WatchMovieAudio.shared.request(audioOwner, playing: playing || starting || inPicture)
        if policy.audio || inPicture {
            if nowPlaying == nil, playing { registerRemoteControls(player) }
            if let nowPlaying {
                player.currentItem?.nowPlayingInfo = [MPMediaItemPropertyTitle: title, MPMediaItemPropertyArtist: artist]
                if playing && !nowPlaying.isActive { nowPlaying.becomeActiveIfPossible(completion: nil) }
            }
        } else { releaseRemoteControls() }
    }

    func setBackground(_ value: Bool) {
        background = value
        grace?.cancel()
        // An automatic system window can stay above the app on iPadOS.
        // Reclaim its layer when we return, including a rapid app switch
        // while PiP is starting. Leave explicitly requested PiP alone.
        returningToApp = !value && !manualPicture && (inPicture || starting) && !restoring
        if returningToApp && inPicture { controller?.stopPictureInPicture() }
        guard value, let playback else { return }
        if policy.canContinue(pictureActive: inPicture) { return }
        guard policy.automaticPicture && controller != nil || starting else { playback.pause(); return }
        // iOS can deliver didEnterBackground just before its PiP delegate.
        // Never continue audio indefinitely if the automatic transition fails.
        grace = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
            self?.pauseIfNeeded()
        }
    }

    private func pauseIfNeeded() {
        if background && !policy.canContinue(pictureActive: inPicture) { playback?.pause() }
    }

    func startPicture() {
        guard !starting, !inPicture, policy.pip, controller?.isPictureInPicturePossible == true else { return }
        manualPicture = true
        controller?.startPictureInPicture()
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        starting = true
        applyPolicy()
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        starting = false
        inPicture = true
        updateAudio(playing: playback?.playing == true)
        if returningToApp { controller.stopPictureInPicture() }
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        starting = false
        manualPicture = false
        returningToApp = false
        inPicture = false
        applyPolicy()
        pauseIfNeeded()
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void) {
        restoring = true
        if !returningToApp { restoreCount &+= 1 }
        completion(layer != nil)
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        inPicture = false
        starting = false
        manualPicture = false
        returningToApp = false
        applyPolicy()
        if !restoring { pauseIfNeeded() }
        restoring = false
        updateAudio(playing: playback?.playing == true)
    }

    private func registerRemoteControls(_ player: AVPlayer) {
        let session = MPNowPlayingSession(players: [player])
        nowPlaying = session
        session.automaticallyPublishesNowPlayingInfo = true
        let center = session.remoteCommandCenter
        func install(_ command: MPRemoteCommand, _ action: @escaping @Sendable (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus) {
            command.isEnabled = true
            commands.append((command, command.addTarget(handler: action)))
        }
        install(center.playCommand) { [weak self] _ in
            Task { @MainActor in
                if let playback = self?.playback, !playback.playing { playback.playPause() }
            }
            return .success
        }
        install(center.pauseCommand) { [weak self] _ in
            Task { @MainActor in self?.playback?.pause() }
            return .success
        }
        install(center.togglePlayPauseCommand) { [weak self] _ in
            Task { @MainActor in self?.playback?.playPause() }
            return .success
        }
        install(center.changePlaybackPositionCommand) { [weak self] event in
            guard let seek = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let time = seek.positionTime
            Task { @MainActor in self?.playback?.seek(time) }
            return .success
        }
    }

    private func releaseRemoteControls() {
        guard let nowPlaying else { return }
        for (command, target) in commands { command.removeTarget(target) }
        commands.removeAll()
        nowPlaying.automaticallyPublishesNowPlayingInfo = false
        layer?.player?.currentItem?.nowPlayingInfo = nil
        self.nowPlaying = nil
    }

    private func releasePicture() {
        observation = nil
        controller?.delegate = nil
        controller?.canStartPictureInPictureAutomaticallyFromInline = false
        if inPicture || starting { controller?.stopPictureInPicture() }
        controller = nil
        starting = false
        restoring = false
        manualPicture = false
        returningToApp = false
        if inPicture { inPicture = false }
        if canStart { canStart = false }
    }

    func finish() {
        grace?.cancel()
        grace = nil
        layer?.player?.pause()
        releasePicture()
        releaseRemoteControls()
        WatchMovieAudio.shared.request(audioOwner, playing: false)
    }
}

/// The full player lives through layout changes. Background behavior follows
/// the *active* playback path, never a stale native controller after fallback.
struct WatchMovieLifecycle: ViewModifier {
    @Environment(\.scenePhase) private var phase
    @ObservedObject var movie: WatchMovieSession
    @ObservedObject var playback: YouTubePlayback
    let video: WatchVideo
    let policy: WatchBackgroundPolicy
    @Binding var minimized: Bool
    let embedded: Bool
    let save: () -> Void

    private var native: Bool { !video.identifiedShort && !embedded && playback.native != nil }

    func body(content: Content) -> some View {
        content
            .environmentObject(movie)
            .onChange(of: native, initial: true) { _, enabled in
                if enabled { movie.configure(policy, playback: playback, video: video) }
                else { movie.finish() }
            }
            .onChange(of: policy) { _, value in
                if native { movie.configure(value, playback: playback, video: video) }
            }
            .onChange(of: video) { _, value in
                if native { movie.configure(policy, playback: playback, video: value) }
            }
            .onChange(of: playback.playing) { _, playing in
                if native { movie.updateAudio(playing: playing) }
                else if phase == .background && playing { playback.pause() }
            }
            .onChange(of: movie.restoreCount) { _, _ in minimized = false }
            .onChange(of: phase) { _, newPhase in
                if newPhase != .active { playback.hold(false) }
                if newPhase == .background {
                    save()
                    if native { movie.setBackground(true) } else { playback.pause() }
                } else if newPhase == .active { movie.setBackground(false) }
            }
    }
}
