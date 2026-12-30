import Foundation
import Observation

/// Compare AVPlayer movement to real elapsed time. A seek, a paused frame
/// or a prepared player isn't evidence that the interval was watched.
struct YouTubeViewingClock {
    private var start: Double?
    private var last: (position: Double, time: TimeInterval)?
    private var activeSeconds = 0.0
    private var eligible = false

    mutating func sample(position: Double, speed: Double, at time: TimeInterval) -> YouTubeWatchedPortion? {
        guard position.isFinite, position >= 0, speed.isFinite, speed > 0, time.isFinite,
              position < 7 * 86_400 else { return stop() }
        defer { last = (position, time) }
        guard let previous = last else { start = position; return nil }
        let delta = position - previous.position
        let seconds = time - previous.time
        guard delta > 0, seconds > 0, seconds <= 2.5,
              delta <= seconds * min(8, speed) + 0.32,
              seconds <= delta / max(0.1, speed) + 0.5 else {
            let partial = stop()
            start = position
            return partial
        }
        activeSeconds += min(seconds, delta / speed)
        guard activeSeconds >= (eligible ? 30 : 5), let start else { return nil }
        eligible = true
        self.start = position
        activeSeconds = 0
        return YouTubeWatchedPortion(start: start, end: position)
    }

    mutating func stop() -> YouTubeWatchedPortion? {
        defer { start = nil; last = nil; activeSeconds = 0 }
        guard eligible, let start, let last, last.position - start >= 0.25 else { return nil }
        return YouTubeWatchedPortion(start: start, end: last.position, finished: true)
    }
}

/// One viewing and playback nonce per actual foreground player.
@MainActor
final class YouTubeViewing {
    let id = UUID()
    let source: UUID
    let video: String
    let length: Double
    var clock = YouTubeViewingClock()
    fileprivate var waiting = [YouTubeWatchedPortion]()
    fileprivate var timing: YouTubeWatchTime?
    fileprivate var failed = false

    init(source: UUID, video: String, length: Double) {
        self.source = source
        self.video = video
        self.length = length
    }
}

/// Keep network activity off the playback path. No persistent queue, retries
/// of uncertain writes, importing of old plays or sharing across sign-ins.
@MainActor @Observable
final class YouTubeHistorySync {
    enum Status: Equatable {
        case idle, sending, sent, unavailable
    }
    private(set) var status = Status.idle
    private(set) var recent = YouTubeResume()
    private(set) var readFailed = false
    private var fetchedAt = Date.distantPast
    private struct Bookmark {
        let seconds: Double
        let since: Date
        var lastSeen: Date
    }
    private var observed = [String: Bookmark]()
    private var loading: Task<YouTubeResume, Error>?
    var reading: Bool { loading != nil }
    @ObservationIgnored private var tasks = [UUID: Task<Void, Never>]()

    func progress(for id: String, local: WatchRecord?) -> WatchRecord? {
        recent.progress(for: id, local: local, since: observed[id]?.since ?? fetchedAt)
    }

    func refresh(client: YouTubeHomeClient, session: HomeSession, force: Bool) async {
        guard session.savePlays == true, !Task.isCancelled, loading == nil,
              force || Date.now.timeIntervalSince(fetchedAt) >= 30 else { return }
        let started = Date.now
        let task = Task { try await client.resumePoints(session: session) }
        loading = task
        defer { if loading == task { loading = nil } }
        do {
            let snapshot = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard loading == task, !Task.isCancelled else { return }
            // An unchanged server timestamp must not undo a local restart,
            // including after returning from another app.
            // Keep a bounded set of time comparisons across a brief gap.
            // A missing card itself must disappear, including after deletion.
            var next = [String: Bookmark]()
            for row in snapshot.rows {
                let old = observed[row.id]
                let since = old?.seconds == row.seconds ? old?.since ?? started : started
                next[row.id] = Bookmark(seconds: row.seconds, since: since, lastSeen: started)
            }
            if next.count < 80 {
                for (id, old) in observed where next[id] == nil && started.timeIntervalSince(old.lastSeen) < 600 {
                    next[id] = old
                    if next.count == 80 { break }
                }
            }
            observed = next
            fetchedAt = started
            recent = snapshot
            readFailed = false
        } catch {
            guard loading == task, !Task.isCancelled else { return }
            readFailed = true
            recent = YouTubeResume()
        }
    }

    func cancel() {
        loading?.cancel()
        loading = nil
        recent = YouTubeResume()
        fetchedAt = .distantPast
        observed.removeAll()
        readFailed = false
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        status = .idle
    }

    func enqueue(_ portion: YouTubeWatchedPortion, viewing: YouTubeViewing,
                 client: YouTubeHomeClient, session: HomeSession) {
        guard !viewing.failed, session.id == viewing.source, session.savePlays == true,
              viewing.length.isFinite, portion.end <= viewing.length + 0.1,
              YouTubeIdentity.isVideo(viewing.video) else { return }
        // A stalled service must not turn repeated seeks into a growing queue.
        if viewing.waiting.count >= 3 { viewing.waiting.removeFirst() }
        viewing.waiting.append(portion)
        guard tasks[viewing.id] == nil else { return }
        guard tasks.count < 3 else {
            viewing.waiting.removeAll()
            status = .unavailable
            return
        }
        status = .sending
        tasks[viewing.id] = Task { [weak self] in
            defer { if !Task.isCancelled { self?.tasks[viewing.id] = nil } }
            do {
                while let part = viewing.waiting.first {
                    try Task.checkCancellation()
                    viewing.waiting.removeFirst()
                    let timing: YouTubeWatchTime
                    if let prior = viewing.timing {
                        timing = prior
                    } else {
                        timing = try await client.timing(for: viewing.video, length: viewing.length, session: session)
                        try Task.checkCancellation()
                        try await client.record(part, timing: timing, first: true, session: session)
                        viewing.timing = timing
                    }
                    try Task.checkCancellation()
                    try await client.record(part, timing: timing, first: false, session: session)
                }
                if !Task.isCancelled { self?.status = .sent }
            } catch {
                guard !Task.isCancelled else { return }
                viewing.waiting.removeAll()
                viewing.failed = true
                self?.status = .unavailable
            }
        }
    }
}
