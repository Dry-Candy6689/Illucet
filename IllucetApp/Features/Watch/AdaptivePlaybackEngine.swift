import AVFoundation

/// Prepares the ordered cards from either feed. A prediction never writes watch history.
enum AdaptivePlaybackEngine {
    static let reserve = 512 * 1_048_576
    static let maxOpenings = 36
    // Reserve extra space for a recent page without making distant
    // items compete for the connection with visible cards.
    static let expandedOpenings = 48
    static let expandedCapacity = expandedOpenings + 12
    static let standbyCount = 4
    static let shortLead = 10
    static let openingSeconds = 3.0
    static let softLimit = 700_000_000
    static let expandedSoftLimit = 1_050_000_000

    /// A single, short-lived set of first-screen cards. Publishing counts,
    /// mounting a preview or paging down must not start another burst.
    struct HomeStart {
        enum State: String { case away, refreshing, visible }
        private var until: ContinuousClock.Instant?
        private var left: ContinuousClock.Instant?
        private var movies = Set<String>()
        private var clips = Set<String>()

        mutating func update(_ state: State, rows: [WatchVideo], columns: Int = 1, now: ContinuousClock.Instant = .now) {
            switch state {
            case .refreshing:
                self = .init()
                return
            case .away:
                if left == nil { left = now }
                return
            case .visible:
                if let left, left.duration(to: now) >= .seconds(30) { self = .init() }
                left = nil
            }
            guard !rows.isEmpty else { return }
            if until == nil { until = now.advanced(by: .seconds(6)) }
            guard let until, now < until else { return }
            // A partial Home response may publish movies before its shelf.
            // A phone's first row of Shorts needs all four remaining slots.
            let movieCount = WatchFeed.firstShelf
            for row in rows.prefix(WatchRequestQueue.homeLimit) {
                if movies.count + clips.count >= WatchRequestQueue.homeLimit { break }
                if row.identifiedShort {
                    if clips.count < standbyCount { clips.insert(row.id) }
                } else if movies.count < movieCount { movies.insert(row.id) }
            }
        }

        func contains(_ id: String, now: ContinuousClock.Instant = .now) -> Bool {
            guard left == nil, let until, now < until else { return false }
            return movies.contains(id) || clips.contains(id)
        }

        /// An ordinary queue or standby lookup between first-screen jobs
        /// would make the whole group wait for the ordinary reader limit.
        func prioritized(_ targets: [WatchVideo], visible: Set<String> = [],
                         now: ContinuousClock.Instant = .now) -> [WatchVideo] {
            // Always follow the new viewport, even during the launch burst.
            let onScreen = targets.filter { visible.contains($0.id) }
            let rest = visible.isEmpty ? targets : targets.filter { !visible.contains($0.id) }
            guard let first = targets.first, contains(first.id, now: now) else { return onScreen + rest }
            let front = rest.prefix(2 * WatchRequestQueue.homeLimit)
            let opening = front.filter { contains($0.id, now: now) }
            return onScreen + opening + front.filter { !contains($0.id, now: now) } + rest.dropFirst(front.count)
        }
    }

    static func slots(available: Int, footprint: UInt64?, retained: Int, aggressive: Bool = false) -> Int {
        guard available > reserve else { return 0 }
        // Already buffered players are included in the footprint. Estimate only
        // *new* openings, then recheck the actual charge as AVFoundation loads.
        let limit = aggressive ? expandedSoftLimit : softLimit
        let refillBelow = limit - 50_000_000
        let capacity = min(aggressive ? expandedCapacity : maxOpenings, (available - reserve) / (14 * 1_048_576))
        guard let footprint else { return min(capacity, 4) }
        if footprint >= limit { return min(capacity, retained * 3 / 4) }
        let extra = max(0, refillBelow - Int(footprint)) / 12_000_000
        return min(capacity, retained + extra)
    }

    /// The player in use owns the connection first. Keep already prepared
    /// items during a stall, but stop asking for additional media.
    enum Delivery: Equatable {
        case recovering, startingShort, narrow, steady, fast

