import AVKit
import Combine
import MediaPlayer
import SwiftUI

struct WatchMoviePreferences: DynamicProperty {
    @AppStorage("watch.systemPiP") var systemPiP = true
    @AppStorage("watch.lockScreen") private var lockScreen = true
    @AppStorage("watch.automaticPiP") private var automaticPiP = true
    @AppStorage("watch.backgroundAudio") private var backgroundAudio = false

    var policy: WatchBackgroundPolicy {
        WatchBackgroundPolicy(pip: systemPiP, automatic: automaticPiP, audio: backgroundAudio, lockScreen: lockScreen)
    }

    @MainActor static func requestOrientation(expanded enabled: Bool, wide: Bool) {
        guard UIDevice.current.userInterfaceIdiom == .phone, enabled != wide,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive && $0.keyWindow != nil }) else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: enabled ? .landscape : .portrait)) { _ in }
    }
}

enum WatchMovieArtwork: Equatable {
    case online
    case download(UIImage?)
}

/// Only used by an opened long-form movie. Shorts, posters, feed previews and
/// the embedded player never acquire a background audio session.
struct WatchBackgroundPolicy: Equatable {
    var pip = true
    var automatic = true
    var audio = false
    var lockScreen = true

    var automaticPicture: Bool { pip && automatic }
    func needsPictureController(manual: Bool, covered: Bool) -> Bool {
        pip && !covered && (automatic || manual)
    }

    func playerPolicy(pictureActive: Bool) -> AVPlayerAudiovisualBackgroundPlaybackPolicy {
        if pip && pictureActive { return .automatic }
        if audio { return .continuesIfPossible }
        if automaticPicture { return .automatic }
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
    private var transition: Task<Void, Never>?
    private var release: Task<Void, Never>?
    private var pausedOwner: UUID?
    private var resetObservation: AnyCancellable?
    private var generation: UInt = 0
    let mediaResets = PassthroughSubject<Void, Never>()
    private let releaseDelay: Duration
    private let pauseDelay: Duration
    private let setActive: @Sendable (Bool) async throws -> Void

    init(releaseDelay: Duration = .milliseconds(350), pauseDelay: Duration = .seconds(12),
         notifications: NotificationCenter = .default,
         setActive: @escaping @Sendable (Bool) async throws -> Void = apply) {
        self.releaseDelay = releaseDelay
        self.pauseDelay = pauseDelay
        self.setActive = setActive
        resetObservation = notifications.publisher(for: AVAudioSession.mediaServicesWereResetNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                invalidate()
                mediaResets.send()
            }
    }

    /// The old activation and its category belong to the previous media
    /// server. A player error can arrive before the system notification.
    func invalidate(owner id: UUID? = nil) {
        guard id == nil || owner == nil || owner == id else { return }
        generation &+= 1
        release?.cancel()
        release = nil
        pausedOwner = nil
        active = false
        owner = nil
    }

    func request(_ id: UUID, playing: Bool, pausedInPlace: Bool = false) {
        if playing {
            release?.cancel()
            release = nil
            pausedOwner = nil
            owner = id
            reconcile()
        } else if owner == id || (pausedOwner == id && !pausedInPlace) {
            owner = nil
            // Hold the route briefly after a deliberate pause. A new owner
            // can claim it immediately. Covering, closing or backgrounding
            // this page restores the usual short release interval.
            pausedOwner = pausedInPlace ? id : nil
            let delay = pausedInPlace ? pauseDelay : releaseDelay
            release?.cancel()
            release = Task { [weak self] in
                do { try await Task.sleep(for: delay) } catch { return }
                guard let self, !Task.isCancelled, owner == nil else { return }
                release = nil
                pausedOwner = nil
                reconcile()
            }
        }
    }

    /// A released swipe can reuse an active session synchronously. Never
    /// interrupt a different owner or race an activation or deactivation.
    func claimWarmSession(_ id: UUID) -> Bool {
        guard active, owner == nil, transition == nil else { return false }
        request(id, playing: true)
        return true
    }

    /// If iOS is already deactivating the previous session, wait for the
    /// matching activation before sending the first samples of a new item.
    func prepareToPlay(_ id: UUID) async -> Bool {
        guard !Task.isCancelled else { return false }
        request(id, playing: true)
        await transition?.value
        if !active, !Task.isCancelled, owner == id {
            // iOS may briefly refuse activation as the prior route closes.
            // Try once more while the new player is still paused.
            reconcile()
            await transition?.value
        }
        return !Task.isCancelled && active && owner == id
    }

    private func reconcile() {
        guard transition == nil, active != (owner != nil) else { return }
        transition = Task {
            defer { transition = nil }
            while active != (owner != nil) {
                let requested = owner
                let attempt = generation
                if requested == nil && release != nil { return }
                do {
                    try await setActive(requested != nil)
                    guard attempt == generation else { continue }
                    active = requested != nil
                } catch {
                    guard attempt == generation else { continue }
                    // Let the next playback event retry after an interruption.
                    active = false
                    if requested == owner { break }
                }
            }
        }
    }

    private enum SessionError: Error { case activationDenied }

    @concurrent private nonisolated static func apply(_ enabled: Bool) async throws {
        let session = AVAudioSession.sharedInstance()
        if enabled { try session.setCategory(.playback, mode: .moviePlayback) }
        if #available(iOS 27.0, *) {
            if enabled {
                guard try await session.activate(options: []) else { throw SessionError.activationDenied }
            } else {
                _ = try await session.deactivate(options: [.notifyOthersOnDeactivation])
            }
        } else {
            try session.setActive(enabled, options: enabled ? [] : [.notifyOthersOnDeactivation])
        }
    }
}

