import AVFoundation
import MediaPlayer

/// Only the active cell can receive commands. A preroll, an old page or a
/// covered movie must never handle the same press as the current Short.
@MainActor
final class WatchShortRemote {
    struct Neighbors: Equatable {
        var previous: String?
        var next: String?

        init(_ rows: [WatchVideo], current: String) {
            guard let index = rows.firstIndex(where: { $0.id == current }) else { return }
            if index > 0 { previous = rows[index - 1].id }
            if index + 1 < rows.count { next = rows[index + 1].id }
        }
    }

    enum Action: Sendable { case next, previous, play, pause, toggle }
    private weak var playback: YouTubePlayback?
    private weak var player: AVPlayer?
    private var session: MPNowPlayingSession?
    private var commands = [(MPRemoteCommand, Any)]()
    private var slide: ((String) -> Void)?
    private var neighbors: Neighbors

    init(playback: YouTubePlayback, player: AVPlayer, neighbors: Neighbors,
         slide: @escaping (String) -> Void) {
        self.playback = playback
        self.player = player
        self.neighbors = neighbors
        self.slide = slide
        let session = MPNowPlayingSession(players: [player])
        self.session = session
        // These controls are foreground only. Don't publish watch history,
        // titles or artwork to a car or the Lock Screen.
        session.automaticallyPublishesNowPlayingInfo = false
        let center = session.remoteCommandCenter
        func bind(_ command: MPRemoteCommand, _ action: Action) {
            command.isEnabled = true
            let token = command.addTarget { [weak self] _ in
                Task { @MainActor [weak self] in self?.handle(action) }
                return .success
            }
            commands.append((command, token))
        }
        bind(center.nextTrackCommand, .next)
        bind(center.previousTrackCommand, .previous)
        bind(center.playCommand, .play)
        bind(center.pauseCommand, .pause)
        bind(center.togglePlayPauseCommand, .toggle)
        update(neighbors)
        session.becomeActiveIfPossible(completion: nil)
    }

    func update(_ neighbors: Neighbors) {
        self.neighbors = neighbors
        session?.remoteCommandCenter.nextTrackCommand.isEnabled = neighbors.next != nil
        session?.remoteCommandCenter.previousTrackCommand.isEnabled = neighbors.previous != nil
    }

    func handle(_ action: Action) {
        guard session != nil, let player, let playback, playback.native === player,
              !playback.covered, playback.ready else { return }
        switch action {
        case .next: if let next = neighbors.next { slide?(next) }
        case .previous: if let previous = neighbors.previous { slide?(previous) }
        case .play: if !playback.playing { playback.playPause() }
        case .pause: playback.pause()
        case .toggle: playback.playPause()
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    var isActive: Bool { session?.isActive == true }
    #endif

    func stop() {
        for (command, token) in commands { command.removeTarget(token) }
        commands.removeAll()
        session = nil
        slide = nil
    }
}