        static func measure(waiting: Bool, available: Double, rate: Double,
                            observed: Double, indicated: Double) -> Self {
            if waiting { return .recovering }
            let speed = rate.isFinite ? max(1, rate) : 1
            let seconds = available / speed
            if seconds.isFinite && seconds < 1 { return .narrow }
            guard observed.isFinite, observed > 0, indicated.isFinite, indicated > 0 else { return .steady }
            let headroom = observed / indicated / speed
            if headroom < 1.5 && seconds < 8 { return .narrow }
            if headroom >= 4 && seconds >= 3 { return .fast }
            return .steady
        }

        var hasSpareBandwidth: Bool { self == .steady || self == .fast }

        var horizon: Int {
            switch self {
            case .recovering: 0
            case .startingShort: 1
            case .narrow: 3
            case .steady, .fast: maxOpenings
            }
        }

        func horizon(aggressive: Bool) -> Int {
            aggressive && hasSpareBandwidth ? expandedOpenings : horizon
        }

        func priority(rank: Int, onScreen: Bool, burst: Bool, aggressive: Bool,
                      available: Int) -> WatchRequestQueue.Priority {
            if self == .narrow { return .distant }
            if (onScreen || burst) && hasSpareBandwidth && available > reserve + 96 * 1_048_576 {
                return .firstScreen
            }
            let expand = aggressive && hasSpareBandwidth && available > reserve + 64 * 1_048_576
            if rank < WatchRequestQueue.homeLimit { return expand ? .aggressiveOpening : .opening }
            return expand ? .aggressiveAhead : .ahead
        }

        func interval(rank: Int) -> Duration {
            if self == .narrow { return .seconds(2) }
            if rank < 2 { return .milliseconds(200) }
            if rank < 6 { return .milliseconds(750) }
            return self == .fast ? .milliseconds(1200) : .milliseconds(1800)
        }
    }

    /// On a metered network, prepare only this viewport and the next
    /// reachable row. Finish an adjacent four-Short shelf as a unit so its
    /// lower-right tile starts alongside the other three. No queue, history
    /// or far-off predictions are added to this window.
    static func cellularTargets(_ layout: WatchHomeLayout, visible: Set<String>, excluding: Set<String>) -> [WatchVideo] {
        let offsets = layout.offsets(of: visible)
        let rows = layout.ordered
        guard !rows.isEmpty else { return [] }
        // Visibility updates can include a distant disappearing row in the
        // same frame. Never spend a cellular slot on the gap between them.
        let onScreen = offsets.isEmpty ? [0] : offsets
        let next = (onScreen.last ?? 0) + 1
        var picks = onScreen
        if rows.indices.contains(next) {
            let shelf = rows[next].identifiedShort
            let available = shelf ? 4 : max(1, layout.columns)
            for i in next..<min(next + available, rows.count) {
                guard rows[i].identifiedShort == shelf else { break }
                picks.append(i)
            }
        }
        return Array(picks.lazy.map { rows[$0] }.filter { !excluding.contains($0.id) }
            .prefix(WatchRequestQueue.homeLimit))
    }

    // Sources are ordered by the feed. Change preparation order only.
    static func targets(home: [WatchVideo], visible: Set<String>, upcoming: [WatchVideo],
                        excluding: Set<String>, homeFirst: Bool = false, columns: Int = 1,
                        requireFour: Bool = false) -> [WatchVideo] {
        targets(layout: WatchHomeLayout(home, columns: columns, requireFour: requireFour),
                visible: visible, upcoming: upcoming, excluding: excluding, homeFirst: homeFirst)
    }

