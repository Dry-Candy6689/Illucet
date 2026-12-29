import AVFoundation
import Combine
import SwiftUI
import WebKit

enum WatchShortBuffer {
    static func limit(on path: NetworkPathSnapshot, thermal: ProcessInfo.ThermalState) -> Int {
        guard path.isSatisfied, !path.isConstrained, thermal == .nominal || thermal == .fair else { return 0 }
        if path.isUnmeteredLocalNetwork { return thermal == .nominal ? 3 : 1 }
        return path.interface == .cellular ? 1 : 0
    }

    /// Estimate headroom using the media actually delivered, not the Wi-Fi link rate.
    static func depth(observed: Double, indicated: Double, speed: Double, stalled: Bool,
                      buffered: Double, elapsed: Double) -> Int {
        guard !stalled, speed.isFinite, speed > 0 else { return 1 }
        let rate = max(1, speed)
        if observed.isFinite, indicated.isFinite, indicated > 0, observed > 0 {
            let ratio = observed / indicated / rate
            return ratio >= 8 ? 3 : ratio >= 4 ? 2 : 1
        }
        guard elapsed > 0, buffered.isFinite, buffered >= 2 else { return 1 }
        let ratio = buffered / elapsed / rate
        return ratio >= 6 ? 3 : ratio >= 3 ? 2 : 1
    }
}

/// Owned by one Watch window. No media or transport is written to disk.
/// Share the pending resolution when a tap replaces an inline preview.
@MainActor
final class WatchPlaybackBuffer: ObservableObject {
    private struct Entry {
        var value: WatchPlaybackStart
        let until: ContinuousClock.Instant
        var expandOnTap = false
    }
    private enum Lookup: Sendable {
        case response(WatchPlaybackStart)
        case transientFailure(WatchStreamFailure)
        case unavailable
    }
    private struct Pending {
        let task: Task<Lookup, Never>
        let ticket: UUID
        let playback: Bool
        let preview: Bool
        let catalog: WatchStreamCatalog
        var awaitingPlayer = false
    }
    private struct Prepared {
        let start: WatchPlaybackStart
        let player: AVPlayer
        let until: ContinuousClock.Instant
        var preparation: Task<Void, Never>?
        var retained = false
        var captionChoice: Bool?
        var pauseObservation: NSKeyValueObservation?
    }
    let discussions = WatchDiscussionCache()
    let openingBuffered = PassthroughSubject<String, Never>()
    private var playingPreview: String?
    @Published private var prepared = [String: Prepared]()
    private var buildingPairs = [String: WatchPairBuild]()
    // This slot only takes ownership of a player that was already playing.
    // Forward predictions can change without evicting the page just left.
    @Published private var previousShort: Prepared?
    // Only an explicit move to another movie makes the outgoing player
    // eligible for Previous. A late cancellation cannot replace a newer one.
    private weak var leavingMovie: AVPlayer?
    private var previousMovie: Prepared?
    private var movieExpiry: Task<Void, Never>?
    private var retiring: (id: String, ahead: Bool)?
    private var activeShortID: String?
    private let landingOwner = UUID()
    private var landing: (id: String, player: AVPlayer, limit: Task<Void, Never>)?
    private var expiry: Task<Void, Never>?
    @Published private(set) var epoch = 0
    var preparedCount: Int { prepared.count }
    private var entries = [String: Entry]()
    private weak var shortPage: WatchVideoPage?
    private var counters = [String: (likes: Int64?, comments: Int64?, until: ContinuousClock.Instant)]()
    private var pending = [String: Pending]()
    private var selectedOpening: (id: String, sample: WatchPlaybackLog.Opening)?
    private var wanted = Set<String>()
    private(set) var playerLimit = 3
    private var lookupLimit = 8
    private static let openingBackoff = Duration.seconds(90)
    private var retryAfter = [String: ContinuousClock.Instant]()
    private var earlyRetryUsedUntil = [String: ContinuousClock.Instant]()
    private var nearest = [String]()
    private var retentionOrder = [String]()
    var homeStart = AdaptivePlaybackEngine.HomeStart()
    private var needsScreenRestore = false
    private var restoreUntil: ContinuousClock.Instant?
    var restoringScreen: Bool { restoreUntil.map { .now < $0 } ?? false }
    private var lastBackgroundLookup: ContinuousClock.Instant?
    private weak var moviePlayback: YouTubePlayback?
    private weak var shortPlayback: YouTubePlayback?
    private var resetObservation: AnyCancellable?

    init(audio: WatchMovieAudio = .shared) {
        resetObservation = audio.mediaResets.sink { [weak self] in
            // Keep validated catalogs, discussion pages and service refusals.
            // Only the media objects were invalidated by the system.
            guard let self else { return }
            epoch &+= 1
            forgetMovieReturn()
            cancelLanding()
            releasePrevious()
            keepPrepared([])
        }
    }

    struct Refusal: Equatable {
        let reason: WatchStreamRefusal
        let until: ContinuousClock.Instant
    }
    private var refusals = [String: Refusal]()
    private var pauseUntil: ContinuousClock.Instant?

    func refusal(for id: String, now: ContinuousClock.Instant = .now) -> Refusal? {
        guard let entry = refusals[id], entry.until > now else { return nil }
        return entry
    }

    func canSpeculate(now: ContinuousClock.Instant = .now) -> Bool {
        pauseUntil.map { $0 <= now } ?? true
    }

    func suspendLookup(_ id: String, _ reason: WatchStreamRefusal, now: ContinuousClock.Instant = .now) {
        refusals = refusals.filter { $0.value.until > now }
        if refusals.count >= 32, let first = refusals.min(by: { $0.value.until < $1.value.until }) {
            refusals[first.key] = nil
        }
        let until = now.advanced(by: .seconds(reason == .limited ? 60 : 300))
        refusals[id] = Refusal(reason: reason, until: until)
        if reason.pausesPredictions {
            pauseUntil = max(pauseUntil ?? until, until)
            discussions.prioritize(nil)
            // After the service pause give other videos the first turn.
            // A foreground tap can try this ID once its own refusal expires.
            retryAfter[id] = until.advanced(by: .seconds(60))
            // The request queue checks permission at dispatch. Aborting an
            // unrelated reply already on the wire would waste the request
            // and force a new one if its card is tapped during the pause.
        }
    }

    @discardableResult
    func recordNativeRefusal(for id: String, issue: WatchStartIssue?) -> Refusal? {
        guard !Task.isCancelled, let reason = issue?.refusal else { return nil }
        discard(id)
        suspendLookup(id, reason)
        return refusal(for: id)
    }

    private func cache(_ value: WatchPlaybackStart) {
        if entries[value.id] == nil, entries.count >= lookupLimit, let oldest = entries.min(by: { $0.value.until < $1.value.until }) {
            entries[oldest.key] = nil
        }
        entries[value.id] = Entry(value: value, until: .now.advanced(by: .seconds(lookupLimit > 8 ? 900 : 90)))
        // Redraw the rail before waiting for AVFoundation or a paired track.
        if let summary = value.summary, summary.likes != nil || summary.commentCount != nil,
           wanted.contains(value.id) { objectWillChange.send() }
    }

    func recent(_ id: String, now: ContinuousClock.Instant = .now) -> WatchPlaybackStart? {
        guard refusal(for: id, now: now) == nil else { return nil }
        if let prior = previousShort {
            if prior.until <= now || prior.player.status == .failed { releasePrevious() }
            else if prior.start.id == id { return prior.start }
        }
        if let prior = previousMovie {
            if prior.until <= now || prior.player.status == .failed || prior.player.currentItem?.status != .readyToPlay {
                releaseMovie()
            } else if prior.start.id == id { return prior.start }
        }
        // This is on the scroll and tap path. Expire this item directly,
        // then sweep the rest together when the preparation window moves.
        if let item = prepared[id], item.until <= now { release(id) }
        if let item = prepared[id] {
            if item.player.status != .failed, let media = item.player.currentItem, media.status != .failed {
                return item.start
            }
            abandonOpening(id)
        }
        guard let entry = entries[id] else { return nil }
        guard entry.until > now else { entries[id] = nil; return nil }
        var start = entry.value
        guard !entry.expandOnTap, !start.sources.isEmpty else { return nil }
        if let entry = discussions.cached(id, now: now) { start.summary = entry.page }
        return start
    }

    func summary(for id: String) -> WatchDetails? {
        guard let entry = entries[id], entry.until > .now, refusal(for: id) == nil else { return nil }
        return entry.value.summary
    }

    /// A clip tapped during a prediction inherits the same count update.
    /// Only keep numbers, including when a playable format never arrives.
    func countUpdate(for id: String) -> WatchCountUpdate {
        let started = epoch
        return { [weak self] likes, comments in
            guard let self, self.epoch == started, likes != nil || comments != nil else { return }
            self.counters = self.counters.filter { $0.value.until > .now }
            if self.counters[id] == nil, self.counters.count >= max(self.playerLimit, AdaptivePlaybackEngine.maxOpenings),
               let oldest = self.counters.min(by: { $0.value.until < $1.value.until }) {
                self.counters[oldest.key] = nil
            }
            #if DEBUG
            WatchSwipeTrial.note(id, "totals")
            #endif
            let prior = self.counters[id]
            self.counters[id] = (likes ?? prior?.likes, comments ?? prior?.comments,
                                 .now.advanced(by: .seconds(120)))
            self.shortPage?.supplyPublicCounts(for: id, likes: likes, comments: comments)
            if self.wanted.contains(id) { self.objectWillChange.send() }
        }
    }

    /// Read-only for the first SwiftUI pass. Don't wait for a view task or
    /// another extractor call to show counts already returned with the stream.
    func preparedListing(_ video: WatchVideo, now: ContinuousClock.Instant = .now) -> WatchVideo {
        let short = video.identifiedShort
        guard short || video.creator == nil || video.channelID == nil ||
                (video.avatarID == nil && video.channelPicture == nil) else { return video }
        let previous = short ? previousShort : previousMovie
        let slot = previous?.start.id == video.id ? previous : prepared[video.id]
        let entry = entries[video.id]
        let candidate = slot.flatMap { $0.until > now ? $0.start.summary : nil }
            ?? entry.flatMap { $0.until > now ? $0.value.summary : nil }
        let page = candidate?.video.id == video.id ? candidate : nil
        let saved = discussions.listing(for: video.id, now: now)
        let early = counters[video.id].flatMap { $0.until > now ? $0 : nil }
        var listing = video
        if let saved { listing = listing.fillingOwner(from: saved.video) }
        if let page { listing = listing.fillingOwner(from: page.video) }
        guard short else { return listing }
        listing.rankingLikes = saved?.likes ?? page?.likes ?? video.rankingLikes ?? early?.likes
        listing.listingComments = saved?.comments ?? page?.commentCount ?? video.listingComments ?? early?.comments
        return listing
    }

    /// A neighbouring page can show the paused picture while the scroll
    /// settles. A committed landing can start it before ownership transfers.
    func still(for id: String) -> AVPlayer? {
        guard let slot = previousShort?.start.id == id ? previousShort : prepared[id],
              slot.start.id == id, slot.until > .now, slot.player.isMuted,
              slot.player.rate == 0, slot.player.status != .failed else { return nil }
        return slot.player
    }

    func previewPlaying(_ id: String, started: Bool) {
        if started {
            playingPreview = id
            openingBuffered.send(id)
        } else if playingPreview == id {
            playingPreview = nil
        }
    }

    func preparedForDiscussion(_ id: String, preview: Bool = false) -> Bool {
        guard canSpeculate(), refusal(for: id) == nil else { return false }
        let start: WatchPlaybackStart?
        if preview {
            guard playingPreview == id else { return false }
            start = recent(id)
        } else {
            guard let next = prepared[id], next.until > .now, Self.hasOpening(next.player) else { return false }
            start = next.start
        }
        guard let start, !start.sources.isEmpty, let summary = start.summary else { return false }
        return summary.video.id == id && summary.commentCount != 0 && !summary.commentsAvailable
    }

    func permitsOpening(_ id: String) -> Bool {
        guard let owner = pending[id], refusal(for: id) == nil else { return false }
        return owner.playback || canSpeculate()
    }

    /// Previews, the shelf and the pager all use this admission check.
    /// A tap can adopt the task even before it enters the request queue.
    func opening(_ id: String, catalog: WatchStreamCatalog, runtime: RuntimeEnvironment,
                 priority: WatchRequestQueue.Priority = .opening, short: Bool = false) async throws -> WatchPlaybackStart {
        guard permitsOpening(id), !Task.isCancelled else { throw CancellationError() }
        return try await runtime.watchPlayback(for: id, catalog: catalog,
                                               priority: pending[id]?.playback == true ? .playback : priority,
                                               counts: short ? countUpdate(for: id) : nil,
                                               permitted: { [weak self] in self?.permitsOpening(id) == true })
    }

    // A cold tap can reach the runtime while SwiftUI lays out the player.
    // Existing preload closures hop to the main actor for buffer ownership.
    private nonisolated func lookup(_ id: String, priority: TaskPriority? = nil,
                                    load: @escaping @Sendable () async throws -> WatchPlaybackStart) -> Task<Lookup, Never> {
        Task(priority: priority) { [weak self] in
            do {
                try Task.checkCancellation()
                return .response(try await load())
            } catch let refusal as WatchStreamRefusal {
                if !Task.isCancelled { await self?.suspendLookup(id, refusal) }
                return .unavailable
            } catch let failure as WatchStreamFailure where failure == .network || failure == .incompleteAvailability {
                #if DEBUG
                await WatchSwipeTrial.note(id, failure == .network ? "network" : "incomplete visibility")
                #endif
                return .transientFailure(failure)
            } catch {
                #if DEBUG
                await WatchSwipeTrial.note(id, error is CancellationError ? "cancelled" : "catalog failed")
                #endif
                return .unavailable
            }
        }
    }

