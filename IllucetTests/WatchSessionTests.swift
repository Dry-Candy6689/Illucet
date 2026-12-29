import AVFoundation
import Foundation
import MediaPlayer
import SwiftData
import Testing
import UIKit
@testable import Illucet

// Keep this schema frozen at the version shipped in 1.5.0. Opening a real
// on-disk store catches migrations which a freshly created fixture misses.
private enum Flow15 {
    @Model final class WatchProgress {
        #Index<WatchProgress>([\.profile, \.watchedAt])
        @Attribute(.unique) var key: String
        var profile: String
        var videoID: String
        var watchedAt: Date
        var seconds: Double
        var duration: Double?
        var completed: Bool
        var short: Bool
        var title: String
        var creator: String
        var handle: String
        var genre: String?
        var channel: String?
        var topic: String?

        init(profile: String, video: WatchVideo, seconds: Double) {
            key = profile + "/" + video.id
            self.profile = profile
            videoID = video.id
            watchedAt = .now
            self.seconds = seconds
            duration = video.duration
            completed = false
            short = false
            title = video.title
            creator = ""
            handle = ""
        }
    }
}

struct WatchSessionTests {
    #if DEBUG
    @MainActor @Test func openingTimingKeepsOldLogsAndStoresOnlyRelativeStages() throws {
        let suite = UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let key = "watch.playbackLog.v1"
        let old = #"{"recent":[{"number":1,"kind":"movie","event":"play","state":"paused","position":82,"buffered":5}],"lastFailure":[]}"#
        preferences.set(Data(old.utf8), forKey: key)
        let library = WatchLibrary(preferences: preferences, fixture: true)
        let log = try #require(library.playbackLog)
        #expect(log.report.contains("movie play paused @82s +5s"))
        let id = "shortClip01"
        let now = ContinuousClock.now
        let buffer = WatchPlaybackBuffer()
        buffer.select(id, requests: WatchRequestQueue(), logging: true, now: now)
        let opening = buffer.takeOpening(id, now: now.advanced(by: .milliseconds(125)))
        #expect(opening.selected && opening.preparation == .cold)
        #expect(!buffer.takeOpening(id).selected)
        #expect(opening.sample(.seek) == nil)
        for (event, elapsed) in [(WatchPlaybackLog.Event.open, 125), (.hls, 1950), (.started, 2117)] {
            log.record(event, kind: .short, state: event == .started ? .playing : .opening,
                       position: 0, bufferedUntil: 0, timing: opening.sample(event, now: now.advanced(by: .milliseconds(elapsed))))
        }
        #expect(log.report.contains("cold tap+125ms"))
        #expect(log.report.contains("tap+1950ms"))
        #expect(log.report.contains("tap+2117ms"))
        let saved = try #require(preferences.data(forKey: key))
        #expect(!String(decoding: saved, as: UTF8.self).contains(id))
        #expect(WatchPlaybackLog(preferences: preferences).report == log.report)
        buffer.select(id, requests: WatchRequestQueue(), logging: true)
        #expect(!buffer.takeOpening("shortClip02").selected)
        buffer.select(id, requests: WatchRequestQueue(), logging: false)
        #expect(!buffer.takeOpening(id).selected)
        let player = YouTubePlayback()
        player.useSession(library, short: true, opening: opening)
        player.record(.hls)
        player.record(.started)
        player.record(.pause)
        #expect(log.report.split(separator: "\n").suffix(4).map { $0.contains("tap+") } == [true, true, true, false])
    }

    @MainActor @Test func playbackLogIsOptInBoundedAndExcludesPrivateFieldsAndIncognito() throws {
        let suite = UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let library = WatchLibrary(preferences: preferences, fixture: true)
        let log = try #require(library.playbackLog)
        let player = YouTubePlayback()
        player.useSession(library, short: false)
        #if DEBUG
        player.showFixture(duration: 502, start: 67, speed: 1, hold: 2)
        #endif
        player.sceneChanged(.background)
        #expect(!log.enabled && log.isEmpty && log.report.isEmpty)
        log.setEnabled(true)
        player.sceneChanged(.active)
        player.playPause()
        player.playPause()
        player.sceneChanged(.inactive)
        player.sceneChanged(.background)
        let privateText = "private.invalid/session?signature=secret"
        let error = NSError(domain: NSURLErrorDomain, code: -1005, userInfo: [
            NSURLErrorFailingURLErrorKey: try #require(URL(string: "https://" + privateText)),
            NSLocalizedDescriptionKey: privateText, "Authorization": privateText
        ])
        player.record(.stopped, failure: .init(status: 503, error: error))
        player.record(.waitingForPlay)
        player.sceneChanged(.active)
        player.record(.reconnect)
        player.record(.started, failure: .init(status: -1200, error: NSError(domain: privateText, code: 7135)))
        #if DEBUG
        #expect(log.report.contains("movie background paused @67s"))
        #else
        #expect(log.report.contains("movie background opening @0s"))
        #endif
        #expect(log.report.contains("HTTP 503 network -1005"))
        #expect(!log.report.contains(privateText) && !log.report.contains("7135"))
        let saved = try #require(preferences.data(forKey: "watch.playbackLog.v1"))
        #expect(!String(decoding: saved, as: UTF8.self).contains("private.invalid"))
        let privateLibrary = WatchLibrary(preferences: preferences, fixture: true, incognito: true)
        #expect(privateLibrary.playbackLog == nil)
        let incognito = YouTubePlayback()
        incognito.useSession(privateLibrary, short: true)
        incognito.record(.gaveUp)
        #expect(preferences.data(forKey: "watch.playbackLog.v1") == saved)
        let reopened = WatchPlaybackLog(preferences: preferences)
        #expect(reopened.enabled && reopened.report == log.report)
        for _ in 0..<(WatchPlaybackLog.limit + 25) {
            reopened.record(.started, kind: .short, state: .playing, position: .nan, bufferedUntil: .infinity)
        }
        #expect(reopened.report.contains("HTTP 503 network -1005"))
        #expect(reopened.report.split(separator: "\n").count <= WatchPlaybackLog.limit + 16)
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        reopened.copy(to: board)
        #expect(board.string == reopened.report)
        reopened.clear()
        #expect(reopened.enabled && WatchPlaybackLog(preferences: preferences).report.isEmpty)
        reopened.record(.open, kind: .offline, state: .opening, position: 0, bufferedUntil: 0)
        reopened.setEnabled(false)
        #expect(!WatchPlaybackLog(preferences: preferences).enabled)
        #expect(preferences.data(forKey: "watch.playbackLog.v1") == nil)
    }

    #else
    @MainActor @Test func publicReleaseDoesNotReopenInternalPlaybackLogs() throws {
        let suite = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set(Data(#"{"recent":[],"lastFailure":[]}"#.utf8), forKey: "watch.playbackLog.v1")
        #expect(WatchLibrary(preferences: prefs, fixture: true).playbackLog == nil)
        #expect(WatchSettingsSearch.results("log", scope: .init(incognito: false, google: false, youtube: false)).isEmpty)
    }
    #endif

    @MainActor @Test func rotatingWithoutSoftwareKeyboardKeepsNavigation() {
        #expect(!IllucetRootView.keyboardCoversContent(CGRect(x: 0, y: 951, width: 669, height: 0)))
        #expect(!IllucetRootView.keyboardCoversContent(nil))
        #expect(IllucetRootView.keyboardCoversContent(CGRect(x: 0, y: 635, width: 669, height: 316)))
    }

    @MainActor @Test func oldAutoAdvanceDefaultMigratesOnceWithoutChangingOtherSettings() throws {
        let key = "Flow-Replay-" + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: key))
        defer { prefs.removePersistentDomain(forName: key) }
        var old = WatchPlaybackSettings()
        old.shortEnd = .next
        old.jump = 15
        prefs.set(try JSONEncoder().encode(old), forKey: "watch.playback")
        let library = WatchLibrary(preferences: prefs, fixture: true)
        #expect(library.playback.shortEnd == .replay && library.playback.jump == 15)
        #expect(WatchPlaybackSettings.restore(from: prefs, key: "watch.playback").shortEnd == .replay)
        library.playback.shortEnd = .next
        #expect(WatchLibrary(preferences: prefs, fixture: true).playback == old)
        prefs.removeObject(forKey: "watch.replayDefaultApplied")
        prefs.set(false, forKey: "watch.shortReplayBeforeAutoscroll")
        #expect(WatchPlaybackSettings.restore(from: prefs, key: "watch.playback").shortEnd == .next)
    }

