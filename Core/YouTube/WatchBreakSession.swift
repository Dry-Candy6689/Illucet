import Combine
import Foundation

/// Viewing time belongs to the app process. Only the user's preferences and
/// an explicit "quiet today" choice survive termination. No video IDs are needed.
@MainActor
final class WatchBreakSession: ObservableObject {
    enum Mode: String, CaseIterable, Codable, Sendable {
        case reminder, hideRecommendations
    }
    enum Status: Equatable {
        case counting, reminder, hidden, quietUntil(Date)
    }

    nonisolated static let intervals = [15, 30, 45, 60, 90, 120, 180, 240, 300, 360]
    @Published private(set) var status = Status.counting
    @Published var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            preferences.set(enabled, forKey: "watch.break.enabled")
            restart()
        }
    }
    @Published var minutes: Int {
        didSet {
            guard minutes != oldValue else { return }
            preferences.set(minutes, forKey: "watch.break.minutes")
            update()
        }
    }
    @Published var mode: Mode {
        didSet {
            preferences.set(mode.rawValue, forKey: "watch.break.mode")
            if status == .reminder || status == .hidden {
                status = mode == .reminder ? .reminder : .hidden
            }
        }
    }

    private let preferences: UserDefaults
    private let uptime: () -> TimeInterval
    private let date: () -> Date
    private var viewer: UUID?
    private var started: TimeInterval?
    private(set) var accumulated: TimeInterval = 0
    private var alarm: Task<Void, Never>?
    private var threshold: TimeInterval { TimeInterval(minutes * 60) }
    var blocksAutoplay: Bool { status == .hidden || status == .reminder }

    init(preferences: UserDefaults, uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         date: @escaping () -> Date = { Date() }) {
        self.preferences = preferences
        self.uptime = uptime
        self.date = date
        enabled = preferences.bool(forKey: "watch.break.enabled")
        let saved = preferences.integer(forKey: "watch.break.minutes")
        minutes = Self.intervals.contains(saved) ? saved : 180
        mode = Mode(rawValue: preferences.string(forKey: "watch.break.mode") ?? "") ?? .reminder
        if enabled, let until = preferences.object(forKey: "watch.break.quietUntil") as? Date, until > date() {
            status = .quietUntil(until)
            update()
        }
    }

    /// A late disappear from a previous player cannot stop a newly selected one.
    func watching(_ token: UUID, active: Bool) {
        if active {
            guard viewer != token else { return }
            viewer = token
        } else {
            guard viewer == token else { return }
            viewer = nil
        }
        update()
    }

    func restart() {
        accumulated = 0
        started = nil
        preferences.removeObject(forKey: "watch.break.quietUntil")
        status = .counting
        update()
    }

    func quietToday(calendar: Calendar = .current) {
        guard let end = calendar.dateInterval(of: .day, for: date())?.end else { return }
        accumulated = 0
        started = nil
        preferences.set(end, forKey: "watch.break.quietUntil")
        status = .quietUntil(end)
        update()
    }

    func hideRecommendations() {
        status = .hidden
        update()
    }

    /// Settle time on changes to visibility, playback or settings. Scrubs,
    /// SponsorBlock jumps, speed changes and wall-clock corrections add no time.
    func update() {
        alarm?.cancel()
        alarm = nil
        let now = uptime()
        if let started { accumulated += max(0, now - started) }
        started = nil
        guard enabled else { return }
        if case let .quietUntil(end) = status {
            let remaining = end.timeIntervalSince(date())
            if remaining > 0 { schedule(in: remaining); return }
            preferences.removeObject(forKey: "watch.break.quietUntil")
            status = .counting
        }
        guard status == .counting else { return }
        if accumulated >= threshold {
            status = mode == .reminder ? .reminder : .hidden
        } else if viewer != nil {
            started = now
            schedule(in: threshold - accumulated)
        }
    }

    private func schedule(in seconds: TimeInterval) {
        alarm = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.update()
        }
    }

    #if DEBUG
    func prepareUITest(hide: Bool) {
        enabled = true
        mode = hide ? .hideRecommendations : .reminder
        // Preload an almost-complete session. A real play event is still
        // required, and restarting from the reminder uses the full interval.
        accumulated = threshold - 4
    }
    #endif
}