    func resolve(_ id: String, playback: Bool = false, preparing: Bool = false, preview: Bool = false,
                 afterFailure previous: WatchPlaybackStart? = nil,
                 load: @escaping @MainActor (WatchStreamCatalog) async throws -> WatchPlaybackStart) async -> WatchPlaybackStart? {
        guard !Task.isCancelled else { return nil }
        if previous == nil, let cached = recent(id) { return cached }
        // A failed preload already tested the quick catalog. A tap can
        // go straight to the one permitted expansion instead of replaying it.
        var failed = previous
        if failed == nil, playback, let entry = entries[id], entry.until > .now, entry.expandOnTap {
            failed = entry.value
        }
        if let failed {
            guard playback, failed.valid(for: id), failed.canExpand == true,
                  refusal(for: id) == nil, pending[id]?.playback != true else { return nil }
            discard(id)
        }
        var nextCatalog: WatchStreamCatalog = failed == nil ? .quick : .full
        var retriedQuickLookup = false
        while !Task.isCancelled {
            guard refusal(for: id) == nil, playback || (canSpeculate() && retryAfter[id].map { $0 <= .now } != false)
            else { return nil }
            let ticket = UUID()
            // A tap can adopt a preview, and either can adopt an opening.
            // Work farther down the queue cannot steal their completion.
            if !playback, let current = pending[id], current.playback || (current.preview && !preview) { return nil }
            let catalog = pending[id]?.catalog ?? nextCatalog
            #if DEBUG
            WatchSwipeTrial.note(id, pending[id] == nil ? "lookup" : "joined")
            #endif
            let task = pending[id]?.task ?? lookup(id) { try await load(catalog) }
            pending[id] = Pending(task: task, ticket: ticket, playback: playback, preview: preview, catalog: catalog)
            let result = await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                Task { @MainActor [weak self] in
                    // Allow the new viewer to claim a preview in the same transition.
                    try? await Task.sleep(for: .milliseconds(250))
                    if self?.pending[id]?.ticket == ticket, !preparing || self?.wanted.contains(id) != true {
                        self?.discard(id)
                    }
                }
            }
            #if DEBUG
            WatchSwipeTrial.note(id, pending[id]?.ticket == ticket ? "returned" : "transferred")
            #endif
            guard pending[id]?.ticket == ticket else { return nil }
            pending[id] = nil
            if case .transientFailure(let failure) = result {
                guard !Task.isCancelled, canSpeculate(), refusal(for: id) == nil else { return nil }
                if preparing && !playback && !preview {
                    // A partial reply can include counts but no visibility. Discard
                    // its formats. A healthy, nearby opening can spend its one
                    // early retry now, at the same priority, before the next swipe.
                    guard failure == .incompleteAvailability, catalog == .quick, !retriedQuickLookup,
                          wanted.contains(id), WatchMemory.available > AdaptivePlaybackEngine.reserve,
                          delivery().hasSpareBandwidth, takeEarlyRetry(id, now: .now) else {
                        delayOpening(id, transient: true)
                        return nil
                    }
                } else {
                    guard playback || preview, !retriedQuickLookup, catalog == .quick else { return nil }
                }
                retriedQuickLookup = true
                continue
            }
            guard case .response(var result) = result, result.valid(for: id) else { return nil }
            if catalog == .full {
                result.canExpand = nil
                result.retryable = nil
            }
            if let previous = failed {
                // A new URL can be useful after expiry. An identical stream
                // just failed and would only repeat the first startup wait.
                var alternatives = result.sources.filter { candidate in
                    !previous.sources.contains { candidate.sameMedia(as: $0) }
                }
                guard !alternatives.isEmpty else { return nil }
                // Prefer a ready single-file stream after a failed playlist
                // (and vice versa) before trying another of the same kind.
                let now = Date.now.timeIntervalSince1970
                if let fresh = alternatives.firstIndex(where: { stream in
                    stream.audioURL == nil && (stream.availableAt ?? 0) <= now &&
                        !previous.sources.contains { $0.audioURL == nil && $0.hls == stream.hls }
                }) {
                    alternatives.swapAt(0, fresh)
                }
                result = WatchPlaybackStart(id: id, sources: alternatives, summary: result.summary ?? previous.summary,
                                            related: result.related.isEmpty ? previous.related : result.related)
            }
            if !result.sources.isEmpty {
                retryAfter[id] = nil
                cache(result)
                return result
            }
            // An otherwise eligible public page may have counters but no
            // compatible media. It must never appear as a prepared stream.
            if result.summary != nil { cache(result) }
            guard catalog == .quick, playback || preparing || preview, result.retryable == true else { return nil }
            nextCatalog = .full
        }
        return nil
    }

    // Keep speculative requests small. An HLS segment can be longer than
    // the requested window, so this is a target, never a download quota.
    static func startupDuration(distance: Int, speed: Double) -> Double {
        let rate = speed.isFinite ? min(2, max(1, speed)) : 1
        return min(5, (distance == 1 ? 3 : distance == 2 ? 2 : 1) * rate)
    }

    /// Each prediction owns a paused player until eviction or foreground handoff.
    func prepareNext(_ video: WatchVideo, resumeAt: Double, speed: Double, distance: Int = 1,
                     waitForReady: Bool = true, bufferSeconds: Double? = nil, aggressive: Bool = false,
                     makePair: @escaping @MainActor (WatchStream) async throws -> AVPlayerItem = { try await $0.makeItem() },
                     load: @escaping @MainActor (WatchStreamCatalog) async throws -> WatchPlaybackStart) async {
        let id = video.id
        guard distance > 0, distance <= playerLimit, speed.isFinite, speed > 0, !Task.isCancelled else { return }
        _ = recent(id)
        guard previousShort?.start.id != id, previousMovie?.start.id != id else { return }
        let target = bufferSeconds ?? Self.startupDuration(distance: distance, speed: speed)
        if let existing = prepared[id], existing.player.status != .failed,
           let item = existing.player.currentItem, item.status != .failed {
            let grew = item.preferredForwardBufferDuration < target
            item.preferredForwardBufferDuration = target
            guard waitForReady || (grew && item.status == .readyToPlay) else { return }
            await existing.preparation?.value
            guard !Task.isCancelled, prepared[id]?.player === existing.player else { return }
            if existing.retained, resumeAt == 0, existing.player.currentTime().seconds > 0.05 {
                _ = await existing.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                guard !Task.isCancelled, prepared[id]?.player === existing.player else { return }
            }
            if grew, existing.player.status == .readyToPlay, item.status == .readyToPlay {
                existing.player.preroll(atRate: Float(speed)) { _ in }
            }
            return
        }
        if prepared[id] != nil { release(id) }
        guard canSpeculate(), prepared.count + buildingPairs.count < playerLimit || buildingPairs[id] != nil else { return }
        let started = epoch
        guard let result = await resolve(video.id, preparing: true, load: load), !Task.isCancelled,
              let source = result.sources.first else { return }
        do { try await MediaAvailability.waitUntilReady(MediaAvailability.date(timestamp: source.availableAt)) }
        catch { return }
        guard !Task.isCancelled, started == epoch, prepared.count < playerLimit, prepared[id] == nil,
              canSpeculate(), refusal(for: id) == nil, WatchMemory.canPrepare() else { return }
        let item: AVPlayerItem
        if source.audioURL != nil {
            guard let build = beginPair(id, source: source, make: makePair) else { return }
            let ticket = UUID()
            build.prediction = ticket
            let issue = await withTaskCancellationHandler {
                await build.waitForPreparation()
            } onCancel: {
                Task { @MainActor [weak self, weak build] in
                    // A tap or replacement prediction can claim this build
                    // in the same transition, before the old planner retires.
                    try? await Task.sleep(for: .milliseconds(250))
                    guard let self, let build, build.prediction == ticket, self.buildingPairs[id] === build,
                          !self.wanted.contains(id) else { return }
                    self.release(id)
                }
            }
            guard !Task.isCancelled, build.prediction == ticket, buildingPairs[id] === build else { return }
            buildingPairs[id] = nil
            if let issue {
                rejectOpening(id, source: source, issue: issue)
                return
            }
            guard let ready = build.takeItem(), canSpeculate(), refusal(for: id) == nil else { return }
            item = ready
        } else {
            guard let ready = try? await source.makeItem(), !Task.isCancelled else { return }
            item = ready
        }
        guard started == epoch, prepared.count + buildingPairs.count < playerLimit, prepared[id] == nil else { return }
        item.preferredForwardBufferDuration = target
        let presentation: YouTubePlayback.Presentation = video.identifiedShort ? .short : .movie
        let lightweight = bufferSeconds != nil && source.hls
        if lightweight {
            // Apply before AVPlayer chooses the first adaptive variant. The
            // foreground presentation restores normal quality on this item.
            presentation.configureOpening(item, aggressive: aggressive)
        }
        let player = WatchCaptions.player(item: item, queue: presentation == .short)
        presentation.configure(player, source: source, target: target, preserveOpeningQuality: lightweight)
        player.isMuted = true
        player.allowsExternalPlayback = false
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = false
        let until = ContinuousClock.now.advanced(by: .seconds(900))
        // A swipe can cancel one prediction while the next prediction still
        // wants this player. Keep loading owned by the slot, and cancel it
        // immediately on eviction or transfer to the foreground.
        let preparation = Task { @MainActor [weak self] in
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while player.status == .unknown || item.status == .unknown {
                guard self?.prepared[id]?.player === player else { return }
                // A tap cancels the planner. Its player belongs to the viewer or
                // the next plan now, even while AVFoundation is still loading.
                guard !Task.isCancelled else { return }
                guard ContinuousClock.now < deadline else { self?.abandonOpening(id, timedOut: true); return }
                try? await Task.sleep(for: .milliseconds(40))
            }
            guard self?.prepared[id]?.player === player else { return }
            guard !Task.isCancelled else { return }
            guard player.status == .readyToPlay, item.status == .readyToPlay else {
                self?.abandonOpening(id)
                return
            }
            if resumeAt > 0 && resumeAt < item.duration.seconds {
                await player.seek(to: CMTime(seconds: resumeAt, preferredTimescale: 600))
            }
            guard !Task.isCancelled, self?.prepared[id]?.player === player,
                  player.status == .readyToPlay else { return }
            player.preroll(atRate: Float(speed)) { _ in }
            // readyToPlay can precede actual media. A permanently empty
            // preroll must not occupy a slot for the whole cache lifetime.
            guard bufferSeconds != nil, !waitForReady else { return }
            while !Task.isCancelled, self?.prepared[id]?.player === player {
                if Self.hasOpening(player) {
                    self?.openingBuffered.send(id)
                    return
                }
                if item.status == .failed || player.status == .failed || ContinuousClock.now >= deadline {
                    self?.abandonOpening(id, timedOut: .now >= deadline)
                    return
                }
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
        }
        prepared[id] = Prepared(start: result, player: player, until: until, preparation: preparation)
        // Home can resolve the next visible link during preroll. The slot
        // owns the task until a tap, eviction or the normal readiness limit.
        if waitForReady { await preparation.value }
    }

    /// Resolve in playback order on the shared extractor. Once the first link
    /// is known, AVFoundation can fill its buffer while we resolve the next
    /// link. Only strong connections get additional paused players.
    func prepareShorts(_ candidates: [WatchVideo], current: String? = nil, speed: Double, resume: @MainActor (WatchVideo) -> Double,
                       load: @escaping @MainActor (String, WatchStreamCatalog) async throws -> WatchPlaybackStart) async {
        var seen = Set<String>()
        var clips = candidates.prefix(3).filter { $0.id != current && $0.identifiedShort && seen.insert($0.id).inserted }
        let start = epoch
        // A cold foreground lookup enters the shared extractor first. A swipe
        // onto a ready clip can start replenishing the far end immediately.
        if let current, pending[current] == nil, recent(current) == nil { await Task.yield() }
        while let first = clips.first {
            guard !Task.isCancelled, epoch == start, canSpeculate(), WatchMemory.canPrepare() else { return }
            if await resolve(first.id, preparing: true, load: { try await load(first.id, $0) }) != nil { break }
            // An unavailable neighbour should not block the rest of the window.
            clips.removeFirst()
        }
        guard let first = clips.first, !Task.isCancelled, epoch == start else { return }
        let position = resume(first)
        let measure = clips.count > 1
        async let head = prepareHead(first, resumeAt: position, speed: speed, measure: measure, load: load)
        var secondResolved = false
        if clips.count > 1, canSpeculate(), WatchMemory.canPrepare(), !Task.isCancelled {
            let second = clips[1]
            secondResolved = await resolve(second.id, preparing: true, load: { try await load(second.id, $0) }) != nil
        }
        let depth = min(await head, clips.count)
        guard !Task.isCancelled, start == epoch else { return }
        keepPrepared(Set(clips.prefix(depth).map(\.id)), transferring: current)
        guard depth > 1, canSpeculate(), WatchMemory.canPrepare() else { return }
        let second = clips[1], offset = resume(second)
        async let following: Void = secondResolved ? prepareNext(second, resumeAt: offset, speed: speed, distance: 2) {
            try await load(second.id, $0)
        } : ()
        if depth > 2, !Task.isCancelled {
            let third = clips[2]
            await prepareNext(third, resumeAt: resume(third), speed: speed, distance: 3) {
                try await load(third.id, $0)
            }
        }
        await following
    }

    private func prepareHead(_ first: WatchVideo, resumeAt: Double, speed: Double, measure: Bool,
                             load: @escaping @MainActor (String, WatchStreamCatalog) async throws -> WatchPlaybackStart) async -> Int {
        let began = ContinuousClock.now
        await prepareNext(first, resumeAt: resumeAt, speed: speed) { try await load(first.id, $0) }
        guard measure, !Task.isCancelled else { return 1 }
        return await shortDepth(after: first.id, speed: speed, since: began)
    }

    /// Sample actual media delivery before enabling more paused players. Do not probe the
    /// network with a synthetic speed test or wait on the active player's clock.
    func shortDepth(after id: String, speed: Double, since began: ContinuousClock.Instant) async -> Int {
        guard let item = prepared[id]?.player.currentItem else { return 1 }
        for _ in 0..<6 {
            guard !Task.isCancelled, prepared[id]?.player.currentItem === item else { return 1 }
            let event = item.accessLog()?.events.last
            let seconds = item.loadedTimeRanges.first?.timeRangeValue.duration.seconds ?? 0
            let elapsed = began.duration(to: .now).components
            let depth = WatchShortBuffer.depth(observed: event?.observedBitrate ?? 0, indicated: event?.indicatedBitrate ?? 0,
                speed: speed, stalled: (event?.numberOfStalls ?? 0) > 0, buffered: seconds,
                elapsed: Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
            if depth > 1 || seconds >= 3 { return depth }
            try? await Task.sleep(for: .milliseconds(80))
        }
        return 1
    }

    func beginShort(_ id: String) {
        if activeShortID != id { movingToShort(id, fromPrevious: nil) }
    }

    func movingToShort(_ id: String, fromPrevious previous: String?, fromNext next: String? = nil,
                       keepingBehind: Set<String> = []) {
        cancelLanding()
        activeShortID = id
        retiring = previous.map { ($0, false) } ?? next.map { ($0, true) }
        guard let prior = previousShort, prior.start.id != id else { return }
        // Move the existing paused player, with its position and counters,
        // into the same evictable window as forward predictions.
        if keepingBehind.contains(prior.start.id), prior.until > .now, playerLimit > 0,
           prepared[prior.start.id] == nil, buildingPairs[prior.start.id] == nil {
            expiry?.cancel()
            expiry = nil
            previousShort = nil
            prepared[prior.start.id] = prior
        } else {
            releasePrevious()
        }
    }

    /// After the user releases the page, let a decoded Short start on its
    /// existing layer while SwiftUI attaches the destination's controls. Cold
    /// sessions, seeks and insufficient buffer use the normal startup path.
    func startLanding(_ id: String, at offset: Double, resumePrevious: Bool, speed: Double) {
        let returning = previousShort?.start.id == id
        guard activeShortID == id, landing == nil, refusal(for: id) == nil, speed.isFinite,
              (0.1...4).contains(speed), UIApplication.shared.applicationState == .active,
              let slot = returning ? previousShort : prepared[id], slot.start.id == id,
              let player = still(for: id), let item = player.currentItem, item.status == .readyToPlay,
              player.status == .readyToPlay, slot.start.sources.first?.matches(item.asset) == true else { return }
        let time = player.currentTime().seconds, length = item.duration.seconds
        guard time.isFinite, time >= 0, length.isFinite, length > time + 0.5,
              (slot.retained && resumePrevious) || abs(time - offset) < 0.05,
              YouTubePlayback.bufferedEnd(item.loadedTimeRanges, at: time, duration: length) > time + 0.5,
              WatchMovieAudio.shared.claimWarmSession(landingOwner) else { return }
        slot.preparation?.cancel()
        player.cancelPendingPrerolls()
        item.cancelPendingSeeks()
        player.defaultRate = Float(speed)
        #if DEBUG
        if WatchBrowser.liveSwipes || WatchBrowser.liveShelf { player.volume = 0; WatchSwipeTrial.mark("warm start") }
        #endif
        player.isMuted = false
        player.playImmediately(atRate: Float(speed))
        // If a transition is abandoned before its SwiftUI task runs, no
        // provisional player can keep playing in the background.
        let limit = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            self?.cancelLanding()
        }
        landing = (id, player, limit)
    }

    func cancelLanding() {
        guard let landing else { return }
        landing.player.isMuted = true
        landing.player.pause()
        finishLanding()
    }

    private func finishLanding() {
        landing?.limit.cancel()
        landing = nil
        WatchMovieAudio.shared.request(landingOwner, playing: false)
    }

    func expectMovieReturn(_ player: AVPlayer?) {
        leavingMovie = player
    }

    func forgetMovieReturn() {
        leavingMovie = nil
        releaseMovie()
    }

    private func releaseMovie() {
        movieExpiry?.cancel()
        movieExpiry = nil
        previousMovie?.player.replaceCurrentItem(with: nil)
        previousMovie = nil
    }

    func retainMovie(_ start: WatchPlaybackStart, player: AVPlayer, choice: Bool?) -> Bool {
        guard leavingMovie === player else { return false }
        leavingMovie = nil
        guard let slot = parked(start, player: player, choice: choice) else { return false }
        releaseMovie()
        previousMovie = slot
        let until = slot.until
        movieExpiry = Task { [weak self] in
            do { try await Task.sleep(until: until, clock: .continuous) } catch { return }
            self?.releaseMovie()
        }
        return true
    }

    private func parked(_ start: WatchPlaybackStart, player: AVPlayer, choice: Bool?) -> Prepared? {
        let system = ProcessInfo.processInfo
        guard start.valid(for: start.id), refusal(for: start.id) == nil, WatchMemory.canPrepare(),
              !system.isLowPowerModeEnabled, system.thermalState != .serious, system.thermalState != .critical,
              let source = start.sources.first,
              let item = player.currentItem, item.status == .readyToPlay, player.status == .readyToPlay,
              source.matches(item.asset) else { return nil }
        player.isMuted = true
        player.cancelPendingPrerolls()
        item.cancelPendingSeeks()
        player.pause()
        item.preferredForwardBufferDuration = 1
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = false
        let until = ContinuousClock.now.advanced(by: .seconds(120))
        var slot = Prepared(start: start, player: player, until: until, retained: true, captionChoice: choice)
        // During rapid swipes a late playImmediately rate change can arrive
        // after pause(). Only the parked player still owned here may be stopped.
        let id = start.id
        slot.pauseObservation = player.observe(\.rate, options: [.initial, .new]) { [weak self] player, change in
            guard let rate = change.newValue, rate != 0 else { return }
            Task { @MainActor [weak self, weak player] in
                guard let self, let player, player.rate != 0, self.landing?.player !== player,
                      self.previousShort?.player === player || self.prepared[id]?.player === player ||
                      self.previousMovie?.player === player else { return }
                player.pause()
            }
        }
        return slot
    }

    /// Called at the end of the old page's playback task. Late cancellation
    /// from a rapid swipe must never replace the actual previous page.
    func retainShort(_ start: WatchPlaybackStart, player: AVPlayer, choice: Bool?, epoch: Int) -> Bool {
        guard epoch == self.epoch, start.id == retiring?.id || start.id == activeShortID,
              let slot = parked(start, player: player, choice: choice) else { return false }
        let ahead = retiring?.id == start.id && retiring?.ahead == true
        retiring = nil
        if activeShortID == start.id { activeShortID = nil }
        if ahead {
            // After a back swipe the outgoing player is now first in line.
            // An unrelated lookup limit pauses new work, but this player
            // already has a decoded picture. Keep it without a new request.
            guard wanted.contains(start.id), prepared[start.id] == nil, buildingPairs[start.id] == nil,
                  prepared.count + buildingPairs.count < playerLimit else { return false }
            prepared[start.id] = slot
            return true
        }
        releasePrevious()
        previousShort = slot
        let until = slot.until
        expiry = Task { [weak self] in
            do { try await Task.sleep(until: until, clock: .continuous) } catch { return }
            self?.releasePrevious()
        }
        return true
    }

    func previousCaptions(for id: String) -> Bool? {
        if previousMovie?.start.id == id { return previousMovie?.captionChoice }
        return previousShort?.start.id == id ? previousShort?.captionChoice : prepared[id]?.captionChoice
    }

    func leaveShorts(_ id: String) {
        guard activeShortID == id else { return }
        cancelLanding()
        activeShortID = nil
        retiring = (id, false)
    }

    func endShorts() {
        cancelLanding()
        activeShortID = nil
        retiring = nil
        releasePrevious()
    }

    private func releasePrevious() {
        if let landing, previousShort?.player === landing.player { cancelLanding() }
        expiry?.cancel()
        expiry = nil
        previousShort?.player.replaceCurrentItem(with: nil)
        previousShort = nil
    }

    func takeNext(_ id: String, source: WatchStream) -> AVPlayer? {
        let returning = previousShort?.start.id == id
        let movie = previousMovie?.start.id == id
        let slot = returning ? previousShort : movie ? previousMovie : prepared[id]
        guard let prepared = slot, prepared.start.id == id,
              prepared.start.sources.first?.sameMedia(as: source) == true, prepared.until > .now else { return nil }
        if landing?.player === prepared.player { finishLanding() }
        prepared.pauseObservation?.invalidate()
        prepared.preparation?.cancel()
        if returning {
            previousShort = nil
            releasePrevious()
        } else if movie {
            previousMovie = nil
            releaseMovie()
        } else {
            self.prepared[id] = nil
        }
        prepared.player.cancelPendingPrerolls()
        prepared.player.currentItem?.cancelPendingSeeks()
        cache(prepared.start)
        guard prepared.player.status != .failed, prepared.player.currentItem?.status != .failed else { return nil }
        return prepared.player
    }

    func beginPair(_ id: String, source: WatchStream,
                   make: @escaping @MainActor (WatchStream) async throws -> AVPlayerItem) -> WatchPairBuild? {
        guard !Task.isCancelled, source.audioURL != nil, source.valid(for: id), prepared[id] == nil,
              refusal(for: id) == nil, canSpeculate() else { return nil }
        if let current = buildingPairs[id] {
            if current.source.sameMedia(as: source) { return current }
            current.cancel()
            buildingPairs[id] = nil
        }
        guard prepared.count + buildingPairs.count < playerLimit else { return nil }
        let build = WatchPairBuild(source, make: make)
        buildingPairs[id] = build
        return build
    }

    func takePair(_ id: String, source: WatchStream) -> WatchPairBuild? {
        guard let build = buildingPairs[id], build.source.sameMedia(as: source),
              source.valid(for: id), refusal(for: id) == nil else { return nil }
        return buildingPairs.removeValue(forKey: id)
    }

    func keepPrepared(_ ids: Set<String>, transferring current: String? = nil) {
        // The pager can publish its next window before the destination claims
        // its player. Don't evict a ready player or an in-flight pair mid-swipe.
        let old = wanted
        wanted = ids
        if let current { wanted.insert(current) }
        for key in buildingPairs.keys where !wanted.contains(key) { release(key) }
        for key in prepared.keys where !wanted.contains(key) { release(key) }
        for key in old.subtracting(wanted) where pending[key]?.playback == false { discard(key) }
    }

    private func release(_ id: String) {
        if landing?.id == id { cancelLanding() }
        buildingPairs.removeValue(forKey: id)?.cancel()
        guard let prepared = prepared.removeValue(forKey: id) else { return }
        prepared.preparation?.cancel()
        prepared.player.cancelPendingPrerolls()
        prepared.player.replaceCurrentItem(with: nil)
    }

    private func takeEarlyRetry(_ id: String, now: ContinuousClock.Instant) -> Bool {
        guard nearest.contains(id), earlyRetryUsedUntil[id].map({ $0 <= now }) ?? true else { return false }
        earlyRetryUsedUntil[id] = now.advanced(by: Self.openingBackoff)
        return true
    }

    /// Transport failures need time to recover. They share the nearby
    /// opening's retry budget with incomplete catalog replies.
    private func delayOpening(_ id: String, transient: Bool) {
        let now = ContinuousClock.now
        guard refusal(for: id, now: now) == nil, canSpeculate(now: now),
              retryAfter[id].map({ $0 <= now }) ?? true else { return }
        if transient, takeEarlyRetry(id, now: now) {
            retryAfter[id] = now.advanced(by: .seconds(2))
        } else {
            retryAfter[id] = now.advanced(by: Self.openingBackoff)
        }
    }

    func needsFrontRefill(now: ContinuousClock.Instant = .now) -> Bool {
        nearest.contains { id in
            pending[id] == nil && buildingPairs[id] == nil && needsOpening(id, now: now)
        }
    }

    private func abandonOpening(_ id: String, timedOut: Bool = false) {
        guard let slot = prepared[id], let source = slot.start.sources.first else { return }
        let item = slot.player.currentItem
        let error = item?.error ?? slot.player.error
        let issue = WatchStartIssue.failure(status: item?.errorLog()?.events.last?.errorStatusCode,
                                            error: error, timedOut: timedOut)
        // Inspect refusals before releasing the item, including a tap that
        // beats the preparation task to an already failed player.
        rejectOpening(id, source: source, issue: issue, error: error)
        release(id)
    }

    /// A failed preview or preroll disqualifies its exact route. An old
    /// preview may finish after a different source already took its place.
    func rejectOpening(_ id: String, source: WatchStream, issue: WatchStartIssue, error: Error? = nil) {
        guard !Task.isCancelled, issue != .interrupted else { return }
        // A live item can outlast its lookup entry. A service denial still
        // applies to this ID even when the preparation window has moved.
        if recordNativeRefusal(for: id, issue: issue) != nil { return }
        guard let entry = entries[id], entry.until > .now,
              entry.value.sources.first?.sameMedia(as: source) == true else { return }
        let remaining = entry.value.sources.filter { !$0.sameMedia(as: source) }
        if !remaining.isEmpty {
            entries[id]?.value.sources = remaining
            retryAfter[id] = nil
            return
        }
        let transient = issue.isTransient(error: error)
        if !transient, entry.value.canExpand == true {
            entries[id]?.expandOnTap = true
        } else {
            entries[id] = nil
        }
        delayOpening(id, transient: transient)
    }

    func discard(_ id: String) {
        #if DEBUG
        WatchSwipeTrial.note(id, "discard")
        #endif
        if previousShort?.start.id == id { releasePrevious() }
        if previousMovie?.start.id == id { releaseMovie() }
        release(id)
        pending.removeValue(forKey: id)?.task.cancel()
        entries[id] = nil
    }

    func prepareVisible(_ id: String, load: @escaping @MainActor (WatchStreamCatalog) async throws -> WatchPlaybackStart) async {
        // Low-priority work must never take ownership away from a preview or tap.
        guard pending[id] == nil, recent(id) == nil else { return }
        _ = await resolve(id, load: load)
    }

    private func preparation(_ id: String, now: ContinuousClock.Instant) -> WatchPlaybackLog.Preparation {
        if pending[id] != nil { return .resolving }
        let slot = previousShort?.start.id == id ? previousShort : previousMovie?.start.id == id ? previousMovie : prepared[id]
        if let slot, slot.until > now, slot.player.status != .failed, slot.player.currentItem?.status != .failed {
            return Self.hasOpening(slot.player) ? .buffered : .buffering
        }
        if let entry = entries[id], entry.until > now, !entry.expandOnTap, !entry.value.sources.isEmpty { return .resolved }
        return .cold
    }

    func select(_ id: String, requests: WatchRequestQueue, logging: Bool, upcoming: [WatchVideo] = [],
                now: ContinuousClock.Instant = .now, begin: (@Sendable () async throws -> WatchPlaybackStart)? = nil) {
        selectedOpening = logging ? (id, .init(preparation: preparation(id, now: now), selected: true, began: now)) : nil
        prioritize(id, upcoming: upcoming)
        let task: Task<Lookup, Never>
        let catalog: WatchStreamCatalog
        if let current = pending[id] {
            Task.detached(priority: .userInitiated) { await requests.promote(id, to: .playback) }
            // A live selection owns the job immediately. Queue priority alone
            // cannot protect it from the outgoing feed or preview's cancellation.
            // Leave an attached player or explicit handoff in control.
            guard begin != nil, !current.playback else { return }
            task = current.task
            catalog = current.catalog
        } else {
            guard let begin, recent(id) == nil, refusal(for: id) == nil, canSpeculate(),
                  entries[id]?.expandOnTap != true else { return }
            #if DEBUG
            WatchSwipeTrial.note(id, "selected")
            #endif
            task = lookup(id, priority: .userInitiated, load: begin)
            catalog = .quick
        }
        // Only the incoming player may validate, retry or publish this reply.
        let ticket = UUID()
        pending[id] = Pending(task: task, ticket: ticket, playback: true, preview: false,
                              catalog: catalog, awaitingPlayer: true)
        Task { [weak self] in
            // The page can be dismissed before SwiftUI attaches its task.
            // Ownership changes the ticket, including for a slow connection.
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            if self?.pending[id]?.ticket == ticket { self?.discard(id) }
        }
    }

    func takeOpening(_ id: String, now: ContinuousClock.Instant = .now) -> WatchPlaybackLog.Opening {
        defer { selectedOpening = nil }
        if let selectedOpening, selectedOpening.id == id, selectedOpening.sample.began.duration(to: now) < .seconds(5) {
            return selectedOpening.sample
        }
        return .init(preparation: preparation(id, now: now), selected: false, began: now)
    }

    func prioritize(_ id: String, upcoming: [WatchVideo] = []) {
        discussions.prioritize(id)
        discussions.trim()
        // If this tap needs no lookup, let the new planner inherit the
        // next in-flight clip. Cold taps still go ahead of all speculation.
        let cold = pending[id] == nil && recent(id) == nil
        var keep = cold ? Set<String>() : Set(upcoming.prefix(playerLimit).map(\.id))
        let nearby = nearest.filter { wanted.contains($0) && pending[$0]?.catalog == .quick }
        let counted = pending.keys.filter { wanted.contains($0) && (counters[$0]?.until ?? .now) > .now }
        if cold {
            // Reserve a slot for the tap. Prefer the next clip in the new
            // pager to a card that was closest on the outgoing screen.
            let next = upcoming.lazy.map(\.id).first { self.wanted.contains($0) && self.pending[$0]?.catalog == .quick }
            if let best = next ?? nearby.first(where: counted.contains) ?? counted.first ?? nearby.first {
                keep.insert(best)
            }
        } else {
            keep.formUnion(counted)
            keep.formUnion(nearby)
        }
        for (other, item) in pending where other != id && (item.awaitingPlayer || (!item.playback && !keep.contains(other))) {
            discard(other)
        }
    }

    /// A brief trip out of the app should release speculative decoders
    /// without requesting the same public catalogs all over again. Preserve
    /// only lightweight results. Never extend their original lifetime.
    func enterBackground(now: ContinuousClock.Instant = .now) {
        let cutoff = now.advanced(by: .seconds(90))
        let closest = Set(nearest)
        let candidates = entries.filter { id, entry in
            entry.until > now && refusal(for: id, now: now) == nil &&
                !entry.expandOnTap && !entry.value.sources.isEmpty
        }.sorted { a, b in
            if closest.contains(a.key) != closest.contains(b.key) { return closest.contains(a.key) }
            if wanted.contains(a.key) != wanted.contains(b.key) { return wanted.contains(a.key) }
            return a.value.until > b.value.until
        }.prefix(WatchRequestQueue.homeLimit)
        clear(keepingPlayback: true)
        needsScreenRestore = true
        for (id, entry) in candidates {
            entries[id] = Entry(value: entry.value, until: min(cutoff, entry.until))
        }
    }

    func clear(keepingPlayback: Bool = false) {
        homeStart = .init()
        needsScreenRestore = false
        restoreUntil = nil
        playingPreview = nil
        selectedOpening = nil
        epoch &+= 1
        counters.removeAll()
        shortPage = nil
        endWindow()
        discussions.clear()
        forgetMovieReturn()
        endShorts()
        keepPrepared([])
        for (id, item) in pending where !keepingPlayback || !item.playback || item.awaitingPlayer {
            item.task.cancel()
            pending[id] = nil
        }
        entries.removeAll()
    }
}