    static func targets(layout: WatchHomeLayout, visible: Set<String>, upcoming: [WatchVideo],
                        excluding: Set<String>, homeFirst: Bool, standby: [WatchVideo] = [],
                        aggressive: Bool = false) -> [WatchVideo] {
        let rows = layout.ordered
        let offsets = layout.offsets(of: visible)
        let start = offsets.first ?? 0
        let limit = aggressive ? expandedOpenings : maxOpenings
        var seen = excluding
        var result: [WatchVideo] = []
        result.reserveCapacity(limit)
        func add(_ candidates: some Sequence<WatchVideo>) {
            guard result.count < limit else { return }
            for video in candidates where seen.insert(video.id).inserted {
                result.append(video)
                if result.count == limit { break }
            }
        }
        // The queue head and the nearest player suggestions are higher
        // priority than a whole page of recommendations. Keep the Shorts
        // tab within reach even during a long movie or a deep Home scroll.
        if !homeFirst { add(upcoming.prefix(3)) }
        if homeFirst {
            add(offsets.map { rows[$0] })
            if offsets.count < max(2, layout.columns) { add(rows[start...].prefix(max(2, layout.columns))) }
            add(upcoming.prefix(1))
        }
        add(standby.prefix(standbyCount))
        if !homeFirst {
            add(upcoming)
            add(offsets.map { rows[$0] })
        }
        add(rows[start...].prefix(6))
        if homeFirst { add(upcoming.dropFirst().prefix(2)) }
        add(rows[..<start].reversed().prefix(5))
        add(rows[start...].dropFirst(6))
        add(rows[..<start].reversed().dropFirst(5))
        return result
    }

    /// Follow the displayed row of movies and the first shelf together.
    /// In the pager reserve the reads for clips within swiping distance.
    static func discussionWindow(_ rows: [WatchVideo], inShorts: Bool, watchingMovie: Bool,
                                 columns: Int = 1) -> [WatchVideo] {
        if watchingMovie { return Array(rows.prefix(1)) }
        if inShorts { return Array(rows.prefix(6).filter(\.identifiedShort).prefix(3)) }
        var movies = max(2, min(columns, 3)), clips = standbyCount
        return rows.prefix(8).filter { row in
            if row.identifiedShort {
                guard clips > 0 else { return false }
                clips -= 1
            } else {
                guard movies > 0 else { return false }
                movies -= 1
            }
            return true
        }
    }

    /// Initialize the existing runtime while the feed request is in flight.
    /// This makes no media request and takes no turn in the stream queue.
    static func prime(_ runtime: RuntimeEnvironment) async {
        guard !Task.isCancelled else { return }
        _ = try? await runtime.startedPython()
    }

