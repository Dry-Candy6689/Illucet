import Combine
import Foundation

/// Only the opened player can append events. Neither storage nor the
/// clipboard accepts free-form text, asset identifiers, URLs or userInfo.
@MainActor
final class WatchPlaybackLog: ObservableObject {
    enum Kind: String, Codable { case movie, short, offline, embedded }
    enum State: String, Codable { case opening, playing, buffering, paused, ended }
    enum Preparation: String, Codable { case cold, resolving, resolved, buffering, buffered }

    /// The live clock belongs to a single player. Only the phase at entry and
    /// relative times can enter the report, even with concurrent players.
    struct Opening {
        let preparation: Preparation
        let selected: Bool
        let began: ContinuousClock.Instant

        func sample(_ event: Event, now: ContinuousClock.Instant = .now) -> Timing? {
            guard event == .open || event == .hls || event == .combined || event == .paired ||
                    event == .started || event.isFailure else { return nil }
            let elapsed = began.duration(to: now).components
            return Timing(preparation: event == .open ? preparation : nil, selected: selected,
                          milliseconds: max(0, elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000))
        }
    }

    struct Timing: Codable {
        let preparation: Preparation?
        let selected: Bool
        let milliseconds: Int64
    }
    enum Event: String, Codable {
        case open, hls, combined, paired, started, pause, play, seek, cover, reveal
        case inactive, background, active, pipStarted, pipStopped
        case retry, reconnect, alternate, waitingForPlay, rebuild
        case remotePlay, remotePause, remoteBlocked
        case mediaReset, seekTimeout
        case noStream, timeout, connectionLost, interrupted, stopped, unavailable
        case restricted, verification, rateLimited, externalOnly, embeddedError, gaveUp

        var isFailure: Bool {
            switch self {
            case .noStream, .timeout, .connectionLost, .interrupted, .stopped, .unavailable,
                 .restricted, .verification, .rateLimited, .externalOnly, .embeddedError, .gaveUp,
                 .mediaReset, .seekTimeout: true
            default: false
            }
        }
    }

    /// Restrict system errors to known numeric namespaces. A media error
    /// may contain sensitive request details even in its localized message.
    struct Failure: Codable {
        enum Domain: String, Codable { case av, network, media, system }
        let http: Int?
        let domain: Domain?
        let code: Int?

        init(status: Int?, error: Error?) {
            http = status.flatMap { (400...599).contains($0) ? $0 : nil }
            let error = error as NSError?
            domain = switch error?.domain {
            case "AVFoundationErrorDomain": .av
            case NSURLErrorDomain: .network
            case "CoreMediaErrorDomain": .media
            case NSOSStatusErrorDomain: .system
            default: nil
            }
            code = domain == nil ? nil : error?.code
        }
    }

    #if DEBUG
    private struct Entry: Codable {
        let number: Int
        let elapsed: Int?
        let kind: Kind
        let event: Event
        let state: State
        let position: Int
        let buffered: Int
        let failure: Failure?
        let timing: Timing?

        var text: String {
            let time = elapsed.map { "+\($0)s" } ?? "start"
            var line = "\(time) \(kind.rawValue) \(event.rawValue) \(state.rawValue) @\(position)s +\(buffered)s"
            if let timing {
                if let preparation = timing.preparation { line += " \(preparation.rawValue)" }
                line += " \(timing.selected ? "tap" : "open")+\(timing.milliseconds)ms"
            }
            if let http = failure?.http { line += " HTTP \(http)" }
            if let domain = failure?.domain, let code = failure?.code { line += " \(domain.rawValue) \(code)" }
            return line
        }
    }

    private struct Archive: Codable {
        var recent: [Entry] = []
        var lastFailure: [Entry] = []
    }

    private let preferences: UserDefaults
    private static let key = "watch.playbackLog.v1"
    static let limit = 80
    private var lastEvent: ContinuousClock.Instant?
    @Published private var archive: Archive?

    init(preferences: UserDefaults) {
        self.preferences = preferences
        if let data = preferences.data(forKey: Self.key) {
            archive = try? JSONDecoder().decode(Archive.self, from: data)
        }
    }

    var enabled: Bool { archive != nil }
    var isEmpty: Bool { archive?.recent.isEmpty != false }

    func setEnabled(_ value: Bool) {
        guard value != enabled else { return }
        lastEvent = nil
        archive = value ? Archive() : nil
        save()
    }

    func clear() {
        guard enabled else { return }
        archive = Archive()
        lastEvent = nil
        save()
    }

    func record(_ event: Event, kind: Kind, state: State, position: Double, bufferedUntil: Double,
                failure: Failure? = nil, timing: Timing? = nil) {
        guard var log = archive else { return }
        let now = ContinuousClock.now
        func seconds(_ value: Double) -> Int {
            value.isFinite ? Int(min(31_536_000, max(0, value))) : 0
        }
        let entry = Entry(number: (log.recent.last?.number ?? 0) &+ 1,
                          elapsed: lastEvent.map { Int($0.duration(to: now).components.seconds) },
                          kind: kind, event: event, state: state, position: seconds(position),
                          buffered: seconds(bufferedUntil - position), failure: failure, timing: timing)
        lastEvent = now
        log.recent.append(entry)
        if log.recent.count > Self.limit { log.recent.removeFirst(log.recent.count - Self.limit) }
        // Keep the last failure in reach even after a long successful session.
        if event.isFailure { log.lastFailure = Array(log.recent.suffix(12)) }
        archive = log
        save()
    }

    private func save() {
        guard let archive else { preferences.removeObject(forKey: Self.key); return }
        if let data = try? JSONEncoder().encode(archive) { preferences.set(data, forKey: Self.key) }
    }

    var report: String {
        guard let archive, let first = archive.recent.first else { return "" }
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap(Int.init) ?? 0
        var lines = ["Illucet Flow • build \(build) • iOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
                     "Gap • player • event • state • @position • +buffer"]
        if let last = archive.lastFailure.last, last.number < first.number {
            lines.append("Last failure")
            lines.append(contentsOf: archive.lastFailure.map(\.text))
            lines.append("Recent events")
        }
        lines.append(contentsOf: archive.recent.map(\.text))
        return lines.joined(separator: "\n")
    }
    #else
    // Release builds use the same player event types, without a recorder,
    // storage key or exportable report.
    private init() {}
    let enabled = false
    #endif
}