extension WatchPlaybackBuffer {
    #if DEBUG
    func cooldownSeconds(now: ContinuousClock.Instant = .now) -> Int? {
        guard let pauseUntil, pauseUntil > now else { return nil }
        let remaining = now.duration(to: pauseUntil).components
        return Int(remaining.seconds) + (remaining.attoseconds > 0 ? 1 : 0)
    }

    #endif

    var resumeLookupsAt: ContinuousClock.Instant? { canSpeculate() ? nil : pauseUntil }

    func follow(_ playback: YouTubePlayback, short: Bool, page: WatchVideoPage? = nil) {
        if short {
            shortPlayback = playback
            shortPage = page
        } else { moviePlayback = playback }
    }

    func delivery() -> AdaptivePlaybackEngine.Delivery {
        if let request = pending.first(where: { $0.value.playback }) {
            // A cold Short may be waiting only on the public catalog. Use the
            // second worker for its immediate neighbour. A real rebuffer,
            // another foreground request or a full lookup keeps both slots.
            guard request.key == activeShortID, request.value.catalog == .quick,
                  canSpeculate(), shortPlayback?.hasPlayed != true,
                  !pending.contains(where: { $0.key != request.key && $0.value.playback }) else { return .recovering }
            return .startingShort
        }
        // The iframe doesn't expose its available throughput. Leave the
        // connection to it while it starts or rebuffers.
        if let moviePlayback, moviePlayback.usingWebPlayer, !moviePlayback.covered,
           !moviePlayback.ready || moviePlayback.buffering { return .recovering }
        let active = shortPlayback?.native != nil && shortPlayback?.covered == false ? shortPlayback : moviePlayback
        guard let active, !active.covered, let player = active.native,
              let item = player.currentItem else { return .steady }
        if active.buffering || player.timeControlStatus == .waitingToPlayAtSpecifiedRate { return .recovering }
        guard player.rate > 0 else {
            // Leave bandwidth for the current video to refill on return.
            if active.ready && active.hasPlayed && !active.ended && active.duration - active.position > 1 &&
                active.bufferedUntil < active.position + 0.75 { return .narrow }
            return .steady
        }
        if active.needsSkipData { return .recovering }
        let event = item.accessLog()?.events.last
        return .measure(waiting: false, available: active.bufferedUntil - active.position,
                        rate: Double(player.rate), observed: event?.observedBitrate ?? 0,
                        indicated: event?.indicatedBitrate ?? 0)
    }