    /// Trimming must stay responsive while a lookup or track build is
    /// suspended. Never keep the foreground player in the eviction pool.
    @MainActor
    private static func monitor(_ rows: [WatchVideo], transferring: String?, buffer: WatchPlaybackBuffer,
                                epoch: Int, aggressive: Bool, visible: Set<String>) async {
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard epoch == buffer.epoch, !Task.isCancelled else { return }
            let available = WatchMemory.available
            let footprint = ProcessFootprint.bytes()
            if slots(available: available, footprint: footprint, retained: buffer.preparedCount,
                     aggressive: aggressive) < buffer.playerLimit {
                _ = buffer.updateWindow(rows, transferring: transferring, available: available, footprint: footprint,
                                        aggressive: aggressive, visible: visible)
            }
        }
    }

    @MainActor
    static func fill(_ rows: [WatchVideo], transferring: String?, buffer: WatchPlaybackBuffer,
                     library: WatchLibrary, resume: Bool, runtime: RuntimeEnvironment,
                     aggressive: Bool = false, visible: Set<String> = [], cellular: Bool = false,
                     arrivals: AsyncStream<Void>.Continuation? = nil,
                     duringLaunch: (@MainActor () -> Bool)? = nil) async {
        defer { arrivals?.finish() }
        let epoch = buffer.epoch
        async let trimming: Void = monitor(rows, transferring: transferring, buffer: buffer, epoch: epoch, aggressive: aggressive, visible: visible)
        while !Task.isCancelled && buffer.epoch == epoch {
            guard duringLaunch?() != false else { return }
            let window = buffer.updateWindow(rows, transferring: transferring, available: WatchMemory.available,
                                             aggressive: aggressive, visible: visible)
            if rows.isEmpty {
                // While a menu covers the feed, hold paid-for openings only.
                // The monitor can still trim immediately as headroom falls.
                guard aggressive, buffer.preparedCount > 0 else { return }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                continue
            }
            if let until = buffer.resumeLookupsAt {
                guard duringLaunch == nil else { return }
                // Wake even if the user never moves the feed again.
                do { try await Task.sleep(until: until, clock: .continuous) } catch { return }
                continue
            }
            // A tap has its own reader. Visible cards get a turn before
            // the queue, remembered Shorts and farther recommendations.
            await withTaskGroup(of: Void.self) { group in
                var inFlight = 0
                for (rank, video) in window.enumerated() {
                    guard !Task.isCancelled, buffer.epoch == epoch, rank < buffer.playerLimit else { break }
                    guard buffer.needsOpening(video.id) else { continue }
                    // Re-evaluate the active player's needs every time a slot
                    // opens. The visible cards may overtake the previous window.
                    let onScreen = visible.contains(video.id)
                    @MainActor func priority() -> WatchRequestQueue.Priority? {
                        let available = WatchMemory.available
                        guard !Task.isCancelled, buffer.epoch == epoch, buffer.canSpeculate(),
                              available > reserve else { return nil }
                        let delivery = buffer.delivery()
                        guard rank < delivery.horizon(aggressive: aggressive) else { return nil }
                        let burst = buffer.homeStart.contains(video.id) ||
                            (rank < WatchRequestQueue.homeLimit && buffer.restoringScreen)
                        return delivery.priority(rank: rank, onScreen: onScreen, burst: burst,
                                                 aggressive: aggressive, available: available)
                    }
                    var admission = priority()
                    while let candidate = admission, inFlight >= (cellular ? min(2, candidate.limit) : candidate.limit) {
                        await group.next()
                        inFlight -= 1
                        admission = priority()
                    }
                    guard let priority = admission else { break }
                    if rank >= WatchRequestQueue.homeLimit, buffer.needsFrontRefill() { break }
                    if priority.isOpening {
                        await runtime.watchRequests.promote(video.id, to: priority)
                    }
                    let spacing: Duration
                    switch priority {
                    case .firstScreen: spacing = .zero
                    case .aggressiveOpening: spacing = .milliseconds(65)
                    case .opening: spacing = .milliseconds(110)
                    case .aggressiveAhead: spacing = .milliseconds(420)
                    default: spacing = buffer.delivery().interval(rank: rank)
                    }
                    await buffer.paceLookup(for: video.id, spacing: spacing)
                    guard !Task.isCancelled, buffer.epoch == epoch, duringLaunch?() != false,
                          rank < buffer.playerLimit, rank < buffer.delivery().horizon(aggressive: aggressive), buffer.canSpeculate() else { break }
                    let offset = resume ? library.playbackRecord(video.id)?.resumeAt ?? 0 : 0
                    let speed = library.speed(short: video.identifiedShort)
                    group.addTask(priority: priority.isOpening ? .userInitiated : .utility) {
                        guard !Task.isCancelled, await buffer.epoch == epoch else { return }
                        await buffer.warm(video, rank: rank, resume: offset, speed: speed, aggressive: aggressive) {
                            try await buffer.opening(video.id, catalog: $0, runtime: runtime,
                                                     priority: priority, short: video.identifiedShort)
                        }
                        arrivals?.yield(())
                    }
                    inFlight += 1
                }
            }
            // Before the view mounts, do a single pass. Only the visible
            // feed should schedule retries or keep the window alive.
            guard duringLaunch == nil, !Task.isCancelled, epoch == buffer.epoch else { return }
            buffer.discussions.trim()
            if buffer.resumeLookupsAt != nil { continue }
            let wait: Duration
            let delivery = buffer.delivery()
            // Playback can recover without another card arriving. Reuse the
            // existing delivery check to wake a deferred first page.
            if delivery.hasSpareBandwidth { arrivals?.yield(()) }
            switch delivery {
            case .recovering, .startingShort: wait = .milliseconds(250)
            case .narrow, .steady, .fast: wait = .seconds(1)
            }
            do { try await Task.sleep(for: wait) } catch { return }
        }
        _ = await trimming
    }
}