/// One session accompanies one native movie through inline, landscape, docked
/// and system Picture in Picture. It never owns the player after dismissal.
@MainActor
final class WatchMovieSession: NSObject, ObservableObject, @MainActor AVPictureInPictureControllerDelegate {
    // One in-memory route for this movie, never another decoder or a
    // history record. Switching players is not a request for a new URL.
    private var nativeRoute: WatchPlaybackStart?
    private var returnUntil: ContinuousClock.Instant?

    func usingNativeRoute(_ start: WatchPlaybackStart) {
        nativeRoute = start
        returnUntil = nil
    }

    func switchToWeb(working: Bool, now: ContinuousClock.Instant = .now) {
        if !working { nativeRoute = nil }
        returnUntil = nativeRoute == nil ? nil : now.advanced(by: .seconds(120))
    }

    func takeNativeReturn(for id: String, now: ContinuousClock.Instant = .now) -> WatchPlaybackStart? {
        defer { nativeRoute = nil; returnUntil = nil }
        guard let returnUntil, now < returnUntil, let nativeRoute, nativeRoute.valid(for: id),
              !nativeRoute.sources.isEmpty else { return nil }
        return nativeRoute
    }

    @Published private var controllerReady = false
    #if DEBUG
    private(set) var pictureStarts = 0
    #endif
    var canStart: Bool {
        guard policy.pip, !playbackIsCovered, !starting, !inPicture else { return false }
        if controller != nil { return controllerReady }
        return !policy.automatic && layer?.player != nil && playback?.ready == true &&
            AVPictureInPictureController.isPictureInPictureSupported()
    }
    @Published private(set) var inPicture = false
    @Published private(set) var restoreCount = 0
    private weak var layer: AVPlayerLayer?
    private weak var playback: YouTubePlayback?
    private var controller: AVPictureInPictureController?
    private var observation: NSKeyValueObservation?
    private var nowPlaying: MPNowPlayingSession?
    private var commandOwner: UUID?
    private var commands = [(MPRemoteCommand, Any)]()
    private var policy = WatchBackgroundPolicy()
    private var title = ""
    private var artist = ""
    private var artwork: MPMediaItemArtwork?
    private var artworkID: String?
    private var artworkTask: Task<Void, Never>?
    private var background = false
    private var starting = false
    private var restoring = false
    private var manualPicture = false
    private var waitingForPicture = false
    private var returningToApp = false
    private var grace: Task<Void, Never>?
    private var manualTimeout: Task<Void, Never>?

    func attach(_ movie: AVPlayerLayer) {
        guard layer !== movie else { return }
        layer = movie
        applyPolicy()
        // Prepared players can become ready before SwiftUI mounts the layer.
        if let playback { updateAudio(playing: playback.playing) }
    }

    func detach(_ movie: AVPlayerLayer) {
        guard layer === movie else { return }
        finish()
        layer = nil
    }