    func needsOpening(_ id: String, now: ContinuousClock.Instant = .now) -> Bool {
        guard refusal(for: id, now: now) == nil, retryAfter[id].map({ $0 <= now }) ?? true,
              pending[id]?.playback != true else { return false }
        let previous = previousShort?.start.id == id ? previousShort : previousMovie?.start.id == id ? previousMovie : nil
        guard let slot = previous ?? prepared[id] else { return true }
        return slot.until <= now || slot.player.status == .failed || slot.player.currentItem == nil ||
            slot.player.currentItem?.status == .failed
    }

    func paceLookup(for id: String, spacing: Duration) async {
        guard pending[id] == nil, recent(id) == nil, refusal(for: id) == nil,
              retryAfter[id].map({ $0 <= .now }) ?? true else { return }
        if let lastBackgroundLookup {
            let next = lastBackgroundLookup.advanced(by: spacing)
            if next > .now {
                do { try await Task.sleep(until: next, clock: .continuous) } catch { return }
            }
        }
        if !Task.isCancelled { lastBackgroundLookup = .now }
    }

    private static func hasOpening(_ player: AVPlayer) -> Bool {
        guard player.status == .readyToPlay, let item = player.currentItem, item.status == .readyToPlay else { return false }
        let position = player.currentTime().seconds
        return YouTubePlayback.bufferedEnd(item.loadedTimeRanges, at: position,
                                           duration: item.duration.seconds) > position + 0.25
    }

    #if DEBUG
    var bufferedPlayers: Int {
        prepared.values.filter { $0.until > .now && Self.hasOpening($0.player) }.count
    }
    #endif

    func endWindow() {
        nearest.removeAll()
        retentionOrder.removeAll()
        playerLimit = 3
        lookupLimit = 8
        retryAfter = retryAfter.filter { $0.value > .now }
        if entries.count > lookupLimit {
            let keep = entries.sorted { $0.value.until > $1.value.until }.prefix(lookupLimit)
            entries = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
    }

    // Cache recently visited links for backtracking, but only request new
    // streams for openings close enough to actually buffer.
    func updateWindow(_ rows: [WatchVideo], transferring: String?, available: Int,
                      footprint: UInt64? = ProcessFootprint.bytes(), aggressive: Bool = false,
                      visible: Set<String> = []) -> ArraySlice<WatchVideo> {
        let slots = AdaptivePlaybackEngine.slots(available: available, footprint: footprint, retained: prepared.count,
                                                aggressive: aggressive)
        let now = ContinuousClock.now
        for (id, item) in prepared where item.until <= now { release(id) }
        for (id, entry) in entries where entry.until <= now { entries[id] = nil }
        retryAfter = retryAfter.filter { $0.value > now }
        earlyRetryUsedUntil = earlyRetryUsedUntil.filter { $0.value > now }
        // Start the clock after returning to a real screen. System
        // suspension and a buffering movie shouldn't consume the burst.
        if needsScreenRestore && slots > 0 && !rows.isEmpty && delivery().hasSpareBandwidth {
            needsScreenRestore = false
            restoreUntil = now.advanced(by: .seconds(6))
        }
        nearest = rows.prefix(min(WatchRequestQueue.homeLimit, slots)).enumerated().compactMap { rank, row in
            rank < WatchRequestQueue.regularLimit || visible.contains(row.id) || homeStart.contains(row.id) ? row.id : nil
        }
        let active = aggressive ? min(slots, AdaptivePlaybackEngine.expandedOpenings) : slots
        let window = rows.filter { refusal(for: $0.id, now: now) == nil && retryAfter[$0.id] == nil }.prefix(active)
        var ids = Set(window.map(\.id))
        if aggressive {
            // Retain only work already paid for. No new requests for cards
            // behind the viewer. The nearest new page always wins on pressure.
            var order = window.map(\.id)
            for id in retentionOrder {
                if ids.count >= slots { break }
                guard !ids.contains(id), id != transferring, let ready = prepared[id], ready.until > now,
                      ready.player.status != .failed, ready.player.currentItem?.status != .failed else { continue }
                ids.insert(id)
                order.append(id)
            }
            retentionOrder = order
        } else { retentionOrder.removeAll() }
        playerLimit = ids.count
        lookupLimit = max(8, slots * 2)
        keepPrepared(ids, transferring: transferring)
        if entries.count > lookupLimit {
            entries = entries.filter { ids.contains($0.key) || $0.key == transferring }
        }
        return window
    }

    func warm(_ video: WatchVideo, rank: Int, resume: Double, speed: Double, aggressive: Bool = false,
              load: @escaping @MainActor (WatchStreamCatalog) async throws -> WatchPlaybackStart) async {
        let id = video.id
        guard !Task.isCancelled, rank < playerLimit, canSpeculate(), refusal(for: id) == nil,
              retryAfter[id].map({ $0 <= .now }) ?? true,
              pending[id]?.playback != true, WatchMemory.available > AdaptivePlaybackEngine.reserve else { return }
        if let slot = prepared[id], slot.until > .now,
           slot.player.status != .failed, slot.player.currentItem?.status != .failed { return }
        let start = epoch
        await prepareNext(video, resumeAt: resume, speed: speed, distance: rank + 1, waitForReady: false,
                          bufferSeconds: AdaptivePlaybackEngine.openingSeconds, aggressive: aggressive, load: load)
        guard !Task.isCancelled, epoch == start, pending[id] == nil, canSpeculate() else { return }
        guard refusal(for: id) == nil, wanted.contains(id), rank < playerLimit else { return }
        if recent(id) == nil { delayOpening(id, transient: false) }
    }
}

/// Retain only the reason. Player errors and logs can contain signed URLs.
enum WatchStartIssue: Equatable {
    case unavailable, timedOut, seekTimedOut, connectionLost, interrupted, stopped, mediaReset, refused(WatchStreamRefusal)

    var logEvent: WatchPlaybackLog.Event {
        switch self {
        case .unavailable: .unavailable
        case .timedOut: .timeout
        case .seekTimedOut: .seekTimeout
        case .mediaReset: .mediaReset
        case .connectionLost: .connectionLost
        case .interrupted: .interrupted
        case .stopped: .stopped
        case .refused(.limited): .rateLimited
        case .refused(.verification): .verification
        case .refused(.restricted): .restricted
        case .refused(.externalOnly): .externalOnly
        }
    }

    var refusal: WatchStreamRefusal? {
        if case .refused(let value) = self { return value }
        return nil
    }

    var message: String {
        switch self {
        case .timedOut: "The stream took too long to start."
        case .seekTimedOut: "The video took too long to resume."
        case .mediaReset: "The system restarted media playback services."
        case .connectionLost: "The connection was lost."
        case .interrupted: "Playback was interrupted."
        case .stopped: "Playback stopped."
        case .refused: "YouTube declined the stream."
        case .unavailable: "Flow couldn’t play this format."
        }
    }

    /// A failed item can no longer tell us whether it was playing. Use
    /// the last good sample, and never turn a deliberate pause into a play.
    func recoveryPosition(_ position: Double, wasPlaying: Bool, short: Bool) -> Double? {
        guard wasPlaying, position.isFinite, position >= 0,
              isTransient(error: nil) || self == .stopped || (!short && self == .mediaReset) else { return nil }
        return position
    }

    func isTransient(error: Error?) -> Bool {
        if self == .timedOut || self == .seekTimedOut || self == .connectionLost { return true }
        guard self == .unavailable, let code = (error as? URLError)?.code else { return false }
        return [.networkConnectionLost, .cannotConnectToHost, .dnsLookupFailed, .notConnectedToInternet].contains(code)
    }

    static func failure(status: Int?, error: Error?, timedOut: Bool, started: Bool = false,
                        activeShort: Bool = false) -> Self {
        if let refusal = error as? WatchStreamRefusal { return .refused(refusal) }
        if status == 429 { return .refused(.limited) }
        if let status, [401, 403, 412, 451].contains(status) { return .refused(.restricted) }
        let networkCode = (error as? URLError)?.code
        if networkCode == .userAuthenticationRequired { return .refused(.restricted) }
        if let issue = error as? AVError, issue.code == .contentIsNotAuthorized { return .refused(.restricted) }
        if let error = error as NSError?, error.domain == AVFoundationErrorDomain,
           error.code == AVError.Code.mediaServicesWereReset.rawValue { return .mediaReset }
        if started && !activeShort { return .stopped }
        if networkCode == .timedOut || status == 408 || status == 504 { return .timedOut }
        if networkCode == .networkConnectionLost || status == 500 || status == 502 || status == 503 { return .connectionLost }
        if timedOut { return .timedOut }
        return started ? .stopped : .unavailable
    }
}

/// One automatic recovery per interruption. A new Play request or a stretch
/// of real playback can earn another try, never a seek or a sleeping phone.
struct WatchRecoveryBudget {
    private var used = false

    mutating func allow(short: Bool, resumed: Bool, advanced: Double) -> Bool {
        guard !used || (!short && (resumed || advanced >= 10)) else { return false }
        used = true
        return true
    }
}

/// A playing video can lose its connection after the first frame. A
/// user's pause, a covered viewer or a working seek resets the deadline.
struct WatchStreamProgress {
    static let backupDelay = Duration.seconds(2.5)
    private var waitingSince: ContinuousClock.Instant?
    private var emptySince: ContinuousClock.Instant?
    private var lastPosition = 0.0
    private var interval: UInt = 0

    /// Only shorten an empty start when a distinct, usable second
    /// candidate is already on hand. A slow but filling buffer gets time.
    mutating func emptyStart(waiting: Bool, buffered: Double, hasBackup: Bool,
                             interval: UInt = 0,
                             now: ContinuousClock.Instant = .now) -> Bool {
        stalled(waiting: waiting, position: buffered, now: now, timeout: .seconds(10),
                emptyWithBackup: hasBackup && buffered <= 0, interval: interval)
    }

    mutating func stalled(waiting: Bool, position: Double, now: ContinuousClock.Instant = .now,
                          timeout: Duration = .seconds(8), emptyWithBackup: Bool = false,
                          interval: UInt = 0) -> Bool {
        guard waiting, position.isFinite else { self = .init(); return false }
        // An entire pause/lock/unlock can fall between two AVPlayer samples.
        if self.interval != interval {
            self = .init()
            self.interval = interval
        }
        if let waitingSince, abs(position - lastPosition) < 0.05 {
            if waitingSince.duration(to: now) >= timeout { return true }
        } else {
            waitingSince = now
            lastPosition = position
            emptySince = nil
        }
        // Only continuous, empty buffering counts toward an early switch.
        // Don't charge time spent playing, paused, seeking or filling.
        guard emptyWithBackup else { emptySince = nil; return false }
        guard let emptySince else { self.emptySince = now; return false }
        return emptySince.duration(to: now) >= Self.backupDelay
    }
}

/// The iframe becoming ready only means its controls are available. Detect
/// an actual lack of progress without restarting ads, pauses or restrictions.
struct WatchEmbeddedProgress {
    // IFrame state 3 is buffering. Releasing the audio session in this
    // interval interrupts WebKit again as soon as the next frames arrive.
    static func wantsPlayback(state: Int, alreadyPlaying: Bool) -> Bool {
        state == 1 || (state == 3 && alreadyPlaying)
    }

    private var lastMovement: ContinuousClock.Instant?
    private var position: Double?
    private var awaitingFirstFrame = false

    // A ready iframe can sit at "unstarted" or cycle through cued and
    // buffering without delivering any frames. Keep one deadline across
    // those states. A pause, finish or cover ends the request.
    mutating func beginOpening(now: ContinuousClock.Instant = .now) {
        awaitingFirstFrame = true
        lastMovement = now
        position = nil
    }

    mutating func receive(state: Int, seconds: Double, now: ContinuousClock.Instant = .now) {
        if awaitingFirstFrame && (state == -1 || state == 5 || state == 3) { return }
        awaitingFirstFrame = false
        guard state == 1 || state == 3 else { self = .init(); return }
        if position.map({ abs($0 - seconds) >= 0.05 }) ?? true {
            lastMovement = now
            position = seconds
        }
    }

