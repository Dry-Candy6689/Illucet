import AVFoundation
import UIKit
import Combine
import Testing
@testable import Illucet

@MainActor
struct AdaptivePlaybackEngineTests {
    #if DEBUG
    @Test func shortMediaControlsOnlyFollowTheVisiblePageWithRealNeighbors() async throws {
        let rows = (1...3).map { WatchVideo(id: "shortClip0\($0)", title: "Clip \($0)", isShort: true) }
        let first = WatchShortRemote.Neighbors(rows, current: rows[0].id)
        let middle = WatchShortRemote.Neighbors(rows, current: rows[1].id)
        let last = WatchShortRemote.Neighbors(rows, current: rows[2].id)
        #expect(first.previous == nil && first.next == rows[1].id)
        #expect(middle.previous == rows[0].id && middle.next == rows[2].id)
        #expect(last.previous == rows[1].id && last.next == nil)
        let player = AVPlayer()
        let playback = YouTubePlayback()
        playback.showFixture(duration: 25, start: 2, speed: 1, hold: 2, native: player)
        var steps = [String]()
        let controls = WatchShortRemote(playback: playback, player: player, neighbors: first) { steps.append($0) }
        defer { controls.stop() }
        controls.handle(.previous)
        #expect(steps.isEmpty)
        controls.update(middle)
        controls.handle(.previous)
        controls.handle(.next)
        controls.update(last)
        controls.handle(.next)
        playback.setCovered(true)
        controls.handle(.previous)
        playback.setCovered(false)
        controls.stop()
        controls.handle(.previous)
        #expect(steps == [rows[0].id, rows[2].id])
    }