    func configure(_ policy: WatchBackgroundPolicy, playback: YouTubePlayback, video: WatchVideo,
                   source: WatchMovieArtwork = .online) {
        self.playback = playback
        self.policy = policy
        playback.allowBackgroundAudio = policy.audio
        title = video.title
        artist = video.byline
        let id = policy.lockScreen ? video.id : nil
        if case .download(let image) = source {
            artworkTask?.cancel()
            artworkID = nil
            artwork = policy.lockScreen ? image.map(Self.lockScreenArtwork) : nil
        } else if artworkID != id {
            artworkTask?.cancel()
            artwork = nil
            artworkID = id
            if let id {
                artworkTask = Task { [weak self] in
                    guard let image = await WatchArtwork.image(for: video),
                          !Task.isCancelled, let self, artworkID == id else { return }
                    artwork = Self.lockScreenArtwork(image)
                    updateAudio(playing: playback.playing)
                }
            }
        }
        applyPolicy()
        updateAudio(playing: playback.playing)
    }

    // MediaPlayer requests JPEGs on its own queue, including after the player
    // has gone away. Only capture the immutable image, never the UI actor.
    nonisolated static func lockScreenArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
    }

    private func applyPolicy() {
        guard let layer, let player = layer.player else { return }
        player.audiovisualBackgroundPlaybackPolicy = policy.playerPolicy(pictureActive: inPicture || starting || manualPicture)
        // A player that occupies the scene can still enter PiP when only
        // automatic *inline* PiP is disabled. Arm a manual-only session on tap.
        if !policy.needsPictureController(manual: manualPicture, covered: playbackIsCovered) {
            if controller != nil { releasePicture() }
        } else if controller == nil, AVPictureInPictureController.isPictureInPictureSupported(),
                  let pip = AVPictureInPictureController(playerLayer: layer) {
            controller = pip
            pip.delegate = self
            observation = pip.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { @Sendable [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self, let controller else { return }
                    let ready = controller.isPictureInPicturePossible
                    if controllerReady != ready { controllerReady = ready }
                    if ready && waitingForPicture { startManualPictureIfReady() }
                }
            }
        }
        controller?.canStartPictureInPictureAutomaticallyFromInline = policy.automaticPicture
    }

    private var playbackIsCovered: Bool { playback?.covered == true }

    func updateAudio(playing: Bool) {
        guard let player = layer?.player else { return }
        playback?.pictureActive = starting || inPicture
        if policy.lockScreen && !playbackIsCovered {
            if nowPlaying == nil, playing { registerRemoteControls(player) }
            if let nowPlaying {
                var info: [String: Any] = [MPMediaItemPropertyTitle: title, MPMediaItemPropertyArtist: artist]
                info[MPMediaItemPropertyArtwork] = artwork
                player.currentItem?.nowPlayingInfo = info
                if playing && !nowPlaying.isActive { nowPlaying.becomeActiveIfPossible(completion: nil) }
            }
        } else { releaseRemoteControls() }
    }

    func setBackground(_ value: Bool) {
        background = value
        if value && manualTimeout != nil { cancelPendingPicture() }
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

    // AVKit may report a newly attached layer as possible one or more frames
    // before its window can open. Attach on tap, start after the sheet closes.
    func preparePicture() {
        guard canStart, !manualPicture, !background else { return }
        manualPicture = true
        applyPolicy()
        guard controller != nil else { cancelPendingPicture(); return }
        // AVKit can ignore a start without sending a failure callback. Never
        // leave a manual-only controller armed for a future background event.
        manualTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.cancelPendingPicture()
        }
    }

    func startRequestedPicture() {
        guard manualTimeout != nil else { return }
        waitingForPicture = true
        startManualPictureIfReady()
    }

    private func startManualPictureIfReady() {
        guard waitingForPicture, manualPicture, !starting, !inPicture, !background,
              let controller, controller.isPictureInPicturePossible else { return }
        waitingForPicture = false
        controller.startPictureInPicture()
    }

    private func clearPictureRequest() {
        waitingForPicture = false
        manualTimeout?.cancel()
        manualTimeout = nil
    }

    private func cancelPendingPicture() {
        clearPictureRequest()
        manualPicture = false
        applyPolicy()
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        clearPictureRequest()
        starting = true
        applyPolicy()
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        #if DEBUG
        pictureStarts += 1
        #endif
        starting = false
        inPicture = true
        updateAudio(playing: playback?.playing == true)
        if returningToApp { controller.stopPictureInPicture() }
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        clearPictureRequest()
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

    enum RemoteAction { case play, pause, toggle }

    /// A Now Playing card can outlive the media service that created the
    /// player. Route its commands to the current movie, including recovery.
    func handleRemote(_ action: RemoteAction) {
        guard policy.lockScreen, let playback, !playback.covered else { return }
        if action == .pause || (action == .toggle && (playback.playing || playback.awaitingRemoteStart)) {
            playback.record(.remotePause)
            playback.pause()
            return
        }
        guard !playback.playing, !playback.awaitingRemoteStart else { return }
        guard !background || policy.canContinue(pictureActive: inPicture) else {
            playback.record(.remoteBlocked)
            return
        }
        playback.remotePlay()
    }

    private func registerRemoteControls(_ player: AVPlayer) {
        let session = MPNowPlayingSession(players: [player])
        nowPlaying = session
        let owner = UUID()
        commandOwner = owner
        session.automaticallyPublishesNowPlayingInfo = true
        let center = session.remoteCommandCenter
        func install(_ command: MPRemoteCommand, _ action: @escaping @Sendable (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus) {
            command.isEnabled = true
            commands.append((command, command.addTarget(handler: action)))
        }
        func bind(_ command: MPRemoteCommand, to action: RemoteAction) {
            install(command) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.commandOwner == owner else { return }
                    self.handleRemote(action)
                }
                return .success
            }
        }
        bind(center.playCommand, to: .play)
        bind(center.pauseCommand, to: .pause)
        bind(center.togglePlayPauseCommand, to: .toggle)
        install(center.changePlaybackPositionCommand) { [weak self] event in
            guard let seek = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let time = seek.positionTime
            Task { @MainActor in
                guard let self, self.commandOwner == owner else { return }
                self.playback?.seek(time)
            }
            return .success
        }
    }

    private func releaseRemoteControls() {
        guard let nowPlaying else { return }
        commandOwner = nil
        for (command, target) in commands { command.removeTarget(target) }
        commands.removeAll()
        nowPlaying.automaticallyPublishesNowPlayingInfo = false
        nowPlaying.nowPlayingInfoCenter.nowPlayingInfo = nil
        layer?.player?.currentItem?.nowPlayingInfo = nil
        self.nowPlaying = nil
    }

    private func releasePicture() {
        clearPictureRequest()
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
        if controllerReady { controllerReady = false }
    }

    func finish() {
        artworkTask?.cancel()
        artworkTask = nil
        artworkID = nil
        artwork = nil
        grace?.cancel()
        grace = nil
        layer?.player?.pause()
        releasePicture()
        releaseRemoteControls()
        playback?.pictureActive = false
    }
}