    func stalled(now: ContinuousClock.Instant = .now) -> Bool {
        lastMovement.map { $0.duration(to: now) >= .seconds(12) } ?? false
    }
}

/// One playback state for an AVPlayer stream or the embedded player.
/// The latter uses a nonpersistent cookie store and owns its controls.
@MainActor
final class YouTubePlayback: NSObject, ObservableObject, WKScriptMessageHandler, WKNavigationDelegate, UIGestureRecognizerDelegate {
    private let audioSession: WatchMovieAudio
    private let audioOwner = UUID()
    var pictureActive = false {
        didSet {
            if oldValue != pictureActive {
                updateAudio()
                record(pictureActive ? .pipStarted : .pipStopped)
            }
        }
    }

    init(audioSession: WatchMovieAudio = .shared) {
        self.audioSession = audioSession
        super.init()
    }

    // All audible Flow players need the playback category, regardless of
    // whether there's a movie layer, a PiP controller or a Lock Screen card.
    private func updateAudio() {
        let audible = (native != nil || web != nil) && !covered && !muted
        audioSession.request(audioOwner, playing: audible && (playing || pictureActive),
                             pausedInPlace: audible && pausedInPlace && sceneIsActive && !ended && ready)
    }

    @Published private(set) var playing = false {
        didSet { if oldValue != playing { updateAudio() } }
    }
    @Published private(set) var ready = false
    @Published private(set) var position: Double = 0
    @Published private(set) var bufferedUntil: Double = 0
    private var presentation: Presentation = .movie
    @Published private(set) var duration: Double = 0
    @Published private(set) var rate: Double = 1
    @Published private(set) var held = false
    @Published private(set) var error: String?
    @Published private(set) var embeddedListing: WatchVideo?
    @Published private(set) var rates = WatchTimeline.rates
    @Published private(set) var hasPlayed = false
    private(set) var startIssue: WatchStartIssue?
    private(set) var recoveryPosition: Double?
    private var progressInterval: UInt = 0
    private var pausedInPlace = false
    #if DEBUG && targetEnvironment(simulator)
    private weak var pausedItem: AVPlayerItem?
    private var playRequest: ContinuousClock.Instant?
    @Published private(set) var resumeSample = ""
    #endif
    private var replayEnabled = false
    private var queuedOpening: AVPlayerItem?
    private weak var replayAttempt: AVPlayerItem?
    @Published private(set) var completedLoops = 0
    private(set) var resumedMovie = false
    private(set) var advancedSeconds = 0.0
    private var retryOnPlay: AsyncStream<Void>.Continuation?
    private var retryRequested = false
    private var sceneIsActive = true
    private var offline = false
    var allowBackgroundAudio = false
    // A second command can arrive while the replacement player is seeking,
    // before it has controls of its own.
    private enum RemoteResume { case idle, requested, paused }
    private var remoteResume = RemoteResume.idle
    var awaitingRemoteStart: Bool { remoteResume == .requested }
    private var mayStartInBackground: Bool {
        presentation == .movie && !covered && awaitingRemoteStart && allowBackgroundAudio
    }
    var usingWebPlayer: Bool { web != nil }
    @Published private(set) var muted = false {
        didSet { if oldValue != muted { updateAudio() } }
    }
    /// Nil when this player doesn't expose a selectable caption track.
    @Published private(set) var captions: Bool?
    @Published private(set) var ended = false
    @Published private(set) var native: AVPlayer?
    @Published private(set) var buffering = false
    @Published private(set) var currentSize = CGSize.zero
    var displayedDimensions: String? {
        let size = currentSize
        guard
              (1...16384).contains(size.width), (1...16384).contains(size.height) else { return nil }
        return "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
    }

    static func movieSizes(_ variants: [CGSize]) -> [Int: CGSize] {
        var sizes = [Int: CGSize]()
        for size in variants where (144...8192).contains(size.width) && (144...8192).contains(size.height) {
            let edge = Int(min(size.width, size.height).rounded())
            guard edge <= 2160 else { continue }
            if let old = sizes[edge], old.width * old.height >= size.width * size.height { continue }
            sizes[edge] = size
        }
        return sizes
    }
    private var movieSizes = [Int: CGSize]()
    private var legibleGroup: AVMediaSelectionGroup?
    private var shortAudioGroup: AVMediaSelectionGroup?
    @Published private(set) var shortAudioIndex: Int?
    @Published private(set) var shortQuality: Int?
    @Published private(set) var shortMaximum: Int?
    var shortAudioTracks: [String] { shortAudioGroup?.options.map(\.displayName) ?? [] }
    var shortResolution: Int? {
        guard let size = native?.currentItem?.presentationSize else { return nil }
        let edge = min(size.width, size.height)
        return (1...16384).contains(edge) ? Int(edge.rounded()) : nil
    }

    func selectShortAudio(_ index: Int) {
        guard let item = native?.currentItem, let group = shortAudioGroup, group.options.indices.contains(index) else { return }
        item.select(group.options[index], in: group)
        queuedOpening?.select(group.options[index], in: group)
        shortAudioIndex = group.options.firstIndex { $0 == item.currentMediaSelection.selectedMediaOption(in: group) }
    }

    func selectShortQuality(_ cap: Int?) {
        guard let item = native?.currentItem, let maximum = shortMaximum, (144...maximum).contains(cap ?? maximum) else { return }
        shortQuality = cap
        item.preferredMaximumResolution = Presentation.short.maximumSize(cap ?? maximum)
        queuedOpening?.preferredMaximumResolution = item.preferredMaximumResolution
    }
    @Published private(set) var movieHeights: [Int] = []
    @Published private(set) var movieQuality: Int?
    @Published private(set) var minimizeRequest = 0

    func selectMovieQuality(_ cap: Int?) {
        guard let maximum = movieHeights.last, movieHeights.contains(cap ?? maximum) else { return }
        movieQuality = cap
        if let item = native?.currentItem {
            Self.applyQuality(to: item, size: cap.flatMap { movieSizes[$0] })
        }
    }

    nonisolated static func applyQuality(to item: AVPlayerItem, size: CGSize?) {
        // Remove both restrictions when returning to adaptive playback.
        // Existing buffered segments can still play at the prior resolution.
        item.preferredPeakBitRate = 0
        item.preferredMaximumResolution = size ?? .zero
    }

    private var volumeObservation: AnyCancellable?
    private var trackObservation: AnyCancellable?
    private var captionPolicy = WatchCaptionPolicy(preferred: false)
    private var captionTask: Task<Void, Never>?
    private var captionLoader: WatchCaptions.Loader?
    private(set) var previewSeconds = 0.0
    private var previewOutput: AVPlayerItemLegibleOutput?
    @Published private var previewText: String?
    private var timedCaptions: WatchCaptions?
    var captionLine: String? { captions == true ? (timedCaptions?.text(at: position) ?? previewText) : nil }
    private var id = ""
    private var preferredRate: Double = 1
    private var touchDownRate: Double?
    private var requestedRate: Double?
    private var rateChange: Task<Void, Never>?
    var holdRate: Double = 2
    struct SpeedNotice: Equatable {
        let locking: Bool
        let pending: Bool
        let speed: Double
        var text: String {
            let rate = WatchTimeline.speedLabel(speed)
            if pending { return locking ? "Release to lock at \(rate)" : "Release to return to \(rate)" }
            return locking ? "Locked at \(rate)" : "Unlocked · \(rate)"
        }
    }
    @Published private(set) var speedNotice: SpeedNotice?
    @Published private(set) var shortDescriptionRequest = 0
    private weak var library: WatchLibrary?
    private var short = false
    private var drag: WatchSpeedDrag?
    private var clearNotice: Task<Void, Never>?
    private weak var web: WKWebView?
    private var timeout: Task<Void, Never>?
    private var embeddedProgress = WatchEmbeddedProgress()
    @Published private(set) var canReloadEmbed = false
    private var timeBeforeSeek: Date?
    private var skipWindow: WatchTimeline.SkipWindow?
    private var skipBudget = 0.0

    /// Give a close landing priority over *new* speculative requests. An
    /// exceptionally long break must not starve the rest of the feed.
    var needsSkipData: Bool {
        guard let skipWindow, skipWindow.start - position <= 8 * rate,
              skipWindow.landing - position <= skipBudget else { return false }
        return bufferedUntil < min(duration, skipWindow.landing + rate)
    }

    func prepareSkips(_ markers: [WatchSegment]) {
        guard let item = native?.currentItem, presentation != .preview, ready else { return }
        let next = markers.isEmpty || !playing ? nil :
            WatchTimeline.skipWindow(at: position, speed: rate, duration: duration, in: markers)
        guard next != nil || skipWindow != nil else { return }
        let base = presentation.forwardDuration(speed: rate)
        // Extend the same item and clock (including during PiP). Sample the
        // stream cost at break changes instead of copying access logs every tick.
        if next != skipWindow {
            skipWindow = next
            let bps = next == nil ? 0 : item.accessLog()?.events.last?.indicatedBitrate ?? 0
            let spare = max(0, WatchMemory.available - AdaptivePlaybackEngine.reserve)
            let bytes = min(96 * 1_048_576, spare / 8)
            skipBudget = base + min(150, Double(bytes) * 8 / max(1_000_000, bps))
        }
        let needed = (next?.through ?? position) - position
        let target = max(base, min(skipBudget, ceil(needed / 5) * 5))
        if item.preferredForwardBufferDuration != target { item.preferredForwardBufferDuration = target }
    }
    private var preview = false