    @MainActor @Test func lockScreenArtworkAnswersRequestsOffTheMainActor() async throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 36)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 36))
        }
        let result = await Task.detached {
            dispatchPrecondition(condition: .notOnQueue(.main))
            let artwork = WatchMovieSession.lockScreenArtwork(image)
            let supplied = artwork.image(at: CGSize(width: 32, height: 18))
            return (supplied?.size, supplied?.jpegData(compressionQuality: 0.8)?.count)
        }.value
        #expect(result.0 == image.size)
        #expect((result.1 ?? 0) > 0)
    }

    @Test func dragInitiallyKeepsDetailsAttachedThenLeavesThePicture() {
        #expect(WatchMoviePull.detailsOpacity(0) == 1)
        #expect(WatchMoviePull.detailsOpacity(23) == 1)
        #expect(WatchMoviePull.detailsOpacity(56) == 0.5)
        #expect(WatchMoviePull.detailsOpacity(95) == 0)
        #expect(WatchMoviePull.detailsOpacity(400) == 0)
    }

    @Test func movieZoomClampsFollowsThePinchAndStaysInsideThePicture() {
        var zoom = WatchMovieZoom()
        let frame = CGSize(width: 400, height: 225)
        let middle = CGPoint(x: 200, y: 112.5)
        let left = CGPoint(x: 100, y: 112.5)
        func zoomAtLeft(_ factor: CGFloat) {
            zoom.move(factor: factor, from: left, to: left, frame: frame, picture: frame)
        }
        #expect(zoom.label == "Original · 1×")
        zoomAtLeft(1.1)
        #expect(zoom.label.hasSuffix("1×") && zoom.scale == 1.1)
        zoomAtLeft(2 / 1.1)
        let focal = zoom.offset(in: frame, picture: frame)
        #expect(abs(focal.width - 100) < 0.001 && focal.height == 0)
        zoom.move(factor: 1, from: middle, to: .init(x: -300, y: 450), frame: frame, picture: frame)
        #expect(zoom.offset(in: frame, picture: frame) == CGSize(width: -200, height: 112.5))
        #expect(zoom.offset(in: frame, picture: .init(width: 100, height: 200)).width == 0)
        zoomAtLeft(20)
        #expect(zoom.scale == 8)
        zoomAtLeft(.nan)
        zoomAtLeft(.infinity)
        #expect(zoom.scale == 8)
        zoomAtLeft(0.13)
        zoom.finish()
        #expect(zoom == WatchMovieZoom())
        zoomAtLeft(0.25)
        #expect(zoom.scale == 1 && zoom.offset(in: frame, picture: frame) == .zero)
    }

    @MainActor @Test func rollingWindowsSeparatePlaybackFromPredictionAndStopAtHoles() {
        let movie = YouTubePlayback.Presentation.movie
        #expect(movie.forwardDuration(speed: 0.5) == 30)
        #expect(movie.forwardDuration(speed: 1.5) == 45)
        #expect(movie.forwardDuration(speed: 3) == 60)
        #expect((1...3).map { WatchPlaybackBuffer.startupDuration(distance: $0, speed: 1) } == [3, 2, 1])
        #expect((1...3).map { WatchPlaybackBuffer.startupDuration(distance: $0, speed: 3) } == [5, 4, 2])
        let wifi = NetworkPathSnapshot(isSatisfied: true, interface: .wifi, isExpensive: false, isConstrained: false)
        let mobile = NetworkPathSnapshot(isSatisfied: true, interface: .cellular, isExpensive: true, isConstrained: false)
        let constrained = NetworkPathSnapshot(isSatisfied: true, interface: .wifi, isExpensive: false, isConstrained: true)
        #expect(WatchShortBuffer.limit(on: wifi, thermal: .nominal) == 3)
        #expect(WatchShortBuffer.limit(on: wifi, thermal: .fair) == 1)
        #expect(WatchShortBuffer.limit(on: wifi, thermal: .serious) == 0)
        #expect(WatchShortBuffer.limit(on: mobile, thermal: .nominal) == 1)
        #expect(WatchShortBuffer.limit(on: constrained, thermal: .nominal) == 0)
        let ranges = [0, 10, 80].map { start in
            NSValue(timeRange: CMTimeRange(start: CMTime(value: CMTimeValue(start), timescale: 1),
                                           duration: CMTime(value: 10, timescale: 1)))
        }
        #expect(YouTubePlayback.bufferedEnd(ranges, at: 3, duration: 100) == 20)
        #expect(YouTubePlayback.bufferedEnd(ranges, at: 22, duration: 100) == 0)
        #expect(YouTubePlayback.bufferedEnd(ranges, at: 82, duration: 88) == 88)
        #expect(YouTubePlayback.bufferedEnd(ranges, at: .nan, duration: 100) == 0)
    }

    @Test func floatingYouTubeViewportLeavesRoomForItsToolbar() {
        let screen = CGSize(width: 390, height: 700)
        let web = WatchFloatingLayout(screen: screen, bottomInset: 68, scale: 0.3, embedded: true)
        #expect(web.compact.width >= 200 && web.compact.height >= 244)
        #expect(web.compact.height + web.travel.height == screen.height)
        let native = WatchFloatingLayout(screen: screen, bottomInset: 68, scale: 0.3)
        #expect(native.compact.width == 144 && native.compact.height == 81)
    }

    @Test func partialHandleSearchRanksTheRightCreatorAndSkipsUnrelatedText() {
        let exact = WatchSearchPage.Channel(id: channel, name: "Studio Unreleased Library", handle: "@studioUnreleasedLibrary")
        let small = WatchSearchPage.Channel(id: other, name: "Studio", handle: "@studio")
        let term = "studiounreleased"
        #expect(exact.matches(term))
        #expect(exact.matches("@Studio Unre"))
        #expect(!exact.matches("st", exactly: false))
        #expect(!exact.matches("studio albums"))
        #expect(!exact.matches(term, exactly: true))
        let matches = WatchSearchPage.Channel.matching(term, channels: [small, exact], videos: [])
        #expect(matches.map(\.id) == [channel, other])
        var watched = video
        watched.creator = exact.name
        watched.channelID = channel
        watched.handle = exact.handle
        #expect(WatchSearchPage.Channel.matching(term, channels: [], videos: [watched, watched]).map(\.id) == [channel])
        #expect(WatchSearchPage.Channel.matching("https://example.org/", channels: [exact], videos: [watched]).isEmpty)
        let values = WatchSearchTerm.choices(history: [term], predictions: ["#unrelated", "Studio Unreleased music"], query: term)
        #expect(values == [term, "Studio Unreleased music"])
    }

    private let channel = "UC0123456789012345678901"
    private let other = "UC0123456789012345678902"
    private let video = WatchVideo(id: "YE7VzlLtp-4", title: "Big Buck Bunny", duration: 596)

    @MainActor @Test func artworkUpgradeKeepsBothGuestAndSignedInProgressFromFlow15() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let guest = WatchHistoryStore.guest
        let profile = WatchHistoryStore.profile(channel: channel)
        do {
            let schema = Schema([Flow15.WatchProgress.self])
            let config = ModelConfiguration(schema: schema, url: directory.appending(path: "History.store"), cloudKitDatabase: .none)
            let old = try ModelContainer(for: schema, configurations: [config])
            let context = ModelContext(old)
            context.insert(Flow15.WatchProgress(profile: guest, video: video, seconds: 88))
            context.insert(Flow15.WatchProgress(profile: profile, video: video, seconds: 204))
            try context.save()
        }
        let history = try WatchHistoryStore(directory: directory)
        let original = try #require(try history.record(video.id, profile: guest))
        #expect(original.resumeAt == 88 && original.video.title == video.title)
        #expect(original.video.avatarID == nil)
        var refreshed = video
        refreshed.avatarID = "PublicChannel"
        try history.write(.init(video: refreshed, seconds: 105, watchedAt: .now), profile: guest)
        #expect(try history.record(video.id, profile: guest)?.video.avatarID == "PublicChannel")
        #expect(try history.record(video.id, profile: profile)?.resumeAt == 204)
    }

    @MainActor @Test func twoObservedTitlesStayLocalAndOnlyPublicDetailsReachHistory() throws {
        var listing = video
        listing.title = "The listing title"
        listing.creator = "Private channel label"
        listing.channelID = channel
        listing.accountMetadata = true
        listing.channelPicture = WatchPicture.url("PrivatePicture")
        let details = WatchDetails(video: video)
        #expect(details.listingTitle(for: listing) == listing.title)
        #expect(details.listingTitle(for: video) == nil)
        #expect(details.listingTitle(for: .init(id: video.id, title: "YouTube video")) == nil)
        #expect(details.listingTitle(for: .init(id: video.id, title: "Big buck…")) == nil)
        #expect(details.listingTitle(for: .init(id: video.id, title: " BIG  BUCK bunny ")) == nil)
        #expect(details.listingTitle(for: .init(id: "shortClip01", title: "Unrelated")) == nil)
        let history = try WatchHistoryStore()
        let profile = WatchHistoryStore.guest
        try history.write(.init(video: listing, seconds: 4, watchedAt: .now), profile: profile)
        #expect(try history.record(video.id, profile: profile)?.video.title == "YouTube video")
        let record = details.historyVideo(for: details.enriched(listing))
        try history.write(.init(video: record, seconds: 24, watchedAt: .now), profile: profile)
        let safe = try #require(try history.record(video.id, profile: profile)?.video)
        #expect(safe.title == video.title && safe.creator == nil && safe.avatarID == nil)
        #expect(details.historyVideo(for: .init(id: "shortClip01", title: "Unrelated", accountMetadata: true)).accountMetadata == true)
    }

    @MainActor @Test func historyKeepsValidatedArtworkIdentifiersThroughRelaunch() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let profile = WatchHistoryStore.guest
        var short = WatchVideo(id: video.id, title: "A clip", isShort: true, channelID: channel,
                               portrait: "oar2", channelPicture: WatchPicture.url("ChannelIcon"))
        do {
            let history = try WatchHistoryStore(directory: directory)
            try history.write(.init(video: short, seconds: 8, watchedAt: .now), profile: profile)
            short.portrait = nil
            short.channelPicture = nil
            try history.write(.init(video: short, seconds: 9, watchedAt: .now), profile: profile)
        }
        let history = try WatchHistoryStore(directory: directory)
        let entry = try #require(try history.record(video.id, profile: profile))
        #expect(entry.seconds == 9)
        #expect(entry.video.avatarID == "ChannelIcon" && entry.video.channelPicture == nil)
        #expect(entry.video.thumbnails.first?.lastPathComponent == "oar2.jpg")
        short.channelID = other
        try history.write(.init(video: short, seconds: 10, watchedAt: .now), profile: profile)
        #expect(try history.record(video.id, profile: profile)?.video.avatarID == nil)
    }

    @MainActor @Test func firstShortsShelfFillsMissingCountersOncePerBatch() {
        let clips = (0..<80).map { index in
            WatchVideo(id: String(format: "clip%07d", index), title: "Clip \(index)",
                       isShort: true, channelID: index < 40 ? channel : nil)
        }
        var complete = WatchVideo(id: "shortClip20", title: "Known", isShort: true, rankingLikes: 0, listingComments: 0)
        #expect(WatchBrowser.shortStatsBatch([video, complete]).isEmpty)
        complete.listingComments = nil
        #expect(WatchBrowser.shortStatsBatch([complete, complete] + clips.prefix(4)) == [complete] + clips.prefix(4))
        let stats = WatchBrowser.shortStatsBatch(clips + clips)
        #expect(stats.count == 50 && Set(stats.map(\.id)).count == 50)
        #expect(stats.prefix(25).allSatisfy { $0.channelID != nil })
        #expect(stats.suffix(25).allSatisfy { $0.channelID == nil })
    }

    @MainActor @Test func publicShortSuggestionsShareTheBatchAndUseTheUpdatedAudienceAndCounts() {
        let feed = WatchFeed(topic: nil, round: 0, history: [], available: [.science])
        let clip = WatchVideo(id: "shortClip01", title: "Space experiment", isShort: true, channelID: channel)
        let hidden = WatchVideo(id: "shortClip02", title: "Space telescope", isShort: true)
        let existing = WatchVideo(id: "shortClip03", title: "Space exploration", isShort: true)
        let unrelated = WatchVideo(id: "shortClip04", title: "Football", isShort: true, topic: WatchTopic.sports.rawValue)
        let privateRow = WatchVideo(id: "shortClip05", title: "Space", isShort: true, accountMetadata: true)
        let rows = feed.shortCandidates(opening: [], clips: [], following: [],
            nearby: [existing, hidden, clip, unrelated, privateRow, clip], excluding: [existing],
            feedback: .init(hidden: [hidden.id]))
        #expect(WatchBrowser.shortStatsBatch(rows) == [clip])
        var updated = clip
        updated.rankingLikes = 9
        updated.listingComments = 0
        func ranked(_ row: WatchVideo) -> [WatchVideo] {
            feed.mix(groups: [[clip]], subscriptions: [], shorts: [row], excluding: [],
                     hideFinished: false, related: [clip])
        }
        #expect(ranked(updated) == [updated])
        updated.madeForKids = true
        #expect(ranked(updated).isEmpty)
    }

    @MainActor @Test func preparedMovieCreditUsesOnlyTheSameVideoAndKeepsHomeMetadata() async throws {
        let buffer = WatchPlaybackBuffer()
        let card = WatchVideo(id: "sampleFilm1", title: "Listed title", views: 198)
        let channel = "UC0123456789012345678901"
        let source = WatchVideo(id: card.id, title: "Alternate", creator: "Studio", views: 200,
                                handle: "@studio", channelID: channel)
        let stream = WatchStream(url: try #require(URL(string: "https://cdn.googlevideo.com/media")),
                                 height: 720, hls: true, availableAt: nil)
        _ = await buffer.resolve(card.id, preparing: true) { _ in
            .init(id: card.id, sources: [stream], summary: .init(video: source, likes: 42))
        }
        let credited = buffer.preparedListing(card)
        #expect(credited.channelID == channel && credited.byline == "@studio" && credited.creator == "Studio")
        #expect(credited.title == card.title && credited.views == card.views && credited.rankingLikes == nil)
        var different = card
        different.channelID = "UC0123456789012345678902"
        #expect(buffer.preparedListing(different) == different)
        let unrelated = WatchVideo(id: "sampleFilm2", title: "Listed title")
        #expect(buffer.preparedListing(unrelated) == unrelated)
        buffer.clear()
        #expect(buffer.preparedListing(card) == card)
    }

    @MainActor @Test func edgeSwipeKeepsTravelThatArrivedBeforeRecognition() {
        let pan = WatchPageBackSwipe.Coordinator(allowLeft: true)
        let flick = CGPoint(x: 236, y: 4)
        #expect(pan.accepts(travel: flick, velocity: .zero, edge: true))
        #expect(pan.movement(.zero, began: true) == flick)
        #expect(pan.movement(.zero, began: false) == flick)
        #expect(pan.movement(CGPoint(x: -235, y: -4), began: false).x == 1)
        #expect(!pan.accepts(travel: flick, velocity: .zero, edge: false))
        #expect(!pan.accepts(travel: CGPoint(x: 2, y: -280), velocity: .zero, edge: true))
        let left = CGPoint(x: -64, y: 1)
        #expect(pan.accepts(travel: left, velocity: .zero, edge: false))
        #expect(pan.movement(left, began: true) == left)
        #expect(pan.movement(CGPoint(x: -96, y: 4), began: false).x == -96)
        let channel = WatchPageBackSwipe.Coordinator(allowLeft: false)
        #expect(!channel.accepts(travel: left, velocity: .zero, edge: false))
        #expect(channel.accepts(travel: .zero, velocity: CGPoint(x: 390, y: 20), edge: true))
    }

    @MainActor @Test func shortBylinesFollowTheExactClipFromWarmAndLateMetadata() async throws {
        let buffer = WatchPlaybackBuffer()
        defer { buffer.clear() }
        let clip = WatchVideo(id: "shortClip01", title: "Shelf title", isShort: true, portrait: "oar1")
        let owner = WatchVideo(id: clip.id, title: "Watch title", creator: "Public channel",
                               handle: "@owner", channelID: channel)
        let stream = WatchStream(url: try #require(URL(string: "https://cdn.googlevideo.com/preview")),
                                 height: 720, hls: true, availableAt: nil)
        let summary = WatchDetails(video: owner, commentCount: 42, commentsAvailable: false)
        _ = await buffer.resolve(clip.id, preparing: true) { _ in .init(id: clip.id, sources: [stream], summary: summary) }
        let warm = buffer.preparedListing(clip)
        #expect(warm.byline == "@owner" && warm.channelID == channel && warm.listingComments == 42)
        #expect(warm.title == clip.title && warm.portrait == clip.portrait && warm.isShort)
        let credited = WatchVideo(id: clip.id, title: "Card", creator: "Artist", isShort: true, channelID: other)
        #expect(buffer.preparedListing(credited).byline == "Artist" && buffer.preparedListing(credited).channelID == other)
        let next = WatchVideo(id: "shortClip02", title: "Next", isShort: true)
        #expect(next.fillingOwner(from: owner) == next)
        buffer.discussions.store(.init(video: .init(id: next.id, title: "Details", creator: "Second", channelID: other)))
        #expect(buffer.preparedListing(next).byline == "Second")
        #expect(buffer.preparedListing(next, now: .now.advanced(by: .seconds(125))) == next)

        let page = WatchVideoPage()
        page.begin(clip)
        page.received(.init(video: clip, commentCount: 25), for: clip.id)
        var late = owner
        late.isShort = true
        late.accountMetadata = true
        page.supplyShortCounts(late)
        #expect(page.playerListing?.byline == "@owner")
        #expect(page.value?.video == clip && page.value?.commentCount == 25)
        page.begin(next)
        page.supplyShortCounts(late)
        #expect(page.playerListing == next && page.value == nil)
    }

    @MainActor @Test func warmShortHandsOffItsCountersAndTheNextLookup() async throws {
        let buffer = WatchPlaybackBuffer()
        defer { buffer.clear() }
        let stream = WatchStream(url: try #require(URL(string: "https://cdn.googlevideo.com/media")),
                                 height: 720, hls: true, availableAt: nil)
        let clip = WatchVideo(id: "shortClip01", title: "First", isShort: true, listingComments: 8)
        let next = WatchVideo(id: "shortClip02", title: "Second", isShort: true)
        let page = WatchDetails(video: clip, likes: 9_500, commentsAvailable: false)
        _ = await buffer.resolve(clip.id, preparing: true) { _ in .init(id: clip.id, sources: [stream], summary: page) }
        let listing = buffer.preparedListing(clip)
        #expect(listing.rankingLikes == 9_500 && listing.listingComments == 8)
        #expect(buffer.preparedListing(next) == next)
        buffer.discussions.store(WatchDetails(video: next, likes: 320, commentCount: 77))
        let cached = buffer.preparedListing(next)
        #expect(cached.rankingLikes == 320 && cached.listingComments == 77)
        #expect(buffer.preparedListing(clip) == listing)
        #expect(buffer.preparedListing(next, now: .now.advanced(by: .seconds(125))) == next)
        #expect(buffer.preparedListing(clip, now: .now.advanced(by: .seconds(120))) == clip)
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        var fetching = false
        let pending = Task {
            await buffer.resolve(next.id, preparing: true) { _ in
                fetching = true
                for await _ in gate.stream { break }
                try Task.checkCancellation()
                return .init(id: next.id, sources: [stream])
            }
        }
        while !fetching { await Task.yield() }
        buffer.prioritize(clip.id, upcoming: [next])
        gate.continuation.yield()
        #expect(await pending.value?.id == next.id)
        _ = await buffer.resolve(next.id, playback: true) { _ in
            Issue.record("A swipe repeated the in-flight lookup")
            throw YouTubeError.unavailable
        }
    }

    @MainActor @Test func embeddedMetadataMustMatchTheRequestedVideo() throws {
        let record = ["video": "shortClip01", "title": "A view of the sky", "author": "Science"]
        let movie = try #require(YouTubePlayback.embeddedVideo(record, matching: "shortClip01"))
        #expect(movie.title == record["title"] && movie.creator == record["author"])
        #expect(YouTubePlayback.embeddedVideo(record, matching: "shortClip02") == nil)
        var malformed = record
        malformed["title"] = "https://example.invalid/?sig=unsafe"
        #expect(YouTubePlayback.embeddedVideo(malformed, matching: "shortClip01") == nil)
    }

    @MainActor @Test func openMovieResolutionSurvivesClearingPredictionsAndStartingAShort() async throws {
        let buffer = WatchPlaybackBuffer()
        let stream = WatchStream(url: try #require(URL(string: "https://cdn.googlevideo.com/media")),
                                 height: 720, hls: true, availableAt: nil)
        let start = WatchPlaybackStart(id: video.id, sources: [stream])
        var started = false
        let movie = Task {
            await buffer.resolve(video.id, playback: true) { _ in
                started = true
                try await Task.sleep(for: .milliseconds(50))
                return start
            }
        }
        while !started { await Task.yield() }
        buffer.prioritize("shortClip01")
        buffer.clear(keepingPlayback: true)
        let ignored = await buffer.resolve(video.id) { _ in
            Issue.record("A visible card interrupted the open movie")
            return start
        }
        #expect(ignored == nil)
        #expect(await movie.value?.id == video.id)
        buffer.clear()
        #expect(buffer.recent(video.id) == nil)
    }

    @Test func sharingUsesOnlyTheCanonicalVideoAndWholeSeconds() throws {
        #expect(video.shareURL(at: 0) == video.url)
        #expect(video.shareURL(at: .infinity) == video.url)
        let url = try #require(video.shareURL(at: 88.9))
        let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(parts.queryItems?.first { $0.name == "t" }?.value == "88")
        #expect(WatchVideo.link(url.absoluteString)?.id == video.id)
        #expect(WatchVideo(id: "bad", title: "Not a video").shareURL(at: 8) == nil)
    }

    @MainActor @Test func reactionsAreImmediateOrderedAndRecoverFromAFailedWrite() async throws {
        let state = WatchEngagement()
        let id = video.id
        let initial = state.version(for: id)
        var writes: [WatchRating] = []
        var failures = 0
        let send: (WatchRating) async throws -> Void = { rating in
            writes.append(rating)
            try await Task.sleep(for: .milliseconds(20))
        }
        let failed: (Error) -> Void = { _ in failures += 1 }
        let liked = state.toggle(.like, id: id, send: send, failed: failed)
        #expect(liked && state.ratings[id] == .like && writes.isEmpty)
        for _ in 0..<200 where writes.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        state.toggle(.dislike, id: id, send: send, failed: failed)
        state.received(.none, for: id, version: initial)
        #expect(state.ratings[id] == .dislike)
        for _ in 0..<200 where state.version(for: id) <= 2 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(writes == [.like, .dislike])
        state.received(.like, for: id, version: initial)
        #expect(state.ratings[id] == .dislike)
        state.toggle(.like, id: id, send: { _ in throw YouTubeError.unavailable }, failed: failed)
        #expect(state.ratings[id] == .like)
        for _ in 0..<200 where failures == 0 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(state.ratings[id] == .dislike && failures == 1)
    }

    @MainActor @Test func inboxBaselinesAreSilentScopedAndSurviveRelaunch() throws {
        let suite = "FlowAlerts." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let center = WatchAlerts(preferences: prefs)
        #expect(center.enabled && !center.system && center.badge == nil)
        center.selectProfile(WatchHistoryStore.profile(channel: other))
        center.set(.all, channel: channel, name: "Studio")
        func upload(_ index: Int) -> WatchVideo {
            .init(id: String(format: "news%07d", index), title: "Episode \(index)", channelID: channel)
        }
        let post = "Ug1234567890"
        let newer = "Ug0123456789"
        #expect(center.receive([upload(0)], posts: [post], for: channel).isEmpty)
        let fresh = center.receive([upload(1), upload(0), upload(3)], posts: [post, newer, "bad"], for: channel)
        #expect(fresh.count == 2 && center.unread == 2 && center.badge == "2")
        #expect(center.receive([upload(1), upload(0)], posts: [post, newer], for: channel).isEmpty)
        center.markRead(fresh[0])
        #expect(center.unread == 1)
        let second = WatchAlerts(preferences: prefs)
        second.selectProfile(WatchHistoryStore.profile(channel: other))
        #expect(second.unread == 1 && second.entries.count == 2)
        second.selectProfile(WatchHistoryStore.guest)
        #expect(second.entries.isEmpty && second.choice(channel) == .none)
        #expect(second.receive([upload(5)], posts: nil, for: channel).isEmpty)
        let empty = "UC0123456789012345678903"
        center.set(.all, channel: empty, name: "New channel")
        #expect(center.dueChannels(.videos, before: .distantFuture, limit: 1) == [empty])
        #expect(center.dueChannels(.posts, before: .distantFuture, limit: 1) == [empty])
        #expect(center.receive([], posts: [], for: empty).isEmpty)
        #expect(center.dueChannels(.posts, before: .distantFuture, limit: 1) == [channel])
        #expect(center.dueChannels(.videos, before: Date.now.addingTimeInterval(-900), limit: 4).isEmpty)
        var first = upload(106)
        first.channelID = empty
        first.title = "https://media.example/private?token=excluded"
        first.channelPicture = WatchPicture.url("ChannelIcon")
        let updates = center.receive([first], posts: ["Ugabcdefghij", "Ugabcdefghij"], for: empty)
        #expect(updates.count == 2 && updates.first?.title == "New video" && updates.last?.post == "Ugabcdefghij")
        #expect(updates.first?.video?.channelPicture == nil)
        let saved = try #require(prefs.data(forKey: "watch.alerts." + WatchHistoryStore.profile(channel: other)))
        #expect(!String(decoding: saved, as: UTF8.self).contains("excluded"))
        center.set(.none, channel: empty, name: "New channel")
        center.set(.videos, channel: channel, name: "Studio")
        center.receive((4...105).reversed().map(upload), posts: ["Ug0123456788"], for: channel)
        #expect(center.badge == "99+" && center.entries.count == 106)
        center.markRead()
        #expect(center.unread == 0 && center.badge == nil)
        center.enabled = false
        #expect(!center.hasBackgroundWork && center.receive([upload(108)], posts: nil, for: channel).isEmpty)
        center.enabled = true
        #expect(center.receive([upload(110)], posts: nil, for: channel).isEmpty)
        center.set(.none, channel: channel, name: "Studio")
        #expect(center.rules.isEmpty)
        center.clear()
        #expect(center.entries.isEmpty)
    }

    @Test func creatorRecoveryUsesOnlyExactVideoAndChannelIDs() {
        let partial = WatchVideo(id: "sampleFilm1", title: "News")
        let listing = WatchVideo(id: partial.id, title: "Other title", creator: "Source",
                                 channelID: channel, avatarID: "PublicIcon")
        let another = WatchVideo(id: "sampleFilm2", title: "More", channelID: channel)
        let namesake = WatchVideo(id: "sampleFilm3", title: "News", creator: "Source", channelID: other)
        let fixed = WatchVideo.withKnownOwners([partial, another, namesake], from: [listing])
        #expect(fixed[0].channelID == channel && fixed[0].title == partial.title)
        #expect(fixed[0].avatarID == listing.avatarID && fixed[1].creator == listing.creator)
        #expect(fixed[1].avatarID == listing.avatarID && fixed[2].avatarID == nil)
        var conflict = listing
        conflict.channelID = other
        #expect(WatchVideo.withKnownOwners([partial], from: [listing, conflict]) == [partial])
    }

    @Test func watchNextIsOptionalBoundedAndCannotDisplacePlayback() throws {
        func decode(_ rows: Any, summary: Any = NSNull()) throws -> WatchPlaybackStart {
            let body: [String: Any] = [
                "id": "sampleFilm1",
                "sources": [["url": "https://cdn.googlevideo.com/media", "height": 720, "hls": true]],
                "related": rows, "summary": summary
            ]
            return try JSONDecoder().decode(WatchPlaybackStart.self, from: JSONSerialization.data(withJSONObject: body))
        }
        let row = WatchVideo(id: "sampleFilm2", title: "Public result", channelID: channel)
        let clip = WatchVideo(id: "shortClip01", title: "A related Short", isShort: true)
        let list = [row, row, clip, WatchVideo(id: "sampleFilm1", title: "Self"),
                    WatchVideo(id: "sampleFilm3", title: "Account row", accountMetadata: true),
                    WatchVideo(id: "bad", title: "Malformed"),
                    WatchVideo(id: "sampleFilm4", title: "https://example.org/not-a-title")]
        let response = try decode(JSONSerialization.jsonObject(with: JSONEncoder().encode(list)))
        #expect(response.valid(for: "sampleFilm1"))
        #expect(response.related == [row, clip])
        let badStats = try decode([], summary: "new view count shape")
        #expect(badStats.summary == nil && badStats.valid(for: "sampleFilm1"))
        #expect(!badStats.valid(for: "sampleFilm2"))
        let badType = try decode("new renderer shape")
        #expect(badType.valid(for: "sampleFilm1") && badType.related.isEmpty)
        let oversized = try decode(JSONSerialization.jsonObject(with: JSONEncoder().encode(Array(repeating: row, count: 25))))
        #expect(oversized.related.isEmpty && oversized.valid(for: "sampleFilm1"))
    }

    @MainActor @Test func watchNextNeedsEngagementAndRespectsProfileHistoryAndFeedback() throws {
        let suite = "FlowPublicSuggestions." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        let directory = URL.temporaryDirectory.appending(path: suite)
        defer {
            prefs.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let library = WatchLibrary(preferences: prefs, fixture: true, historyDirectory: directory)
        let first = WatchVideo(id: "shortClip01", title: "Phones", duration: 30, isShort: true)
        let movie = WatchVideo(id: "sampleFilm2", title: "Testing a phone", channelID: channel)
        let second = WatchVideo(id: "shortClip02", title: "A new phone", isShort: true)
        let rows = [movie, second, WatchVideo(id: "sampleFilm3", title: "Account", accountMetadata: true)]
        library.remember(first, seconds: 5, related: rows)
        #expect(library.publicSuggestions().isEmpty)
        library.remember(first, seconds: 10, related: rows)
        #expect(library.publicSuggestions() == [movie, second])
        for key in ["watch.personalized", "watch.remember"] {
            prefs.set(false, forKey: key)
            #expect(library.publicSuggestions().isEmpty)
            prefs.set(true, forKey: key)
        }
        library.block(channel: channel)
        #expect(library.publicSuggestions() == [second])
        library.resetFeedback()
        let feed = library.recommendationFeed(at: .now)
        let results = feed.mix(groups: [], subscriptions: [], shorts: [], excluding: [], hideFinished: true,
                               related: library.publicSuggestions())
        #expect(results == [movie, second])
        let selected = WatchFeed(topic: .science, round: 0, history: [])
        #expect(selected.mix(groups: [], subscriptions: [], shorts: [], excluding: [], hideFinished: false,
                             related: library.publicSuggestions()).isEmpty)
        library.remove(first.id)
        #expect(library.publicSuggestions().isEmpty)
        library.remember(first, seconds: 10, related: rows)
        library.selectProfile(channel: channel)
        #expect(library.publicSuggestions().isEmpty)
        library.selectProfile(channel: nil)
        #expect(library.publicSuggestions().isEmpty)
        library.remember(first, seconds: 10, related: rows)
        #expect(library.publicSuggestions(now: .now.advanced(by: .seconds(901))).isEmpty)
        library.remember(first, seconds: 10, related: rows)
        library.clearHistory()
        #expect(library.publicSuggestions().isEmpty)
    }

    @Test func watchNextSeedsThePlayerWithoutSkippingTheFirstSearchPage() {
        let current = WatchVideo(id: "sampleFilm1", title: "Phones and software", channelID: channel)
        let feed = WatchFeed(topic: nil, round: 2, history: [])
        let hits = (0..<10).map { number in
            WatchVideo(id: String(format: "film%07d", number), title: "New phone \(number)",
                       channelID: "UC" + String(format: "%022d", number))
        }
        var pages = WatchSuggestionPages()
        let tiny = pages.seed(current: current, related: Array(hits.prefix(3)), home: [], following: [],
                              profile: "guest", feed: feed)
        #expect(!tiny)
        #expect(pages.next == 0 && pages.all.isEmpty)
        let seeded = pages.seed(current: current, related: hits, home: [], following: [], profile: "guest", feed: feed)
        #expect(seeded)
        #expect(pages.next == 1 && pages.searchPage == 0 && pages.hasMore)
        #expect(pages.related == hits)
        pages.append(current: current, related: hits, discovery: [], home: [], following: [], profile: "guest", feed: feed)
        #expect(pages.searchPage == 1 && Set(pages.all.map(\.id)).count == pages.all.count)
    }

    @Test func allSuggestionsMixOtherSubjectsAndAppendPastSixteenWithoutMovingEarlierRows() {
        let current = WatchVideo(id: "sampleFilm1", title: "Phones and software", channelID: channel)
        let feed = WatchFeed(topic: nil, round: 2, history: [], available: [.tech, .science])
        func row(_ number: Int, _ topic: WatchTopic) -> WatchVideo {
            WatchVideo(id: String(format: "film%07d", number), title: "\(topic.rawValue) report \(number)",
                       channelID: "UC" + String(format: "%022d", number % 9), topic: topic.rawValue)
        }
        let narrow = (0..<20).map { row($0, .tech) }
        let broader = (20..<40).map { row($0, .science) }
        var pages = WatchSuggestionPages()
        pages.append(current: current, related: narrow, discovery: broader, home: [current] + narrow,
                     following: [], profile: "guest", feed: feed)
        let first = pages.all
        #expect(first.count > 16 && pages.hasMore && pages.next == 1)
        #expect(first.prefix(12).filter { $0.topic == "Science" }.count >= 5)
        #expect(pages.related == narrow)
        pages.append(current: current, related: narrow, discovery: (40..<60).map { row($0, .science) },
                     home: [], following: [], profile: "guest", feed: feed)
        #expect(pages.all.count > first.count && pages.all.starts(with: first))
        #expect(Set(pages.all.map(\.id)).count == pages.all.count)
        #expect(!pages.all.contains { $0.id == current.id })
        for index in pages.all.indices.dropFirst(2) {
            #expect(Set(pages.all[(index-2)...index].compactMap(\.channelID)).count == 3)
        }
        let count = pages.next
        pages.append(current: current, related: [], discovery: [], home: [], following: [], profile: "other", feed: feed)
        #expect(pages.next == count)
        pages.append(current: current, related: [], discovery: [], home: [], following: [], profile: "guest", feed: feed)
        #expect(!pages.hasMore)
    }

    @Test func guestMovieDiscoveryStaysNearbyEvenWithALongCollection() {
        let seed = WatchVideo(id: "sampleFilm1", title: "Smartphone hardware")
        let broad = WatchVideo(id: "sampleFilm2", title: "New engineering projects", creator: "New voice")
        let collection = (0..<40).map { index in
            WatchVideo(id: String(format: "home%07d", index), title: "An art process", creator: "Artist \(index)")
        }
        let feed = WatchFeed(topic: nil, round: 6, history: [])
        for page in 0..<5 {
            #expect(WatchTopic.tech.neighbors.contains(feed.discoveryQuery(for: seed, following: [], page: page)))
        }
        let unrelated = WatchVideo(id: "sampleFilm3", title: "Gameplay for kids", madeForKids: true)
        let first = feed.movieSuggestions(for: seed, related: [unrelated], home: collection,
                                          discovery: [broad], following: [], after: [])
        #expect(first.prefix(3).contains(broad))
        #expect(!first.contains(unrelated))
    }

    @Test func discoveryExpandsNearbySubjectsAndRespectsExplicitChoices() {
        let favorite = WatchVideo(id: "sampleFilm1", title: "Physics experiments", channelID: channel)
        let feed = WatchFeed(topic: nil, round: 0, history: [], available: [.tech, .science, .nature])
        #expect(feed.discoveryTopics(subscriptions: [favorite]) == [.science, .tech])
        let focused = WatchFeed(topic: .science, round: 0, history: [])
        #expect(focused.discoveryTopics(subscriptions: [favorite]) == [.science])
        let unconnected = WatchVideo(id: "sampleFilm2", title: "New game highlights", channelID: other)
        let kids = WatchVideo(id: "sampleFilm3", title: "Animal friends", madeForKids: true)
        let neighbor = WatchVideo(id: "sampleFilm4", title: "Wildlife engineering", creator: "New channel")
        let choices = feed.mix(groups: [[unconnected, kids, neighbor]], subscriptions: [favorite], shorts: [],
                               excluding: [], hideFinished: true)
        #expect(Set(choices.map(\.id)) == [favorite.id, neighbor.id])
        let following = feed.mix(groups: [], subscriptions: [unconnected, kids], shorts: [], excluding: [], hideFinished: false)
        #expect(following.count == 2)
    }

    @Test func fillingMoreShelvesKeepsTheTapTargetsAndReplacesAFinishedShort() {
        let clips = (0..<12).map { i in
            WatchVideo(id: String(format: "clip%07d", i), title: "Ocean research \(i)", isShort: true,
                       channelID: String(format: "UC%022d", i))
        }
        let movies = (0..<7).map { i in
            WatchVideo(id: String(format: "film%07d", i), title: "Ocean research \(i)",
                       channelID: String(format: "UC%022d", 50 + i))
        }
        let feed = WatchFeed(topic: nil, round: 0, history: [])
        let early = Array(clips[0...3].reversed()).map(\.id)
        let rows = feed.mix(groups: [movies], subscriptions: [], shorts: clips, excluding: [], hideFinished: true,
                            leadingClips: early)
        #expect(rows.filter(\.identifiedShort).prefix(4).map(\.id) == early)
        let eligible = feed.mix(groups: [movies], subscriptions: [], shorts: clips, excluding: [early[1]],
                                hideFinished: true, leadingClips: early)
        #expect(!eligible.contains(where: { $0.id == early[1] }))
        let page = WatchHomeLayout(eligible, columns: 1, requireFour: true)
        #expect(page.ordered.filter(\.identifiedShort).count == 8)
    }

    @Test func continuingHomeShowsNewMoviesBeforeTheirShelfWithoutRepeatingTheLastChannel() {
        func video(_ id: Int, creator: Int, short: Bool = false) -> WatchVideo {
            WatchVideo(id: String(format: "demo%07d", id), title: "Ocean research \(id)", isShort: short,
                       channelID: String(format: "UC%022d", creator))
        }
        let earlier = [video(1, creator: 1), video(2, creator: 2)]
        let group = [earlier[1], video(3, creator: 2), video(4, creator: 3), video(5, creator: 4)]
        let clips = (6...9).map { video($0, creator: $0, short: true) }
        let feed = WatchFeed(topic: nil, round: 0, history: [])
        let preview = feed.mix(groups: [group], subscriptions: [], shorts: [], excluding: Set(earlier.map(\.id)),
                               hideFinished: false, existing: earlier, awaitingShorts: true)
        #expect(preview.count == 3 && preview.last?.channelID == earlier.last?.channelID)
        let showing = WatchFeed.appending(preview, after: earlier, showShorts: true)
        let final = feed.mix(groups: [group, [video(10, creator: 5)]], subscriptions: [], shorts: clips,
                             excluding: Set(earlier.map(\.id)), hideFinished: false,
                             leadingIDs: preview.map(\.id), existing: earlier)
        let all = WatchFeed.appending(final, after: earlier, showShorts: true)
        #expect(Array(all.prefix(showing.count)) == showing)
        #expect(all.filter(\.identifiedShort).count == 4)
        #expect(WatchFeed.appending(final, after: showing, showShorts: true) == all)
        #expect(WatchFeed.appending(final, after: earlier, showShorts: false) == all.filter { !$0.identifiedShort })
    }

    @Test func aPendingShortDoesNotMoveFromAnOpeningMovieCardIntoTheShelf() {
        let feed = WatchFeed(topic: nil, round: 0, history: [])
        let upload = WatchVideo(id: "sampleFilm1", title: "Brief review", duration: 180,
                                channelID: channel, accountMetadata: true)
        let knownMovie = WatchVideo(id: "sampleFilm2", title: "Full review", duration: 181,
                                    channelID: other, accountMetadata: true)
        let sources = [upload, knownMovie]
        var publicCopy = upload
        publicCopy.accountMetadata = nil
        let opening = feed.mix(groups: [[publicCopy]], subscriptions: sources, shorts: [], excluding: [],
                               hideFinished: false, awaitingShorts: true)
        #expect(opening == [knownMovie])
        var confirmed = upload
        confirmed.isShort = true
        let final = feed.mix(groups: [], subscriptions: sources, shorts: [confirmed], excluding: [],
                             hideFinished: false, leadingIDs: opening.map(\.id))
        #expect(final == [knownMovie, confirmed])
        let landscape = feed.mix(groups: [], subscriptions: sources, shorts: [], excluding: [],
                                 hideFinished: false, leadingIDs: opening.map(\.id))
        #expect(landscape == [knownMovie, upload])
    }

    @Test func homeReconcilesAChannelUploadWithItsConfirmedShort() {
        let stamp = "2026-05-16T15:00:00Z"
        let upload = WatchVideo(id: "sampleFilm1", title: "Board tactics", publishedAt: stamp, channelID: channel)
        let short = WatchVideo(id: "shortClip01", title: "BOARD  TACTICS #Shorts", isShort: true,
                               publishedAt: stamp, channelID: channel)
        let another = WatchVideo(id: "sampleFilm2", title: upload.title, publishedAt: stamp, channelID: other)
        let feed = WatchFeed(topic: nil, round: 0, history: [])
        func home(_ film: WatchVideo, earlier: [WatchVideo] = []) -> [WatchVideo] {
            feed.mix(groups: [], subscriptions: [film], shorts: [short], excluding: [], hideFinished: false, existing: earlier)
        }
        #expect(home(upload) == [short])
        #expect(home(upload, earlier: [upload]).isEmpty)
        #expect(home(upload, earlier: [short]).isEmpty)
        #expect(home(another).count == 2)
        var differentDay = upload
        differentDay.publishedAt = "2026-05-15T15:00:00Z"
        #expect(home(differentDay).count == 2)
        var longEpisode = upload
        longEpisode.duration = 900
        #expect(home(longEpisode).count == 2)
        #expect(WatchVideo.unique([upload, short], showShorts: true).count == 2)
    }

    @Test func broadQueryAloneDoesNotTurnSportsIntoAMatchForEveryGame() {
        let favorite = WatchVideo(id: "sampleFilm1", title: "Arena game strategy for 2026", channelID: channel)
        let game = WatchVideo(id: "sampleFilm2", title: "Arena game highlights", channelID: other, topic: "Gaming")
        let sports = WatchVideo(id: "sampleFilm3", title: "2026 football full game highlights", creator: "Sports",
                                topic: "Gaming")
        let feed = WatchFeed(topic: nil, round: 0, history: [])
        func home(_ feed: WatchFeed, following: [WatchVideo]) -> [WatchVideo] {
            feed.mix(groups: [[sports, game]], subscriptions: following, shorts: [], excluding: [], hideFinished: false)
        }
        #expect(!home(feed, following: [favorite]).contains(sports))
        #expect(home(feed, following: [favorite]).contains(game))
        #expect(home(feed, following: [sports]).contains(sports))
        #expect(home(feed, following: []).contains(sports))
        let fan = WatchFeed(topic: nil, round: 0, history: [
            .init(video: .init(id: "sampleFilm4", title: "Football highlights"), seconds: 120, watchedAt: .now)
        ])
        #expect(home(fan, following: [favorite]).contains(sports))
    }

    @Test func discoveryFavorsActualSubjectMatchesOverTheSearchLabel() {
        let favorite = WatchVideo(id: "sampleFilm1", title: "Building a smartphone", channelID: channel)
        let tech = WatchVideo(id: "shortClip01", title: "Why your laptop runs hot", isShort: true, channelID: other, topic: "Tech")
        let otherSubject = WatchVideo(id: "shortClip02", title: "Watch their reaction", isShort: true,
                                     views: 10_000_000, channelID: "UC0123456789012345678903", topic: "Tech")
        let feed = WatchFeed(topic: nil, round: 0, history: [])
        let result = feed.mix(groups: [], subscriptions: [favorite], shorts: [otherSubject, tech],
                              excluding: [], hideFinished: false)
        #expect(result.first(where: \.identifiedShort) == tech)
        #expect(result.contains(otherSubject))
    }

    @Test func signedInMixPrioritizesCreatorsAndKeepsShortsSeparate() {
        let uploads = (0..<12).map {
            WatchVideo(id: String(format: "film%07d", $0), title: "Technology test \($0)", channelID: channel)
        }
        let unrelated = (0..<15).map {
            WatchVideo(id: String(format: "test%07d", $0), title: "Other episode \($0)", channelID: other)
        }
        var clip = uploads[0]
        clip.isShort = true
        let stranger = WatchVideo(id: "sampleShort", title: "Random Short", isShort: true)
        let feed = WatchFeed(topic: nil, round: 0, history: [])
        #expect(feed.suggestedTopics(subscriptions: uploads) == [.tech])
        let items = feed.mix(groups: [unrelated], subscriptions: uploads, shorts: [stranger, clip],
                             excluding: [], hideFinished: true)
        // Two creators cannot fill twelve positions without breaking the gap.
        #expect(items.filter { !$0.isShort }.map(\.channelID) == [channel, other])
        #expect(items.first(where: \.isShort)?.id == clip.id)
        #expect(items.filter { $0.id == clip.id }.count == 1)
        #expect(WatchFeed(topic: .film, round: 0, history: []).suggestedTopics(subscriptions: uploads) == [.film])
    }

    @MainActor @Test func commentTimesUseOnlyThisMovieAndNeverLinkAnInvalidTime() throws {
        let draft = "🎬 A great scene"
        let insertion = WatchCommentTime.inserting(3661.9, in: draft, replacing: draft.range(of: "great"))
        #expect(insertion == "🎬 A 1:01:01 scene")
        #expect(WatchCommentTime.inserting(62.9, in: "Watch", replacing: nil) == "Watch 1:02")
        #expect(WatchCommentTime.inserting(0, in: "", replacing: nil) == "0:00")
        #expect(WatchCommentTime.inserting(4, in: "", replacing: draft.range(of: "great")) == "0:04")
        let source = "🎥 0:12 and 1:02:03, 0:99, 3:60:50, 1:02:04 or 2:00:01"
        let formatted = WatchCommentTime.linked(source, duration: 3724)
        #expect(String(formatted.characters) == source)
        #expect(formatted.runs.compactMap { $0.link?.lastPathComponent } == ["12", "3723"])
        #expect(WatchCommentTime.linked(source, duration: 0).runs.allSatisfy { $0.link == nil })
        let page = WatchVideoPage()
        let player = YouTubePlayback()
        page.attach(player, for: "sampleFilm1")
        #expect(page.playback(for: "sampleFilm1") === player)
        #expect(page.playback(for: "sampleFilm2") == nil)
    }

    @MainActor @Test func shortcutsPreserveOrderLimitAndLegacyChoice() throws {
        let suite = "CardShortcuts." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func reopen() -> WatchLibrary { WatchLibrary(preferences: defaults, fixture: true) }
        #expect(reopen().shortcuts == nil)
        defaults.set(false, forKey: "watch.showFeedActions")
        let library = reopen()
        #expect(library.shortcuts == [.more])
        library.setShortcuts([.next, .playlist, .youtube, .hide])
        library.setShortcuts([.more, .more])
        library.setShortcuts([.queue, .next, .playlist, .share, .more])
        #expect(reopen().shortcuts == [.next, .playlist, .youtube, .hide])
        library.setShortcuts([])
        #expect(reopen().shortcuts == [])
        library.setShortcuts(nil)
        #expect(reopen().shortcuts == nil)
    }

    @MainActor @Test func portablePreferencesPreserveSettingsButNeverCopyHistoryOrLogins() async throws {
        let suite = "FlowPortable." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        let directory = URL.temporaryDirectory.appending(path: suite)
        defer {
            prefs.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let library = WatchLibrary(preferences: prefs, fixture: true, historyDirectory: directory)
        let breaks = WatchBreakSession(preferences: prefs)
        let id = "sampleShort"
        let item = WatchVideo(id: id, title: "My Private Video Title", creator: "My Channel",
                              duration: 59, isShort: true, channelID: channel, topic: "Music")
        library.recordSearch("My private query")
        library.remember(item, seconds: 21)
        library.toggleSaved(item)
        library.playback.holdSpeed = 1.75
        library.playback.shortEnd = .next
        library.setTopic(.food, enabled: false)
        library.setDownloadOutput(.init(container: .mkv, maximumResolution: 720))
        library.saveOfflineDetails = false
        breaks.minutes = 60
        prefs.set(false, forKey: "watch.fullScreenTitle")
        library.setShortcuts([.save, .next, .playlist])
        prefs.set("private-value", forKey: "watch.oauth")
        let data = try library.exportPreferences(breaks: breaks, includeMemory: true)
        #expect(data.count < 8_192)
        let json = String(decoding: data, as: UTF8.self)
        for field in [item.title, item.id, "My Channel", "My private query", "private-value", "watchedAt", "://"] {
            #expect(!json.contains(field))
        }
        let url = directory.appending(path: "settings.json")
        try data.write(to: url)
        let file = try await WatchPreferences.read(from: url)
        #expect(file.interests?.shorts.channels[channel] != nil)
        #expect(file.interests?.shorts.topics["Music"] != nil)
        #expect(try WatchPreferences.decode(library.exportPreferences(breaks: breaks, includeMemory: false)).interests == nil)
        prefs.set(false, forKey: "watch.personalized")
        #expect(try WatchPreferences.decode(library.exportPreferences(breaks: breaks, includeMemory: true)).interests == nil)
        let guest = library.profile
        library.selectProfile(channel: other)
        let profile = library.profile
        #expect(profile != guest)
        library.playback.holdSpeed = 1
        breaks.minutes = 15
        prefs.set(true, forKey: "watch.fullScreenTitle")
        library.setShortcuts([])
        library.setDownloadOutput(.init())
        library.saveOfflineDetails = true
        #expect(throws: WatchPreferences.Failure.profileChanged) {
            try library.importPreferences(file, into: guest, breaks: breaks)
        }
        #expect(library.playback.holdSpeed == 1)
        try library.importPreferences(file, into: profile, breaks: breaks)
        #expect(library.shortcuts == [.save, .next, .playlist])
        #expect(library.history.isEmpty && library.watchedIDs.isEmpty && library.recentSearches.isEmpty)
        #expect(library.playback.holdSpeed == 1.75 && library.playback.shortEnd == .next)
        #expect(!library.topics.contains(.food))
        #expect(breaks.minutes == 60 && library.offline == WatchOfflineOptions(includeDetails: false))
        #expect(library.downloadOutput.container == .mkv)
        #expect(!prefs.bool(forKey: "watch.fullScreenTitle") && prefs.bool(forKey: "watch.personalized"))
        #expect(library.importedInterests == file.interests)
        #expect(WatchFeed(topic: nil, round: 0, history: [], seed: library.importedInterests).topics.first == .music)
        library.selectProfile(channel: nil)
        #expect(library.importedInterests.isEmpty && library.record(id)?.seconds == 21)
        try library.importPreferences(file, into: guest, breaks: breaks)
        #expect(library.recommendationHistory.isEmpty && library.record(id)?.seconds == 21)
        let again = try WatchPreferences.decode(library.exportPreferences(breaks: breaks, includeMemory: true))
        #expect(again.interests == file.interests)
        library.selectProfile(channel: other)
        library.selectProfile(channel: nil)
        #expect(library.recommendationHistory.isEmpty && library.importedInterests == file.interests)
        library.remember(item, seconds: 24)
        #expect(library.recommendationHistory.first?.seconds == 24)
        library.forgetInterests()
        #expect(library.recommendationHistory == library.history)
        library.selectProfile(channel: other)
        #expect(library.importedInterests == file.interests)
        library.clearHistory()
        #expect(library.importedInterests.isEmpty)
        #expect(library.saved.first?.id == id)
        for bad in [json.replacingOccurrences(of: "fullScreenTitle", with: "privateKey"),
                    json.replacingOccurrences(of: channel, with: "https://example.invalid"),
                    json.replacingOccurrences(of: "1.75", with: "200.75"),
                    json.replacingOccurrences(of: "Illucet.Flow.Preferences", with: "other")] {
            #expect(throws: WatchPreferences.Failure.invalid) { try WatchPreferences.decode(Data(bad.utf8)) }
        }
        try Data(count: WatchPreferences.maximumBytes + 1).write(to: url)
        await #expect(throws: WatchPreferences.Failure.invalid) { try await WatchPreferences.read(from: url) }
    }

    @Test(arguments: [WatchRequestQueue.Priority.opening, .playback])
    func firstShelfCanPrepareTwoDifferentClipsTogether(firstPriority: WatchRequestQueue.Priority) async throws {
        let queue = WatchRequestQueue()
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let first = Task {
            try await queue.perform(firstPriority, video: "shortClip01", work: .stream) {
                started.continuation.finish()
                for await _ in release.stream { break }
            }
        }
        for await _ in started.stream { break }
        let limit = Task {
            try await Task.sleep(for: .seconds(2))
            release.continuation.finish()
        }
        defer { limit.cancel(); release.continuation.finish() }
        let began = ContinuousClock.now
        let result = try await queue.perform(.opening, video: "shortClip02", work: .stream) { 42 }
        #expect(result == 42 && began.duration(to: .now) < .seconds(1))
        release.continuation.finish()
        try await first.value
    }

    @Test(arguments: [false, true])
    func firstScreenHasRoomForATapAndDoesNotOverlapSameVideoOrExclusiveWork(draining: Bool) async throws {
        let queue = WatchRequestQueue()
        let ids = (0..<WatchRequestQueue.homeLimit).map { "opening\($0)" }
        let readers = AsyncStream<String>.makeStream()
        let gates = ids.map { _ in AsyncStream<Void>.makeStream() }
        let deadline = Task {
            try await Task.sleep(for: .seconds(3))
            readers.continuation.finish()
            for gate in gates { gate.continuation.finish() }
        }
        defer {
            deadline.cancel()
            for gate in gates { gate.continuation.finish() }
            readers.continuation.finish()
        }
        var jobs = [Task<Void, Error>]()
        var running = Set<String>()
        for (id, gate) in zip(ids, gates) {
            let old = draining && id == ids.first
            jobs.append(Task {
                try await queue.perform(old ? .distant : .firstScreen, video: id, work: .stream) {
                    readers.continuation.yield(id)
                    for await _ in gate.stream { break }
                }
            })
            if old {
                for await first in readers.stream { running.insert(first); break }
            }
        }
        for await id in readers.stream {
            running.insert(id)
            if running.count == ids.count { break }
        }
        try #require(ids.count == 6 && running == Set(ids))
        let last = try #require(ids.last)
        let comments = Task { try await queue.perform(.discussion, video: last, work: .comments) { 1 } }
        let normal = Task { try await queue.perform(.browse) { 2 } }
        let waiting = ContinuousClock.now
        while await queue.waitingCount != 2, waiting.duration(to: .now) < .seconds(1) { await Task.yield() }
        #expect(await queue.waitingCount == 2)
        let tapped = try await queue.perform(.playback, video: "newVideo", work: .stream) { 3 }
        #expect(tapped == 3 && waiting.duration(to: .now) < .seconds(2))
        let expanded = try await queue.perform(.playback, video: "newVideo", work: .expandedStream) { 4 }
        #expect(expanded == 4 && waiting.duration(to: .now) < .seconds(2))
        for gate in gates.dropLast() { gate.continuation.finish() }
        for job in jobs.dropLast() { try await job.value }
        #expect(await queue.waitingCount == 2)
        gates.last?.continuation.finish()
        for job in jobs { try await job.value }
        #expect(try await normal.value == 2)
        #expect(try await comments.value == 1)
        #expect(await queue.waitingCount == 0)
    }

    @Test func savingOfflineCommentsCannotDelayTheTappedVideoOrConsumeItsPromotion() async throws {
        let queue = WatchRequestQueue()
        let started = AsyncStream<Void>.makeStream(), release = AsyncStream<Void>.makeStream()
        let timeout = Task {
            try await Task.sleep(for: .seconds(4))
            release.continuation.finish()
        }
        defer { timeout.cancel(); release.continuation.finish() }
        let saving = Task {
            try await queue.perform(.browse, video: "saved", work: .offlineComments) {
                started.continuation.finish()
                for await _ in release.stream { break }
            }
        }
        for await _ in started.stream { break }
        let next = Task { try await queue.perform(.browse, video: "next", work: .offlineComments) { 1 } }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await queue.waitingCount == 0, ContinuousClock.now < deadline { await Task.yield() }
        try #require(await queue.waitingCount == 1)
        await queue.promote("next", to: .playback)
        #expect(try await queue.perform(.playback, video: "saved", work: .stream) { 2 } == 2)
        #expect(try await queue.perform(.playback, video: "next", work: .expandedStream) { 3 } == 3)
        #expect(try await queue.perform(.discussion, video: "saved", work: .comments) { 4 } == 4)
        #expect(ContinuousClock.now < deadline)
        #expect(await queue.waitingCount == 1)
        let exclusive = Task { try await queue.perform(.browse) { 5 } }
        while await queue.waitingCount < 2, ContinuousClock.now < deadline { await Task.yield() }
        #expect(await queue.waitingCount == 2)
        release.continuation.finish()
        try await saving.value
        #expect(try await next.value == 1)
        #expect(try await exclusive.value == 5)
    }

    @Test func coldOpeningsAndThreadsGoBeforeCaptionsAndATapCanPassACaptionRead() async throws {
        let queue = WatchRequestQueue()
        let started = AsyncStream<Void>.makeStream(), release = AsyncStream<Void>.makeStream()
        let captionStarted = AsyncStream<Void>.makeStream(), captionDone = AsyncStream<Void>.makeStream()
        let timeout = Task {
            try await Task.sleep(for: .seconds(4))
            release.continuation.finish()
            captionDone.continuation.finish()
            captionStarted.continuation.finish()
        }
        defer {
            timeout.cancel()
            release.continuation.finish()
            captionDone.continuation.finish()
        }
        let initial = Task {
            try await queue.perform(.firstScreen, video: "shelf", work: .stream) {
                started.continuation.finish()
                for await _ in release.stream { break }
            }
        }
        for await _ in started.stream { break }
        let cc = Task {
            try await queue.perform(.captions, video: "playing", work: .captions) {
                captionStarted.continuation.finish()
                for await _ in captionDone.stream { break }
            }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await queue.waitingCount == 0, ContinuousClock.now < deadline { await Task.yield() }
        try #require(await queue.waitingCount == 1)
        // Promoting the selected media cannot promote subtitle work with it.
        await queue.promote("playing", to: .playback)
        #expect(await queue.waitingCount == 1)
        #expect(try await queue.perform(.firstScreen, video: "lastShort", work: .stream) { 1 } == 1)
        #expect(try await queue.perform(.homeDiscussion, video: "firstMovie", work: .comments) { 2 } == 2)
        #expect(await queue.waitingCount == 1)
        release.continuation.finish()
        try await initial.value
        for await _ in captionStarted.stream { break }
        #expect(try await queue.perform(.discussion, video: "playing", work: .comments) { 4 } == 4)
        #expect(try await queue.perform(.playback, video: "playing", work: .expandedStream) { 3 } == 3)
        #expect(ContinuousClock.now < deadline)
        captionDone.continuation.finish()
        try await cc.value
        #expect(await queue.waitingCount == 0)
    }

    @Test(arguments: [WatchRequestQueue.Priority.opening, .ahead, .aggressiveOpening, .aggressiveAhead, .firstScreen],
          [WatchRequestQueue.Work.stream, .expandedStream])
    func tapHasAReservedSlotDuringOrdinaryBrowsing(priority: WatchRequestQueue.Priority, kind: WatchRequestQueue.Work) async throws {
        let queue = WatchRequestQueue()
        let promoted = kind == .expandedStream
        let started = AsyncStream<String>.makeStream()
        let gates = (0..<priority.limit).map { _ in AsyncStream<Void>.makeStream() }
        let timeout = Task {
            try await Task.sleep(for: .seconds(3))
            started.continuation.finish()
            for gate in gates { gate.continuation.finish() }
        }
        defer {
            timeout.cancel()
            started.continuation.finish()
            for gate in gates { gate.continuation.finish() }
        }
        let background = gates.enumerated().map { index, gate in
            Task {
                let id = "warm\(index)"
                try await queue.perform(priority, video: id, work: .stream) {
                    started.continuation.yield(id)
                    for await _ in gate.stream { break }
                }
            }
        }
        var active = Set<String>()
        for await id in started.stream {
            active.insert(id)
            if active.count == gates.count { break }
        }
        try #require(active == Set(gates.indices.map { "warm\($0)" }))
        let tap = Task {
            try await queue.perform(promoted ? .opening : .playback, video: "selected", work: kind) { 42 }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        if promoted {
            while await queue.waitingCount == 0, ContinuousClock.now < deadline { await Task.yield() }
            try #require(await queue.waitingCount == 1)
            await queue.promote("selected", to: .playback)
        }
        #expect(try await tap.value == 42)
        #expect(ContinuousClock.now < deadline)
        for gate in gates { gate.continuation.finish() }
        for job in background { try await job.value }
    }

    @Test func widerCatalogIsSerialButAllowsADifferentVideoToStart() async throws {
        let queue = WatchRequestQueue()
        let ready = AsyncStream<Void>.makeStream(), hold = AsyncStream<Void>.makeStream()
        let timeout = Task {
            try await Task.sleep(for: .seconds(3))
            hold.continuation.finish()
        }
        defer { timeout.cancel(); hold.continuation.finish() }
        let first = Task {
            try await queue.perform(.opening, video: "waiting", work: .expandedStream) {
                ready.continuation.finish()
                for await _ in hold.stream { break }
            }
        }
        for await _ in ready.stream { break }
        let second = Task { try await queue.perform(.playback, video: "selected", work: .expandedStream) { 7 } }
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while await queue.waitingCount == 0, ContinuousClock.now < deadline { await Task.yield() }
        try #require(await queue.waitingCount == 1)
        #expect(try await queue.perform(.playback, video: "other", work: .stream) { 5 } == 5)
        #expect(await queue.waitingCount == 1)
        #expect(ContinuousClock.now < deadline)
        hold.continuation.finish()
        try await first.value
        #expect(try await second.value == 7)
    }

    @Test func cancellingASlowReadGivesTheNextTapPriorityBeforeTheSocketReturns() async throws {
        let queue = WatchRequestQueue()
        let started = AsyncStream<Int>.makeStream()
        let hold = AsyncStream<Void>.makeStream()
        // Model a noncooperative wait without blocking the test executor.
        let socket = Task { for await _ in hold.stream { break } }
        let timeout = Task {
            try await Task.sleep(for: .seconds(3))
            hold.continuation.finish()
            started.continuation.finish()
        }
        defer { timeout.cancel(); hold.continuation.finish(); started.continuation.finish() }
        let readers = [0, 1].map { index in
            Task {
                try await queue.perform(index == 0 ? .playback : .opening, video: "job\(index)", work: .stream) {
                    started.continuation.yield(index)
                    await socket.value
                }
            }
        }
        var count = 0
        for await _ in started.stream {
            count += 1
            if count == 2 { break }
        }
        try #require(count == 2)
        readers[0].cancel()
        let match = Task { try await queue.perform(.playback, video: "job0", work: .stream) { 1 } }
        let began = ContinuousClock.now
        while await queue.waitingCount != 1, began.duration(to: .now) < .seconds(1) { await Task.yield() }
        try #require(await queue.waitingCount == 1)
        #expect(try await queue.perform(.playback, video: "new", work: .stream) { 2 } == 2)
        #expect(began.duration(to: .now) < .seconds(1))
        #expect(await queue.waitingCount == 1)
        hold.continuation.finish()
        for reader in readers { try await reader.value }
        #expect(try await match.value == 1)
    }

    @Test func twoHomeListingsCanOverlapWithoutBlockingATapOrAdmittingAThirdListing() async throws {
        let queue = WatchRequestQueue()
        let started = AsyncStream<Int>.makeStream()
        let gates = [AsyncStream<Void>.makeStream(), AsyncStream<Void>.makeStream()]
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        let timeout = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            started.continuation.finish()
            for gate in gates { gate.continuation.finish() }
        }
        defer {
            timeout.cancel()
            for gate in gates { gate.continuation.finish() }
            started.continuation.finish()
        }
        let listings = gates.enumerated().map { index, gate in
            Task {
                try await queue.perform(.browse, work: .topic) {
                    started.continuation.yield(index)
                    for await _ in gate.stream { break }
                }
            }
        }
        var running = Set<Int>()
        for await id in started.stream {
            running.insert(id)
            if running.count == 2 { break }
        }
        try #require(running == [0, 1])
        let newListing = Task { try await queue.perform(.browse, work: .topic) { 3 } }
        while await queue.waitingCount == 0 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        try #require(await queue.waitingCount == 1)
        let tapped = try await queue.perform(.playback, video: "selected001", work: .stream) { 42 }
        #expect(tapped == 42)
        #expect(ContinuousClock.now < deadline)
        #expect(await queue.waitingCount == 1)
        gates[0].continuation.finish()
        #expect(try await newListing.value == 3)
        gates[1].continuation.finish()
        for listing in listings { try await listing.value }
        #expect(await queue.waitingCount == 0)
    }

    @Test func watchQueueOverlapsOnlyIndependentNearbyGuestReads() async throws {
        let queue = WatchRequestQueue()
        let began = AsyncStream<Void>.makeStream(), gates = AsyncStream<Void>.makeStream()
        let second = AsyncStream<Void>.makeStream(), release = AsyncStream<Void>.makeStream()
        defer { gates.continuation.finish(); release.continuation.finish() }
        let first = Task {
            try await queue.perform(.distant, video: "shortClip01", work: .stream) {
                began.continuation.finish()
                for await _ in gates.stream { break }
            }
        }
        for await _ in began.stream { break }
        let next = Task {
            try await queue.perform(.distant, video: "shortClip02", work: .stream) {
                second.continuation.finish()
                for await _ in release.stream { break }
            }
        }
        func queued(_ count: Int) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while await queue.waitingCount != count && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(2))
            }
            try #require(await queue.waitingCount == count)
        }
        try await queued(1)
        await queue.promote("shortClip02", to: .opening)
        #expect(await queue.waitingCount == 1)
        #expect(try await queue.perform(.distant, video: "shortClip03", work: .comments) { 11 } == 11)
        await queue.promote("shortClip02", to: .playback)
        try await queued(0)
        for await _ in second.stream { break }
        // Another tap cannot stack a second override on an active foreground read.
        let third = Task { try await queue.perform(.playback, video: "shortClip03", work: .stream) { 3 } }
        try await queued(1)
        gates.continuation.finish()
        try await first.value
        #expect(try await third.value == 3)
        let same = Task { try await queue.perform(.discussion, video: "shortClip02", work: .comments) { 4 } }
        try await queued(1)
        same.cancel()
        await #expect(throws: CancellationError.self) { try await same.value }
        let other = Task { try await queue.perform(.browse, video: "shortClip04") { 5 } }
        try await queued(1)
        // Browse is due but exclusive. While it waits for the current
        // network read, a tap must be able to use the free worker.
        let tapped = AsyncStream<Int>.makeStream()
        let passing = Task {
            try await queue.perform(.playback, video: "shortClip05", work: .stream) {
                tapped.continuation.yield(6)
                tapped.continuation.finish()
            }
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(2))
            tapped.continuation.finish()
        }
        var values = [Int]()
        for await value in tapped.stream { values.append(value) }
        timeout.cancel()
        #expect(values == [6])
        release.continuation.finish()
        try await passing.value
        try await next.value
        #expect(try await other.value == 5)
    }

    @Test func streamLookupsPassWaitingBrowseWorkWithoutStarvingIt() async throws {
        let queue = WatchRequestQueue()
        let started = AsyncStream<Void>.makeStream()
        let hold = AsyncStream<Void>.makeStream()
        defer { hold.continuation.finish() }
        let first = Task {
            try await queue.perform(.browse) {
                started.continuation.finish()
                for await _ in hold.stream { break }
            }
        }
        for await _ in started.stream { break }
        await #expect(throws: CancellationError.self) {
            try await queue.perform(.browse, onlyIfIdle: true) { 1 }
        }
        #expect(await queue.waitingCount == 0)
        actor Recorder {
            var order = [String]()
            func mark(_ item: String) { order.append(item) }
        }
        let recorder = Recorder()
        var jobs = [Task<Void, Error>]()
        func wait(for count: Int) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while await queue.waitingCount != count, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(1))
            }
            try #require(await queue.waitingCount == count)
        }
        for name in ["cancelled", "preload", "search", "opening", "play1", "play2", "play3", "related", "tapped"] {
            jobs.append(Task {
                let priority: WatchRequestQueue.Priority = switch name {
                case "preload", "tapped": .distant
                case "opening": .opening
                case "search", "related": .browse
                default: .playback
                }
                try await queue.perform(priority, video: name) { await recorder.mark(name) }
            })
            try await wait(for: jobs.count)
        }
        await queue.promote("tapped", to: .playback)
        let cancelled = jobs.removeFirst()
        cancelled.cancel()
        try await wait(for: jobs.count)
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        hold.continuation.finish()
        try await first.value
        for task in jobs { try await task.value }
        #expect(await recorder.order == ["play1", "play2", "search", "play3", "tapped", "related", "opening", "preload"])
        #expect(try await queue.perform(.playback) { 7 } == 7)
    }

    @Test func firstShelfSelectsUniqueFollowedAndRelatedCreatorsFromTheAvailableGroups() {
        func item(_ index: Int) -> WatchVideo {
            .init(id: String(format: "sample%05d", index), title: "Test", channelID: "UC" + String(format: "%022d", index))
        }
        let channels = [item(1), item(1), item(2), item(3)]
        let groups = [[item(1), item(4), item(5)], [item(6), item(7)]]
        let seeds = WatchFeed.openingCreators(topics: groups, following: channels, turn: 0)
        #expect(seeds.prefix(4).map(\.id) == [1, 2, 4, 6].map { item($0).id })
        #expect(Set(seeds.compactMap(\.channelID)).count == seeds.count)
        let guest = WatchFeed.openingCreators(topics: groups, following: [], turn: 1)
        #expect(guest.prefix(4).map(\.id) == [4, 7, 5, 6].map { item($0).id })
        let sparse = WatchFeed.openingCreators(topics: [[], [item(1)]], following: [item(1)], turn: 123_456)
        #expect(sparse == [item(1)])
        #expect(WatchFeed.openingCreators(topics: [], following: [], turn: 0).isEmpty)
    }

    @MainActor @Test func openingShelfStartsBeforeBothTopicsFinishAndReusesEachRequest() async throws {
        actor Recorder {
            var ids = [String]()
            func add(_ id: String) { ids.append(id) }
        }
        let recorder = Recorder()
        let api = YouTubeAPI { request in
            let url = try #require(request.url)
            let channel = try #require(url.query?.split(separator: "=").last.map(String.init))
            await recorder.add(channel)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return .init(response: response, data: Data("<feed/>".utf8))
        }
        let groups = [[1, 2], [3, 4]].map { group in
            group.map { WatchVideo(id: String(format: "sample%05d", $0), title: "Test", channelID: "UC" + String(format: "%022d", $0)) }
        }
        let cache = WatchHomeTopics()
        var reads = YouTubeAPI.OpeningShorts()
        defer { reads.cancel() }
        var received = [Int]()
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        try await cache.listings(["first", "second"], page: 0, shorts: false, onArrival: { items in
            reads.start(api: api, topic: items, following: [], turn: 0)
        }) { query in
            if query == "second" { return groups[1] }
            // Hold the primary listing until the secondary creator feeds start.
            while await recorder.ids.count < 2, .now < deadline { try await Task.sleep(for: .milliseconds(2)) }
            let started = await recorder.ids
            #expect(Set(started) == Set(groups[1].compactMap(\.channelID)))
            return groups[0]
        } receive: { index, _ in received.append(index) }
        #expect(received == [0, 1])
        _ = await api.recentPublicShorts(from: groups, turn: 0, opening: reads)
        let requests = await recorder.ids
        #expect(requests.count == 4)
        #expect(Set(requests) == Set(groups.joined().compactMap(\.channelID)))
    }

    @Test func overlapNeverRequestsAnExtraChannelEvenWithDuplicatesOrSubscriptions() {
        func item(_ n: Int) -> WatchVideo {
            WatchVideo(id: String(format: "sample%05d", n), title: "Test", channelID: "UC" + String(format: "%022d", n))
        }
        for turn in 0..<5 {
            for following in [[], [1], [2, 2], [1, 2, 3, 5, 7]].map({ $0.map(item) }) {
                let groups = [[1, 2, 2, 4, 5, 6], [6, 2, 4, 7, 8, 9]].map { $0.map(item) }
                let final = WatchFeed.openingCreators(topics: groups, following: following, turn: turn).prefix(4)
                for partial in [[]] + groups {
                    let early = WatchFeed.openingCreators(topics: [partial], following: following, turn: turn).prefix(2)
                    #expect(Set(early.compactMap(\.channelID)).isSubset(of: Set(final.compactMap(\.channelID))))
                }
            }
        }
    }

    @Test func guestShortsRequireMatchingLinksAndNeverSendPrivateState() async throws {
        let channel = self.channel
        let xml = """
        <feed xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns:media="http://search.yahoo.com/mrss/">
          <entry>
            <yt:videoId>sampleShort</yt:videoId><yt:channelId>\(channel)</yt:channelId>
            <title>Films &amp; light</title>
            <link rel="alternate" href="https://www.youtube.com/shorts/sampleShort"/>
            <published>2026-12-20T19:40:00+00:00</published>
            <media:group><media:community><media:statistics views="1200"/></media:community></media:group>
          </entry>
        </feed>
        """
        let seed = WatchVideo(id: "sampleFilm1", title: "A film", creator: "Studio", channelID: channel, topic: "Film")
        func fetch(_ text: String) async -> [WatchVideo] {
            let api = YouTubeAPI { request in
                let url = try #require(request.url)
                #expect(url.absoluteString == "https://www.youtube.com/feeds/videos.xml?channel_id=" + channel)
                #expect(request.allHTTPHeaderFields?.isEmpty != false && request.httpBody == nil)
                let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                return .init(response: response, data: Data(text.utf8))
            }
            return await api.recentPublicShorts(from: [[seed, seed]], turn: 0)
        }
        let rows = await fetch(xml)
        let first = try #require(rows.first)
        #expect(rows.count == 1 && first.id == "sampleShort" && first.identifiedShort)
        #expect(first.creator == "Studio" && first.channelID == channel && first.title == "Films & light")
        #expect(first.views == 1200 && first.publishedAt == "2026-12-20T19:40:00+00:00")
        for bad in [xml.replacingOccurrences(of: channel, with: "UC0123456789012345678900"),
                    xml.replacingOccurrences(of: "/shorts/", with: "/watch?v="),
                    xml.replacingOccurrences(of: "shorts/sampleShort", with: "shorts/shortClip03"),
                    xml.replacingOccurrences(of: "www.youtube.com", with: "other.invalid"),
                    xml.replacingOccurrences(of: "2026-12-20", with: "2999-12-20"),
                    "<!DOCTYPE feed>" + xml, String(xml.dropLast(3))] {
            #expect(await fetch(bad).isEmpty)
        }
    }

    @Test func subscriptionsRotateWithoutShowingUnfollowedCreatorsForever() {
        var window = WatchSubscriptionWindow()
        let older = WatchVideo(id: "sampleFilm1", title: "Earlier video", channelID: channel)
        let next = WatchVideo(id: "sampleFilm2", title: "Second creator", channelID: other)
        let fresh = WatchVideo(id: "sampleFilm3", title: "New upload", channelID: channel)
        window.accept(.init(videos: [older, next], next: nil), for: nil)
        window.accept(.init(videos: [fresh], next: "page2"), for: nil)
        #expect(window.videos == [fresh, next])
        window.accept(.init(videos: [older], next: nil), for: nil)
        #expect(window.cursor == "page2" && window.videos == [fresh, next])
        window.accept(.init(videos: [], next: nil), for: "page2")
        #expect(window.cursor == nil && window.videos == [fresh])
        window.accept(.init(videos: [], next: nil), for: nil)
        #expect(window.videos.isEmpty)
    }

    @MainActor @Test func shortCountersSurvivePartialResponsesButNeverCrossVideos() {
        let video = WatchVideo(id: "sampleFilm1", title: "First", isShort: true, rankingLikes: 84, listingComments: 11)
        let second = WatchVideo(id: "sampleFilm2", title: "Second", isShort: true)
        let page = WatchVideoPage()
        page.begin(video)
        #expect(page.value?.likes == 84 && page.value?.commentCount == 11 && page.waitingForInitialDiscussion)
        page.received(WatchDetails(video: video, likes: 92, commentsAvailable: false), for: video.id)
        #expect(page.value?.likes == 92 && page.value?.commentCount == 11)
        page.received(WatchDetails(video: video, commentCount: 0), for: video.id)
        #expect(page.value?.likes == 92 && page.value?.commentCount == 0)
        page.begin(second)
        page.received(WatchDetails(video: video, likes: 12, commentCount: 5), for: video.id)
        #expect(page.value == nil)
    }

    @Test func chartAndClipPicturesUseOnePublicBatchAndExactOwners() async throws {
        let a = "UC" + String(repeating: "a", count: 22)
        let b = "UC" + String(repeating: "b", count: 22)
        let image = "https://yt3.googleusercontent.com/ytc/ChannelIcon=s88-c-k-c0x00ffffff-no-rj-mo,br=1"
        let api = YouTubeAPI { request in
            let url = try #require(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(url.lastPathComponent == "channels" && request.timeoutInterval == 2)
            #expect(query.contains(.init(name: "id", value: a + "," + b)))
            #expect(!url.absoluteString.contains("sampleFilm"))
            let data = """
            {"items":[
            {"id":"\(b)","snippet":{"title":"Other","thumbnails":{"default":{"url":"\(image)?bad=1"}}}},
            {"id":"\(a)","snippet":{"title":"Creator","thumbnails":{"default":{"url":"\(image)"}}}}]}
            """
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return .init(response: response, data: Data(data.utf8))
        }
        let rows = [WatchVideo(id: "sampleFilm1", title: "One", channelID: a),
                    WatchVideo(id: "sampleFilm2", title: "Two", creator: "Known", isShort: true, channelID: a),
                    WatchVideo(id: "sampleFilm3", title: "Three", channelID: b),
                    WatchVideo(id: "sampleFilm4", title: "Four")]
        let updated = await api.withChannelPictures(rows, token: "fixture")
        #expect(updated.map(\.id) == rows.map(\.id))
        #expect(updated.map(\.creator) == ["Creator", "Known", "Other", nil])
        #expect(updated.map(\.avatarID) == ["ytc/ChannelIcon", "ytc/ChannelIcon", nil, nil])
        #expect(!String(decoding: try JSONEncoder().encode(updated), as: UTF8.self).contains("googleusercontent"))
        let offline = YouTubeAPI { _ in throw URLError(.notConnectedToInternet) }
        #expect(await offline.withChannelPictures(rows, token: "fixture") == rows)
    }

    @Test func popularityRequestsDoNotMixUpChannelsOrSendWatchHistory() async throws {
        let owner = channel
        let published = Date.now.addingTimeInterval(-3_600).ISO8601Format()
        let api = YouTubeAPI { request in
            let url = try #require(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(url.lastPathComponent == "videos" && request.timeoutInterval == 4)
            #expect(query.contains { $0.name == "part" && $0.value?.contains("contentDetails") == true })
            #expect(query.contains { $0.name == "fields" && $0.value?.contains("contentDetails/duration") == true })
            if query.contains(.init(name: "chart", value: "mostPopular")) {
                #expect(!query.contains { $0.name == "id" })
            } else {
                #expect(query.contains(.init(name: "id", value: "sampleFilm1,sampleFilm2")))
            }
            let payload = """
            {"items":[
              {"id":"sampleFilm1","snippet":{"channelId":"\(owner)","title":"A game","channelTitle":"Games","publishedAt":"\(published)","categoryId":"20"},"contentDetails":{"duration":"PT1H2M3S"},"statistics":{"viewCount":"12500","likeCount":"30","commentCount":"14"}},
              {"id":"sampleFilm2","snippet":{"channelId":"unknown","title":"Other","publishedAt":"\(published)"},"statistics":{"viewCount":"10000","likeCount":"22"}}]}
            """
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return .init(response: response, data: Data(payload.utf8))
        }
        let items = ["sampleFilm1", "sampleFilm2"].map { WatchVideo(id: $0, title: "Clip", channelID: owner) }
        let counts = try await api.uploadStats(token: "fixture", videos: items)
        #expect(counts[0].duration == 3723 && counts[1].duration == nil)
        #expect(counts[0].views == 12_500 && counts[0].rankingLikes == 30 && counts[0].topic == "Gaming")
        #expect(counts[1].views == nil && counts[1].rankingLikes == nil)
        let clips = items.map { WatchVideo(id: $0.id, title: $0.title, isShort: true) }
        let shelf = try await api.uploadStats(token: "fixture", videos: clips)
        #expect(shelf[0].channelID == owner && shelf[0].creator == "Games")
        #expect(shelf[0].listingComments == 14 && shelf[0].rankingLikes == 30)
        let serialized = try JSONEncoder().encode(shelf[0])
        let restored = try JSONDecoder().decode(WatchVideo.self, from: serialized)
        #expect(restored.listingComments == nil && restored.rankingLikes == nil)
        #expect(shelf[0].publishedAt == published && WatchFormat.isNewShort(shelf[0], watched: false))
        #expect(shelf[1] == clips[1])
        #expect(!String(decoding: try JSONEncoder().encode(counts[0]), as: UTF8.self).contains("rankingLikes"))
        let top = try await api.popularUploads(token: "fixture")
        #expect(top.count == 1 && top.first?.id == "sampleFilm1")
    }

    @MainActor @Test func streamLimitsStopAutomaticRetriesWithoutBlockingOtherTaps() async throws {
        func refusal(_ code: String, action: String = "watch_stream", retry: Bool = false) -> WatchStreamRefusal? {
            let payload = #"{"ok":false,"action":"\#(action)","error":{"code":"\#(code)","retryable":\#(retry)}}"#
            if case .refused(let reason) = WatchStreamFailure.read(Data(payload.utf8)) { return reason }
            return nil
        }
        #expect(refusal("service_challenge") == .limited)
        #expect(refusal("verification_required") == .verification)
        #expect(refusal("stream_refused") == .restricted)
        #expect(refusal("embedding_disabled") == .externalOnly)
        #expect(refusal("embedding_disabled", action: "watch_search") == nil)
        #expect(refusal("membership_required") == .restricted)
        #expect(refusal("regional_restriction") == .restricted)
        #expect(refusal("removed_media") == .restricted)
        #expect(refusal("service_challenge", action: "watch_search") == nil)
        #expect(refusal("network_failure", retry: true) == nil)
        let incomplete = #"{"ok":false,"action":"watch_stream","error":{"code":"incomplete_availability","retryable":true}}"#
        #expect(WatchStreamFailure.read(Data(incomplete.utf8)) == .incompleteAvailability)
        let buffer = WatchPlaybackBuffer()
        let id = "sampleFilm1"
        var count = 0
        _ = await buffer.resolve(id) { _ in count += 1; throw WatchStreamRefusal.limited }
        let limit = try #require(buffer.refusal(for: id))
        #expect(limit.reason == .limited && !buffer.canSpeculate())
        buffer.clear(keepingPlayback: true)
        _ = await buffer.resolve(id, playback: true) { _ in count += 1; throw YouTubeError.unavailable }
        _ = await buffer.resolve("sampleFilm2", preparing: true) { _ in count += 1; throw YouTubeError.unavailable }
        #expect(count == 1)
        _ = await buffer.resolve("sampleFilm2", playback: true) { _ in count += 1; throw WatchStreamRefusal.restricted }
        #expect(count == 2 && buffer.refusal(for: "sampleFilm2")?.reason == .restricted)
        #expect(buffer.canSpeculate(now: limit.until) && buffer.refusal(for: id, now: limit.until) == nil)
        let page = WatchVideoPage()
        let sample = WatchVideo(id: id, title: "Sample")
        page.begin(sample)
        page.stopInitialRequest(for: "sampleFilm2")
        #expect(page.waitingForInitialDiscussion)
        page.stopInitialRequest(for: id, refusal: limit)
        #expect(page.failed && !page.waitingForInitialDiscussion && page.blocked == limit)
        page.endedPause(limit)
        #expect(page.blocked == nil && page.failed)
    }

    @MainActor @Test func onlyAnEligibleEmptyPlaybackOrBufferLookupGetsOneRetry() async throws {
        let id = "sampleFilm1"
        let source = WatchStream(url: try #require(URL(string: "https://test.googlevideo.com/video")),
                                 height: 720, hls: true, availableAt: nil)
        let buffer = WatchPlaybackBuffer()
        var count = 0
        let empty = WatchPlaybackStart(id: id, sources: [], retryable: true)
        let prepared = await buffer.resolve(id) { _ in count += 1; return empty }
        #expect(prepared == nil && count == 1)
        count = 0
        let speculative = await buffer.resolve(id, preparing: true) { _ in count += 1; return empty }
        #expect(speculative == nil && count == 2)
        count = 0
        let unavailable = await buffer.resolve(id, playback: true) { _ in count += 1; return .init(id: id, sources: []) }
        #expect(unavailable == nil && count == 1)
        count = 0
        let missing = await buffer.resolve(id, playback: true) { _ in count += 1; return empty }
        #expect(missing == nil && count == 2)
        count = 0
        var lookups = [WatchStreamCatalog]()
        let result = await buffer.resolve(id, playback: true) { catalog in
            count += 1
            lookups.append(catalog)
            return count == 1 ? empty : .init(id: id, sources: [source])
        }
        #expect(result?.id == id && count == 2)
        #expect(lookups == [.quick, .full])
        #expect(buffer.recent(id)?.sources.first?.height == 720)
    }

    @MainActor @Test func failedPublicCandidateCanUseOneDifferentNativeRoute() async throws {
        let id = "sampleFilm1"
        let buffer = WatchPlaybackBuffer()
        let hls = WatchStream(url: try #require(URL(string: "https://test.googlevideo.com/master")),
                              height: 720, hls: true, availableAt: nil)
        let audio = try #require(URL(string: "https://test.googlevideo.com/sound"))
        let pair = WatchStream(url: try #require(URL(string: "https://test.googlevideo.com/picture")),
                               height: 1080, hls: false, availableAt: nil,
                               audioURL: audio)
        var calls = [WatchStreamCatalog]()
        let quick = await buffer.resolve(id, playback: true) { catalog in
            calls.append(catalog)
            return .init(id: id, sources: [hls], canExpand: true)
        }
        let first = try #require(quick)
        let alternate = await buffer.resolve(id, playback: true, afterFailure: first) { catalog in
            calls.append(catalog)
            return .init(id: id, sources: [pair, hls], canExpand: true)
        }
        let recovered = try #require(alternate)
        #expect(recovered.sources.count == 1 && recovered.sources[0].sameMedia(as: pair))
        #expect(buffer.recent(id)?.sources.first?.audioURL == pair.audioURL)
        #expect(recovered.canExpand != true)
        for start in [recovered, .init(id: id, sources: [hls]),
                      .init(id: "sampleFilm2", sources: [hls], canExpand: true),
                      .init(id: id, sources: [], canExpand: true)] {
            let result = await buffer.resolve(id, playback: true, afterFailure: start) { catalog in
                calls.append(catalog)
                return first
            }
            #expect(result == nil)
        }
        let duplicate = await buffer.resolve(id, playback: true, afterFailure: first) { _ in first }
        #expect(duplicate == nil && buffer.recent(id) == nil)
        buffer.suspendLookup(id, .restricted)
        let refused = await buffer.resolve(id, playback: true, afterFailure: first) { catalog in
            calls.append(catalog)
            return first
        }
        #expect(refused == nil)
        #expect(calls == [.quick, .full])
    }

    @MainActor @Test func brokenQuickPreviewExpandsOnTapWithoutRepeatingThatStream() async throws {
        let buffer = WatchPlaybackBuffer()
        let id = "sampleFilm1"
        let bad = WatchStream(url: try #require(URL(string: "https://test.googlevideo.com/quick")),
                              height: 720, hls: true, availableAt: nil)
        let good = WatchStream(url: try #require(URL(string: "https://test.googlevideo.com/alternate")),
                               height: 480, hls: false, availableAt: nil)
        var calls = [WatchStreamCatalog]()
        _ = await buffer.resolve(id, preview: true) { catalog in
            calls.append(catalog)
            return .init(id: id, sources: [bad], canExpand: true)
        }
        buffer.rejectOpening(id, source: bad, issue: .interrupted)
        #expect(buffer.recent(id)?.sources.count == 1)
        buffer.rejectOpening(id, source: bad, issue: .unavailable)
        #expect(buffer.recent(id) == nil)
        let alternate = await buffer.resolve(id, playback: true) { catalog in
            calls.append(catalog)
            return .init(id: id, sources: [bad, good])
        }
        #expect(calls == [.quick, .full])
        #expect(alternate?.sources.count == 1 && alternate?.sources.first?.sameMedia(as: good) == true)
    }

    @MainActor @Test func expandedCatalogPrefersADifferentReadyDeliveryAfterFailure() async throws {
        let id = "sampleFilm1"
        let original = WatchStream(url: try #require(URL(string: "https://test.googlevideo.com/master")),
                                   height: 720, hls: true, availableAt: nil)
        let renewed = WatchStream(url: try #require(URL(string: "https://test.googlevideo.com/renewed")),
                                  height: 720, hls: true, availableAt: nil)
        let combined = WatchStream(url: try #require(URL(string: "https://test.googlevideo.com/file")),
                                   height: 360, hls: false, availableAt: nil)
        let later = WatchStream(url: combined.url, height: 360, hls: false, availableAt: Date.now.timeIntervalSince1970 + 30)
        let pair = WatchStream(url: combined.url, height: 720, hls: false, availableAt: nil,
                               audioURL: try #require(URL(string: "https://test.googlevideo.com/sound")))
        for (next, expected) in [(combined, combined), (later, renewed), (pair, renewed)] {
            let buffer = WatchPlaybackBuffer()
            let exhausted = WatchPlaybackStart(id: id, sources: [original], canExpand: true)
            let result = await buffer.resolve(id, playback: true, afterFailure: exhausted) { catalog in
                #expect(catalog == .full)
                return .init(id: id, sources: [renewed, next])
            }
            #expect(result?.sources.count == 2)
            #expect(result?.sources.first?.sameMedia(as: expected) == true)
            #expect(buffer.recent(id)?.sources.first?.sameMedia(as: expected) == true)
        }
    }

    @Test func onlyAnUntriedImmediatelyUsableSourceCanShortenTheStartOrRecoverInPlace() throws {
        let first = WatchStream(url: try #require(URL(string: "https://test.googlevideo.com/primary")),
                                height: 720, hls: true, availableAt: nil)
        let later = WatchStream(url: try #require(URL(string: "https://test.googlevideo.com/alternate")),
                                height: 480, hls: false, availableAt: 121)
        let routes = [first, first, later]
        #expect(!first.hasReadyBackup(in: routes.dropFirst(), now: 120))
        #expect(first.hasReadyBackup(in: routes.dropFirst(), now: 121))
        #expect(!later.hasReadyBackup(in: routes.dropFirst(3), now: 122))
        #expect(!first.hasReadyBackup(in: [first], now: 122))
    }

    @MainActor @Test func lateRefusalOutlivesAnEvictedCatalogButNotACancelledTask() async throws {
        let buffer = WatchPlaybackBuffer()
        let id = "sampleFilm1"
        let source = WatchStream(url: try #require(URL(string: "https://test.googlevideo.com/public")),
                                 height: 720, hls: true, availableAt: nil)
        _ = await buffer.resolve(id) { _ in .init(id: id, sources: [source]) }
        buffer.discard(id)
        let stale = Task { @MainActor in
            buffer.rejectOpening(id, source: source, issue: .refused(.limited))
        }
        stale.cancel()
        await stale.value
        #expect(buffer.refusal(for: id) == nil && buffer.canSpeculate())
        buffer.rejectOpening(id, source: source, issue: .refused(.restricted))
        #expect(buffer.refusal(for: id)?.reason == .restricted && buffer.canSpeculate())
        let denied = await buffer.resolve(id, playback: true) { _ in
            Issue.record("A refusal cannot turn into another stream request.")
            return .init(id: id, sources: [source])
        }
        #expect(denied == nil)
        buffer.rejectOpening("sampleFilm2", source: source, issue: .refused(.limited))
        #expect(!buffer.canSpeculate())
    }

    @MainActor @Test func manualPlayerReturnOnlyReusesTheCurrentWorkingMovieOnce() throws {
        let session = WatchMovieSession()
        let now = ContinuousClock.now
        let source = WatchStream(url: try #require(URL(string: "https://test.googlevideo.com/quick")),
                                 height: 720, hls: true, availableAt: nil)
        let alternate = WatchStream(url: try #require(URL(string: "https://test.googlevideo.com/movie")),
                                    height: 480, hls: false, availableAt: nil)
        let entry = WatchPlaybackStart(id: "sampleFilm1", sources: [source, alternate], canExpand: true)
        func stage(working: Bool = true) {
            session.usingNativeRoute(entry)
            session.switchToWeb(working: working, now: now)
        }
        stage()
        let restored = session.takeNativeReturn(for: entry.id, now: now.advanced(by: .seconds(119)))
        #expect(restored?.sources.first?.sameMedia(as: source) == true && restored?.canExpand == true)
        #expect(restored?.sources.last?.sameMedia(as: alternate) == true)
        #expect(session.takeNativeReturn(for: entry.id, now: now) == nil)
        stage()
        #expect(session.takeNativeReturn(for: "sampleFilm2", now: now) == nil)
        stage()
        #expect(session.takeNativeReturn(for: entry.id, now: now.advanced(by: .seconds(120))) == nil)
        stage(working: false)
        #expect(session.takeNativeReturn(for: entry.id, now: now) == nil)
    }

    @Test func embeddingPermissionDoesNotRemoveAnIndependentNativeSource() throws {
        let payload = #"{"id":"sampleFilm1","sources":[{"url":"https://test.googlevideo.com/playlist","height":720,"hls":true,"allowsEmbedding":false}]}"#
        let value = try JSONDecoder().decode(WatchPlaybackStart.self, from: Data(payload.utf8))
        #expect(value.valid(for: "sampleFilm1"))
        #expect(value.sources.first?.allowsEmbedding == false && value.canExpand != true)
    }

    @Test func nativePlayerIssuesClassifyDenialsBeforeTimeouts() {
        for code in [401, 403, 412, 451] {
            #expect(WatchStartIssue.failure(status: code, error: nil, timedOut: true).refusal == .restricted)
        }
        #expect(WatchStartIssue.failure(status: 429, error: nil, timedOut: true).refusal == .limited)
        #expect(WatchStartIssue.failure(status: nil, error: URLError(.timedOut), timedOut: false) == .timedOut)
        #expect(WatchStartIssue.failure(status: nil, error: nil, timedOut: false) == .unavailable)
        #expect(WatchStartIssue.failure(status: nil, error: URLError(.timedOut), timedOut: true, started: true) == .stopped)
        #expect(WatchStartIssue.failure(status: 429, error: nil, timedOut: false, started: true).refusal == .limited)
        let loss = URLError(.networkConnectionLost)
        #expect(WatchStartIssue.failure(status: nil, error: loss, timedOut: false, started: true) == .stopped)
        for code in [401, 403, 412, 429, 451] {
            let blocked = WatchStartIssue.failure(status: code, error: loss, timedOut: true, started: true, activeShort: true)
            #expect(blocked.refusal != nil && !blocked.isTransient(error: loss))
        }
        #expect(WatchStartIssue.failure(status: nil, error: loss, timedOut: false, started: true, activeShort: true) == .connectionLost)
        for code in [408, 500, 502, 503, 504] {
            #expect(WatchStartIssue.failure(status: code, error: nil, timedOut: false).isTransient(error: nil))
            let error = WatchStartIssue.failure(status: code, error: nil, timedOut: false, started: true, activeShort: true)
            #expect(error.isTransient(error: nil))
        }
    }

    @MainActor @Test func servicePauseKeepsTheInFlightReplyAndStopsUnsentPredictions() async throws {
        let buffer = WatchPlaybackBuffer()
        let queue = WatchRequestQueue()
        let first = "sampleFilm1", queued = "sampleFilm2"
        let source = WatchStream(url: try #require(URL(string: "https://test.googlevideo.com/public")),
                                 height: 720, hls: true, availableAt: nil)
        let hold = AsyncStream<Void>.makeStream()
        let dispatched = AsyncStream<Void>.makeStream()
        defer { hold.continuation.finish(); buffer.clear() }
        let loading = Task {
            await buffer.resolve(first, preparing: true) { _ in
                try await queue.perform(.opening, video: first, work: .stream,
                                        permitted: { buffer.permitsOpening(first) }) {
                    dispatched.continuation.finish()
                    for await _ in hold.stream { break }
                    try Task.checkCancellation()
                    return WatchPlaybackStart(id: first, sources: [source])
                }
            }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        let stop = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            dispatched.continuation.finish()
            hold.continuation.finish()
        }
        defer { stop.cancel() }
        for await _ in dispatched.stream { break }
        let waiting = Task {
            await buffer.resolve(queued, preparing: true) { _ in
                try await queue.perform(.distant, video: queued, work: .stream,
                                        permitted: { buffer.permitsOpening(queued) }) {
                    Issue.record("An unsent prediction started during the pause.")
                    return WatchPlaybackStart(id: queued, sources: [source])
                }
            }
        }
        while await queue.waitingCount == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        try #require(await queue.waitingCount == 1)
        let now = ContinuousClock.now
        buffer.suspendLookup("sampleFilm3", .verification, now: now)
        buffer.suspendLookup("sampleFilm4", .limited, now: now)
        #expect(!buffer.canSpeculate(now: now.advanced(by: .seconds(61))))
        #expect(buffer.canSpeculate(now: now.advanced(by: .seconds(300))))
        hold.continuation.finish()
        #expect(await loading.value?.id == first)
        #expect(await waiting.value == nil)
        let hit = await buffer.resolve(first, playback: true) { _ in
            Issue.record("A completed, usable lookup should be reused.")
            throw YouTubeError.unavailable
        }
        #expect(hit?.sources.first?.sameMedia(as: source) == true)
        #expect(!buffer.canSpeculate() && buffer.recent(queued) == nil)
    }

    @MainActor @Test func previewRefusalDiscardsCachedSourcesAndBlocksFurtherAutomaticLookups() async throws {
        let id = "sampleFilm1"
        let other = "sampleFilm2"
        let source = WatchStream(url: try #require(URL(string: "https://test.googlevideo.com/video")),
                                 height: 720, hls: true, availableAt: nil)
        let buffer = WatchPlaybackBuffer()
        _ = await buffer.resolve(id) { _ in .init(id: id, sources: [source], canExpand: true) }
        let denial = WatchStartIssue.failure(status: 429, error: nil, timedOut: false)
        #expect(buffer.recordNativeRefusal(for: id, issue: .unavailable) == nil)
        #expect(buffer.recent(id)?.canExpand == true)
        let cancelled = Task { buffer.recordNativeRefusal(for: other, issue: denial) }
        cancelled.cancel()
        #expect(await cancelled.value == nil)
        #expect(buffer.refusal(for: other) == nil)

        #expect(buffer.recordNativeRefusal(for: id, issue: denial)?.reason == .limited)
        #expect(buffer.recent(id) == nil)
        var calls = [String]()
        _ = await buffer.resolve(id, playback: true) { _ in
            calls.append(id)
            return .init(id: id, sources: [source])
        }
        _ = await buffer.resolve(other) { _ in
            calls.append(other)
            return .init(id: other, sources: [source])
        }
        #expect(calls.isEmpty)
        _ = await buffer.resolve(other, playback: true) { _ in
            calls.append(other)
            return .init(id: other, sources: [source])
        }
        #expect(calls == [other])
    }

    @Test func shortBadgeUsesLocalDaysAndNeverMarksAWatchedOrUndatedClip() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        // The clocks change this weekend. A 48-hour window gives the wrong answer.
        let now = try Date("2026-11-02T04:30:00Z", strategy: .iso8601)
        let id = "sampleShort"
        func badge(_ date: String?, watched: Bool = false, short: Bool = true) -> Bool {
            let video = WatchVideo(id: id, title: "Clip", isShort: short, publishedAt: date)
            return WatchFormat.isNewShort(video, watched: watched, now: now, calendar: calendar)
        }
        #expect(badge("2026-11-02T04:00:00Z"))
        #expect(badge("2026-10-31T04:00:00Z"))
        #expect(!badge("2026-10-31T03:59:59Z"))
        #expect(badge("2026-10-31T00:00:00Z"))
        #expect(!badge("2026-11-02T04:00:00Z", watched: true))
        #expect(!badge("2026-11-02T04:00:00Z", short: false))
        #expect(!badge("2026-11-02T05:01:00Z"))
        #expect(!badge(nil))
    }

    @Test func firstFiveSecondsOfAShortDoNotRewardItsChannelOrSubject() {
        let clip = WatchVideo(id: "sampleShort", title: "Guitar lessons", duration: 40, isShort: true, channelID: channel)
        let now = Date.now
        for time in [0.2, 4, 5] {
            let feed = WatchFeed(topic: nil, round: 0, history: [.init(video: clip, seconds: time, watchedAt: now)], now: now)
            #expect(feed.history.isEmpty)
            #expect(feed.interests.shorts.channels.isEmpty)
            #expect(!feed.watched.contains(clip.id))
            #expect(feed.interests.shorts.topics.isEmpty)
            #expect(feed.interests.movies.channels.isEmpty)
        }
        let viewing = WatchRecord(video: clip, seconds: 35, watchedAt: now)
        let active = WatchInterests().learning(from: [viewing], now: now)
        let inactive = WatchInterests().learning(from: [viewing], now: now.addingTimeInterval(60 * 86_400))
        #expect(active.shorts.channels[channel, default: 0] > inactive.shorts.channels[channel, default: 0])
        #expect(active.shorts.topics["Music", default: 0] > 0)
        #expect(active.valid)
    }

    @Test func onlyRepeatedForwardSwipesAffectTheCreatorAndTheSignalExpires() {
        let now = Date.now
        let rows = (1...2).map { n in
            WatchRecord(video: WatchVideo(id: "shortClip0\(n)", title: "Piano \(n)", duration: 30, isShort: true, channelID: channel),
                        seconds: 2, watchedAt: now)
        }
        var memory = WatchSuggestionMemory()
        memory.record(Set(rows.map(\.id)), now: now)
        func weights(at date: Date) -> WatchInterests.Weights {
            WatchInterests().learning(from: rows, suggestions: memory, now: date).shorts
        }
        #expect(weights(at: now).channels.isEmpty)
        memory.record([rows[0].id], swipe: true, now: now)
        #expect(weights(at: now).channels.isEmpty)
        memory.record([rows[1].id], swipe: true, now: now)
        #expect(weights(at: now).channels[channel] == -4)
        #expect(weights(at: now).topics.isEmpty)
        #expect(weights(at: now.addingTimeInterval(8 * 86_400)).channels.isEmpty)
        let positive = WatchRecord(video: rows[0].video, seconds: 19, watchedAt: now)
        #expect(!memory.skipped(positive, now: now))
        let seed = WatchInterests().learning(from: [positive], now: now)
        #expect(seed.learning(from: rows, now: now) == seed)
    }

    @Test func passedCardsReturnAtWiderIntervalsWithoutHurtingOtherVideos() throws {
        let now = Date.now
        let a = WatchVideo(id: "sampleFilm1", title: "One", channelID: channel)
        let b = WatchVideo(id: "sampleFilm2", title: "Two", channelID: channel)
        var memory = WatchSuggestionMemory()
        var date = now
        for gap: Double in [3_600, 86_400, 7 * 86_400, 21 * 86_400] {
            let added = memory.record([a.id], now: date)
            let tooSoon = memory.record([a.id], now: date.addingTimeInterval(1))
            #expect(added && !tooSoon)
            #expect(memory.cooling(a.id, now: date.addingTimeInterval(gap - 1)))
            let ready = WatchFeed(topic: nil, round: 0, history: [], suggestions: memory, now: date)
                .mix(groups: [[a, b]], subscriptions: [], shorts: [], excluding: [], hideFinished: false)
            #expect(ready == [b])
            date = date.addingTimeInterval(gap)
            #expect(!memory.cooling(a.id, now: date))
        }
        let many = Set((0..<400).map { String(format: "item%07d", $0) })
        memory.record(many, now: date)
        #expect(memory.valid && many.filter { memory.cooling($0, now: date) }.count == 256)
        #expect(try JSONEncoder().encode(memory).count <= 40 * 1024)
    }

    @MainActor @Test func movieMixKeepsCreatorGapsAfterQueueAndHistoryFiltering() throws {
        let suite = "MovieMix." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let library = WatchLibrary(preferences: prefs, fixture: true)
        let one = WatchVideo(id: "sampleFilm1", title: "One", channelID: channel)
        let two = WatchVideo(id: "sampleFilm2", title: "Two", creator: "Other")
        let three = WatchVideo(id: "sampleFilm3", title: "Three", creator: "Science")
        let four = WatchVideo(id: "sampleFilm4", title: "Four", channelID: channel)
        let five = WatchVideo(id: "sampleFilm5", title: "Five", creator: "News")
        let rows = [one, two, three, four, five]
        library.enqueue(two)
        for remember in [true, false] {
            prefs.set(remember, forKey: "watch.remember")
            #expect(library.recommendations(rows, excluding: "sampleFilm0", spaceCreators: true) == [one, three, five, four])
            #expect(library.recommendations([one, four], excluding: "sampleFilm0") == [one, four])
        }
        prefs.set(true, forKey: "watch.remember")
        library.sawSuggestions([three.id], profile: library.profile)
        #expect(library.recommendations(rows, excluding: "sampleFilm0", spaceCreators: true) == [one, five])
    }

    @MainActor @Test func rotationRespectsHistoryControlsProfileAndPrivacy() throws {
        let suite = "FlowRotation." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        let directory = URL.temporaryDirectory.appending(path: suite)
        defer {
            prefs.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let library = WatchLibrary(preferences: prefs, fixture: true, historyDirectory: directory)
        let guest = library.profile
        let a = WatchVideo(id: "sampleFilm1", title: "One", channelID: channel)
        let b = WatchVideo(id: "sampleFilm2", title: "Two")
        let clip = WatchVideo(id: "sampleShort", title: "Clip", duration: 30, isShort: true, channelID: channel)
        let before = library.suggestionMemory
        library.sawSuggestions([a.id], profile: guest)
        #expect(library.recommendations([a,b], excluding: clip.id, rotation: before) == [a,b])
        #expect(library.recommendations([a,b], excluding: clip.id) == [b])
        #expect(library.history.isEmpty)
        let data = try library.exportPreferences(breaks: WatchBreakSession(preferences: prefs), includeMemory: true)
        #expect(!String(decoding: data, as: UTF8.self).contains(a.id))
        library.selectProfile(channel: channel)
        library.sawSuggestions([b.id], profile: guest)
        #expect(library.suggestionMemory.isEmpty)
        library.selectProfile(channel: nil)
        #expect(library.suggestionMemory.cooling(a.id, now: .now))
        for key in ["watch.remember", "watch.personalized"] {
            prefs.set(false, forKey: key)
            #expect(library.suggestionMemory.isEmpty)
            library.sawSuggestions([b.id], profile: guest)
            prefs.set(true, forKey: key)
            #expect(!library.suggestionMemory.cooling(b.id, now: .now))
        }
        let row = WatchRecord(video: clip, seconds: 2, watchedAt: .now)
        library.remember(clip, seconds: 2)
        #expect(!library.suggestionMemory.skipped(row, now: .now))
        library.movedPastShort(row, profile: guest)
        #expect(library.suggestionMemory.skipped(row, now: .now))
        library.remember(clip, seconds: 20)
        #expect(!library.suggestionMemory.skipped(row, now: .now))
        library.clearHistory()
        library.selectProfile(channel: nil)
        #expect(library.suggestionMemory.isEmpty)
    }

    @Test func discoverSpacesSubscriptionsAndBuildsDistinctShelvesAcrossPages() {
        let authors = (0..<8).map { String(format: "UC%022d", $0) }
        let uploads = (0..<40).map { index in
            WatchVideo(id: String(format: "film%07d", index), title: "Tech episode \(index)", channelID: authors[index / 10])
        }
        let extras = (0..<20).map { index in
            WatchVideo(id: String(format: "extra%06d", index), title: "Other \(index)", channelID: authors[4 + index % 4])
        }
        let clips = (0..<32).map { index in
            WatchVideo(id: String(format: "clip%07d", index), title: "Test clip \(index)", isShort: true,
                       channelID: authors[index % 8], topic: index % 8 >= 6 ? "Music" : "Tech")
        }
        let history = WatchRecord(video: clips[6], seconds: 10, watchedAt: .now)
        let feed = WatchFeed(topic: nil, round: 0, history: [history])
        var rows = [WatchVideo]()
        for _ in 0...1 {
            let page = feed.mix(groups: [extras], subscriptions: uploads, shorts: clips, excluding: [],
                                hideFinished: true, existing: rows)
            #expect(page.filter { !$0.isShort }.count == 12)
            #expect(page.filter { !$0.isShort && $0.id.hasPrefix("film") }.count == 9)
            #expect(page.filter(\.isShort).count == 12)
            rows.append(contentsOf: page)
        }
        #expect(Set(rows.map(\.id)).count == rows.count)
        let films = rows.filter { !$0.isShort }
        for offset in 2..<films.count {
            #expect(Set(films[(offset-2)...offset].compactMap(\.channelID)).count == 3)
        }
        let vertical = rows.filter(\.isShort)
        for index in vertical.indices {
            let lastThree = vertical.prefix(index).suffix(3)
            #expect(!lastThree.contains { $0.channelID == vertical[index].channelID })
        }
        for offset in stride(from: 0, to: vertical.count, by: 4) {
            let shelf = vertical[offset..<(offset+4)]
            #expect(Set(shelf.compactMap(\.channelID)).count == 4)
            #expect(shelf.prefix(2).allSatisfy { authors.prefix(4).contains($0.channelID ?? "") })
            #expect(Set(shelf.suffix(2).compactMap(\.topic)) == ["Music", "Tech"])
        }
        let hidden = WatchFeed.spaced(rows.filter { $0.channelID != authors[2] })
        let remaining = hidden.filter { !$0.identifiedShort }.compactMap(\.channelID)
        for index in remaining.indices { #expect(!remaining.prefix(index).suffix(2).contains(remaining[index])) }
        let clipsLeft = hidden.filter(\.identifiedShort).compactMap(\.channelID)
        for index in clipsLeft.indices { #expect(!clipsLeft.prefix(index).suffix(3).contains(clipsLeft[index])) }
    }

    @Test func spacingIsAMinimumAcrossShelvesPagesAndThinPools() {
        func upload(_ index: Int, _ author: Int, short: Bool = true) -> WatchVideo {
            WatchVideo(id: String(format: "item%07d", index), title: "Clip \(index)", isShort: short,
                       channelID: String(format: "UC%022d", author))
        }
        let feed = WatchFeed(topic: nil, round: 0, history: [])
        let page = (0..<4).map { upload($0, $0) }
        // First candidate would repeat the final creator of the previous shelf.
        let next = (0..<4).map { upload(4 + $0, 3 - $0) }
        let added = feed.mix(groups: [], subscriptions: [], shorts: next, excluding: [], hideFinished: false, existing: page)
        #expect(added.compactMap(\.channelID) == page.compactMap(\.channelID))
        #expect(feed.mix(groups: [], subscriptions: [], shorts: [next[0]], excluding: [], hideFinished: false,
                         existing: page).isEmpty)
        for short in [false, true] {
            let first = upload(0, 0, short: short)
            let same = upload(1, 0, short: short)
            let others = (2...11).map { upload($0, $0, short: short) }
            let ordered = feed.mix(groups: [[first, same] + others], subscriptions: [], shorts: [],
                                   excluding: [], hideFinished: false)
            #expect(ordered.count == 12)
            #expect(ordered.first?.id == first.id)
            #expect(ordered.last?.id == same.id)
        }
    }

    @Test func newAndUnusuallyPopularUploadsSurfaceEvenWhenInterestHasFaded() {
        let now = Date.now
        let uploads = (0..<5).map { index in
            WatchVideo(id: String(format: "film%07d", index), title: "Upload \(index)",
                       publishedAt: now.addingTimeInterval(-86_400 * Double(index)).ISO8601Format(),
                       views: 200, channelID: channel, rankingLikes: 20)
        }
        let feed = WatchFeed(topic: nil, round: 0, history: [], now: now)
        func top(_ rows: [WatchVideo]) -> String? {
            feed.mix(groups: [], subscriptions: rows, shorts: [], excluding: [], hideFinished: true).first?.id
        }
        #expect(top(uploads.reversed()) == uploads[0].id)
        var popular = uploads
        popular[4].rankingLikes = 120
        #expect(top(popular) == popular[4].id)
        popular[4].rankingLikes = nil
        popular[3].views = 4_000
        #expect(top(popular) == popular[3].id)
    }

    @MainActor @Test func hidingARepostedShortKeepsDifferentCreatorsAndSavedCollectionsIntact() throws {
        let suite = "FlowFeedback." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        let temporary = URL.temporaryDirectory.appending(path: suite)
        defer {
            prefs.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: temporary)
        }
        let library = WatchLibrary(preferences: prefs, fixture: true, historyDirectory: temporary)
        let a = WatchVideo(id: "sampleShort", title: "Trick shot #basketball #shorts", isShort: true, channelID: channel)
        let b = WatchVideo(id: "shortClip01", title: "TRICK  SHOT #basketball #shorts", isShort: true, channelID: channel)
        let c = WatchVideo(id: "shortClip02", title: a.title, isShort: true, channelID: other)
        #expect(WatchFeed.distinct([a, b, c]) == [a, c])
        #expect(WatchFeed.distinct([b, c, c], excluding: [a]) == [c])
        #expect(!WatchTopic.sports.matches(.init(id: video.id, title: "iPhone keynote highlights")))
        #expect(WatchTopic.tech.matches(.init(id: video.id, title: "iPhone keynote highlights")))
        #expect(!WatchTopic.gaming.matches(.init(id: video.id, title: "MacBook reviews")))
        #expect(WatchVideo.unique([a, b, c], showShorts: true) == [a, b, c])
        library.hide(a)
        #expect(!library.feedback.includes(b) && library.feedback.includes(c))
        library.block(channel: channel, handle: "@Creator")
        #expect(!library.feedback.includes(.init(id: video.id, title: "Another upload", handle: "@creator")))
        let stored = try #require(prefs.data(forKey: "watch.feedback"))
        let raw = String(decoding: stored, as: UTF8.self).lowercased()
        #expect(!raw.contains("basketball") && !raw.contains("@creator"))
        let restored = try JSONDecoder().decode(WatchFeedback.self, from: stored)
        #expect(!restored.includes(b) && restored.includes(c))
        let legacy = try JSONDecoder().decode(WatchFeedback.self, from: Data(#"{"hidden":[],"blockedChannels":[]}"#.utf8))
        #expect(legacy.isEmpty)
        library.resetFeedback()
        #expect(library.feedback.includes(b))
    }

    @MainActor @Test func resizingStaysInsideTheWindowAndAutoDropsAllPlaybackCaps() {
        let size = CGSize(width: 393, height: 852)
        let mini = WatchFloatingLayout(screen: size, bottomInset: 72)
        let larger = WatchFloatingLayout(screen: size, bottomInset: 72, scale: 1.45)
        let huge = WatchFloatingLayout(screen: size, bottomInset: 72, scale: 6)
        #expect(larger.compact.width > mini.compact.width && huge.compact.width <= size.width)
        #expect(larger.compact.width * 9 / 16 == larger.compact.height)
        let item = AVPlayerItem(asset: AVMutableComposition())
        item.preferredPeakBitRate = 100_000
        YouTubePlayback.applyQuality(to: item, size: CGSize(width: 1280, height: 720))
        #expect(item.preferredMaximumResolution.height == 720)
        YouTubePlayback.applyQuality(to: item, size: nil)
        #expect(item.preferredMaximumResolution == .zero && item.preferredPeakBitRate == 0)
        #expect(WatchPlaybackSettings().shortEnd == .replay)
    }

    #if DEBUG
    private func writeSilence(to file: URL, seconds: Int) throws {
        let bytes = 8_000 * 2 * seconds
        var wave = Data("RIFF".utf8)
        func append(_ value: Int, size: Int = 4) {
            for i in 0..<size { wave.append(UInt8(truncatingIfNeeded: value >> (8 * i))) }
        }
        append(36 + bytes)
        wave.append(contentsOf: "WAVEfmt ".utf8)
        append(16)
        append(1, size: 2)
        append(1, size: 2)
        append(8_000)
        append(16_000)
        append(2, size: 2)
        append(16, size: 2)
        wave.append(contentsOf: "data".utf8)
        append(bytes)
        wave.append(Data(count: bytes))
        try wave.write(to: file)
    }

    @MainActor private func waitForPlayback(_ test: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while !test() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(15)) }
        try #require(test())
    }

    #if DEBUG
    @MainActor @Test func replayPrimesOneOpeningAndAdvancesOnlyAfterTheLastFrame() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try generateSeparatedPlaybackFixtures(in: folder).video
        let item = AVPlayerItem(url: file)
        let queue = try #require(WatchCaptions.player(item: item, queue: true) as? AVQueuePlayer)
        let playback = YouTubePlayback(audioSession: WatchMovieAudio { _ in })
        playback.setShortReplay(true)
        let run = Task {
            await playback.playCaptionFixture(queue, presentation: .short, preferred: false) { nil }
        }
        defer { run.cancel() }
        try await waitForPlayback { playback.hasPlayed && queue.items().count == 2 }
        playback.playPause()
        let standby = try #require(queue.items().last)
        let paused = queue.currentTime().seconds
        #expect(standby !== item && standby.asset === item.asset && standby.preferredForwardBufferDuration == 3)
        #expect(queue.actionAtItemEnd == .advance && queue.currentItem === item)
        try await Task.sleep(for: .milliseconds(450))
        #expect(queue.rate == 0 && abs(queue.currentTime().seconds - paused) < 0.05)
        #expect(playback.completedLoops == 0 && !playback.ended)
        playback.playPause()
        try await waitForPlayback { playback.completedLoops == 1 && playback.playing && !playback.buffering }
        #expect(queue.currentItem === standby && !playback.ended)
        try await waitForPlayback { queue.items().count == 2 }
        playback.discardReplay()
        #expect(queue.currentItem === standby && queue.items().count == 1 && queue.actionAtItemEnd == .pause)
        try await waitForPlayback { queue.items().count == 2 }
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: item)
        try await waitForPlayback { playback.completedLoops == 2 && queue.items().count == 2 }
        #expect(!playback.ended && playback.startIssue == nil && playback.native === queue)
        let last = queue.currentItem
        playback.setShortReplay(false)
        #expect(queue.items().count == 1 && queue.currentItem === last && queue.actionAtItemEnd == .pause)
        try await waitForPlayback { playback.ended }
        #expect(playback.completedLoops == 2 && playback.position == playback.duration && queue.rate == 0)
        run.cancel()
        await run.value
        #expect(queue.items().isEmpty)
    }

    @MainActor @Test func pausingKeepsTheSameMovieAndAudioRouteAcrossCachePressure() async throws {
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: file) }
        try writeSilence(to: file, seconds: 20)
        @MainActor final class Route {
            var changes = [Bool]()
            func record(_ active: Bool) { changes.append(active) }
        }
        let route = Route()
        let audio = WatchMovieAudio(releaseDelay: .milliseconds(20), pauseDelay: .seconds(2)) { await route.record($0) }
        let playback = YouTubePlayback(audioSession: audio)
        let player = AVPlayer(url: file)
        let active = try #require(player.currentItem)
        let run = Task {
            await playback.playCaptionFixture(player, presentation: .movie, preferred: false) { nil }
        }
        defer { run.cancel() }
        try await waitForPlayback { playback.hasPlayed && playback.position > 0.15 }
        playback.playPause()
        let at = player.currentTime().seconds
        let buffer = WatchPlaybackBuffer()
        buffer.follow(playback, short: false)
        _ = buffer.updateWindow([], transferring: nil, available: 1, aggressive: true)
        buffer.clear(keepingPlayback: true)
        try await Task.sleep(for: .milliseconds(550))
        #expect(route.changes == [true] && !playback.playing && !playback.buffering)
        #expect(player.currentItem === active && abs(player.currentTime().seconds - at) < 0.08)
        playback.playPause()
        try await waitForPlayback { playback.position > at + 0.1 }
        #expect(route.changes == [true] && playback.native === player && player.currentItem === active)
        playback.playPause()
        playback.sceneChanged(.background)
        try await waitForPlayback { route.changes == [true, false] }
        #expect(!playback.playing && player.currentItem === active)
        playback.sceneChanged(.active)
        playback.playPause()
        try await waitForPlayback { route.changes == [true, false, true] && player.rate > 0 }
        run.cancel()
        await run.value
        try await waitForPlayback { route.changes.last == false }
    }
    #endif

    @MainActor @Test func mediaResetWaitsForPlayAndHonorsBackgroundAudioOnAnOfflineMovie() async throws {
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: file) }
        try writeSilence(to: file, seconds: 110)
        let suite = UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let library = WatchLibrary(preferences: preferences, fixture: true)
        let log = try #require(library.playbackLog)
        log.setEnabled(true)
        let notifications = NotificationCenter()
        let audio = WatchMovieAudio(notifications: notifications) { _ in }
        let playback = YouTubePlayback(audioSession: audio)
        playback.useSession(library, short: false, offline: true)
        let remote = WatchMovieSession()
        let video = WatchVideo(id: "sampleFilm1", title: "Local test movie")
        var policy = WatchBackgroundPolicy(pip: false, automatic: false)
        remote.configure(policy, playback: playback, video: video, source: .download(nil))
        let run = Task {
            await playback.playDownload(file, speed: 1, hold: 2, preferCaptions: false, captionsAtZero: false)
        }
        defer { run.cancel(); remote.finish() }
        try await waitForPlayback { playback.hasPlayed }
        playback.seek(82)
        try await waitForPlayback { (playback.native?.currentTime().seconds ?? 0) >= 82 }
        let original = try #require(playback.native)
        // The system resets while playing. Neither that event, reconnecting
        // to a device, nor reopening Flow is an instruction to play.
        notifications.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        try await waitForPlayback { log.report.contains("waitingForPlay") }
        let position = playback.position
        #expect(position >= 82 && position < 85)
        #expect(!playback.playing && !playback.buffering && original.rate == 0)
        playback.sceneChanged(.background)
        remote.setBackground(true)
        remote.handleRemote(.play)
        #expect(log.report.contains("remoteBlocked"))
        playback.sceneChanged(.active)
        remote.setBackground(false)
        try await Task.sleep(for: .milliseconds(150))
        #expect(playback.native === original && playback.position == position && !playback.playing)
        policy.audio = true
        remote.configure(policy, playback: playback, video: video, source: .download(nil))
        playback.sceneChanged(.background)
        remote.setBackground(true)
        remote.handleRemote(.play)
        remote.handleRemote(.pause)
        try await Task.sleep(for: .milliseconds(120))
        #expect(!playback.playing && playback.native === original)
        remote.handleRemote(.toggle)
        try await waitForPlayback { playback.playing && playback.position >= position + 0.1 }
        #expect(playback.native !== original && playback.position <= position + 2)
        #expect(log.report.contains("remotePlay") && log.report.contains("rebuild"))
        #expect(!log.report.contains("Local test movie") && !log.report.contains(file.lastPathComponent))
        remote.handleRemote(.pause)
        #expect(!playback.playing)
        run.cancel()
        await run.value
        #expect(playback.native == nil)
    }

    @MainActor @Test func remotePauseDuringAnAudioRouteChangeCancelsThePendingStart() async throws {
        @MainActor final class Route {
            let (events, gate) = AsyncStream<Void>.makeStream()
            var activations = 0
            var active = false
            func apply(_ enable: Bool) async {
                if enable {
                    activations += 1
                    if activations == 2 {
                        for await _ in events { break }
                    }
                }
                active = enable
            }
        }
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: file) }
        try writeSilence(to: file, seconds: 20)
        let route = Route()
        let notifications = NotificationCenter()
        let audio = WatchMovieAudio(releaseDelay: .zero, notifications: notifications) { await route.apply($0) }
        let playback = YouTubePlayback(audioSession: audio)
        let remote = WatchMovieSession()
        let policy = WatchBackgroundPolicy(pip: false, automatic: false, audio: true)
        remote.configure(policy, playback: playback, video: .init(id: "localMovie1", title: "Movie"), source: .download(nil))
        let run = Task { await playback.playDownload(file, speed: 1, hold: 2, preferCaptions: false, captionsAtZero: false) }
        defer { route.gate.finish(); run.cancel(); remote.finish() }
        try await waitForPlayback { playback.hasPlayed }
        playback.pause()
        try await waitForPlayback { !route.active }
        playback.sceneChanged(.background)
        remote.setBackground(true)
        notifications.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        try await waitForPlayback { playback.startIssue == .mediaReset }
        remote.handleRemote(.play)
        try await waitForPlayback { route.activations == 2 }
        #expect(playback.awaitingRemoteStart && !playback.ready)
        remote.handleRemote(.toggle)
        #expect(!playback.awaitingRemoteStart)
        route.gate.finish()
        playback.sceneChanged(.active)
        remote.setBackground(false)
        try await waitForPlayback { playback.ready && !route.active }
        #expect(!playback.playing && playback.native?.rate == 0 && !playback.buffering)
        remote.handleRemote(.play)
        try await waitForPlayback { playback.playing && route.active }
        remote.handleRemote(.pause)
        run.cancel()
        await run.value
    }

    @MainActor @Test func navigationUsesTheActualAudioPlayerBetweenProgressSamples() async throws {
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: file) }
        try writeSilence(to: file, seconds: 4)
        let player = AVPlayer(url: file)
        defer { player.pause(); player.replaceCurrentItem(with: nil) }
        let item = try #require(player.currentItem)
        let until = ContinuousClock.now.advanced(by: .seconds(6))
        while item.status == .unknown, ContinuousClock.now < until {
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(item.status == .readyToPlay)
        actor Activation {
            var state = false
            func set(_ value: Bool) { state = value }
            func reaches(_ expected: Bool) async throws -> Bool {
                let deadline = ContinuousClock.now.advanced(by: .seconds(1))
                while state != expected && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(5))
                }
                return state == expected
            }
        }
        let active = Activation()
        let playback = YouTubePlayback(audioSession: WatchMovieAudio { await active.set($0) })
        playback.showFixture(duration: 4, start: 0, speed: 1.5, hold: 2, native: player)
        player.playImmediately(atRate: 1.5)
        try #require(!playback.playing && player.timeControlStatus != .paused)
        playback.setCovered(true)
        #expect(player.timeControlStatus == .paused)
        playback.setCovered(false)
        #expect(player.rate == 1.5 && playback.playing)
        #expect(try await active.reaches(true))
        playback.setMuted(true)
        #expect(try await active.reaches(false))
        playback.setMuted(false)
        #expect(try await active.reaches(true))
        player.pause() // A remote pause precedes the next progress tick.
        playback.setCovered(true)
        playback.setCovered(false)
        #expect(player.timeControlStatus == .paused && !playback.playing)
        playback.playPause()
        let navigation = WatchPresentation()
        navigation.activateShort(playback)
        navigation.activateShort(YouTubePlayback())
        playback.playPause()
        #expect(player.isMuted && player.timeControlStatus == .paused)
        #expect(try await active.reaches(false))
    }

    @MainActor @Test func coveringAMovieRestoresOnlyActivePlaybackAndSilencesOldShorts() {
        let movie = YouTubePlayback()
        movie.showFixture(duration: 96, start: 37, speed: 1.5, hold: 2)
        movie.playPause()
        movie.setCovered(true)
        #expect(!movie.playing && movie.position == 37)
        movie.setCovered(true)
        movie.setCovered(false)
        #expect(movie.playing && movie.rate == 1.5 && movie.position == 37)
        movie.pause()
        movie.setCovered(true)
        movie.setCovered(false)
        #expect(!movie.playing)
        let first = YouTubePlayback()
        first.showFixture(duration: 35, start: 0, speed: 1, hold: 2)
        first.playPause()
        let coordinator = WatchPresentation()
        coordinator.activateShort(first)
        coordinator.activateShort(YouTubePlayback())
        #expect(!first.playing && first.covered)
        first.playPause()
        first.restartFromBeginning()
        #expect(!first.playing)
    }
    #endif
}