/// The full player lives through layout changes. Background behavior follows
/// the *active* playback path, never a stale native controller after a player change.
struct WatchMovieLifecycle: ViewModifier {
    @Environment(\.scenePhase) private var phase
    @ObservedObject var movie: WatchMovieSession
    @ObservedObject var playback: YouTubePlayback
    let video: WatchVideo
    let policy: WatchBackgroundPolicy
    @Binding var minimized: Bool
    let embedded: Bool
    let save: () -> Void

    var source: WatchMovieArtwork = .online

    private var native: Bool { (source != .online || !video.identifiedShort) && !embedded && playback.native != nil }

    func body(content: Content) -> some View {
        content
            .environmentObject(movie)
            .onChange(of: native, initial: true) { _, enabled in
                if enabled { movie.configure(policy, playback: playback, video: video, source: source) }
                else { movie.finish() }
            }
            .onChange(of: policy) { _, value in
                if native { movie.configure(value, playback: playback, video: video, source: source) }
            }
            .onChange(of: video) { _, value in
                if native { movie.configure(policy, playback: playback, video: value, source: source) }
            }
            .onChange(of: source) { _, value in
                if native { movie.configure(policy, playback: playback, video: video, source: value) }
            }
            .onChange(of: playback.covered) { _, _ in
                if native { movie.configure(policy, playback: playback, video: video, source: source) }
            }
            .onChange(of: playback.playing) { _, playing in
                if native { movie.updateAudio(playing: playing) }
                else if phase == .background && playing { playback.pause() }
            }
            .onChange(of: movie.restoreCount) { _, _ in minimized = false }
            .onChange(of: phase) { _, newPhase in
                playback.sceneChanged(newPhase)
                if newPhase != .active { playback.hold(false) }
                if newPhase == .background {
                    save()
                    if native { movie.setBackground(true) } else { playback.pause() }
                } else if newPhase == .active { movie.setBackground(false) }
            }
    }
}