    func makeView(id: String, start: Double, speed: Double, hold: Double, captionsOn: Bool = false) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = false
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(self, name: "illucetPlayer")
        let view = WKWebView(frame: .zero, configuration: config)
        view.scrollView.isScrollEnabled = false
        view.isOpaque = true
        view.backgroundColor = .black
        view.navigationDelegate = self
        let press = UILongPressGestureRecognizer(target: self, action: #selector(press(_:)))
        press.minimumPressDuration = 0.35
        press.allowableMovement = 20
        press.cancelsTouchesInView = false
        press.delegate = self
        view.addGestureRecognizer(press)
        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swipeDown))
        swipe.direction = .down
        swipe.delegate = self
        swipe.cancelsTouchesInView = false
        view.addGestureRecognizer(swipe)
        web = view
        self.id = id
        preferredRate = speed
        holdRate = hold
        guard YouTubeIdentity.isVideo(id),
              let origin = Self.origin(Bundle.main.bundleIdentifier) else {
            fail("This video can’t be opened.")
            return view
        }
        let offset = start.isFinite ? Int(min(max(start, 0), 100_000_000)) : 0
        let html = """
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1">
        <meta name="referrer" content="strict-origin-when-cross-origin">
        <style>html,body,#player{margin:0;width:100%;height:100%;background:black;border:0;overflow:hidden}</style>
        </head><body><div id="player"></div>
        <script>
        let player, timer, sentListing = false;
        const send = body => window.webkit.messageHandlers.illucetPlayer.postMessage({id:"\(id)", ...body});
        function sample(rateChanged) {
          if (!player || !player.getPlayerState) return;
          const url = player.getVideoUrl();
          const current = url && new URL(url,location.href).searchParams.get("v");
          if (current && current !== "\(id)") { player.pauseVideo(); clearInterval(timer); send({error: -1}); return; }
          if (!sentListing && current === "\(id)" && player.getPlayerState() === 1 && typeof player.getVideoData === "function") {
            try {
              const info = player.getVideoData();
              if (info && info.video_id === current && typeof info.title === "string" && info.title) {
                sentListing = true;
                send({listing:{video:current,title:info.title.slice(0,512),author:String(info.author||"").slice(0,512)}});
              }
            } catch { sentListing = true; } // Optional metadata must never interrupt playback updates.
          }
          send({state:player.getPlayerState(), position:player.getCurrentTime()||0,
                duration:player.getDuration()||0,rate:player.getPlaybackRate()||1,
                muted:player.isMuted(), rates:player.getAvailablePlaybackRates(), rateChanged:rateChanged === true});
        }
        function onYouTubeIframeAPIReady() {
          player = new YT.Player("player", {
            width:"100%",height:"100%",videoId:"\(id)",
            playerVars:{playsinline:1,controls:1,cc_load_policy:\(captionsOn ? 1 : 0),fs:1,autoplay:1,start:\(offset),origin:"\(origin.absoluteString)"},
            events:{
              onReady:()=>{send({ready:true});sample();timer=setInterval(sample,400)},
              onStateChange:sample,onPlaybackRateChange:()=>sample(true),onApiChange:sample,
              onError:event=>{clearInterval(timer);send({error:event.data})}
            }
          });
        }
        </script>
        <script src="https://www.youtube.com/iframe_api"></script></body></html>
        """
        view.loadHTMLString(html, baseURL: origin)
        timeout?.cancel()
        embeddedProgress = .init()
        timeout = Task { [weak self, weak view] in
            let deadline = ContinuousClock.now.advanced(by: .seconds(25))
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, let view, self.web === view else { return }
                guard !covered, UIApplication.shared.applicationState == .active else {
                    embeddedProgress = .init()
                    continue
                }
                if !ready, .now >= deadline {
                    fail("YouTube didn’t load. Check your connection and try again.", reloadable: true)
                    return
                }
                if ready, embeddedProgress.stalled(), !canReloadEmbed {
                    record(.timeout)
                    error = hasPlayed ? "YouTube playback stalled." : "YouTube hasn’t started playing."
                    canReloadEmbed = true
                }
            }
        }
        return view
    }

    static func origin(_ bundle: String?) -> URL? {
        guard let bundle, bundle.wholeMatch(of: /[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+/) != nil else { return nil }
        return URL(string: "https://" + bundle.lowercased())
    }

    static func embeddedVideo(_ info: [String: String], matching id: String) -> WatchVideo? {
        guard info["video"] == id, let title = WatchVideo.safeText(info["title"]) else { return nil }
        let video = WatchVideo(id: id, title: title, creator: WatchVideo.safeText(info["author"]))
        return video.valid ? video : nil
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.webView === web, message.frameInfo.isMainFrame, message.name == "illucetPlayer",
              let body = message.body as? [String: Any], body["id"] as? String == id else { return }
        if let info = body["listing"] as? [String: String] {
            embeddedListing = Self.embeddedVideo(info, matching: id)
            return
        }
        if let code = body["error"] as? Int {
            fail(code == 101 || code == 150
                 ? "The creator only allows playback on YouTube."
                 : "YouTube couldn’t play this video here (error \(code)).")
            return
        }
        if body["ready"] as? Bool == true {
            if !ready && !covered { embeddedProgress.beginOpening() }
            ready = true
            if canReloadEmbed { error = nil; canReloadEmbed = false }
        }
        if let available = body["rates"] as? [Double] {
            let supported = available.filter { WatchTimeline.rates.contains($0) }
            if !supported.isEmpty && rates != supported { rates = supported }
        }
        guard let state = body["state"] as? Int, let seconds = body["position"] as? Double,
              let length = body["duration"] as? Double, let rate = body["rate"] as? Double,
              seconds.isFinite, length.isFinite, seconds >= 0, length >= 0, rate.isFinite, rate > 0 else { return }
        if ready {
            embeddedProgress.receive(state: covered ? 2 : state, seconds: seconds)
            if canReloadEmbed && !embeddedProgress.stalled() {
                error = nil
                canReloadEmbed = false
            }
        }
        guard ready else { return }
        let silent = body["muted"] as? Bool ?? false
        let wantsPlayback = WatchEmbeddedProgress.wantsPlayback(state: state, alreadyPlaying: playing)
        let finished = state == 0 && hasPlayed
        let firstPlay = state == 1 && !hasPlayed
        if muted != silent { muted = silent }
        if buffering != (state == 3) { buffering = state == 3 }
        if playing != wantsPlayback { playing = wantsPlayback }
        if playing && covered { resumeOnReveal = true; pause() }
        if ended != finished { ended = finished }
        if firstPlay { hasPlayed = true }
        if length > 0, duration != length { duration = length }
        let current = finished ? duration : seconds
        if position != current, timeBeforeSeek.map({ Date.now.timeIntervalSince($0) > 0.65 }) ?? true {
            position = current
        }
        receiveEmbeddedRate(rate, changed: body["rateChanged"] as? Bool == true, firstPlay: firstPlay)
    }

    /// The embedded player's own speed menu can change the rate without going
    /// through chooseSpeed. Polls and echoes of a hold must leave the session alone.
    func receiveEmbeddedRate(_ rate: Double, changed: Bool, firstPlay: Bool) {
        if self.rate != rate { self.rate = rate }
        if firstPlay, rate != preferredRate, rates.contains(preferredRate) { setRate(preferredRate) }
        guard !held, requestedRate == nil, hasPlayed, rates.contains(rate) else { return }
        preferredRate = rate
        if changed, !firstPlay, !ended, let library, rate != library.speed(short: short) {
            library.selectSpeed(rate, short: short)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        if navigationAction.targetFrame?.isMainFrame == false { return .allow }
        guard let url = navigationAction.request.url else { return .cancel }
        if url.absoluteString == "about:blank" { return .allow }
        if let origin = Self.origin(Bundle.main.bundleIdentifier),
           url == origin || url.absoluteString == origin.absoluteString + "/" { return .allow }
        if navigationAction.navigationType == .linkActivated, url.scheme == "https",
           let host = url.host?.lowercased(), host == "youtube.com" || host.hasSuffix(".youtube.com") {
            await UIApplication.shared.open(url)
        }
        return .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === web else { return }
        fail("The YouTube player stopped.", reloadable: true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard webView === web, (error as? URLError)?.code != .cancelled else { return }
        fail("YouTube couldn’t load the player.", reloadable: true)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFail: navigation, withError: error)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // Capture before WebKit and the embedded player's own gestures run.
        if !held { touchDownRate = requestedRate ?? rate }
        return true
    }

    @objc private func swipeDown() {
        if !held { minimizeRequest += 1 }
    }

    @objc private func press(_ recognizer: UILongPressGestureRecognizer) {
        let y = recognizer.location(in: recognizer.view).y
        switch recognizer.state {
        case .began:
            if short, let view = recognizer.view, y >= view.bounds.height * 0.7 {
                shortDescriptionRequest &+= 1
            } else { startHolding(at: y) }
        case .changed: moveHold(to: y)
        case .ended: finishHolding(at: y)
        case .failed, .cancelled: hold(false)
        default: break
        }
    }

    private var opening: WatchPlaybackLog.Opening?

    func useSession(_ library: WatchLibrary, short: Bool, offline: Bool = false, opening: WatchPlaybackLog.Opening? = nil) {
        self.library = library
        self.short = short
        self.offline = offline
        self.opening = opening
        record(.open)
    }

    func record(_ event: WatchPlaybackLog.Event, failure: WatchPlaybackLog.Failure? = nil) {
        #if DEBUG
        guard let log = library?.playbackLog, log.enabled else { opening = nil; return }
        let kind: WatchPlaybackLog.Kind = offline ? .offline : usingWebPlayer ? .embedded : short ? .short : .movie
        let state: WatchPlaybackLog.State = ended ? .ended : buffering ? .buffering :
            playing ? .playing : ready ? .paused : .opening
        log.record(event, kind: kind, state: state, position: position, bufferedUntil: bufferedUntil,
                   failure: failure, timing: opening?.sample(event))
        if event == .started || event.isFailure { opening = nil }
        #endif
    }

    func sceneChanged(_ phase: ScenePhase) {
        progressInterval &+= 1
        sceneIsActive = phase == .active
        if !sceneIsActive { discardReplay() }
        if pausedInPlace {
            if phase == .active { primePausedItem() }
            if phase == .background { updateAudio() }
        }
        retryOnPlay?.yield()
        switch phase {
        case .active: record(.active)
        case .inactive: record(.inactive)
        case .background: record(.background)
        @unknown default: break
        }
    }

    func chooseSpeed(_ speed: Double) {
        guard ready, rates.contains(speed) else { return }
        hold(false)
        speedNotice = nil
        library?.selectSpeed(speed, short: short)
        setRate(speed)
    }

    func startHolding(at y: CGFloat) {
        guard ready, !held, rates.contains(holdRate) else { return }
        clearNotice?.cancel()
        speedNotice = nil
        hold(true)
        if library?.canLockSpeed == true { drag = WatchSpeedDrag(y: y) }
    }

    func moveHold(to y: CGFloat) {
        guard held, let library, drag != nil else { return }
        let wasArmed = drag?.armed
        drag?.move(to: y)
        guard wasArmed != drag?.armed else { return }
        let locking = !library.speedLocked(short: short)
        speedNotice = drag?.armed == true && library.showLockNotice
            ? SpeedNotice(locking: locking, pending: true,
                          speed: locking ? holdRate : library.baseSpeed(short: short)) : nil
    }

    func finishHolding(at y: CGFloat) {
        guard held else { return }
        moveHold(to: y)
        guard drag?.armed == true, let library, library.canLockSpeed else { hold(false); return }
        let locking = !library.speedLocked(short: short)
        if locking { library.selectSpeed(preferredRate, short: short) }
        library.setSpeedLocked(locking, short: short)
        preferredRate = library.speed(short: short)
        hold(false)
        guard library.showLockNotice else { return }
        speedNotice = SpeedNotice(locking: locking, pending: false, speed: preferredRate)
        clearNotice = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1400)) } catch { return }
            self?.speedNotice = nil
        }
    }

    func hold(_ down: Bool) {
        guard ready, down != held else { return }
        if down { preferredRate = touchDownRate ?? rate }
        else { drag = nil; speedNotice = nil }
        touchDownRate = nil
        held = down
        setRate(down ? holdRate : preferredRate)
    }

    func setRate(_ speed: Double) {
        guard rates.contains(speed) else { return }
        if !held { preferredRate = speed }
        if let native {
            native.currentItem?.preferredForwardBufferDuration = presentation.forwardDuration(speed: speed)
            if !held { native.defaultRate = Float(speed) }
            if native.rate > 0 { native.rate = Float(speed) }
            rate = speed
            return
        }
        if preview { rate = speed; return }
        rateChange?.cancel()
        requestedRate = speed
        applyRate(speed)
        // Playback-rate changes are asynchronous. The iframe may still deliver
        // its own long-press event just after recognition or release.
        rateChange = Task { [weak self] in
            for delay in [200, 400, 600] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self, requestedRate == speed else { return }
                if rate != speed { applyRate(speed) }
            }
            self?.requestedRate = nil
        }
    }

    private func applyRate(_ speed: Double) {
        web?.evaluateJavaScript("player.setPlaybackRate(\(speed))")
    }

    // The movie remains mounted behind Shorts. Preserve a deliberate pause
    // even if the next screen arrives while a stream is still resolving.
    @Published private(set) var covered = false
    private var resumeOnReveal = false

    func setCovered(_ value: Bool) {
        guard covered != value else { return }
        covered = value
        if value { discardReplay() }
        record(value ? .cover : .reveal)
        updateAudio()
        if value {
            // A tap can arrive before the first periodic sample, or just
            // after iOS has paused a movie from Control Center.
            resumeOnReveal = retryRequested || (native.map { $0.timeControlStatus != .paused } ?? playing)
            pause()
        } else {
            if resumeOnReveal && !playing && !ended { playPause() }
            resumeOnReveal = false
        }
    }

    func retireShort() {
        // The old page may live on during a drag or while its seek is pending.
        // It cannot resume over the next page even if a late sample arrives.
        setCovered(true)
        native?.isMuted = true
        web?.pauseAllMediaPlayback(completionHandler: nil)
    }

    func remotePlay() {
        guard presentation == .movie, !covered, !playing else { return }
        if remoteResume == .paused {
            record(.remotePlay)
            remoteResume = .requested
        } else if ready && native != nil {
            togglePlayback(remote: true)
        }
    }

    func playPause() {
        togglePlayback(remote: false)
    }

    /// Keep the active timestamp and the same render pipeline. A preroll
    /// prepares the next samples without a seek, sound or a second player.
    private func primePausedItem() {
        guard pausedInPlace, sceneIsActive, !covered, hasPlayed, !ended, ready,
              startIssue == nil, retryOnPlay == nil, let native, native.status == .readyToPlay,
              let item = native.currentItem, item.status == .readyToPlay, !native.isExternalPlaybackActive,
              native.timeControlStatus == .paused, native.rate == 0, rate > 0 else { return }
        native.preroll(atRate: Float(rate)) { _ in }
    }

    private func togglePlayback(remote: Bool) {
        guard ready, !covered || playing else { return }
        record(playing ? .pause : remote ? .remotePlay : .play)
        progressInterval &+= 1
        if let native {
            if playing {
                retryRequested = false
                remoteResume = .idle
                pausedInPlace = presentation != .preview && hasPlayed && !covered && startIssue == nil
                #if DEBUG && targetEnvironment(simulator)
                if presentation == .movie, WatchBrowser.liveShelf {
                    playRequest = nil
                    pausedItem = native.currentItem
                    resumeSample = ""
                }
                #endif
                native.pause()
                primePausedItem()
            } else {
                pausedInPlace = false
                if presentation != .preview, hasPlayed {
                    if presentation == .movie { resumedMovie = true }
                    // A tap can arrive before the next player status poll.
                    // A failed item cannot be restarted by setting its rate.
                    if retryOnPlay != nil || startIssue != nil ||
                        native.status == .failed || native.currentItem?.status == .failed {
                        remoteResume = remote ? .requested : .idle
                        retryRequested = true
                        retryOnPlay?.yield()
                        return
                    }
                }
                if ended { seek(0) }
                #if DEBUG && targetEnvironment(simulator)
                if presentation == .movie, WatchBrowser.liveShelf { playRequest = .now }
                #endif
                if !muted && presentation != .preview { audioSession.request(audioOwner, playing: true) }
                native.playImmediately(atRate: Float(rate))
            }
            updateNativeState(native)
            return
        }
        if preview { playing.toggle(); hasPlayed = true; return }
        web?.evaluateJavaScript(playing ? "player.pauseVideo()" : "player.playVideo()")
    }

    func setMuted(_ enabled: Bool) {
        guard ready, muted != enabled else { return }
        if let native { native.isMuted = enabled; muted = native.isMuted; return }
        if preview { muted = enabled; return }
        web?.evaluateJavaScript(enabled ? "player.mute();sample()" : "player.unMute();sample()")
    }

    var manualCaptions: Bool? { captionPolicy.manual }

    func configureCaptions(preferred: Bool, atZero: Bool) {
        volumeObservation = nil
        captionPolicy.preferred = preferred
        guard atZero, captionPolicy.followsVolume else {
            captionVolumeChanged(toZero: false)
            return
        }
        let session = AVAudioSession.sharedInstance()
        captionVolumeChanged(toZero: session.outputVolume == 0)
        volumeObservation = session.publisher(for: \.outputVolume, options: [.initial, .new])
            .map { @Sendable in $0 == 0 }.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] zero in self?.captionVolumeChanged(toZero: zero) }
    }

    func captionVolumeChanged(toZero zero: Bool) {
        captionPolicy.volumeChanged(toZero: zero)
        applyCaptions()
    }

    func setCaptions(_ enabled: Bool) {
        volumeObservation = nil
        captionPolicy.choose(enabled)
        applyCaptions()
    }

    private func applyCaptions() {
        guard ready else { return }
        let enabled = captionPolicy.enabled
        guard let item = native?.currentItem else {
            if preview && captions != nil { captions = enabled }
            return
        }
        guard enabled else {
            stopCaptionWork(on: item)
            if captions == true { captions = false }
            return
        }
        // Automatic CC waits for playback. A deliberate tap also works while
        // paused. Until then even inspecting the legible group is unnecessary.
        guard (hasPlayed || captionPolicy.manual == true), captions != nil else { return }
        if let group = legibleGroup {
            if presentation == .preview && previewOutput == nil {
                let output = AVPlayerItemLegibleOutput()
                output.suppressesPlayerRendering = true
                output.setDelegate(self, queue: .main)
                item.add(output)
                previewOutput = output
            }
            // Selecting is asynchronous. Reading currentMediaSelection here
            // would return the old track and invert the next tap.
            captions = item.selectCaptions(true, in: group) != nil
        } else if timedCaptions != nil {
            captions = enabled
        } else if captionTask == nil {
            captions = true // The same button can cancel a pending selection.
            // A CC tap is user-initiated even when paused. Only automatic
            // selection runs at utility priority after playback has begun.
            let priority: TaskPriority = captionPolicy.manual == true ? .userInitiated : .utility
            captionTask = Task(priority: priority) { [weak self, captionLoader] in
                let group = try? await item.asset.loadMediaSelectionGroup(for: .legible)
                guard !Task.isCancelled, self?.native?.currentItem === item,
                      self?.captionPolicy.enabled == true else { return }
                if let group, !group.options.isEmpty, let self {
                    captionTask = nil
                    legibleGroup = group
                    trackObservation = NotificationCenter.default.publisher(
                        for: AVPlayerItem.mediaSelectionDidChangeNotification, object: item)
                        .receive(on: DispatchQueue.main)
                        .sink { [weak self] notification in
                            guard let self, let item = notification.object as? AVPlayerItem,
                                  native?.currentItem === item, let group = legibleGroup, captionPolicy.enabled else { return }
                            let selected = item.currentMediaSelection.selectedMediaOption(in: group) != nil
                            if selected != captions { captions = selected }
                        }
                    applyCaptions()
                    return
                }
                do {
                    let track = try await captionLoader?()
                    guard !Task.isCancelled, let self, native?.currentItem === item, captionPolicy.enabled else { return }
                    captionTask = nil
                    timedCaptions = track
                    captions = track == nil ? nil : true
                } catch {
                    guard !Task.isCancelled, let self, native?.currentItem === item else { return }
                    captionTask = nil
                    captions = false // Leave a retry available after a transient failure.
                }
            }
        }
    }

    private func stopCaptionWork(on item: AVPlayerItem) {
        captionTask?.cancel()
        captionTask = nil
        if let group = legibleGroup { item.select(nil, in: group) }
        if let previewOutput { item.remove(previewOutput) }
        previewOutput = nil
        if previewText != nil { previewText = nil }
    }

    private func releaseCaptions(on item: AVPlayerItem) {
        volumeObservation = nil
        trackObservation = nil
        stopCaptionWork(on: item)
        legibleGroup = nil
        timedCaptions = nil
        captionLoader = nil
        captions = nil
    }

    func pause() {
        if pausedInPlace {
            pausedInPlace = false
            updateAudio()
        }
        hold(false)
        progressInterval &+= 1
        if awaitingRemoteStart { remoteResume = ready ? .idle : .paused }
        retryRequested = false
        if let native {
            if playing { record(.pause) }
            // The periodic progress sample can lag a seek or a system resume.
            native.pause()
            updateNativeState(native)
        } else if playing { playPause() }
    }

    /// A first open always waits for the foreground. Only a requested
    /// recovery with background audio enabled can start offscreen.
    func canStartPlayback() async -> Bool {
        while UIApplication.shared.applicationState == .background && !mayStartInBackground {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return false }
        }
        return !Task.isCancelled
    }

    func setShortReplay(_ enabled: Bool) {
        replayEnabled = enabled
        if !enabled { discardReplay() }
    }

    /// Keep one opening on the same decoder queue. Using the current asset
    /// preserves the validated stream, language, and time mapping. Never
    /// start a competing player or seek before the last sample has played.
    private func prepareReplay(_ queue: AVQueuePlayer) {
        guard replayEnabled, !covered, sceneIsActive, !ended, hasPlayed,
              let current = queue.currentItem, current.status == .readyToPlay else { return }
        if let queuedOpening {
            #if DEBUG
            if WatchBrowser.liveShelf, Self.bufferedEnd(queuedOpening.loadedTimeRanges, at: 0, duration: duration) > 0.1 {
                WatchSwipeTrial.shelfMark("primed")
            }
            #endif
            if queuedOpening.status == .failed { discardReplay(retry: false) }
            return
        }
        guard playing, !buffering, current !== replayAttempt, duration > 0,
              duration - position <= max(10, 10 * rate) || bufferedUntil >= duration - 0.1,
              WatchMemory.canPrepare() else { return }
        replayAttempt = current
        let opening = AVPlayerItem(asset: current.asset)
        opening.preferredForwardBufferDuration = 3
        opening.preferredPeakBitRate = current.preferredPeakBitRate
        opening.preferredMaximumResolution = current.preferredMaximumResolution
        if let group = shortAudioGroup, let index = shortAudioIndex, group.options.indices.contains(index) {
            opening.select(group.options[index], in: group)
        }
        if let group = legibleGroup, captionPolicy.enabled {
            _ = opening.selectCaptions(true, in: group)
        }
        guard queue.canInsert(opening, after: current) else { return }
        queuedOpening = opening
        queue.insert(opening, after: current)
        queue.actionAtItemEnd = .advance
        #if DEBUG
        if WatchBrowser.liveShelf { WatchSwipeTrial.shelfMark("queued") }
        #endif
    }

    /// iOS can change the current item before publishing the end notice.
    /// Only discard the standby, never a new pass already on screen.
    func discardReplay(retry: Bool = true) {
        if retry { replayAttempt = nil }
        guard let opening = queuedOpening, let queue = native as? AVQueuePlayer else { return }
        queue.actionAtItemEnd = .pause
        guard opening !== queue.currentItem else { return }
        queuedOpening = nil
        if queue.items().contains(where: { $0 === opening }) { queue.remove(opening) }
    }

    private func acceptReplay(_ queue: AVQueuePlayer) {
        guard let opening = queuedOpening, queue.currentItem === opening else { return }
        queue.actionAtItemEnd = .pause
        queuedOpening = nil
        replayAttempt = nil
        opening.preferredForwardBufferDuration = Presentation.short.forwardDuration(speed: rate)
        timeBeforeSeek = nil
        progressInterval &+= 1
        position = 0
        bufferedUntil = Self.bufferedEnd(opening.loadedTimeRanges, at: 0, duration: duration)
        captionTask?.cancel()
        captionTask = nil
        trackObservation = nil
        legibleGroup = nil
        if captionPolicy.enabled { applyCaptions() }
        completedLoops &+= 1
        #if DEBUG
        if WatchBrowser.liveShelf {
            WatchSwipeTrial.shelfMark("loop")
            if queue.timeControlStatus == .playing { WatchSwipeTrial.shelfMark("running") }
        }
        #endif
    }

    /// A restart is an explicit request to play, including from a paused
    /// preview handoff. A normal scrub must retain the user's pause state.
    func restartFromBeginning() {
        guard ready, !covered, duration > 0 else { return }
        seek(0)
        if let native {
            if retryOnPlay != nil || startIssue != nil || native.status == .failed || native.currentItem?.status == .failed {
                if !playing { playPause() }
                return
            }
            native.play()
            updateNativeState(native)
        } else if preview {
            playing = true
            hasPlayed = true
        } else {
            web?.evaluateJavaScript("player.playVideo()")
        }
    }

    func seek(_ seconds: Double) {
        seek(seconds, skipping: false)
    }

    func seek(_ seconds: Double, skipping: Bool) {
        guard ready, seconds.isFinite, duration > 0 else { return }
        progressInterval &+= 1
        position = min(duration, max(0, seconds))
        record(.seek)
        timeBeforeSeek = .now
        ended = false
        if let native {
            if retryOnPlay != nil { return }
            let target = CMTime(seconds: position, preferredTimescale: 600)
            bufferedUntil = Self.bufferedEnd(native.currentItem?.loadedTimeRanges ?? [], at: position, duration: duration)
            guard skipping else {
                native.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
                return
            }
            // A forward-only tolerance permits the next frame, never one
            // inside the skipped segment. Honor pauses and intervening seeks.
            let stamp = timeBeforeSeek
            let advance = playing && !covered && native.rate > 0 && bufferedUntil > position + rate
            native.seek(to: target, toleranceBefore: .zero, toleranceAfter: CMTime(value: 1, timescale: 30)) {
                [weak self, weak native] finished in
                guard finished else { return }
                Task { @MainActor in
                    guard let self, let native, self.native === native, self.timeBeforeSeek == stamp else { return }
                    self.timeBeforeSeek = nil
                }
            }
            // Issue the rate together with the seek, only for a verified
            // buffered landing. A later pause always wins.
            if advance { native.playImmediately(atRate: Float(rate)) }
            return
        }
        web?.evaluateJavaScript("player.seekTo(\(position),true)")
    }

    /// Only full-length movies can use external playback or continue in the background.
    enum Presentation {
        case movie, short, preview

        // AVFoundation may round this target to a segment boundary. Keep a
        // rolling window instead of trying to fill it before starting playback.
        func forwardDuration(speed: Double) -> Double {
            let rate = speed.isFinite ? min(2, max(1, speed)) : 1
            switch self {
            case .movie: return 30 * rate
            case .short: return 6 * rate
            case .preview: return 4
            }
        }

        func maximumSize(_ resolution: Int) -> CGSize {
            let edge = CGFloat(min(resolution, self == .preview ? 480 : 1080))
            let longEdge = ceil(edge * 16 / 9)
            return self == .short ? CGSize(width: edge, height: longEdge) : CGSize(width: longEdge, height: edge)
        }

        func configureOpening(_ item: AVPlayerItem, aggressive: Bool) {
            item.preferredMaximumResolution = maximumSize(aggressive ? 720 : 360)
            item.preferredPeakBitRate = aggressive ? 3_500_000 : 900_000
        }

        func configure(_ player: AVPlayer, source: WatchStream?, target: Double? = nil,
                       preserveOpeningQuality: Bool = false) {
            guard let item = player.currentItem else { return }
            if let source, source.hls, !preserveOpeningQuality {
                // Auto must drop the preview limit, including during a handoff.
                // A manual cap uses the real variant dimensions, never a guessed aspect ratio.
                YouTubePlayback.applyQuality(to: item, size: self == .movie ? nil : maximumSize(source.height))
            }
            player.isMuted = self == .preview
            player.allowsExternalPlayback = self == .movie
            item.preferredForwardBufferDuration = target ?? forwardDuration(speed: Double(player.defaultRate))
            if self != .movie {
                player.audiovisualBackgroundPlaybackPolicy = .pauses
            }
        }
    }

    /// Transfer an in-flight opening as well as a running preview. Waiting
    /// for the first picture would throw away the partial buffer on a fast tap.
    func detachPreview(matching source: WatchStream) -> AVPlayer? {
        guard presentation == .preview, let player = native, player.status != .failed,
              !ended, let item = player.currentItem, item.status != .failed, source.matches(item.asset) else { return nil }
        player.pause()
        releaseCaptions(on: item)
        item.preferredForwardBufferDuration = Presentation.movie.forwardDuration(speed: rate)
        player.audiovisualBackgroundPlaybackPolicy = .automatic
        native = nil
        return player
    }

    func clearStartIssue() {
        startIssue = nil
        recoveryPosition = nil
    }

    /// The periodic stall checks aren't running during the initial seek.
    /// A missing AVFoundation callback must not block cancellation or the
    /// next candidate. A normal interrupted seek can still be retried.
    static func openingSeek(timeout: Duration, start: (@escaping @Sendable (Bool) -> Void) -> Void) async throws -> Bool {
        try Task.checkCancellation()
        let (results, completion) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let deadline = Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            completion.finish()
        }
        defer { deadline.cancel(); completion.finish() }
        start { finished in
            completion.yield(finished)
            completion.finish()
        }
        var iterator = results.makeAsyncIterator()
        let result = await iterator.next()
        try Task.checkCancellation()
        guard let result else { throw URLError(.timedOut) }
        return result
    }

    func playNative(_ source: WatchStream, start: Double, speed: Double, hold: Double,
                    presentation: Presentation = .movie, preferCaptions: Bool = false,
                    captionsAtZero: Bool = false, hasBackup: Bool = false,
                    prepared: AVPlayer? = nil, building: WatchPairBuild? = nil,
                    captionLoader: WatchCaptions.Loader? = nil,
                    retainPlayer: ((AVPlayer, Bool?) -> Bool)? = nil) async {
        var adopted = false
        defer {
            building?.cancel()
            if !adopted, presentation == .short { prepared?.pause(); prepared?.isMuted = true }
        }
        guard !Task.isCancelled else { return }
        clearStartIssue()
        guard source.valid else { record(.unavailable); return }
        record(source.hls ? .hls : source.audioURL == nil ? .combined : .paired)
        do { try await MediaAvailability.waitUntilReady(MediaAvailability.date(timestamp: source.availableAt)) }
        catch { return }
        guard await canStartPlayback() else { return }
        let player: AVPlayer
        if let prepared, let asset = prepared.currentItem?.asset, source.matches(asset) {
            player = prepared
        } else {
            let item: AVPlayerItem
            do {
                if source.audioURL != nil {
                    let pair = building ?? WatchPairBuild(source) { try await $0.makeItem() }
                    item = try await pair.finish(for: source, hasBackup: hasBackup)
                    guard source.matches(item.asset) else { throw YouTubeError.invalidResponse }
                } else {
                    item = try await source.makeItem()
                }
            } catch {
                if !Task.isCancelled {
                    startIssue = .failure(status: nil, error: error, timedOut: false)
                    if let startIssue { record(startIssue.logEvent, failure: .init(status: nil, error: error)) }
                }
                return
            }
            guard !Task.isCancelled else { return }
            item.preferredForwardBufferDuration = presentation.forwardDuration(speed: speed)
            player = WatchCaptions.player(item: item, queue: presentation == .short)
        }
        adopted = true
        await runNative(player, source: source, start: start, speed: speed, hold: hold, presentation: presentation,
                        preferCaptions: preferCaptions, captionsAtZero: captionsAtZero,
                        hasBackup: hasBackup, prepared: prepared != nil, captionLoader: captionLoader, retainPlayer: retainPlayer)
    }

    /// Downloads join the same AVPlayer lifecycle after obtaining an actual
    /// local asset. No stream lookup, online captions or embedded fallback.
    func playDownload(_ url: URL, speed: Double, hold: Double, preferCaptions: Bool, captionsAtZero: Bool) async {
        guard url.isFileURL else { return }
        var start = 0.0
        while !Task.isCancelled {
            clearStartIssue()
            let asset = AVURLAsset(url: url)
            guard (try? await asset.load(.isPlayable)) == true, await canStartPlayback() else { return }
            await runNative(WatchCaptions.player(item: AVPlayerItem(asset: asset)), source: nil, start: start,
                            speed: speed, hold: hold, presentation: .movie, preferCaptions: preferCaptions,
                            captionsAtZero: captionsAtZero, prepared: false, retainPlayer: nil)
            guard startIssue == .mediaReset, let recoveryPosition, !Task.isCancelled else { return }
            start = recoveryPosition
            record(.rebuild)
            resetForPlayerChange(reconnecting: true)
        }
    }

    private func runNative(_ player: AVPlayer, source: WatchStream?, start: Double, speed: Double, hold: Double,
                           presentation: Presentation, preferCaptions: Bool, captionsAtZero: Bool,
                           hasBackup: Bool = false, prepared: Bool, captionLoader: WatchCaptions.Loader? = nil,
                           retainPlayer: ((AVPlayer, Bool?) -> Bool)?) async {
        guard var item = player.currentItem, !Task.isCancelled else { player.pause(); return }
        let queue = presentation == .short ? player as? AVQueuePlayer : nil
        self.presentation = presentation
        pausedInPlace = false
        resumedMovie = false
        advancedSeconds = 0
        retryRequested = false
        skipWindow = nil
        let asset = item.asset
        // A warm page may be rendering before the SwiftUI controls arrive.
        // Pausing or seeking it here would repeat the first audio samples.
        let continuing = presentation == .short && prepared && !player.isMuted && player.rate > 0
        if !continuing { player.pause() }
        player.defaultRate = Float(speed)
        player.actionAtItemEnd = .pause
        presentation.configure(player, source: source)
        if mayStartInBackground { player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible }
        if presentation == .short {
            if !continuing { player.isMuted = true }
            #if DEBUG
            if WatchBrowser.liveSwipes || WatchBrowser.liveShelf { player.volume = 0 }
            #endif
        }
        configureCaptions(preferred: preferCaptions, atZero: captionsAtZero)
        self.captionLoader = captionLoader
        muted = player.isMuted
        preferredRate = speed
        rate = speed
        holdRate = hold
        native = player
        buffering = true
        var startup = WatchStreamProgress()
        var endObserver: AnyCancellable?
        var replayObserver: AnyCancellable?
        var failureObserver: AnyCancellable?
        var resumeObserver: AnyCancellable?
        var endFailure: Error?
        var audioTask: Task<Void, Never>?
        var variantsTask: Task<Void, Never>?
        func failure(timedOut: Bool) -> WatchStartIssue {
            .failure(status: item.errorLog()?.events.last?.errorStatusCode,
                     error: endFailure ?? item.error ?? player.error, timedOut: timedOut, started: hasPlayed,
                     activeShort: presentation == .short && playing && !ended && !covered &&
                         UIApplication.shared.applicationState == .active)
        }
        func reportFailure() {
            guard let startIssue, !Task.isCancelled, native === player else { return }
            record(startIssue.logEvent, failure: .init(status: item.errorLog()?.events.last?.errorStatusCode,
                                                       error: endFailure ?? item.error ?? player.error))
        }
        func canFinishOpening() async -> Bool {
            // The item or the media service can change while waiting to return.
            guard startIssue == nil, await canStartPlayback() else { return false }
            return startIssue == nil && native === player && player.currentItem === item &&
                item.status == .readyToPlay && player.status != .failed
        }
        let resetObserver = audioSession.mediaResets.sink { [weak self, weak player] in
            guard let self, let player, native === player, !ended, startIssue?.refusal == nil else { return }
            startIssue = .mediaReset
            player.pause()
            playing = false
            buffering = false
            resumeOnReveal = false
            item.cancelPendingSeeks()
        }
        var reported = false
        defer {
            resetObserver.cancel()
            if source != nil, !Task.isCancelled, native === player, startIssue == nil,
               !hasPlayed || item.status == .failed || player.status == .failed {
                startIssue = failure(timedOut: item.status == .unknown)
            }
            if !reported { reportFailure() }
            if !Task.isCancelled, native === player, hasPlayed, !ended, !covered {
                recoveryPosition = startIssue?.recoveryPosition(position, wasPlaying: playing || retryRequested,
                                                               short: presentation == .short && !retryRequested)
            }
            endObserver?.cancel()
            replayObserver?.cancel()
            if native === player, queue != nil {
                discardReplay()
                queuedOpening = nil
            }
            failureObserver?.cancel()
            resumeObserver?.cancel()
            if native === player { releaseCaptions(on: item) }
            audioTask?.cancel()
            variantsTask?.cancel()
            movieHeights = []
            movieSizes = [:]
            movieQuality = nil
            currentSize = .zero
            // A tap may already have transferred this AVPlayer to the movie.
            if native === player {
                player.pause()
                let retained = Task.isCancelled && hasPlayed && !ended && startIssue == nil &&
                    player.status != .failed && item.status == .readyToPlay &&
                    retainPlayer?(player, manualCaptions) == true
                if !retained { player.replaceCurrentItem(with: nil) }
                native = nil
            }
            playing = false
            audioSession.request(audioOwner, playing: false)
            ready = false
            bufferedUntil = 0
            buffering = false
            held = false
            drag = nil
            speedNotice = nil
            shortAudioGroup = nil
            shortAudioIndex = nil
            shortQuality = nil
            shortMaximum = nil
        }
        while native === player, item.status != .failed, player.status != .failed, !Task.isCancelled, startIssue == nil,
              item.status == .unknown || !item.duration.seconds.isFinite || item.duration.seconds <= 0 {
            let waiting = mayStartInBackground || (sceneIsActive && !covered && UIApplication.shared.applicationState == .active)
            if startup.emptyStart(waiting: waiting, buffered: 0, hasBackup: hasBackup && item.loadedTimeRanges.isEmpty,
                                  interval: progressInterval) {
                startIssue = failure(timedOut: true)
                return
            }
            try? await Task.sleep(for: .milliseconds(30))
        }
        guard await canFinishOpening(), item.duration.seconds.isFinite, item.duration.seconds > 0 else { return }
        duration = item.duration.seconds
        let initialPosition = start > 0 && start < duration ? start : 0
        let current = player.currentTime().seconds
        if continuing, current.isFinite {
            position = max(0, current)
        } else if !prepared ? initialPosition > 0 : (!current.isFinite || abs(current - initialPosition) > 0.05) {
            // A preroll can have already decoded the first samples. Complete
            // the resume seek before unmuting playback to avoid hearing them twice.
            position = initialPosition
            let target = CMTime(seconds: position, preferredTimescale: 600)
            do {
                let timeout = hasBackup ? WatchStreamProgress.backupDelay : .seconds(8)
                for attempt in 1...2 {
                    guard native === player, player.currentItem === item, startIssue == nil else { return }
                    let finished = try await Self.openingSeek(timeout: timeout) { completion in
                        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: completion)
                    }
                    if finished { break }
                    guard attempt == 1 else { return }
                }
            } catch {
                guard native === player, player.currentItem === item else { return }
                item.cancelPendingSeeks()
                if !Task.isCancelled, startIssue == nil {
                    let reason = failure(timedOut: true)
                    startIssue = reason == .timedOut ? .seekTimedOut : reason
                }
                return
            }
        }
        guard await canFinishOpening() else { return }
        if presentation != .preview && !covered && remoteResume != .paused {
            let ownsSession = await audioSession.prepareToPlay(audioOwner)
            guard !Task.isCancelled, native === player, player.currentItem === item, startIssue == nil else { return }
            guard ownsSession || covered else { startIssue = .interrupted; return }
            guard await canFinishOpening() else { return }
        }
        if presentation != .preview {
            player.isMuted = false
            muted = false
        }
        ready = true
        captions = false
        // A buffered resume often goes waiting → playing between two progress
        // samples. React to that transition without polling the timeline faster.
        if presentation != .preview {
            resumeObserver = player.publisher(for: \.timeControlStatus, options: [.new])
                .filter { $0 == .playing }
                .receive(on: DispatchQueue.main)
                .sink { [weak self, weak player] _ in
                    guard let self, let player, native === player, !ended, !covered,
                          player.timeControlStatus == .playing else { return }
                    updateNativeState(player)
                }
        }
        if let queue {
            replayObserver = queue.publisher(for: \.currentItem, options: [.new])
                .receive(on: DispatchQueue.main)
                .sink { [weak self, weak queue] _ in
                    guard let self, let queue, native === queue, let next = queue.currentItem else { return }
                    // Release the finished pass as soon as its replacement takes over.
                    item = next
                    acceptReplay(queue)
                }
        }
        // Filter against the current pass at delivery. Late notifications
        // from a completed pass must not stop its successor.
        failureObserver = NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak player] notification in
                guard let self, let player, native === player, !ended,
                      let failed = notification.object as? AVPlayerItem, failed === player.currentItem else { return }
                endFailure = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                let issue = failure(timedOut: false)
                if issue.refusal != nil || startIssue != .mediaReset { startIssue = issue }
            }
        endObserver = NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak player] notification in
                guard let self, let player, native === player,
                      let finished = notification.object as? AVPlayerItem, finished === player.currentItem,
                      queuedOpening == nil else { return }
                replayAttempt = nil
                playing = false
                position = duration
                ended = true
            }
        #if DEBUG
        if presentation == .short && WatchBrowser.liveSwipes {
            WatchSwipeTrial.mark(continuing ? "adopt" : "play request")
        }
        #endif
        if remoteResume == .paused {
            remoteResume = .idle
            player.pause()
            buffering = false
            audioSession.request(audioOwner, playing: false)
        }
        else if covered { player.pause(); resumeOnReveal = true }
        else if continuing { updateNativeState(player) }
        else if prepared,
                Self.bufferedEnd(item.loadedTimeRanges, at: initialPosition, duration: duration) >
                    initialPosition + (presentation == .short ? 0.5 : max(0.75, speed)) {
            player.playImmediately(atRate: Float(speed))
        } else {
            player.play()
        }
        startup = WatchStreamProgress()
        if presentation == .movie, source?.hls == true, let asset = asset as? AVURLAsset {
            variantsTask = Task { [weak self] in
                guard let variants = try? await asset.load(.variants), !Task.isCancelled,
                      let self, native === player else { return }
                movieSizes = Self.movieSizes(variants.compactMap { $0.videoAttributes?.presentationSize })
                movieHeights = movieSizes.keys.sorted()
            }
        }
        if presentation == .short, let source, source.hls {
            shortMaximum = source.height
            audioTask = Task { [weak self] in
                guard let group = try? await asset.loadMediaSelectionGroup(for: .audible),
                      !Task.isCancelled, let self, native === player, group.options.count > 1 else { return }
                shortAudioGroup = group
                shortAudioIndex = group.options.firstIndex { $0 == item.currentMediaSelection.selectedMediaOption(in: group) }
            }
        }
        var lastSample = player.currentTime().seconds
        var progress = WatchStreamProgress()
        while !Task.isCancelled, native === player, let current = player.currentItem,
              current.status != .failed, player.status != .failed, startIssue == nil {
            if item !== current { item = current }
            updateNativeState(player)
            if let queue { prepareReplay(queue) }
            if presentation != .short {
                // Only count time advanced by playback, not a resume position or a scrub.
                let sample = player.currentTime().seconds
                let delta = sample - lastSample
                if player.timeControlStatus == .playing, delta > 0, delta < 1,
                   timeBeforeSeek.map({ Date.now.timeIntervalSince($0) > 0.45 }) ?? true {
                    if presentation == .preview { previewSeconds += delta }
                    else { advancedSeconds += delta }
                }
                lastSample = sample
            }
            if presentation != .preview, source != nil, hasPlayed, progress.stalled(
                waiting: sceneIsActive && (buffering || playing) && !ended && !covered && UIApplication.shared.applicationState == .active,
                position: player.currentTime().seconds, timeout: presentation == .short ? .seconds(8) : .seconds(15),
                emptyWithBackup: hasBackup && buffering && bufferedUntil <= position && !pictureActive &&
                    (timeBeforeSeek.map { Date.now.timeIntervalSince($0) > 0.45 } ?? true), interval: progressInterval) {
                startIssue = failure(timedOut: true)
                break
            }
            if !hasPlayed, startup.emptyStart(
                waiting: mayStartInBackground || (sceneIsActive && buffering && !covered && UIApplication.shared.applicationState == .active),
                buffered: max(0, bufferedUntil - position), hasBackup: hasBackup, interval: progressInterval) {
                startIssue = failure(timedOut: true)
                break
            }
            let nearSkip = skipWindow.map { playing && $0.start > position && $0.start - position < 0.35 * rate } ?? false
            try? await Task.sleep(for: .milliseconds(hasPlayed && !nearSkip ? 200 : 30))
        }
        guard !Task.isCancelled, native === player, presentation != .preview, hasPlayed, !ended else { return }
        if startIssue == nil { startIssue = failure(timedOut: false) }
        if startIssue == .mediaReset {
            // Even a buffered item is unusable after a media server reset.
            // Let an explicit Play restart it, never the reset itself.
            player.pause()
            playing = false
            buffering = false
            resumeOnReveal = false
            audioSession.invalidate(owner: audioOwner)
        }
        reportFailure()
        reported = true
        guard startIssue?.refusal == nil, source != nil || presentation == .short || startIssue == .mediaReset else { return }
        await waitForResume()
    }

    /// Keep a paused video's controls and timestamp while its transport is
    /// unusable. No timer, network traffic or autoplay while waiting for Play.
    private func waitForResume() async {
        guard !(sceneIsActive || mayStartInBackground) || covered || (!playing && !retryRequested) else { return }
        let (changes, wake) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        retryOnPlay = wake
        defer { wake.finish(); retryOnPlay = nil }
        buffering = false
        bufferedUntil = 0
        if !playing && !retryRequested { record(.waitingForPlay) }
        for await _ in changes {
            if (sceneIsActive || mayStartInBackground), !covered, playing || retryRequested { return }
        }
    }

    /// Only show the contiguous, playable part. A later range across a gap
    /// is common after scrubbing and does not mean the gap is downloaded.
    static func bufferedEnd(_ ranges: [NSValue], at position: Double, duration: Double) -> Double {
        guard position.isFinite, duration.isFinite, duration > position, position >= 0 else { return 0 }
        var edge = position
        for value in ranges {
            let range = value.timeRangeValue
            let start = range.start.seconds
            let end = range.end.seconds
            guard start.isFinite, end.isFinite, start <= edge + 0.05, end > edge else { continue }
            edge = end
        }
        return edge > position ? min(edge, duration) : 0
    }

    private func updateNativeState(_ player: AVPlayer) {
        if queuedOpening != nil, let queue = player as? AVQueuePlayer { acceptReplay(queue) }
        guard startIssue == nil, player.status != .failed, player.currentItem?.status != .failed else {
            // Keep the last good time. A failed item's currentTime can be zero.
            if player.timeControlStatus == .paused { playing = false; buffering = false }
            return
        }
        if let size = player.currentItem?.presentationSize, size.width > 0, size.height > 0, size != currentSize {
            currentSize = size
        }
        let active = player.timeControlStatus == .playing
        let waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        if buffering != waiting { buffering = waiting }
        if playing != (active || waiting) { playing = active || waiting }
        if active { pausedInPlace = false }
        #if DEBUG && targetEnvironment(simulator)
        if active, let started = playRequest {
            playRequest = nil
            let elapsed = started.duration(to: .now).components
            let ms = elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000
            resumeSample = "\(pausedItem === player.currentItem ? "same" : "new") item, \(ms)ms to playing"
        }
        #endif
        if active && !hasPlayed {
            #if DEBUG
            if presentation == .short && WatchBrowser.liveSwipes { WatchSwipeTrial.mark("native") }
            #endif
            hasPlayed = true
            remoteResume = .idle
            record(.started)
            if captionPolicy.enabled { applyCaptions() }
        }
        let current = player.currentTime().seconds
        #if DEBUG
        if active, completedLoops > 0, WatchBrowser.liveShelf {
            WatchSwipeTrial.shelfMark("running")
            if current >= 0.05 { WatchSwipeTrial.shelfMark("advanced") }
        }
        #endif
        if !ended, current.isFinite, current >= 0, abs(position - current) > 0.04,
           timeBeforeSeek.map({ Date.now.timeIntervalSince($0) > 0.45 }) ?? true {
            position = min(current, duration)
        }
        if let item = player.currentItem, !ended {
            let end = Self.bufferedEnd(item.loadedTimeRanges, at: position, duration: duration)
            if end != bufferedUntil { bufferedUntil = end }
        }
    }

    func resetForPlayerChange(reconnecting: Bool = false) {
        if !reconnecting {
            pause()
            remoteResume = .idle
        }
        if let web { detach(web) }
        error = nil
        timeBeforeSeek = nil
        buffering = false
        embeddedProgress = .init()
        canReloadEmbed = false
        embeddedListing = nil
        bufferedUntil = 0
        ready = false
        playing = false
        ended = false
        hasPlayed = false
        rates = WatchTimeline.rates
    }

    func detach(_ view: WKWebView) {
        view.pauseAllMediaPlayback(completionHandler: nil)
        view.configuration.userContentController.removeScriptMessageHandler(forName: "illucetPlayer")
        view.navigationDelegate = nil
        view.stopLoading()
        if view === web {
            web = nil
            audioSession.request(audioOwner, playing: false)
            timeout?.cancel()
            rateChange?.cancel()
            requestedRate = nil
        }
    }

    private func fail(_ text: String, reloadable: Bool = false) {
        record(.embeddedError)
        timeout?.cancel()
        canReloadEmbed = reloadable
        rateChange?.cancel()
        error = text
        buffering = false
        ready = false
        playing = false
    }

    #if DEBUG
    /// Exercise the real player against a silent local clip, including the
    /// point at which a separate caption track would be requested.
    func playCaptionFixture(_ player: AVPlayer, presentation: Presentation, preferred: Bool,
                            loader: @escaping WatchCaptions.Loader) async {
        player.volume = 0
        await runNative(player, source: nil, start: 0, speed: 1, hold: 2, presentation: presentation,
                        preferCaptions: preferred, captionsAtZero: false, prepared: false,
                        captionLoader: loader, retainPlayer: nil)
    }

    func endFixture() {
        guard preview else { return }
        hasPlayed = true
        position = duration
        playing = false
        ended = true
    }

    func showFixture(duration: Double, start: Double, speed: Double, hold: Double,
                     muted: Bool = false, captions: Bool? = nil, native: AVPlayer? = nil) {
        self.native = native
        preview = native == nil
        ready = true
        self.muted = muted
        self.captions = captions
        if let captions { configureCaptions(preferred: captions, atZero: false) }
        movieHeights = [360, 720, 1080]
        self.duration = duration
        position = start
        rate = speed
        holdRate = hold
        preferredRate = speed
    }
    #endif
}

extension YouTubePlayback: @preconcurrency AVPlayerItemLegibleOutputPushDelegate {
    func legibleOutput(_ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings strings: [NSAttributedString],
                       nativeSampleBuffers nativeSamples: [Any], forItemTime itemTime: CMTime) {
        guard previewOutput === output else { return }
        let text = strings.map(\.string).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        previewText = text.isEmpty ? nil : String(text.prefix(320))
    }
}

struct YouTubePlayer: UIViewRepresentable {
    let playback: YouTubePlayback
    let id: String
    let start: Double
    let speed: Double
    let hold: Double
    var captionsOn = false

    func makeCoordinator() -> YouTubePlayback { playback }
    func makeUIView(context: Context) -> WKWebView {
        playback.makeView(id: id, start: start, speed: speed, hold: hold, captionsOn: captionsOn)
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
    static func dismantleUIView(_ uiView: WKWebView, coordinator: YouTubePlayback) { coordinator.detach(uiView) }
}