    @Test func stalledShortRecoversFromLastFrameWithoutOverridingPause() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try generateSeparatedPlaybackFixtures(in: folder).video
        func wait(_ check: @MainActor () -> Bool) async throws {
            let end = ContinuousClock.now + .seconds(4)
            while !check() && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
            try #require(check())
        }
        for paused in [false, true] {
            let item = AVPlayerItem(url: file)
            let player = WatchCaptions.player(item: item)
            let playback = YouTubePlayback()
            let task = Task {
                await playback.playCaptionFixture(player, presentation: .short, preferred: false) { nil }
            }
            defer { task.cancel() }
            try await wait { playback.playing && playback.position > 0.05 }
            for gap in [40, 190, 270] {
                playback.playPause()
                try await Task.sleep(for: .milliseconds(gap))
                try #require(!playback.playing && !playback.buffering)
                playback.playPause()
                try await wait { player.timeControlStatus == .playing && !playback.buffering }
            }
            if paused { playback.pause() }
            let position = playback.position
            NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification,
                object: item, userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: AVError(.unknown)])
            try await wait { playback.startIssue == .stopped }
            if paused {
                try await Task.sleep(for: .milliseconds(300))
                try #require(playback.ready && !playback.playing && playback.recoveryPosition == nil)
                playback.playPause()
            }
            try await wait { playback.native == nil }
            #expect(playback.recoveryPosition == position)
            await task.value
        }
    }

    @Test func captionsStayOffTheOpeningPathForMoviesShortsAndPreviews() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try generateSeparatedPlaybackFixtures(in: folder).video
        // The source clip lasts two seconds. Let the real AVPlayer keep
        // advancing through the cue even when a simulator runs slowly.
        let asset = AVURLAsset(url: file)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try #require(tracks.first)
        let range = try await track.load(.timeRange)
        let timeline = AVMutableComposition()
        let video = try #require(timeline.addMutableTrack(withMediaType: .video,
                                                         preferredTrackID: kCMPersistentTrackID_Invalid))
        for index in 0..<10 {
            try video.insertTimeRange(range, of: track, at: CMTimeMultiply(range.duration, multiplier: Int32(index)))
        }
        // Build one standalone fixture, so each player can open a plain file
        // without scheduling a new ten-part composition on the simulator.
        let clip = folder.appending(path: "caption-fixture.mp4")
        let export = try #require(AVAssetExportSession(asset: timeline, presetName: AVAssetExportPresetPassthrough))
        try await export.export(to: clip, as: .mp4)
        func freshPlayer() -> AVPlayer { WatchCaptions.player(item: AVPlayerItem(url: clip)) }
        // This fixture has no audio. Session changes from another test
        // should not interrupt the caption and preview checks.
        let audio = WatchMovieAudio(notifications: NotificationCenter()) { _ in }
        let cues = try #require(WatchCaptions(data: Data("WEBVTT\n\n00:00:00.000 --> 00:00:20.000\nExample\n\n".utf8)))
        actor Reads {
            private(set) var calls = [Bool]()
            func record(playing: Bool) { calls.append(playing) }
        }
        func wait(_ step: String, opening: YouTubePlayback? = nil,
                  _ check: @MainActor () async -> Bool) async throws {
            // Allow the native player's own startup watchdog to run. Keep
            // the shorter deadline for CC actions once the clip is playing.
            let end = ContinuousClock.now + .seconds(opening == nil ? 5 : 15)
            while !(await check()) {
                if let opening { try #require(opening.startIssue == nil, Comment(rawValue: step)) }
                try #require(ContinuousClock.now < end, Comment(rawValue: step))
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        for kind: YouTubePlayback.Presentation in [.movie, .short, .preview] {
            let playback = YouTubePlayback(audioSession: audio)
            let reads = Reads()
            let job = Task {
                await playback.playCaptionFixture(freshPlayer(), presentation: kind, preferred: false) { [weak owner = playback] in
                    #expect(Task.currentPriority.rawValue >= TaskPriority.userInitiated.rawValue)
                    let started = await owner?.hasPlayed == true
                    await reads.record(playing: started)
                    return cues
                }
            }
            defer { job.cancel() }
            try await wait("\(kind) should start and advance", opening: playback) { playback.hasPlayed && playback.position > 0 }
            playback.pause()
            #expect(playback.captions == false)
            #expect(await reads.calls.isEmpty)
            #expect(playback.native?.currentItem?.outputs.contains { $0 is AVPlayerItemLegibleOutput } == false)
            playback.setCaptions(true)
            try await wait("\(kind) should display manually selected captions") { playback.captionLine == "Example" }
            playback.setCaptions(false)
            playback.configureCaptions(preferred: true, atZero: true)
            playback.captionVolumeChanged(toZero: true)
            #expect(playback.captions == false && playback.captionLine == nil)
            playback.setCaptions(true)
            #expect(playback.captionLine == "Example")
            #expect(await reads.calls == [true])
            job.cancel()
            await job.value
            #expect(playback.captionLine == nil && playback.captions == nil)
        }
        // A public preview can advertise captions before the actual track
        // list is known. A definitive empty result disables just the control.
        do {
            let preview = YouTubePlayback(audioSession: audio)
            let checks = Reads()
            let previewJob = Task {
                await preview.playCaptionFixture(freshPlayer(), presentation: .preview, preferred: false) {
                    await checks.record(playing: true)
                    return nil
                }
            }
            defer { previewJob.cancel() }
            try await wait("Preview should advance before enabling captions", opening: preview) {
                preview.hasPlayed && preview.position > 0
            }
            #expect(await checks.calls.isEmpty)
            #expect(preview.captions == false)
            let start = preview.position
            preview.setCaptions(true)
            try await wait("Preview should continue with unavailable captions") { preview.captions == nil && preview.position > start }
            #expect(await checks.calls.count == 1)
            #expect(preview.captionLine == nil && preview.playing)
            previewJob.cancel()
            await previewJob.value
        }

        let playback = YouTubePlayback(audioSession: audio)
        let reads = Reads()
        let waiting = AsyncStream<Void>.makeStream()
        let job = Task {
            await playback.playCaptionFixture(freshPlayer(), presentation: .short, preferred: true) { [weak owner = playback] in
                let started = await owner?.hasPlayed == true
                await reads.record(playing: started)
                for await _ in waiting.stream { break }
                return cues
            }
        }
        defer { waiting.continuation.finish(); job.cancel() }
        try await wait("Short should start before automatic captions", opening: playback) { playback.hasPlayed }
        try await wait("Automatic captions should start only after playback") { await reads.calls.count == 1 }
        #expect(await reads.calls == [true])
        playback.setCaptions(false)
        waiting.continuation.finish()
        try await Task.sleep(for: .milliseconds(30))
        #expect(playback.captions == false && playback.captionLine == nil)
        job.cancel()
        await job.value

        let retry = YouTubePlayback(audioSession: audio)
        let retries = Reads()
        let request = Task {
            await retry.playCaptionFixture(freshPlayer(), presentation: .movie, preferred: false) {
                await retries.record(playing: true)
                if await retries.calls.count == 1 { throw URLError(.timedOut) }
                return cues
            }
        }
        defer { request.cancel() }
        try await wait("Movie should start before retrying captions", opening: retry) { retry.hasPlayed }
        retry.pause()
        retry.setCaptions(true)
        try await wait("A failed caption load should allow a retry") { retry.captions == false }
        #expect(await retries.calls.count == 1)
        retry.setCaptions(true)
        try await wait("A second selection should display the cue") { retry.captionLine == "Example" }
        #expect(await retries.calls.count == 2)
        request.cancel()
        await request.value
    }
    #endif

    /// Same guest player as the preview handoff, with two known breaks on
    /// either side of a short stretch of content. Nothing is submitted.
    private func checkSkipLandings(_ player: AVPlayer, source: WatchStream) async throws {
        let movie = YouTubePlayback()
        let layer = AVPlayerLayer(player: player)
        layer.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        let marks = [(8.0, 58.0), (61.0, 87.0)].map { start, end in
            WatchSegment(id: String(start), category: .sponsor, start: start, end: end, rule: .standard(.sponsor))
        }
        let buffer = WatchPlaybackBuffer()
        defer { buffer.clear() }
        let start = WatchPlaybackStart(id: "YE7VzlLtp-4", sources: [source])
        let job = Task {
            await movie.playNative(source, start: 0, speed: 1, hold: 2, prepared: player, retainPlayer: { outgoing, choice in
                buffer.retainMovie(start, player: outgoing, choice: choice)
            })
        }
        defer { job.cancel(); layer.player = nil }
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        let item = try #require(player.currentItem)
        item.add(output)
        defer { item.remove(output) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        for mark in marks {
            while movie.position < mark.start && ContinuousClock.now < deadline {
                if movie.playing { movie.prepareSkips(marks) }
                try await Task.sleep(for: .milliseconds(12))
            }
            try #require(movie.native === player && movie.playing && movie.position >= mark.start)
            let end = YouTubePlayback.bufferedEnd(item.loadedTimeRanges, at: mark.end, duration: movie.duration)
            #expect(item.preferredForwardBufferDuration >= mark.end - mark.start)
            let began = ContinuousClock.now
            movie.seek(mark.end, skipping: true)
            while (player.currentTime().seconds < mark.end - 0.01 || !output.hasNewPixelBuffer(forItemTime: player.currentTime())),
                  began.duration(to: .now) < .seconds(1) {
                try await Task.sleep(for: .milliseconds(5))
            }
            let frame = began.duration(to: .now)
            while (player.currentTime().seconds < mark.end + 0.04 || player.timeControlStatus != .playing),
                  began.duration(to: .now) < .seconds(5) {
                try await Task.sleep(for: .milliseconds(5))
            }
            print("Opening probe skip \(mark.start) to \(mark.end), buffered through \(end), target \(item.preferredForwardBufferDuration), picture check \(frame), moving after \(began.duration(to: .now)), stalls \(item.accessLog()?.events.last?.numberOfStalls ?? -1)")
            #expect(player.currentTime().seconds >= mark.end + 0.04 && player.timeControlStatus == .playing)
        }
        movie.prepareSkips(marks)
        #expect(player.currentItem?.preferredForwardBufferDuration == 30)
        #expect(!buffer.retainMovie(start, player: player, choice: nil))
        buffer.expectMovieReturn(movie.native)
        job.cancel()
        await job.value
        try #require(buffer.recent(start.id) != nil && player.rate == 0 && player.isMuted)
        #expect(!buffer.needsOpening(start.id))
        var mismatch = source
        mismatch.audioURL = source.url
        #expect(buffer.takeNext(start.id, source: mismatch) == nil)
        let returned = try #require(buffer.takeNext(start.id, source: source))
        #expect(returned === player && returned.currentItem === item)
        let resume = returned.currentTime().seconds
        let restored = YouTubePlayback()
        let began = ContinuousClock.now
        let revisit = Task {
            await restored.playNative(source, start: resume, speed: 1, hold: 2, prepared: returned)
        }
        defer { revisit.cancel() }
        while !restored.playing || returned.currentTime().seconds < resume + 0.1 {
            guard began.duration(to: .now) < .seconds(4) else { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        print("Opening probe Previous resumed at \(resume), unmuted \(!returned.isMuted), moving after \(began.duration(to: .now))")
        #expect(restored.playing && !returned.isMuted && returned.currentTime().seconds >= resume + 0.1)
        // Deliver the same terminal notification AVFoundation posts for an
        // unusable stream while the real guest movie is paused off screen.
        restored.playPause()
        let paused = restored.position
        restored.sceneChanged(.inactive)
        restored.sceneChanged(.background)
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: item,
            userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: URLError(.networkConnectionLost)])
        try await Task.sleep(for: .milliseconds(450))
        try #require(restored.startIssue == .stopped && restored.ready && !restored.playing)
        restored.sceneChanged(.active)
        try await Task.sleep(for: .milliseconds(300))
        try #require(restored.native === returned && !restored.playing && restored.position == paused)
        #expect(restored.recoveryPosition == nil)
        restored.playPause()
        let until = ContinuousClock.now + .seconds(2)
        while restored.native != nil, ContinuousClock.now < until { try await Task.sleep(for: .milliseconds(20)) }
        try #require(restored.native == nil && restored.recoveryPosition == paused)
        await revisit.value
        restored.resetForPlayerChange()
        let reconnect = Task { await restored.playNative(source, start: paused, speed: 1, hold: 2) }
        defer { reconnect.cancel() }
        let deadlineAfterPlay = ContinuousClock.now + .seconds(15)
        while (!restored.playing || restored.position < paused + 0.2), ContinuousClock.now < deadlineAfterPlay {
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(restored.playing && restored.position >= paused + 0.2 && restored.position < paused + 3)
        print("Opening probe simulated stream loss while paused, native resume from \(paused) to \(restored.position)")
        // Leaving the player while it is waiting for Play must cancel the
        // suspended task without reconnecting or retaining a failed item.
        restored.pause()
        let replacement = try #require(restored.native?.currentItem)
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: replacement)
        try await Task.sleep(for: .milliseconds(450))
        try #require(restored.startIssue == .stopped && restored.ready)
        reconnect.cancel()
        await reconnect.value
        #expect(restored.native == nil && restored.recoveryPosition == nil)
    }

    @Test func shortAppTripsReuseNearbyPublicLookupsWithoutRetainingPlayers() async throws {
        let buffer = WatchPlaybackBuffer()
        let page = Array(home.prefix(12))
        _ = buffer.updateWindow(page, transferring: nil, available: 2_500_000_000, footprint: 100_000_000)
        var reads = 0
        let source = WatchStream(url: try #require(URL(string: "https://test.googlevideo.com/example")),
                                 height: 720, hls: true, availableAt: nil)
        for row in page {
            _ = await buffer.resolve(row.id) { _ in
                reads += 1
                return .init(id: row.id, sources: [source])
            }
        }
        let now = ContinuousClock.now
        buffer.suspendLookup(page[1].id, .restricted, now: now)
        buffer.enterBackground(now: now)
        #expect(buffer.preparedCount == 0)
        #expect(page.filter { buffer.recent($0.id) != nil }.count == WatchRequestQueue.homeLimit)
        #expect(buffer.recent(page[1].id) == nil)
        let kept = await buffer.resolve(page[0].id, playback: true) { _ in
            reads += 1
            throw YouTubeError.unavailable
        }
        #expect(kept?.id == page[0].id && reads == page.count)
        buffer.enterBackground(now: now.advanced(by: .seconds(60)))
        #expect(buffer.recent(page[0].id, now: now.advanced(by: .seconds(89))) != nil)
        #expect(buffer.recent(page[0].id, now: now.advanced(by: .seconds(91))) == nil)
        buffer.clear()
        #expect(buffer.recent(page[2].id) == nil)
    }

    @Test func returningToVisibleCardsStartsTheBurstOnlyWhenThereIsRoom() {
        let buffer = WatchPlaybackBuffer()
        let rows = Array(home.prefix(12))
        buffer.enterBackground()
        #expect(!buffer.restoringScreen)
        _ = buffer.updateWindow([], transferring: nil, available: 2_500_000_000, footprint: 100_000_000)
        #expect(!buffer.restoringScreen)
        _ = buffer.updateWindow(rows, transferring: nil, available: 125_000_000, footprint: 100_000_000)
        #expect(!buffer.restoringScreen)
        _ = buffer.updateWindow(rows, transferring: nil, available: 2_500_000_000, footprint: 100_000_000)
        #expect(buffer.restoringScreen)
        buffer.clear()
        #expect(!buffer.restoringScreen)
    }

    @Test func movieReturnKeepsItsPublicMetadataAfterBackgrounding() {
        let buffer = WatchPlaybackBuffer()
        let page = WatchVideoPage()
        let movie = YouTubePlayback()
        let row = home[0]
        page.attach(movie, for: row.id, discussions: buffer.discussions)
        page.begin(row)
        let info = WatchDetails(video: row, likes: 125, commentCount: 18, description: "Neptune")
        page.received(info, for: row.id)
        buffer.clear(keepingPlayback: true)
        page.keepForReturn(to: row.id)
        page.begin(home[1])
        #expect(page.value == nil)
        page.begin(row)
        #expect(page.value == info)
        page.didPost(to: row.id)
        page.keepForReturn(to: row.id)
        #expect(buffer.discussions.cached(row.id) == nil)
        buffer.clear()
    }

    @Test func disablingShortsRemovesReservedRowsAndRetainsHomeFilters() {
        let cache = WatchHomeLayout.Cache()
        let movies = (0..<12).map { WatchVideo(id: String(format: "film%07d", $0), title: "Movie") }
        let clips = (0..<4).map { WatchVideo(id: String(format: "clip%07d", $0), title: "Clip", isShort: true) }
        let page = movies + clips
        let hidden: Set<String> = [movies[6].id]
        _ = cache.layout(page, columns: 3, requireFour: true, finished: hidden)
        let off = cache.layout(page, columns: 3, requireFour: true, showShorts: false, finished: hidden)
        #expect(off.groups.map { $0.items.count } == [3, 3, 3, 2])
        #expect(off.ordered.allSatisfy { !$0.identifiedShort && !hidden.contains($0.id) })
        let restored = cache.layout(page, columns: 3, requireFour: true, finished: hidden)
        #expect(restored.groups.first?.items.count == 2 && restored.groups[1].shelf)
    }

    @Test func scrollingReusesLayoutUntilContentOrFiltersChange() {
        let rows: [WatchVideo] = (0..<192).map { index in
            .init(id: String(format: "scroll%05d", index), title: "Example presentation \(index)", isShort: index >= 96)
        }
        let wifi = NetworkPathSnapshot(isSatisfied: true, interface: .wifi, isExpensive: false, isConstrained: false)
        let cache = WatchHomeLayout.Cache()
        for index in Array(0..<86) + Array((0..<86).reversed()) {
            let visible = Set(rows[index...index+1].map(\.id))
            let layout = cache.layout(rows, columns: 1, requireFour: true)
            let posters = layout.ahead(of: visible, path: wifi, openings: 36)
            let order = AdaptivePlaybackEngine.targets(layout: layout, visible: visible, upcoming: [], excluding: [], homeFirst: true)
            let last = layout.ordered.firstIndex { $0.id == rows[index + 1].id }!
            #expect(posters.posters == Array(layout.ordered.dropFirst(last + 1).prefix(36)))
            #expect(order.count == 36 && order.first?.id == rows[index].id)
        }
        let original = cache.layout(rows, columns: 1, requireFour: true)
        let clip = rows[97]
        #expect(cache.openingClips(in: original).contains(clip))
        let filtered = cache.layout(rows, columns: 2, requireFour: true,
                                    feedback: .init(hidden: [clip.id]), finished: [rows[0].id])
        #expect(filtered.columns == 2 && !filtered.groups.isEmpty)
        #expect(!filtered.rows.contains(rows[0]) && !cache.openingClips(in: filtered).contains(clip))
        var updated = rows
        updated[0].title = "Updated title"
        #expect(cache.layout(updated, columns: 1, requireFour: true).ordered.first == updated.first)
    }

    private var home: [WatchVideo] {
        (0..<24).map { index in
            .init(id: String(format: "sample%05d", index), title: "Sample \(index)", isShort: index >= 12)
        }
    }

    @Test func cellularHomeIsAnIndependentOptInAndAlwaysHonorsLowDataMode() throws {
        let mobile = NetworkPathSnapshot(isSatisfied: true, interface: .cellular, isExpensive: true, isConstrained: false)
        var settings = WatchPlaybackSettings()
        settings.aggressivePreloading = true
        let old = try JSONEncoder().encode(settings)
        #expect(!String(decoding: old, as: UTF8.self).contains("cellularOpenings"))
        settings = try JSONDecoder().decode(WatchPlaybackSettings.self, from: old)
        #expect(settings.aggressivePreloading && !settings.allowsCellularHome(on: mobile))
        settings.preloadOnCellular = true
        let encoded = try JSONEncoder().encode(settings)
        settings = try JSONDecoder().decode(WatchPlaybackSettings.self, from: encoded)
        #expect(settings.allowsCellularHome(on: mobile))
        #expect(!settings.allowsCellularHome(on: .init(isSatisfied: true, interface: .cellular, isExpensive: true, isConstrained: true)))
        #expect(!settings.allowsCellularHome(on: .init(isSatisfied: false, interface: .cellular, isExpensive: true, isConstrained: false)))
        #expect(!settings.allowsCellularHome(on: .init(isSatisfied: true, interface: .wifi, isExpensive: true, isConstrained: false)))
        settings.preloadOnCellular = false
        #expect(!settings.allowsCellularHome(on: mobile))
    }

    @Test func cellularLimitsHomeToTheViewportAndAdjacentShelf() {
        let page = WatchHomeLayout(home, columns: 1, requireFour: true)
        let rows = page.ordered
        func picks(_ indices: [Int], skipping omitted: [Int] = []) -> [WatchVideo] {
            AdaptivePlaybackEngine.cellularTargets(page, visible: Set(indices.map { rows[$0].id }),
                excluding: Set(omitted.map { rows[$0].id }))
        }
        #expect(picks([]) == Array(rows.prefix(2)))
        #expect(picks([0, 1]) == Array(rows.prefix(6)))
        #expect(picks([1, 2], skipping: [1]) == Array(rows[2...5]))
        #expect(picks([0, 9]).prefix(2).map(\.id) == [rows[0].id, rows[9].id])
        #expect(picks([rows.count - 1]) == [rows.last!])
        #expect(AdaptivePlaybackEngine.cellularTargets(.init([], columns: 1, requireFour: true), visible: [], excluding: []).isEmpty)
    }

    @Test func coldPageIsFilteredBySourcePrivacyAndPlaybackPreferences() throws {
        var input = WatchBrowseRequest(section: .discover, search: "", shorts: true,
                                       personalized: true, hideFinished: true)
        func key(_ name: String = "profile", privateMode: Bool = false, accessible: Bool = true) -> WatchHomeOpening.Scope? {
            WatchHomeOpening.Scope(input: input, profile: name, incognito: privateMode, storageAvailable: accessible)
        }
        let profile = try #require(key())
        #expect(key(privateMode: true) == nil)
        #expect(key(accessible: false) == nil)
        #expect(key("other") != profile)
        input.homeConnection = UUID()
        let connection = try #require(key())
        #expect(connection != profile)
        input.homeConnection = UUID()
        #expect(key() != connection)
        input.homeConnection = nil
        input.owner = "UC0123456789012345678901"
        #expect(key() != profile)
        input.owner = nil
        input.shorts = false
        #expect(key() != profile)
        input.shorts = true
        input.hideFinished = false
        #expect(key() != profile)
        input.hideFinished = true
        input.search = "space"
        #expect(key() == nil)
        input.search = ""
        input.personalized = false
        #expect(key() == nil)
        input.personalized = true
        input.section = .subscriptions
        #expect(key() == nil)
        #expect(WatchHomeOpening.opening(home, shorts: false) == Array(home.prefix(2)))
        #expect(WatchHomeOpening.opening(Array(home.prefix(15)), shorts: true) == Array(home.prefix(2)))
    }

    #if DEBUG
    @Test func reopeningHomeKeepsTheFirstScreenStableUntilTheUserPullsForANewPage() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = IllucetAppModel(persistence: IllucetPersistence(rootURL: root), fixtureModeOverride: true)
        let library = model.watchLibrary
        let browser = model.watchSessions.current.browser
        let input = WatchBrowseRequest(section: .discover, search: "", shorts: true, personalized: true, hideFinished: true)
        let scope = try #require(WatchHomeOpening.Scope(input: input, profile: library.profile, incognito: false,
                                                       storageAvailable: true))
        let head = WatchHomeOpening.opening(home, shorts: true)
        let loader = WatchArtworkLoader { _ in throw URLError(.notConnectedToInternet) }
        let data = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 160)).pngData {
            $0.fill(CGRect(x: 0, y: 0, width: 240, height: 160))
        }
        for row in head { loader.restorePoster(data, for: row) }
        let directory = root.appending(path: "Opening")
        let writer = WatchHomeOpening(directory: directory)
        await writer.remember(home, scope: scope, loader: loader).value
        library.homeOpening = WatchHomeOpening(directory: directory)
        await browser.requestPage(input, model: model, initial: true).value
        #expect(browser.videos.count > head.count)
        #expect(Array(browser.videos.prefix(6)) == head)
        #expect(Set(browser.videos.map(\.id)).count == browser.videos.count)
        await browser.requestPage(input, model: model).value
        #expect(!browser.videos.isEmpty)
        #expect(Set(browser.videos.map(\.id)).isDisjoint(with: head.map(\.id)))
        library.homeOpening?.clear()
    }
    #endif

    @Test func coldPageReopensWithImagesOnceAndNeverRestoresSessionsOrExpiredCards() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let input = WatchBrowseRequest(section: .discover, search: "", shorts: true, personalized: true, hideFinished: true)
        let scope = try #require(WatchHomeOpening.Scope(input: input, profile: "private-sentinel", incognito: false,
                                                       storageAvailable: true))
        let other = try #require(WatchHomeOpening.Scope(input: input, profile: "other", incognito: false,
                                                       storageAvailable: true))
        let loader = WatchArtworkLoader { _ in throw URLError(.notConnectedToInternet) }
        var rows = home
        rows[0].listingViews = "1.2M"
        rows[0].listingAge = "1d ago"
        rows[0].rankingLikes = 153
        rows[0].avatarID = "PublicChannelAvatar"
        rows[0].channelID = "UC0123456789012345678901"
        let avatarURL = try #require(WatchPicture.url(rows[0].avatarID))
        let avatar = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).pngData {
            $0.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        loader.restoreAvatar(avatar, for: rows[0])
        #expect(loader.cachedAvatar(avatarURL) != nil)
        rows[0].channelPicture = URL(string: "https://example.invalid/?token=unsafe-value")
        let renderer = UIGraphicsImageRenderer(size: .init(width: 240, height: 160))
        let data = renderer.pngData { ctx in ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 160)) }
        let head = Array(rows.prefix(2)) + Array(rows[12..<16])
        for video in head { loader.restorePoster(data, for: video) }
        let writer = WatchHomeOpening(directory: directory)
        await writer.remember(rows, scope: scope, now: now, loader: loader).value
        let file = directory.appending(path: "opening-v1.plist")
        let saved = try Data(contentsOf: file)
        #expect(saved.count <= 1_600_000)
        for marker in ["private-sentinel", "unsafe-value", "https://", "rankingLikes", "sample00016"] {
            #expect(saved.range(of: Data(marker.utf8)) == nil)
        }
        let newLoader = WatchArtworkLoader { _ in throw URLError(.notConnectedToInternet) }
        let reader = WatchHomeOpening(directory: directory)
        let page = await reader.restore(scope, now: now.addingTimeInterval(599), loader: newLoader)
        #expect(page.map(\.id) == head.map(\.id))
        #expect(page.first?.channelPicture == nil && page.first?.rankingLikes == nil)
        #expect(page.first?.listingViews == "1.2M" && page.first?.listingAge == "1d ago")
        #expect(head.allSatisfy { newLoader.cached(WatchArtworkLoader.key(for: $0)) != nil })
        #expect(newLoader.cachedAvatar(avatarURL) != nil)
        #expect(newLoader.avatarURL(for: rows[0].channelID) == avatarURL)
        let changed = try #require(WatchPicture.url("ChangedChannelAvatar"))
        #expect(newLoader.cachedAvatar(changed) == nil)
        #expect(newLoader.cachedAvatar(changed, channelID: rows[0].channelID) != nil)
        #expect(await reader.restore(scope, now: now, loader: newLoader).isEmpty)
        for (candidate, seconds) in [(other, 0.0), (scope, 600), (scope, -1)] {
            try saved.write(to: file)
            let fresh = WatchHomeOpening(directory: directory)
            #expect(await fresh.restore(candidate, now: now.addingTimeInterval(seconds), loader: newLoader).isEmpty)
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
        try Data("corrupt".utf8).write(to: file)
        let invalid = WatchHomeOpening(directory: directory)
        #expect(await invalid.restore(scope, now: now, loader: newLoader).isEmpty)
        let late = writer.remember(rows, scope: scope, now: now, loader: loader)
        writer.clear()
        await late.value
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func firstScreenOpensOnlyOnEntryRefreshOrReturnAndHandlesPartialHome() {
        let now = ContinuousClock.now
        let page = Array(home.prefix(2)) + Array(home[12..<16])
        let next = Array(home[4..<6]) + Array(home[16..<20])
        var start = AdaptivePlaybackEngine.HomeStart()
        start.update(.visible, rows: [], now: now.advanced(by: .seconds(-12)))
        start.update(.visible, rows: Array(page.prefix(2)), now: now)
        start.update(.visible, rows: page, now: now.advanced(by: .milliseconds(150)))
        #expect(page.allSatisfy { start.contains($0.id, now: now.advanced(by: .seconds(1))) })
        start.update(.visible, rows: next, now: now.advanced(by: .seconds(2)))
        #expect(!next.contains { start.contains($0.id, now: now.advanced(by: .seconds(3))) })
        #expect(!page.contains { start.contains($0.id, now: now.advanced(by: .seconds(7))) })
        start.update(.away, rows: [], now: now.advanced(by: .seconds(10)))
        start.update(.visible, rows: next, now: now.advanced(by: .seconds(12)))
        #expect(!next.contains { start.contains($0.id, now: now.advanced(by: .seconds(13))) })
        start.update(.away, rows: [], now: now.advanced(by: .seconds(16)))
        start.update(.away, rows: [], now: now.advanced(by: .seconds(55)))
        start.update(.visible, rows: next, now: now.advanced(by: .seconds(56)))
        #expect(next.allSatisfy { start.contains($0.id, now: now.advanced(by: .seconds(57))) })
        start.update(.refreshing, rows: next, now: now.advanced(by: .seconds(58)))
        #expect(!next.contains { start.contains($0.id, now: now.advanced(by: .seconds(58))) })
        start.update(.visible, rows: page, now: now.advanced(by: .seconds(59)))
        #expect(page.allSatisfy { start.contains($0.id, now: now.advanced(by: .seconds(60))) })
    }

    @Test(arguments: [1, 2, 3])
    func firstScreenUsesDisplayedShelfBeforeStandbyOrQueue(columns: Int) {
        let now = ContinuousClock.now
        let rows = home
        let page = WatchHomeLayout(rows, columns: columns, requireFour: true)
        let screen = Array(page.ordered.prefix(WatchRequestQueue.homeLimit))
        let standby = Array(rows[16..<20])
        let targets = AdaptivePlaybackEngine.targets(layout: page, visible: [], upcoming: [rows[9]],
            excluding: [], homeFirst: true, standby: standby)
        var start = AdaptivePlaybackEngine.HomeStart()
        start.update(.visible, rows: Array(rows.prefix(6)), columns: columns, now: now)
        start.update(.visible, rows: screen, columns: columns, now: now.advanced(by: .milliseconds(200)))
        let priority = start.prioritized(targets, now: now.advanced(by: .seconds(1)))
        #expect(Array(priority.prefix(6)) == screen)
        #expect(priority.count == targets.count)
        #expect(Array(priority.dropFirst(6)) == targets.filter { !screen.contains($0) })
        #expect(start.prioritized(targets, now: now.advanced(by: .seconds(7))) == targets)
        let scrolled = Array(targets.suffix(6)) + Array(targets.dropLast(6))
        #expect(start.prioritized(scrolled, now: now.advanced(by: .seconds(1))) == scrolled)
        let seen = Array(targets.suffix(4))
        for delay in [1, 10] {
            let result = start.prioritized(targets, visible: Set(seen.map(\.id)), now: now.advanced(by: .seconds(delay)))
            #expect(result.prefix(4).elementsEqual(seen))
            #expect(Set(result.map(\.id)) == Set(targets.map(\.id)))
        }
    }

    @Test func visibleRowsAndARestoredWindowBorrowParallelismWithoutTakingTheTapSlot() {
        func priority(_ rank: Int, visible: Bool = false, restoring: Bool = false,
                      aggressive: Bool = false, bytes: Int = 1_000_000_000) -> WatchRequestQueue.Priority {
            AdaptivePlaybackEngine.Delivery.steady.priority(rank: rank, onScreen: visible, burst: restoring,
                                                           aggressive: aggressive, available: bytes)
        }
        for rank in [0, 4, 7] {
            #expect(priority(rank).limit == 3)
            #expect(priority(rank, aggressive: true).limit == 5)
            #expect(priority(rank, visible: true) == .firstScreen)
            #expect(priority(rank, restoring: true) == .firstScreen)
            #expect(priority(rank, visible: true, aggressive: true).limit == 6)
            #expect(priority(rank, visible: true, bytes: AdaptivePlaybackEngine.reserve).limit == 3)
        }
        #expect(WatchRequestQueue.homeLimit < PythonEngine.publicReadLimit)
        #expect(AdaptivePlaybackEngine.Delivery.narrow.priority(rank: 0, onScreen: true, burst: true,
                                                               aggressive: true, available: 1_000_000_000) == .distant)
    }

    @Test func coldTapBeginsOnceAndOnlyThePlayerCanPublishItsResult() async throws {
        let buffer = WatchPlaybackBuffer(), queue = WatchRequestQueue()
        let id = home[15].id
        let stream = WatchStream(url: try #require(URL(string: "https://cdn.googlevideo.com/media")),
                                 height: 720, hls: true, availableAt: nil)
        @MainActor final class Tally { var value = 0 }
        let reads = Tally()
        buffer.select(id, requests: queue, logging: true) {
            await MainActor.run { reads.value += 1 }
            return .init(id: id, sources: [stream])
        }
        let start = ContinuousClock.now
        while reads.value == 0 && start.duration(to: .now) < .seconds(1) { await Task.yield() }
        #expect(reads.value == 1 && buffer.recent(id) == nil)
        #expect(buffer.takeOpening(id).preparation == .cold)
        let result = await buffer.resolve(id, playback: true) { _ in reads.value += 1; throw YouTubeError.unavailable }
        #expect(result?.id == id && buffer.recent(id)?.id == id && reads.value == 1)
        buffer.select(id, requests: queue, logging: false) { Issue.record("Duplicate request"); throw YouTubeError.unavailable }
        let blocked = home[1].id
        buffer.suspendLookup(blocked, .restricted)
        buffer.select(blocked, requests: queue, logging: false) { Issue.record("Refused video"); throw YouTubeError.unavailable }
        await Task.yield()
        #expect(reads.value == 1)
        let other = home[2].id
        buffer.select(other, requests: queue, logging: false) { .init(id: id, sources: [stream]) }
        #expect(await buffer.resolve(other, playback: true) { _ in throw YouTubeError.unavailable } == nil)
        #expect(buffer.recent(other) == nil)
    }

    @Test func supersededColdSelectionNeverPublishesOrBlocksTheNextTap() async {
        let buffer = WatchPlaybackBuffer(), queue = WatchRequestQueue()
        let first = home[12].id, next = home[13].id
        buffer.select(first, requests: queue, logging: true) { throw YouTubeError.unavailable }
        buffer.select(next, requests: queue, logging: true) { throw YouTubeError.unavailable }
        #expect(buffer.needsOpening(first) && !buffer.needsOpening(next))
        buffer.clear(keepingPlayback: true)
        #expect(buffer.needsOpening(next) && !buffer.takeOpening(next).selected)
    }

    @Test(arguments: [false, true])
    func selectedLookupOutlivesItsOldPreviewOrFeedUntilThePlayerAttaches(preview: Bool) async throws {
        let buffer = WatchPlaybackBuffer(), queue = WatchRequestQueue()
        let id = home[15].id
        let stream = WatchStream(url: try #require(URL(string: "https://cdn.googlevideo.com/media")),
                                 height: 720, hls: true, availableAt: nil)
        let began = AsyncStream<Void>.makeStream()
        let hold = AsyncStream<Void>.makeStream()
        defer { hold.continuation.finish(); buffer.clear() }
        buffer.keepPrepared([id])
        let preparation = Task {
            await buffer.resolve(id, preparing: !preview, preview: preview) { _ in
                began.continuation.finish()
                for await _ in hold.stream { break }
                try Task.checkCancellation()
                return WatchPlaybackStart(id: id, sources: [stream])
            }
        }
        for await _ in began.stream { break }
        buffer.select(id, requests: queue, logging: false) {
            Issue.record("The tap must inherit the existing request")
            throw YouTubeError.unavailable
        }
        // The old view goes away before the incoming one owns the lookup.
        preparation.cancel()
        buffer.keepPrepared([])
        try await Task.sleep(for: .milliseconds(320))
        #expect(buffer.permitsOpening(id))
        hold.continuation.finish()
        let result = await buffer.resolve(id, playback: true) { _ in
            Issue.record("The destination must not start a second lookup")
            throw YouTubeError.unavailable
        }
        _ = await preparation.value
        #expect(result?.id == id)
        #expect(buffer.recent(id)?.sources.count == 1)
    }

    @Test func shelfTapPromotesAnExistingLookupBeforeThePlayerMounts() async throws {
        let queue = WatchRequestQueue()
        let buffer = WatchPlaybackBuffer()
        let id = home[15].id
        let started = AsyncStream<Void>.makeStream()
        let hold = AsyncStream<Void>.makeStream()
        let timeout = Task {
            try await Task.sleep(for: .seconds(3))
            hold.continuation.finish()
        }
        defer { timeout.cancel(); hold.continuation.finish() }
        let old = Task {
            try await queue.perform(.distant, video: "otherFilm01", work: .stream) {
                started.continuation.finish()
                for await _ in hold.stream { break }
            }
        }
        for await _ in started.stream { break }
        let stream = WatchStream(url: try #require(URL(string: "https://cdn.googlevideo.com/media")),
                                 height: 720, hls: true, availableAt: nil)
        let lookup = Task {
            await buffer.resolve(id, preparing: true) { _ in
                try await queue.perform(.distant, video: id, work: .stream) { WatchPlaybackStart(id: id, sources: [stream]) }
            }
        }
        let now = ContinuousClock.now
        while await queue.waitingCount == 0 && now.duration(to: .now) < .seconds(1) { await Task.yield() }
        try #require(await queue.waitingCount == 1)
        buffer.select(id, requests: queue, logging: true)
        #expect(await lookup.value?.id == id)
        #expect(now.duration(to: .now) < .seconds(2))
        #expect(buffer.takeOpening(id).preparation == .resolving)
        #expect(buffer.takeOpening(id).preparation == .resolved)
        hold.continuation.finish()
        try await old.value
    }

    @Test(arguments: [false, true])
    func nearbyLookupSurvivesATapBeforeAndAfterItsCounts(arrived: Bool) async throws {
        let buffer = WatchPlaybackBuffer()
        let clip = home[12], next = home[13]
        if arrived { buffer.keepPrepared([clip.id, next.id]) }
        else { _ = buffer.updateWindow([clip, next], transferring: nil, available: 2_000_000_000, footprint: 150_000_000) }
        let stream = WatchStream(url: try #require(URL(string: "https://cdn.googlevideo.com/media")),
                                 height: 720, hls: true, availableAt: nil)
        let gate = AsyncStream<Void>.makeStream(), start = AsyncStream<Void>.makeStream()
        let work = Task {
            await buffer.resolve(clip.id, preparing: true) { _ in
                if arrived { buffer.countUpdate(for: clip.id)(56, 11) }
                start.continuation.finish()
                for await _ in gate.stream { break }
                try Task.checkCancellation()
                return .init(id: clip.id, sources: [stream])
            }
        }
        for await _ in start.stream { break }
        buffer.prioritize(next.id)
        gate.continuation.finish()
        #expect(await work.value?.id == clip.id)
        #expect(buffer.recent(clip.id)?.sources.count == 1)
    }

    @Test func schedulesLoadedShelvesAndMoviesOnceAndMovesWithTheViewport() {
        let rows = home
        let opening = AdaptivePlaybackEngine.targets(home: rows, visible: [], upcoming: [], excluding: [])
        #expect(opening.count == rows.count)
        #expect(opening.prefix(6).map(\.id) == [0, 1, 12, 13, 14, 15].map { rows[$0].id })
        let visible = Set([rows[6].id, rows[7].id])
        let next = AdaptivePlaybackEngine.targets(home: rows, visible: visible, upcoming: [rows[19], rows[6], rows[19]],
                                      excluding: [rows[4].id])
        #expect(next.prefix(3).map(\.id) == [19, 6, 7].map { rows[$0].id })
        #expect(next.count == 23 && !next.contains(rows[4]))
        #expect(Set(next.map(\.id)).count == next.count)
    }

    @Test func homeMakesTheFirstTwoCardsReadyBeforeTheQueueWithoutChangingFeedOrder() {
        let rows = home
        let visible = Set([rows[0].id, rows[1].id])
        for ids in [visible, []] {
            let planned = AdaptivePlaybackEngine.targets(home: rows, visible: ids, upcoming: [rows[9], rows[6]],
                                                         excluding: [], homeFirst: true)
            #expect(Array(planned.prefix(3)) == [rows[0], rows[1], rows[9]])
            #expect(planned.count == Set(planned.map(\.id)).count)
            let preview = AdaptivePlaybackEngine.targets(home: rows, visible: ids, upcoming: [rows[9]],
                                                         excluding: [rows[0].id], homeFirst: true)
            #expect(preview.first == rows[1] && !preview.contains(rows[0]))
        }
        let active = AdaptivePlaybackEngine.targets(home: rows, visible: visible, upcoming: [rows[5], rows[9]],
                                                    excluding: [rows[6].id])
        #expect(Array(active.prefix(2)) == [rows[5], rows[9]])
    }

    @Test func tabletFollowsVisibleColumnsAndDoesNotWarmAnIncompletePhoneShelf() {
        let tablet = AdaptivePlaybackEngine.targets(home: home, visible: [], upcoming: [], excluding: [],
                                                     homeFirst: true, columns: 3)
        #expect(Array(tablet.prefix(4)) == [home[0], home[1], home[2], home[12]])
        let phone = AdaptivePlaybackEngine.targets(home: Array(home.prefix(15)), visible: [],
                                                    upcoming: [], excluding: [], homeFirst: true, requireFour: true)
        #expect(phone.count == 12 && !phone.contains(home[12]))
    }

    @Test func discussionsFollowTheActualFirstShelfAndLeaveDistantClipsAlone() {
        let rows = home
        let order = AdaptivePlaybackEngine.targets(home: rows, visible: [], upcoming: [], excluding: [], homeFirst: true)
        let shelf = AdaptivePlaybackEngine.discussionWindow(order, inShorts: false, watchingMovie: false)
        #expect(shelf == Array(rows.prefix(2)) + rows[12..<16])
        let tablet = AdaptivePlaybackEngine.targets(home: rows, visible: [], upcoming: [], excluding: [],
                                                     homeFirst: true, columns: 3)
        let wide = AdaptivePlaybackEngine.discussionWindow(tablet, inShorts: false, watchingMovie: false, columns: 3)
        #expect(wide == Array(rows.prefix(3)) + rows[12..<16])
        let pager = AdaptivePlaybackEngine.discussionWindow(Array(rows.dropFirst(15)), inShorts: true, watchingMovie: false)
        #expect(pager == Array(rows[15..<18]))
        #expect(AdaptivePlaybackEngine.discussionWindow(order, inShorts: false, watchingMovie: true) == [rows[0]])
        #expect(AdaptivePlaybackEngine.discussionWindow(rows, inShorts: false, watchingMovie: false) == Array(rows.prefix(2)))
    }

    @Test func onlyValidRepliesToTheRequestedCommentAreAccepted() {
        let id = home[13].id
        var row = WatchComment(id: "reply", parent: "thread", author: "A", text: "Example")
        func accepts(_ rows: [WatchComment], parent: String = "thread", video: String? = nil) -> Bool {
            WatchReplyPage(id: id, parent: "thread", comments: rows).valid(for: video ?? id, parent: parent)
        }
        #expect(accepts([row]))
        #expect(!accepts([row], parent: "other"))
        #expect(!accepts([row], video: home[14].id))
        #expect(!accepts([row, row]))
        row.parent = "different"
        #expect(!accepts([row]))
        row.parent = nil
        #expect(!accepts([row]))
    }

    @Test func earlyOpenKeepsInitialRequestAndLaterCountsBelongToTheirOwnClip() {
        let page = WatchVideoPage()
        let video = home[13]
        let details = WatchDetails(video: video, likes: 24, commentCount: 100, commentsAvailable: false)
        page.begin(video)
        page.received(details, for: video.id)
        #expect(page.waitingForInitialDiscussion)
        #expect(page.value?.commentCount == 100 && page.value?.likes == 24)
        page.begin(home[14])
        page.received(details, for: video.id)
        #expect(page.value == nil && page.waitingForInitialDiscussion)
    }

    @Test func aColdShortAllowsJustTheNextOpeningWhileMoviesStillOwnBothWorkers() async {
        let buffer = WatchPlaybackBuffer()
        let clip = home[12]
        buffer.beginShort(clip.id)
        _ = await buffer.resolve(clip.id, playback: true) { _ in
            #expect(buffer.delivery() == .startingShort)
            #expect(buffer.delivery().horizon(aggressive: true) == 1)
            _ = await buffer.resolve(self.home[0].id, playback: true) { _ in
                #expect(buffer.delivery() == .recovering)
                throw YouTubeError.unavailable
            }
            #expect(buffer.delivery() == .startingShort)
            buffer.suspendLookup(self.home[1].id, .limited)
            #expect(buffer.delivery() == .recovering)
            throw YouTubeError.unavailable
        }
        #expect(!buffer.canSpeculate())
        let movie = WatchPlaybackBuffer()
        _ = await movie.resolve(home[0].id, playback: true) { _ in
            #expect(movie.delivery() == .recovering)
            throw YouTubeError.unavailable
        }
        #expect(movie.delivery() == .steady)
    }

    @Test func coldTapKeepsTheUpcomingShortOverTheOutgoingMovie() async {
        let buffer = WatchPlaybackBuffer()
        let movie = home[0], next = home[13], clip = home[12]
        _ = buffer.updateWindow([movie, next, clip], transferring: nil, available: 2_000_000_000, footprint: 100_000_000)
        var completed: [String] = []
        let hold = AsyncStream<Void>.makeStream()
        let begun = AsyncStream<Void>.makeStream()
        let work = [movie, next].map { row in
            Task {
                await buffer.resolve(row.id, preparing: true) { _ in
                    if row.id == movie.id { buffer.countUpdate(for: row.id)(9, 2) }
                    begun.continuation.yield()
                    for await _ in hold.stream { break }
                    try Task.checkCancellation()
                    completed.append(row.id)
                    throw YouTubeError.unavailable
                }
            }
        }
        var iterator = begun.stream.makeAsyncIterator()
        _ = await iterator.next()
        _ = await iterator.next()
        buffer.prioritize(clip.id, upcoming: [next])
        hold.continuation.finish()
        for task in work { _ = await task.value }
        #expect(completed == [next.id])
    }

    @Test func playbackHasFirstClaimOnBandwidthAndAllowsRefillAfterRecovery() {
        typealias Delivery = AdaptivePlaybackEngine.Delivery
        #expect(!Delivery.startingShort.hasSpareBandwidth && !Delivery.recovering.hasSpareBandwidth)
        #expect(!Delivery.narrow.hasSpareBandwidth)
        #expect(Delivery.steady.hasSpareBandwidth && Delivery.fast.hasSpareBandwidth)
        #expect(Delivery.measure(waiting: true, available: 10, rate: 1, observed: 80, indicated: 1).horizon == 0)
        #expect(Delivery.measure(waiting: false, available: 1.5, rate: 2, observed: 80, indicated: 1) == .narrow)
        #expect(Delivery.measure(waiting: false, available: 5, rate: 2, observed: 2, indicated: 1) == .narrow)
        #expect(Delivery.measure(waiting: false, available: 5, rate: 1, observed: .nan, indicated: 0) == .steady)
        #expect(Delivery.measure(waiting: false, available: 7, rate: 2, observed: 9, indicated: 1) == .fast)
        #expect(Delivery.fast.interval(rank: 12) < Delivery.steady.interval(rank: 12))
        #expect(Delivery.steady.interval(rank: 0) < Delivery.steady.interval(rank: 4))
    }

    @Test func afterAServicePauseUnrelatedOpeningsGetTheFirstTurn() async throws {
        let rows = home
        let buffer = WatchPlaybackBuffer()
        let id = rows[0].id
        buffer.suspendLookup(id, .limited, now: .now.advanced(by: .seconds(-61)))
        #expect(buffer.canSpeculate() && buffer.resumeLookupsAt == nil)
        let window = buffer.updateWindow(rows, transferring: nil, available: 1_024 * 1_048_576, footprint: 400_000_000)
        #expect(window.first == rows[1] && !window.contains(rows[0]))
        #expect(!buffer.needsOpening(id) && buffer.needsOpening(rows[1].id))
        let source = WatchStream(url: try #require(URL(string: "https://test.googlevideo.com/video")),
                                 height: 720, hls: true, availableAt: nil)
        var lookups = 0
        _ = await buffer.resolve(id, preparing: true) { _ in
            lookups += 1
            return .init(id: id, sources: [source])
        }
        #expect(lookups == 0)
        let tapped = await buffer.resolve(id, playback: true) { _ in
            lookups += 1
            return .init(id: id, sources: [source])
        }
        #expect(lookups == 1 && tapped?.id == id)
        let generation = buffer.epoch
        buffer.clear()
        #expect(generation != buffer.epoch && buffer.recent(id) == nil)
        #expect(buffer.needsOpening(id))
    }

    @Test func fastFailoverNeedsAnImmediateAlternativeAndNoBufferedMedia() {
        let start = ContinuousClock.now
        var progress = WatchStreamProgress()
        func expired(_ time: Double, buffered: Double = 0, alternate: Bool = true, waiting: Bool = true) -> Bool {
            progress.emptyStart(waiting: waiting, buffered: buffered, hasBackup: alternate,
                                now: start.advanced(by: .seconds(time)))
        }
        #expect(!expired(0))
        #expect(!expired(2.4))
        #expect(expired(2.5))
        #expect(!expired(3, alternate: false))
        #expect(!expired(4, waiting: false))
        #expect(!expired(24))
        #expect(!expired(26, buffered: 0.3))
        #expect(!expired(29, buffered: 0.3))
        #expect(!expired(35, buffered: 0.7))
        #expect(expired(45, buffered: 0.7))
    }

    @Test func playingMovieCanSwitchOnlyAfterContinuousEmptyBufferingWithABackup() {
        let start = ContinuousClock.now
        var progress = WatchStreamProgress()
        func expired(_ t: Double, position: Double = 47, active: Bool = true, empty: Bool = true) -> Bool {
            progress.stalled(waiting: active, position: position, now: start.advanced(by: .seconds(t)),
                             timeout: .seconds(15), emptyWithBackup: empty)
        }
        #expect(!expired(0))
        #expect(!expired(2.4))
        #expect(!expired(2.5, empty: false))
        #expect(!expired(5))
        #expect(!expired(6, active: false))
        #expect(!expired(30))
        #expect(!expired(32.5, position: 48))
        #expect(!expired(34.9, position: 48))
        #expect(expired(35, position: 48))
        #expect(!expired(36, position: 49, empty: false))
        #expect(!expired(50, position: 49, empty: false))
        #expect(expired(51, position: 49, empty: false))
    }

    @Test func shortStallResetsWhenTimeAdvancesOrPlaybackIsPaused() {
        let start = ContinuousClock.now
        var progress = WatchStreamProgress()
        func waiting(_ seconds: Int, at position: Double, buffering: Bool = true) -> Bool {
            progress.stalled(waiting: buffering, position: position, now: start.advanced(by: .seconds(seconds)))
        }
        #expect(!waiting(0, at: 1))
        #expect(!waiting(7, at: 1.2))
        #expect(!waiting(9, at: 1.2))
        #expect(!waiting(18, at: 1.2, buffering: false))
        #expect(!waiting(32, at: 1.2))
        #expect(waiting(40, at: 1.2))
    }

    @Test func previewOffersItsCommentSectionToTheSharedQueueWithoutAnotherOpening() async throws {
        let buffer = WatchPlaybackBuffer()
        let video = home[0]
        let source = WatchStream(url: try #require(URL(string: "https://test.googlevideo.com/example")),
                                 height: 720, hls: true, availableAt: nil)
        var notifications = [String]()
        let observer = buffer.openingBuffered.sink { notifications.append($0) }
        defer { observer.cancel() }
        for total: Int64 in [31, 0] {
            buffer.discard(video.id)
            #expect(!buffer.preparedForDiscussion(video.id, preview: true))
            _ = await buffer.resolve(video.id, preview: true) { _ in
                .init(id: video.id, sources: [source],
                      summary: WatchDetails(video: video, commentCount: total, commentsAvailable: false))
            }
            #expect(!buffer.preparedForDiscussion(video.id))
            #expect(!buffer.preparedForDiscussion(video.id, preview: true))
            buffer.previewPlaying(video.id, started: true)
            #expect(buffer.preparedForDiscussion(video.id, preview: true) == (total > 0))
            #expect(!buffer.preparedForDiscussion("otherFilm01", preview: true))
            buffer.previewPlaying(video.id, started: false)
            #expect(!buffer.preparedForDiscussion(video.id, preview: true))
        }
        #expect(notifications == [video.id, video.id])
    }

    @Test func visiblePreviewKeepsItsLookupAndRecoversOneTransientFailure() async throws {
        let buffer = WatchPlaybackBuffer()
        let id = home[13].id
        let source = WatchStream(url: try #require(URL(string: "https://test.googlevideo.com/example")),
                                 height: 720, hls: true, availableAt: nil)
        let started = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        var calls = 0
        let preview = Task {
            await buffer.resolve(id, preview: true) { _ in
                calls += 1
                if calls == 1 {
                    started.continuation.finish()
                    for await _ in resume.stream { break }
                    throw WatchStreamFailure.network
                }
                return .init(id: id, sources: [source])
            }
        }
        for await _ in started.stream { break }
        let timeout = Task {
            try await Task.sleep(for: .seconds(3))
            Issue.record("A prediction took ownership of the visible preview")
            resume.continuation.finish()
        }
        let lower = await buffer.resolve(id, preparing: true) { _ in
            Issue.record("A prediction initiated a second lookup")
            throw WatchStreamFailure.network
        }
        timeout.cancel()
        resume.continuation.finish()
        #expect(lower == nil)
        #expect(await preview.value?.id == id && calls == 2)
        buffer.discard(id)
        calls = 0
        _ = await buffer.resolve(id, preview: true) { _ in
            calls += 1
            throw WatchStreamRefusal.restricted
        }
        #expect(calls == 1 && buffer.refusal(for: id)?.reason == .restricted)
    }

    @Test(arguments: [WatchStreamFailure.network, .incompleteAvailability])
    func foregroundCanRecoverOnceFromAnInheritedFailure(_ failure: WatchStreamFailure) async throws {
        let buffer = WatchPlaybackBuffer()
        let id = home[13].id
        let source = WatchStream(url: try #require(URL(string: "https://test.googlevideo.com/example")),
                                 height: 720, hls: true, availableAt: nil)
        let start = AsyncStream<Void>.makeStream()
        var calls: [WatchStreamCatalog] = []
        let opening = Task {
            await buffer.resolve(id, preparing: true) { catalog in
                calls.append(catalog)
                start.continuation.finish()
                try await Task.sleep(for: .milliseconds(80))
                throw failure
            }
        }
        for await _ in start.stream { break }
        opening.cancel()
        let active = await buffer.resolve(id, playback: true) { catalog in
            calls.append(catalog)
            return .init(id: id, sources: [source])
        }
        #expect(await opening.value == nil)
        #expect(active?.id == id && calls == [.quick, .quick])
        buffer.discard(id)
        calls = []
        _ = await buffer.resolve(id, playback: true) { catalog in
            calls.append(catalog)
            throw failure
        }
        #expect(calls == [.quick, .quick])
        calls = []
        _ = await buffer.resolve(id, playback: true) { catalog in
            calls.append(catalog)
            throw WatchStreamRefusal.restricted
        }
        #expect(calls == [.quick] && buffer.refusal(for: id)?.reason == .restricted)
    }

    @Test func missingNativeFormatsCanStillSupplyCountsWithoutAPlayableCacheEntry() async {
        let buffer = WatchPlaybackBuffer()
        let clip = home[12]
        let summary = WatchDetails(video: clip, likes: 123, commentCount: 11, commentsAvailable: false)
        let result = await buffer.resolve(clip.id, playback: true) { _ in
            .init(id: clip.id, sources: [], summary: summary)
        }
        #expect(result == nil && buffer.recent(clip.id) == nil)
        #expect(buffer.preparedListing(clip).rankingLikes == 123)
        #expect(buffer.summary(for: clip.id)?.commentCount == 11)
    }

    @Test func readyIframeWithoutPlaybackOffersRecoveryUntilPlayingOrPaused() {
        let start = ContinuousClock.now
        var progress = WatchEmbeddedProgress()
        progress.beginOpening(now: start)
        #expect(progress.stalled(now: start.advanced(by: .seconds(12))))
        for (index, state) in [-1, 5, 3, -1, 3].enumerated() {
            progress.receive(state: state, seconds: 0, now: start.advanced(by: .seconds(index * 2)))
        }
        #expect(!progress.stalled(now: start.advanced(by: .seconds(11))))
        #expect(progress.stalled(now: start.advanced(by: .seconds(12))))
        progress.receive(state: 1, seconds: 0, now: start.advanced(by: .seconds(13)))
        #expect(!progress.stalled(now: start.advanced(by: .seconds(14))))
        for state in [0, 2] {
            progress.beginOpening(now: start)
            progress.receive(state: state, seconds: 0, now: start.advanced(by: .seconds(2)))
            #expect(!progress.stalled(now: start.advanced(by: .seconds(40))))
        }
    }

    @Test func embeddedPlayerReportsOnlySustainedStalls() {
        #expect(WatchEmbeddedProgress.wantsPlayback(state: 1, alreadyPlaying: false))
        #expect(WatchEmbeddedProgress.wantsPlayback(state: 3, alreadyPlaying: true))
        #expect(!WatchEmbeddedProgress.wantsPlayback(state: 3, alreadyPlaying: false))
        #expect(!WatchEmbeddedProgress.wantsPlayback(state: 2, alreadyPlaying: true))
        var progress = WatchEmbeddedProgress()
        let start = ContinuousClock.now
        progress.receive(state: 1, seconds: 42, now: start)
        progress.receive(state: 3, seconds: 42, now: start.advanced(by: .seconds(8)))
        #expect(!progress.stalled(now: start.advanced(by: .seconds(11))))
        #expect(progress.stalled(now: start.advanced(by: .seconds(12))))
        progress.receive(state: 1, seconds: 42.5, now: start.advanced(by: .seconds(13)))
        #expect(!progress.stalled(now: start.advanced(by: .seconds(14))))
        for state in [2, 0, -1, 5] {
            progress.receive(state: 3, seconds: 51, now: start)
            progress.receive(state: state, seconds: 51, now: start.advanced(by: .seconds(1)))
            #expect(!progress.stalled(now: start.advanced(by: .seconds(30))))
        }
    }

    private var longFeed: [WatchVideo] {
        (0..<88).map { index in
            .init(id: String(format: "window%05d", index), title: "Sample \(index)", isShort: index >= 44)
        }
    }

    @Test func openingWindowFollowsFastScrollInBothDirections() throws {
        let rows = longFeed
        let movies = Array(rows.prefix(44))
        let clips = Array(rows.suffix(44))
        let selection = WatchSelection(video: clips[17], collection: clips)
        for lead in [10, 14] {
            let window = selection.shortWindow(limit: lead, feedback: .init(), behind: 3)
            #expect(window.count == lead + 3)
            #expect(window.prefix(2) == clips[18...19])
            #expect(Array(window[2...4]) == [clips[16], clips[15], clips[14]])
            #expect(window.last == clips[17 + lead])
            let mixed = AdaptivePlaybackEngine.targets(home: rows, visible: [], upcoming: window, excluding: [selection.id])
            #expect(mixed.count == 36 && mixed.starts(with: window) && !mixed.contains(selection.video))
        }
        let middle = AdaptivePlaybackEngine.targets(home: movies, visible: [movies[6].id], upcoming: [], excluding: [])
        #expect(middle.count == 36 && middle[0] == movies[6])
        #expect(middle.prefix(12).contains(movies[4]) && middle.prefix(12).contains(movies[10]))
        let end = AdaptivePlaybackEngine.targets(home: movies, visible: [movies[43].id], upcoming: [], excluding: [])
        #expect(end.first == movies[43] && end[1] == movies[42])
    }

    @Test func recoveryOnlyRestartsInterruptedNativePlayback() {
        #expect(WatchStartIssue.stopped.recoveryPosition(67, wasPlaying: true, short: false) == 67)
        #expect(WatchStartIssue.stopped.recoveryPosition(67, wasPlaying: true, short: true) == 67)
        #expect(WatchStartIssue.stopped.recoveryPosition(67, wasPlaying: false, short: true) == nil)
        #expect(WatchStartIssue.failure(status: nil, error: nil, timedOut: true, started: true, activeShort: true) == .timedOut)
        #expect(WatchStartIssue.refused(.restricted).recoveryPosition(67, wasPlaying: true, short: true) == nil)
        #expect(WatchStartIssue.connectionLost.recoveryPosition(11, wasPlaying: true, short: true) == 11)
        #expect(WatchStartIssue.timedOut.recoveryPosition(11, wasPlaying: false, short: false) == nil)
        #expect(WatchStartIssue.refused(.limited).recoveryPosition(11, wasPlaying: true, short: false) == nil)
        #expect(WatchStartIssue.interrupted.recoveryPosition(11, wasPlaying: true, short: false) == nil)
    }

    @Test func lockBetweenSamplesDoesNotExhaustEitherPlaybackDeadline() {
        let now = ContinuousClock.now
        var playback = WatchStreamProgress()
        var startup = WatchStreamProgress()
        func sample(_ seconds: Int, interval: UInt) -> [Bool] {
            let sample = now + .seconds(seconds)
            return [playback.stalled(waiting: true, position: 87, now: sample, timeout: .seconds(15),
                                     emptyWithBackup: true, interval: interval),
                    startup.emptyStart(waiting: true, buffered: 0, hasBackup: true, interval: interval, now: sample)]
        }
        for turn in 0...4 {
            #expect(sample(turn * 60, interval: UInt(turn)) == [false, false])
        }
        #expect(sample(243, interval: 4) == [true, true])
    }

    @Test func mediaResetIsLocalAndCannotOverrideAServiceRefusal() {
        let error = NSError(domain: AVFoundationErrorDomain, code: -11819)
        let reset = WatchStartIssue.failure(status: nil, error: error, timedOut: false, started: true)
        #expect(reset == .mediaReset && reset.logEvent == .mediaReset)
        #expect(reset.recoveryPosition(82, wasPlaying: true, short: false) == 82)
        #expect(reset.recoveryPosition(82, wasPlaying: false, short: false) == nil)
        #expect(reset.recoveryPosition(82, wasPlaying: true, short: true) == nil)
        #expect(WatchStartIssue.failure(status: 403, error: error, timedOut: false) == .refused(.restricted))
        #expect(WatchStartIssue.failure(status: 429, error: error, timedOut: false) == .refused(.limited))
        #expect(WatchStartIssue.failure(status: nil, error: NSError(domain: "other", code: -11819),
                                        timedOut: false, started: true) == .stopped)
    }

    @Test func mediaResetDropsStalePlayersButKeepsCatalogsAndRestrictions() async throws {
        let notifications = NotificationCenter()
        actor Activations {
            private(set) var count = 0
            func record(_ on: Bool) { if on { count += 1 } }
        }
        let activations = Activations()
        let audio = WatchMovieAudio(notifications: notifications) { await activations.record($0) }
        let buffer = WatchPlaybackBuffer(audio: audio)
        let owner = UUID()
        defer { buffer.clear(); audio.request(owner, playing: false) }
        #expect(await audio.prepareToPlay(owner))
        audio.request(owner, playing: false)
        let id = "sampleFilm1"
        let source = WatchStream(url: URL(string: "https://host.googlevideo.com/picture")!, height: 720,
                                 hls: false, availableAt: nil, audioURL: URL(string: "https://host.googlevideo.com/audio")!)
        _ = await buffer.resolve(id) { _ in .init(id: id, sources: [source]) }
        let build = try #require(buffer.beginPair(id, source: source) { _ in AVPlayerItem(asset: AVMutableComposition()) })
        #expect(await build.waitForPreparation() == nil)
        buffer.suspendLookup("sampleFilm2", .restricted)
        let epoch = buffer.epoch
        notifications.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        for _ in 0..<100 where buffer.epoch == epoch { try await Task.sleep(for: .milliseconds(5)) }
        #expect(buffer.epoch != epoch)
        #expect(!audio.claimWarmSession(owner))
        #expect(buffer.takePair(id, source: source) == nil && build.takeItem() == nil)
        #expect(buffer.recent(id)?.sources.first?.sameMedia(as: source) == true)
        #expect(buffer.refusal(for: "sampleFilm2")?.reason == .restricted)
        #expect(await audio.prepareToPlay(owner))
        #expect(await activations.count == 2)
    }

    @Test func openingSeekHandlesAStoppedPlayerAndACallbackThatNeverArrives() async throws {
        let interrupted = try await YouTubePlayback.openingSeek(timeout: .seconds(1)) { done in done(false) }
        #expect(!interrupted)
        let success = try await YouTubePlayback.openingSeek(timeout: .seconds(1)) { done in done(true) }
        #expect(success)
        var lateCompletion: (@Sendable (Bool) -> Void)?
        do {
            _ = try await YouTubePlayback.openingSeek(timeout: .milliseconds(25)) { lateCompletion = $0 }
            Issue.record("Unanswered seek reported completion")
        } catch let error as URLError {
            #expect(error.code == .timedOut)
        }
        lateCompletion?(true)
        let abandoned = Task {
            try await YouTubePlayback.openingSeek(timeout: .seconds(12)) { _ in }
        }
        try await Task.sleep(for: .milliseconds(30))
        let before = ContinuousClock.now
        abandoned.cancel()
        do {
            _ = try await abandoned.value
            Issue.record("Cancelled seek reported completion")
        } catch is CancellationError { }
        #expect(before.duration(to: .now) < .seconds(1))
    }

    @Test func recoveryBudgetCannotLoopAndResetsAfterARealResume() {
        var movie = WatchRecoveryBudget()
        func retry(resumed: Bool = false, advanced: Double = 0) -> Bool {
            movie.allow(short: false, resumed: resumed, advanced: advanced)
        }
        #expect(retry())
        #expect(!retry(advanced: 0.1))
        #expect(retry(resumed: true))
        #expect(!retry(advanced: 1))
        #expect(retry(advanced: 15))
        #expect(!retry())
        var short = WatchRecoveryBudget()
        let first = short.allow(short: true, resumed: false, advanced: 0)
        let second = short.allow(short: true, resumed: true, advanced: 15)
        #expect(first && !second)
    }

    @Test func automaticBreaksLookAheadInWatchedSecondsWithoutSkippingTheGap() {
        func mark(_ start: Double, _ end: Double, _ mode: WatchSegmentMode = .skip) -> WatchSegment {
            var rule = WatchSegmentRule.standard(.sponsor)
            rule.mode = mode
            return .init(id: String(start), category: .sponsor, start: start, end: end, rule: rule)
        }
        let markers = [mark(5, 250, .ask), mark(30, 65), mark(40, 77), mark(46, 200, .mark),
                       mark(80, 110), mark(155, 250), mark(275, 300)]
        func window(_ time: Double, _ speed: Double = 1) -> WatchTimeline.SkipWindow? {
            WatchTimeline.skipWindow(at: time, speed: speed, duration: 300, in: markers)
        }
        #expect(window(0) == nil)
        #expect(window(10) == .init(start: 30, landing: 77, through: 115))
        #expect(window(0, 2) == .init(start: 30, landing: 77, through: 120))
        #expect(window(77)?.landing == 110)
        #expect(WatchTimeline.automaticSkip(at: 30, in: markers)?.end == 77)
        #expect(WatchTimeline.automaticSkip(at: 78, in: markers) == nil)
        #expect(window(110) == nil && window(258) == nil && window(.nan) == nil)
    }

    @Test func aggressiveOptInKeepsQueuedAndStandbyClipsNearTheFront() throws {
        var settings = WatchPlaybackSettings()
        let before = try JSONEncoder().encode(settings)
        #expect(!String(decoding: before, as: UTF8.self).contains("extendedBuffer"))
        #expect(try !JSONDecoder().decode(WatchPlaybackSettings.self, from: before).aggressivePreloading)
        settings.aggressivePreloading = true
        let archive = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(WatchPlaybackSettings.self, from: archive).aggressivePreloading)
        let rows = longFeed
        let standby = Array(rows.suffix(4))
        let queue = Array(rows[9...11])
        let visible = Set([rows[22].id, rows[23].id])
        let layout = WatchHomeLayout(rows, columns: 1, requireFour: true)
        let home = AdaptivePlaybackEngine.targets(layout: layout, visible: visible, upcoming: queue,
                                                 excluding: [], homeFirst: true, standby: standby, aggressive: true)
        #expect(home.count == 48 && Set(home.map(\.id)).count == home.count)
        #expect(home.prefix(3).map(\.id) == [rows[22].id, rows[23].id, queue[0].id])
        #expect(Array(home[3...6]) == standby)
        #expect(queue.allSatisfy { home.prefix(16).contains($0) })
        let suggestions = AdaptivePlaybackEngine.targets(layout: layout, visible: visible, upcoming: queue,
                                                          excluding: [], homeFirst: false, standby: standby, aggressive: true)
        #expect(Array(suggestions.prefix(7)) == queue + standby)
        #expect(AdaptivePlaybackEngine.slots(available: 2_000_000_000, footprint: 740_000_000,
                                            retained: 48, aggressive: true) == 60)
        #expect(AdaptivePlaybackEngine.slots(available: 2_000_000_000, footprint: 1_060_000_000,
                                            retained: 60, aggressive: true) == 45)
    }

    @Test func orderSurvivesClockTicksAndFollowsQueueFeedbackAndHistory() throws {
        let suite = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let library = WatchLibrary(preferences: prefs, fixture: true)
        let order = WatchLibrary.MovieOrder()
        let now = Date.now
        let current = "sampleFilm1"
        let rotation = WatchSuggestionMemory()
        var rows = Array(longFeed.prefix(44))
        func ordered() -> [WatchVideo] {
            order.suggestions(in: library, page: rows, excluding: current, rotation: rotation, now: now)
        }
        #expect(ordered() == rows)
        library.enqueue(rows[0])
        #expect(!ordered().contains(rows[0]))
        library.dequeue(rows[0])
        #expect(ordered().first == rows[0])
        library.hide(rows[1])
        #expect(!ordered().contains(rows[1]))
        rows[0].duration = 100
        library.remember(rows[0], seconds: 100)
        #expect(!ordered().contains(rows[0]))
        prefs.set(false, forKey: "watch.hideFinished")
        #expect(ordered().last == rows[0])
        rows[2].title = "Updated card"
        #expect(ordered().first?.title == "Updated card")
    }

    @Test func headroomAndSoftBudgetControlWindowAndClearRestoresDefaults() throws {
        let buffer = WatchPlaybackBuffer()
        let rows = longFeed
        let mib = 1_048_576
        #expect(try #require(ProcessFootprint.bytes()) > 0)
        #expect(buffer.playerLimit == 3)
        let all = buffer.updateWindow(rows, transferring: nil, available: 1024 * mib, footprint: 200_000_000)
        #expect(all.count == 36 && buffer.playerLimit == 36)
        #expect(AdaptivePlaybackEngine.slots(available: 1024 * mib, footprint: 660_000_000, retained: 26) == 26)
        #expect(AdaptivePlaybackEngine.slots(available: 1024 * mib, footprint: 701_000_000, retained: 36) == 27)
        #expect(AdaptivePlaybackEngine.slots(available: 1024 * mib, footprint: 400_000_000, retained: 27) == 36)
        #expect(AdaptivePlaybackEngine.slots(available: 1024 * mib, footprint: nil, retained: 0) == 4)
        #expect(buffer.updateWindow(rows, transferring: nil, available: 400 * mib).isEmpty)
        #expect(buffer.playerLimit == 0)
        buffer.clear(keepingPlayback: true)
        #expect(buffer.playerLimit == 3)
    }

    @Test func oneRefusalDoesNotBlockTheNextVideoOrRetryTheSameOne() async throws {
        let buffer = WatchPlaybackBuffer()
        let rows = home
        var reads = [String]()
        for row in [rows[0], rows[1], rows[0]] {
            _ = await buffer.resolve(row.id, preparing: true) { _ in
                reads.append(row.id)
                throw WatchStreamRefusal.restricted
            }
        }
        #expect(reads == [rows[0].id, rows[1].id] && buffer.canSpeculate())
        #expect(buffer.resumeLookupsAt == nil)
        buffer.suspendLookup(rows[2].id, .limited)
        let end = try #require(buffer.refusal(for: rows[2].id)?.until)
        #expect(buffer.resumeLookupsAt == end)
        #expect(!buffer.canSpeculate(now: end.advanced(by: .milliseconds(-1))))
        #expect(buffer.canSpeculate(now: end))
        #if DEBUG
        #expect(buffer.cooldownSeconds(now: end.advanced(by: .milliseconds(-1001))) == 2)
        #expect(buffer.cooldownSeconds(now: end) == nil)
        #endif
    }

    @Test func repeatedFailuresAndServiceLimitsDoNotStartARequestLoop() async {
        let buffer = WatchPlaybackBuffer()
        let rows = home
        _ = buffer.updateWindow(rows, transferring: nil, available: 4096 * 1_048_576, footprint: 200_000_000)
        var reads = 0
        for _ in 0..<3 {
            await buffer.warm(rows[0], rank: 0, resume: 0, speed: 1) { _ in
                reads += 1
                throw YouTubeError.unavailable
            }
        }
        #expect(reads == 1)
        buffer.suspendLookup(rows[0].id, .limited)
        await buffer.warm(rows[1], rank: 1, resume: 0, speed: 1) { _ in
            reads += 1
            throw YouTubeError.unavailable
        }
        #expect(reads == 1 && buffer.preparedCount == 0)
    }

    @Test func nearbyShortCanReplaceOneIncompleteReplyBeforeTheNextSwipe() async throws {
        let buffer = WatchPlaybackBuffer()
        defer { buffer.clear() }
        let rows = Array(home.suffix(12))
        _ = buffer.updateWindow(rows, transferring: nil, available: 4096 * 1_048_576, footprint: 200_000_000)
        let id = rows[1].id
        let stream = WatchStream(url: try #require(URL(string: "https://test.googlevideo.com/example")),
                                 height: 720, hls: true, availableAt: nil)
        var attempts = [WatchStreamCatalog]()
        let ready = await buffer.resolve(id, preparing: true) { catalog in
            attempts.append(catalog)
            if attempts.count == 1 { throw WatchStreamFailure.incompleteAvailability }
            return .init(id: id, sources: [stream])
        }
        #expect(ready?.id == id && buffer.recent(id)?.id == id)
        #expect(attempts == [.quick, .quick])
        // A second partial response must not turn into a request loop.
        buffer.discard(id)
        _ = await buffer.resolve(id, preparing: true) { catalog in
            attempts.append(catalog)
            throw WatchStreamFailure.incompleteAvailability
        }
        #expect(attempts.count == 3 && !buffer.needsOpening(id, now: .now.advanced(by: .seconds(30))))
        var misses = [Int]()
        for index in [0, 0, 5] {
            _ = await buffer.resolve(rows[index].id, preparing: true) { catalog in
                #expect(catalog == .quick)
                misses.append(index)
                throw WatchStreamFailure.incompleteAvailability
            }
        }
        #expect(misses == [0, 0, 5])
        #expect(buffer.recent(rows[0].id) == nil)
    }

    @Test func incompletePreloadDefersToActivePlaybackAndHonorsServiceRefusals() async {
        let rows = home
        let buffer = WatchPlaybackBuffer()
        defer { buffer.clear() }
        _ = buffer.updateWindow(rows, transferring: nil, available: 4096 * 1_048_576, footprint: 200_000_000)
        var calls = 0
        _ = await buffer.resolve(rows[10].id, playback: true) { _ in
            _ = await buffer.resolve(rows[0].id, preparing: true) { _ in
                calls += 1
                throw WatchStreamFailure.incompleteAvailability
            }
            throw YouTubeError.unavailable
        }
        #expect(calls == 1)
        #expect(buffer.needsOpening(rows[0].id, now: .now.advanced(by: .seconds(3))))
        _ = await buffer.resolve(rows[1].id, preparing: true) { _ in
            calls += 1
            buffer.suspendLookup(rows[2].id, .limited)
            throw WatchStreamFailure.incompleteAvailability
        }
        #expect(calls == 2 && !buffer.canSpeculate())
    }

    @Test func nearbyNetworkFailureGetsOneEarlyOpportunityWhileDistantCardsWait() async throws {
        let failure = Data(#"{"ok":false,"action":"watch_stream","error":{"code":"network_failure","retryable":true}}"#.utf8)
        #expect(WatchStreamFailure.read(failure) == .network)
        let challenge = Data(#"{"ok":false,"action":"watch_stream","error":{"code":"service_challenge","retryable":true}}"#.utf8)
        #expect(WatchStreamFailure.read(challenge) == nil)
        #expect(WatchStartIssue.timedOut.isTransient(error: nil))
        #expect(!WatchStartIssue.refused(.limited).isTransient(error: URLError(.networkConnectionLost)))
        #expect(!WatchStartIssue.unavailable.isTransient(error: URLError(.unsupportedURL)))
        let rows = home
        let buffer = WatchPlaybackBuffer()
        defer { buffer.clear() }
        func update() {
            _ = buffer.updateWindow(rows, transferring: nil, available: 4096 * 1_048_576, footprint: 200_000_000)
        }
        update()
        var reads = 0
        func miss(_ rank: Int) async {
            await buffer.warm(rows[rank], rank: rank, resume: 0, speed: 1) { _ in
                reads += 1
                throw WatchStreamFailure.network
            }
        }
        buffer.suspendLookup(rows[0].id, .restricted)
        buffer.suspendLookup(rows[2].id, .restricted)
        await miss(1)
        await miss(6)
        update()
        await miss(1)
        #expect(reads == 2 && !buffer.needsFrontRefill())
        let soon = ContinuousClock.now.advanced(by: .seconds(3))
        #expect(buffer.needsFrontRefill(now: soon))
        #expect(buffer.needsOpening(rows[1].id, now: soon))
        #expect(!buffer.needsOpening(rows[6].id, now: soon))
        try await Task.sleep(for: .milliseconds(2050))
        update()
        await miss(1)
        #expect(reads == 3)
        #expect(!buffer.needsFrontRefill(now: .now.advanced(by: .seconds(30))))
        #expect(buffer.needsFrontRefill(now: .now.advanced(by: .seconds(91))))
    }

    @Test func thirtySixPausedPlayersSurviveReorderingAndYieldToPressure() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try generateSeparatedPlaybackFixtures(in: folder)
        let root = "https://host.googlevideo.com/videoplayback?id=test&itag="
        let source = WatchStream(url: URL(string: root + "137")!, height: 1080, hls: false, availableAt: nil,
                                 audioURL: URL(string: root + "140")!)
        let first = AdaptivePlaybackEngine.targets(home: longFeed, visible: [], upcoming: [], excluding: [])
        let remaining = longFeed.filter { !first.contains($0) }
        let scroll = first + remaining
        var buffer = WatchPlaybackBuffer()
        defer { buffer.clear() }
        var reads = 0
        func prepare(_ order: [WatchVideo], aggressive: Bool = false) async {
            _ = buffer.updateWindow(order, transferring: nil, available: 4096 * 1_048_576, footprint: 200_000_000,
                                    aggressive: aggressive)
            for (index, row) in order.enumerated() {
                await buffer.prepareNext(row, resumeAt: 0, speed: 1, distance: index + 1,
                                         bufferSeconds: AdaptivePlaybackEngine.openingSeconds, aggressive: aggressive,
                                         makePair: { _ in AVPlayerItem(url: files.video) }) { _ in
                    reads += 1
                    return .init(id: row.id, sources: [source], summary: WatchDetails(video: row, likes: 51, commentCount: 9))
                }
            }
        }
        await prepare(first)
        await prepare(Array(first.reversed()))
        #expect(reads == 36 && buffer.preparedCount == 36)
        let short = try #require(first.first { $0.identifiedShort })
        let listing = buffer.preparedListing(short)
        #expect(listing.rankingLikes == 51 && listing.listingComments == 9)
        for row in first {
            let player = try #require(buffer.still(for: row.id))
            #expect(player.isMuted && player.rate == 0 && player.currentItem?.status == .readyToPlay)
            #expect(player.currentItem?.preferredForwardBufferDuration == 3)
        }
        var rows = first
        for offset in [9, 18, 27] {
            let leaving = try #require(buffer.still(for: rows[0].id))
            let staying = try #require(buffer.still(for: rows[9].id))
            rows = Array(scroll.dropFirst(offset).prefix(36))
            await prepare(rows)
            #expect(buffer.preparedCount == 36 && reads == 36 + offset)
            #expect(leaving.currentItem == nil && buffer.still(for: rows[0].id) === staying)
        }
        print("Rolling window \(buffer.preparedCount) local players across \(reads) items, footprint \((ProcessFootprint.bytes() ?? 0) / 1_000_000) MB")
        let transfer = rows[35].id
        let ready = try #require(buffer.still(for: transfer))
        _ = buffer.updateWindow(Array(rows.dropLast()), transferring: transfer, available: 1024 * 1_048_576, footprint: 710_000_000)
        #expect(buffer.preparedCount == 28 && buffer.still(for: rows[30].id) == nil)
        #expect(buffer.still(for: rows[0].id) != nil)
        buffer.suspendLookup("sampleFilm1", .limited)
        #expect(buffer.takeNext(transfer, source: source) === ready)
        buffer.clear(keepingPlayback: true)
        #expect(buffer.preparedCount == 0 && ready.currentItem?.status == .readyToPlay)
        ready.replaceCurrentItem(with: nil)

        // A scroll in the expanded window retains an entire earlier set
        // without reopening a player when the viewer scrolls back.
        #expect(!buffer.canSpeculate())  // Clearing memory does not erase a server limit.
        buffer = WatchPlaybackBuffer()
        let page = Array(scroll.prefix(48))
        reads = 0
        await prepare(page, aggressive: true)
        let firstMovie = try #require(buffer.still(for: page[0].id))
        await prepare(Array(scroll[12..<60]), aggressive: true)
        #expect(buffer.preparedCount == 60 && reads == 60)
        // Opening a menu stops new predictions while preserving existing players.
        let held = buffer.updateWindow([], transferring: nil, available: 4096 * 1_048_576,
                                       footprint: 350_000_000, aggressive: true)
        #expect(held.isEmpty && buffer.preparedCount == 60)
        #expect(buffer.still(for: page[0].id) === firstMovie)
        await prepare(page, aggressive: true)
        #expect(reads == 60 && buffer.still(for: page[0].id) === firstMovie)
        _ = buffer.updateWindow(page, transferring: nil, available: 4096 * 1_048_576,
                                footprint: 1_060_000_000, aggressive: true)
        #expect(buffer.preparedCount == 45 && buffer.still(for: page[0].id) === firstMovie)
        #expect(buffer.still(for: scroll[50].id) == nil)
        _ = buffer.updateWindow(first, transferring: nil, available: 4096 * 1_048_576, footprint: 300_000_000)
        #expect(buffer.preparedCount == 36 && buffer.playerLimit == 36)
    }

    #if DEBUG
    // These two opt-in probes measure the Debug-only buffered player counter.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ILLUCET_WATCH_STREAM_LIVE"] == "1" &&
                   ProcessInfo.processInfo.environment["ILLUCET_OPENING_PROBE"] == "1"))
    func guestOpeningAfterCooldown() async throws {
        let runtime = RuntimeEnvironment()
        let buffer = WatchPlaybackBuffer()
        let suite = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        let library = WatchLibrary(preferences: prefs, fixture: true)
        let rows = [WatchVideo(id: "YE7VzlLtp-4", title: "Big Buck Bunny", duration: 596),
                    WatchVideo(id: "IObVISRDfvM", title: "9to5Mac")]
        // Start near the end of a synthetic pause. This avoids spending a
        // real minute asleep and leaves actual server responses untouched.
        buffer.suspendLookup("sampleFilm1", .limited, now: .now.advanced(by: .seconds(-58)))
        let cold = ContinuousClock.now
        async let boot: Void = AdaptivePlaybackEngine.prime(runtime)
        let resumed = try #require(buffer.refusal(for: "sampleFilm1")?.until)
        let effort = Task { await AdaptivePlaybackEngine.fill(rows, transferring: nil, buffer: buffer,
                                                 library: library, resume: false, runtime: runtime) }
        defer {
            effort.cancel()
            buffer.clear()
            prefs.removePersistentDomain(forName: suite)
        }
        await boot
        print("Opening probe runtime ready after \(cold.duration(to: .now))")
        try await Task.sleep(until: resumed, clock: .continuous)
        var ready = 0
        while ready < 2, resumed.duration(to: .now) < .seconds(28), buffer.canSpeculate() {
            try await Task.sleep(for: .milliseconds(50))
            if ready != buffer.bufferedPlayers {
                ready = buffer.bufferedPlayers
                print("Opening probe \(ready) buffered after \(resumed.duration(to: .now))")
            }
        }
        effort.cancel()
        await effort.value
        for (index, row) in rows.enumerated() {
            let source = buffer.recent(row.id)?.sources.first
            let refused = buffer.refusal(for: row.id)?.reason
            print("Opening probe slot \(index), limit \(refused == .limited), verification \(refused == .verification), refused \(refused == .restricted), source \(source != nil), HLS \(source?.hls == true), warm \(buffer.still(for: row.id) != nil)")
        }
        try #require(ready == 2)
        // Tap while the poster is still showing. The first prepared player
        // must transfer before the preview emits a single playback sample.
        let previewID = rows[0].id
        let previewSource = try #require(buffer.recent(previewID)?.sources.first)
        let opening = try #require(buffer.takeNext(previewID, source: previewSource))
        opening.volume = 0
        defer { opening.pause(); opening.replaceCurrentItem(with: nil) }
        let preview = YouTubePlayback()
        let navigation = WatchPresentation(playback: buffer)
        let previewTask = Task {
            await preview.playNative(previewSource, start: 0, speed: 1, hold: 2,
                                     presentation: .preview, prepared: opening)
        }
        defer { previewTask.cancel() }
        let timeout = ContinuousClock.now.advanced(by: .seconds(3))
        while preview.native == nil, ContinuousClock.now < timeout { await Task.yield() }
        try #require(preview.native === opening)
        navigation.stagePreview(previewSource, for: previewID, owner: preview)
        #expect(!navigation.claimPreview(for: previewID))
        previewTask.cancel()
        await previewTask.value
        #expect(navigation.takePreview(for: previewID)?.player === opening)
        #expect(opening.currentItem?.status == .readyToPlay && preview.native == nil)
        try await checkSkipLandings(opening, source: previewSource)
        let id = rows[1].id
        let source = try #require(buffer.recent(id)?.sources.first)
        let player = try #require(buffer.takeNext(id, source: source))
        defer { player.pause(); player.replaceCurrentItem(with: nil) }
        player.volume = 0
        YouTubePlayback.Presentation.movie.configure(player, source: source)
        player.isMuted = true
        let layer = AVPlayerLayer(player: player)
        layer.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        let start = ContinuousClock.now
        player.playImmediately(atRate: 1)
        while !layer.isReadyForDisplay && start.duration(to: .now) < .seconds(6) {
            try await Task.sleep(for: .milliseconds(10))
        }
        print("Opening probe frame \(layer.isReadyForDisplay) after \(start.duration(to: .now))")
        try await Task.sleep(for: .seconds(10))
        let position = player.currentTime().seconds
        print("Opening probe played \(position) seconds, stalls \(player.currentItem?.accessLog()?.events.last?.numberOfStalls ?? -1)")
        #expect(layer.isReadyForDisplay && position > 8)
        layer.player = nil
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ILLUCET_SHORTS_LIVE"] == "1" &&
                   ProcessInfo.processInfo.environment["ILLUCET_WATCH_STREAM_LIVE"] == "1"))
    func guestMixedFeed() async throws {
        let runtime = RuntimeEnvironment()
        let channel = "UCBJycsmduvYEL83R_U4JriQ"
        let page = try await runtime.watchChannel(channel, tab: .shorts)
        let shorts = page.items.filter { $0.identifiedShort && ($0.channelID == nil || $0.channelID == channel) }.prefix(3)
        let movie = WatchVideo(id: "YE7VzlLtp-4", title: "Big Buck Bunny", duration: 596)
        let rows = [movie] + shorts
        try #require(rows.count == 4)
        let buffer = WatchPlaybackBuffer()
        let suite = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        let library = WatchLibrary(preferences: prefs, fixture: true)
        let before = library.history.map(\.id)
        let began = ContinuousClock.now
        let effort = Task { await AdaptivePlaybackEngine.fill(rows, transferring: nil, buffer: buffer,
                                                 library: library, resume: false, runtime: runtime) }
        defer {
            effort.cancel()
            buffer.clear()
            prefs.removePersistentDomain(forName: suite)
        }
        var ready = 0
        while ready < rows.count && began.duration(to: .now) < .seconds(50) && buffer.canSpeculate() {
            try await Task.sleep(for: .milliseconds(50))
            if ready != buffer.bufferedPlayers {
                ready = buffer.bufferedPlayers
                print("Mixed feed \(ready) buffered after \(began.duration(to: .now)), footprint \((ProcessFootprint.bytes() ?? 0) / 1_048_576) MiB")
            }
        }
        effort.cancel()
        await effort.value
        #expect(before == library.history.map(\.id))
        print("Mixed feed \(buffer.preparedCount) prepared, \(ready) buffered. Service limit \(!buffer.canSpeculate()).")
        for (index, row) in rows.enumerated() {
            let source = buffer.recent(row.id)?.sources.first
            let restriction = buffer.refusal(for: row.id)?.reason
            let location = restriction == .verification ? "verification" : restriction == .limited ? "limited" : restriction == .restricted ? "restricted"
                : source == nil ? "no native stream" : source?.audioURL != nil ? "paired" : source?.hls == true ? "HLS" : "direct"
            print("Mixed feed slot \(index) paused \(buffer.still(for: row.id) != nil), \(location), native budget \(buffer.playerLimit)")
        }
        try #require(ready == 4)
        var previous: [String: AVPlayer] = [:]
        for (index, row) in rows.enumerated() {
            let start = try #require(buffer.recent(row.id))
            let item = try #require(start.sources.first)
            let warm = try #require(buffer.still(for: row.id))
            #expect(warm.rate == 0 && warm.isMuted)
            let media = try #require(warm.currentItem)
            let presentation: YouTubePlayback.Presentation = row.identifiedShort ? .short : .movie
            #expect(media.preferredForwardBufferDuration == 3)
            if item.hls {
                #expect(media.preferredPeakBitRate == 900_000)
                #expect(media.preferredMaximumResolution == presentation.maximumSize(360))
            }
            let loaded = media.loadedTimeRanges.first?.timeRangeValue.duration.seconds ?? 0
            let counts = buffer.preparedListing(row)
            let beganHandoff = ContinuousClock.now
            #expect(buffer.takeNext(row.id, source: item) === warm)
            warm.volume = 0
            presentation.configure(warm, source: item)
            warm.isMuted = true
            #expect(media.preferredPeakBitRate == 0)
            #expect(media.preferredForwardBufferDuration == (row.identifiedShort ? 6 : 30))
            let layer = AVPlayerLayer(player: warm)
            layer.frame = CGRect(x: 0, y: 0, width: 180, height: 320)
            warm.playImmediately(atRate: 1)
            while !layer.isReadyForDisplay && beganHandoff.duration(to: .now) < .seconds(4) {
                try await Task.sleep(for: .milliseconds(10))
            }
            warm.pause()
            print("Mixed feed slot \(index) loaded \(loaded)s, likes \(counts.rankingLikes != nil), comments \(counts.listingComments != nil), first frame \(layer.isReadyForDisplay) after \(beganHandoff.duration(to: .now))")
            #expect(layer.isReadyForDisplay)
            layer.player = nil
            if row.identifiedShort {
                let next = index + 1 < rows.count ? rows[index + 1].id : "sampleFilm1"
                buffer.movingToShort(next, fromPrevious: row.id, keepingBehind: Set(previous.keys))
                try #require(buffer.retainShort(start, player: warm, choice: false, epoch: buffer.epoch))
                previous[row.id] = warm
            } else {
                warm.replaceCurrentItem(with: nil)
            }
        }
        #expect(previous.count == 3)
        for (n, row) in rows.dropFirst().reversed().enumerated() {
            let id = row.id
            let player = try #require(previous[id])
            let began = ContinuousClock.now
            let rate = player.rate
            while player.rate != 0 && began.duration(to: .now) < .milliseconds(250) {
                try await Task.sleep(for: .milliseconds(5))
            }
            print("Mixed feed back \(n + 1) rate \(rate) to \(player.rate), muted \(player.isMuted), paused after \(began.duration(to: .now)), same \(buffer.still(for: id) === player)")
            #expect(buffer.still(for: id) === player)
            #expect(buffer.previousCaptions(for: id) == false)
            let source = try #require(buffer.recent(id)?.sources.first)
            #expect(buffer.takeNext(id, source: source) === player)
            player.replaceCurrentItem(with: nil)
        }
        #expect(before == library.history.map(\.id))
    }
    #endif
}
