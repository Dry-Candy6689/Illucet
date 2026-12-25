import AVFoundation
import Foundation
import SwiftUI
import Testing
@testable import Illucet

struct WatchTests {
    private let sample = WatchVideo(id: "YE7VzlLtp-4", title: "Big Buck Bunny", duration: 596)

    @MainActor @Test func artworkRequestsShareFallbacksAndRespectCancellation() async throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 180)).jpegData(withCompressionQuality: 0.8) {
            UIColor.blue.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
        }
        let replies = PosterReplies(data: image)
        let loader = WatchArtworkLoader { try await replies.response(to: $0) }
        let card = Task { await loader.image(for: sample) }
        let save = Task { await loader.image(for: sample) }
        defer { card.cancel(); save.cancel() }
        for _ in 0..<200 where await replies.pending == nil { try await Task.sleep(for: .milliseconds(5)) }
        try #require(await replies.pending != nil)
        card.cancel()
        #expect(await card.value == nil)
        await replies.finish(status: 404)
        #expect(await save.value != nil)
        #expect(await loader.image(for: sample) != nil)
        #expect(await replies.paths == ["hq720.jpg", "hqdefault.jpg"])

        var portrait = sample
        portrait.isShort = true
        #expect(await loader.image(for: portrait) != nil)
        #expect(await replies.paths.last == "oardefault.jpg")
        #expect(await replies.paths.count == 3)

        let other = WatchVideo(id: "sampleFilm1", title: "Another video")
        await replies.holdNext()
        let discarded = Task { await loader.image(for: other) }
        defer { discarded.cancel() }
        for _ in 0..<200 where await replies.pending == nil { try await Task.sleep(for: .milliseconds(5)) }
        try #require(await replies.pending != nil)
        discarded.cancel()
        #expect(await discarded.value == nil)
        await replies.finish(status: 200)
        #expect(await loader.image(for: other) != nil)
        #expect(await replies.paths.count == 5)
    }

    @MainActor @Test func movieLimitsUseActualVariantsIncludingWideAndHighResolutionVideo() {
        let wide = CGSize(width: 2560, height: 1176)
        let tall = CGSize(width: 1440, height: 2560)
        let sizes = YouTubePlayback.movieSizes([.zero, wide, tall, .init(width: 3840, height: 2160),
                                                .init(width: 99999, height: 1440)])
        #expect(sizes[1176] == wide)
        #expect(sizes[1440] == tall)
        #expect(sizes.count == 3)
    }

    @MainActor @Test func searchesArePrivateToEachProfileAndLinksAreNeverHistory() throws {
        let suite = "SearchTests." + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let library = WatchLibrary(preferences: preferences, fixture: true)
        for term in ["MKBHD", "tech", "mkbhd", "https://youtu.be/YE7VzlLtp-4", "youtube.com/watch?v=YE7VzlLtp-4",
                     "Authorization: Bearer test", "x\ny"] { library.recordSearch(term) }
        #expect(library.recentSearches == ["mkbhd", "tech"])
        let results = WatchSearchTerm.choices(history: library.recentSearches, predictions: ["MKBHD", "mkbhd tech"], query: "mk")
        #expect(results == ["mkbhd", "mkbhd tech"])
        library.selectProfile(channel: "UC0123456789012345678901")
        #expect(library.recentSearches.isEmpty)
        library.recordSearch("private profile")
        library.selectProfile(channel: nil)
        #expect(library.recentSearches == ["mkbhd", "tech"])
        library.forgetSearch("tech")
        #expect(library.recentSearches == ["mkbhd"])
        library.forgetSearch()
        #expect(library.recentSearches.isEmpty)
        #expect(WatchVideo.link("youtu.be/YE7VzlLtp-4")?.id == sample.id)
        #expect(WatchVideo.link("youtube.com/shorts/NhM-Y89s8yo")?.identifiedShort == true)
    }

    @Test func searchMatchesCreatorHandlesAndCombinesIndependentFilters() {
        let channel = WatchSearchPage.Channel(id: "UC0123456789012345678901", name: "Marques Brownlee", handle: "@mkbhd")
        #expect(channel.matches("mkbhd", exactly: true))
        #expect(channel.matches("MKBHD tech"))
        #expect(!channel.matches("mkbhd tech", exactly: true))
        var filters = WatchSearchFilters()
        filters.choose(.type, "videos")
        filters.choose(.type, "shorts")
        filters.choose(.features, "4k")
        filters.choose(.features, "cc")
        #expect(filters.kind == "shorts")
        #expect(filters.arguments["features"] as? [String] == ["4k", "cc"])
        filters.choose(.features, "cc")
        #expect(!filters.selected(.features, "cc"))
        filters.choose(.type, "")
        #expect(filters.kind == nil)
    }

    @Test func shortsPreparationRespectsHeadroomPlaybackSpeedAndStalls() {
        func depth(_ rate: Double, _ speed: Double = 1, stalled: Bool = false) -> Int {
            WatchShortBuffer.depth(observed: rate, indicated: 4, speed: speed, stalled: stalled, buffered: 0, elapsed: 1)
        }
        #expect(depth(0) == 1)
        #expect(depth(20) == 2)
        #expect(depth(20, 2) == 1)
        #expect(depth(300, 2) == 3)
        #expect(depth(300, stalled: true) == 1)
    }

    @Test func shortShelfStartsAtTappedClipAndKeepsEarlierUnseenClipsOut() {
        let clips = (0...3).map { WatchVideo(id: "shortVideo\($0)", title: "Clip \($0)", isShort: true) }
        let selection = WatchSelection(video: clips[2], collection: [sample] + clips)
        #expect(selection.initialShorts.map(\.id) == clips.suffix(2).map(\.id))
        #expect(WatchSelection(video: clips[0], collection: []).initialShorts.first?.id == clips[0].id)
    }

    @Test func volumeCaptionsRestoreTheOriginalChoiceAndRespectManualOverrides() {
        for preference in [false, true] {
            var policy = WatchCaptionPolicy(preferred: preference)
            #expect(policy.enabled == preference)
            #expect(policy.followsVolume == !preference)
            policy.volumeChanged(toZero: true)
            policy.volumeChanged(toZero: true)
            #expect(policy.enabled)
            policy.volumeChanged(toZero: false)
            #expect(policy.enabled == preference)
            policy.volumeChanged(toZero: true)
            policy.choose(false)
            #expect(!policy.followsVolume)
            for zero in [true, false, true, false] {
                policy.volumeChanged(toZero: zero)
                #expect(!policy.enabled)
            }
            policy.choose(true)
            policy.volumeChanged(toZero: false)
            #expect(!policy.followsVolume && policy.enabled)
        }
    }

    #if DEBUG
    @MainActor @Test func captionsFollowVolumeUntilAnExplicitTapAndRestartPlays() {
        let player = YouTubePlayback()
        player.showFixture(duration: 90, start: 34, speed: 1.5, hold: 2, captions: false)
        #expect(player.captions == false)
        player.captionVolumeChanged(toZero: true)
        #expect(player.captions == true)
        player.captionVolumeChanged(toZero: false)
        #expect(player.captions == false)
        player.captionVolumeChanged(toZero: true)
        player.setCaptions(false)
        for zero in [true, false, true] {
            player.captionVolumeChanged(toZero: zero)
            #expect(player.captions == false)
        }
        let next = YouTubePlayback()
        next.showFixture(duration: 90, start: 0, speed: 1, hold: 2, captions: false)
        next.captionVolumeChanged(toZero: true)
        #expect(next.captions == true)
        player.seek(13)
        #expect(player.position == 13 && !player.playing)
        player.restartFromBeginning()
        #expect(player.playing && player.position == 0 && player.rate == 1.5)
    }
    #endif

    @Test func cellularQueueBufferingNeedsItsOwnConsentAndHonorsLowDataMode() {
        let cellular = NetworkPathSnapshot(isSatisfied: true, interface: .cellular, isExpensive: true, isConstrained: false)
        let lowData = NetworkPathSnapshot(isSatisfied: true, interface: .cellular, isExpensive: true, isConstrained: true)
        #expect(!WatchQueueNetwork.allows(cellular, wifi: true, cellular: false))
        #expect(WatchQueueNetwork.allows(cellular, wifi: false, cellular: true))
        #expect(!WatchQueueNetwork.allows(lowData, wifi: true, cellular: true))
    }

    @Test func floatingVideoStartsClearOfBarAndCanReachEveryEdge() {
        let layout = WatchFloatingLayout(screen: .init(width: 1210, height: 860), bottomInset: 90)
        let start = layout.center(at: layout.initialAnchor, translation: .zero)
        #expect(start.y + layout.compact.height / 2 <= 770)
        let end = layout.center(at: layout.initialAnchor, translation: .init(width: 5000, height: 5000))
        #expect(end.x + layout.compact.width / 2 == 1210)
        #expect(end.y + layout.compact.height / 2 == 860)
        #expect(layout.minimum.x == layout.compact.width / 2)
        #expect(layout.minimum.y == layout.compact.height / 2)
    }

    @Test func autoplayRespectsQueuesAndEndsWithoutRecyclingSuggestions() {
        let other = WatchVideo(id: "otherVideo1", title: "Next")
        let last = WatchVideo(id: "otherVideo2", title: "Last")
        let browse = WatchSelection(video: sample)
        let rows = [sample, other, last]
        #expect(!browse.followsList([]))
        #expect(browse.followsList([last]))
        #expect(browse.nextForAutoplay(queue: [last], suggestions: rows, played: [])?.id == last.id)
        #expect(browse.nextForAutoplay(queue: [], suggestions: rows, played: [other.id])?.id == last.id)
        #expect(browse.nextForAutoplay(queue: [], suggestions: rows, played: [other.id, last.id]) == nil)
        let playlist = WatchSelection(video: other, collection: rows, isPlaylist: true)
        let end = playlist.nextForAutoplay(queue: [], suggestions: [sample], played: [])
        #expect(end?.id == last.id)
        #expect(end?.nextForAutoplay(queue: [], suggestions: [sample], played: []) == nil)
        let queued = WatchSelection(video: sample, collection: rows, isQueue: true)
        #expect(queued.nextForAutoplay(queue: [], suggestions: [other], played: []) == nil)
    }

    @MainActor @Test func oldMovieCannotDeactivateTheNextMoviesAudio() async throws {
        actor Recorder {
            var requests: [Bool] = []
            func record(_ active: Bool) { requests.append(active) }
            func wait(for count: Int) async throws -> [Bool] {
                let deadline = ContinuousClock.now.advanced(by: .seconds(2))
                while requests.count < count && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(5))
                }
                return requests
            }
        }
        let recorder = Recorder()
        let audio = WatchMovieAudio { await recorder.record($0) }
        let old = UUID(), next = UUID()
        audio.request(old, playing: true)
        #expect(try await recorder.wait(for: 1) == [true])
        audio.request(next, playing: true)
        audio.request(old, playing: false)
        // Allow a wrongly scheduled deactivation to complete before releasing next.
        await Task.yield()
        audio.request(next, playing: true)
        audio.request(next, playing: false)
        #expect(try await recorder.wait(for: 2) == [true, false])
    }

    @Test func channelResponsesKeepTheirOwnerTabOrderingAndPublicContent() throws {
        let owner = "UCSMOQeBJ2RAnuFungnQOxLg"
        func accepts(_ page: WatchCreatorPage) -> Bool {
            page.valid(for: owner, section: page.tab, order: page.sort, list: page.playlist)
        }
        var movie = sample
        movie.channelID = owner
        var videos = WatchCreatorPage(channel: owner, tab: .videos, sort: .popular, items: [movie])
        #expect(accepts(videos))
        #expect(!videos.valid(for: owner, section: .shorts, order: .popular, list: nil))
        #expect(!videos.valid(for: owner, section: .videos, order: .oldest, list: nil))
        videos.items[0].isShort = true
        #expect(!accepts(videos))
        videos.items[0].isShort = false
        videos.items[0].channelID = "UCHnyfMqiRRG1u-2MsSQLbXA"
        #expect(!accepts(videos))
        let group = WatchCreatorPage.Playlist(id: "PL1234567890", title: "Films", cover: sample.id)
        var lists = WatchCreatorPage(channel: owner, tab: .playlists, sort: .updated, playlists: [group])
        #expect(accepts(lists))
        lists.sort = .popular
        #expect(!accepts(lists))
        lists.sort = .latest
        lists.playlists = [group, group]
        #expect(!accepts(lists))
        var poll = WatchCreatorPage.Post(id: "Ug1234567890", text: "Pick one", choices: ["A", "B"])
        var posts = WatchCreatorPage(channel: owner, tab: .posts, sort: .latest, posts: [poll])
        #expect(accepts(posts))
        posts.posts = [poll, poll]
        #expect(!accepts(posts))
        poll.choices.append(String(repeating: "x", count: 301))
        posts.posts = [poll]
        #expect(!accepts(posts))
        for address in ["https://localhost/", "https://127.0.0.1/", "https://example.com/?key=x", "https://user@example.com/"] {
            let link = WatchCreatorPage.About.Site(name: "Link", address: try #require(URL(string: address)))
            #expect(!link.valid)
        }
        let homepage = WatchCreatorPage.About.Site(name: "Films", address: try #require(URL(string: "https://www.blender.org/films/")))
        var about = WatchCreatorPage(channel: owner, tab: .about, sort: .latest, about: .init(links: [homepage]))
        #expect(accepts(about))
        about.about?.views = -1
        #expect(!accepts(about))
    }

    @Test func moviePolicyRequiresAnActivePictureOrExplicitAudioPermission() {
        var policy = WatchBackgroundPolicy()
        #expect(policy.automaticPicture && !policy.audio)
        #expect(!policy.canContinue(pictureActive: false))
        #expect(policy.canContinue(pictureActive: true))
        #expect(policy.playerPolicy(pictureActive: false) == .automatic)
        policy.automatic = false
        #expect(policy.playerPolicy(pictureActive: false) == .pauses)
        #expect(policy.playerPolicy(pictureActive: true) == .automatic)
        policy.pip = false
        policy.automatic = true
        #expect(!policy.automaticPicture && !policy.canContinue(pictureActive: true))
        #expect(policy.playerPolicy(pictureActive: true) == .pauses)
        policy.audio = true
        #expect(policy.canContinue(pictureActive: false))
        #expect(policy.playerPolicy(pictureActive: false) == .continuesIfPossible)
    }

    @MainActor @Test func openingInDownloadPreservesDraftAndNeverStartsAnAutomaticDownload() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = IllucetAppModel(persistence: IllucetPersistence(rootURL: root), fixtureModeOverride: true)
        defer { model.saveTask?.cancel(); model.sponsorBlockPreviewTask?.cancel() }
        try await model.waitForShortcutStartup()
        let url = try #require(sample.url)
        model.settings.sharedLinks = SharedLinkPreferences()
        model.settings.sharedLinks?.behavior = .presetImmediate
        model.selectedTab = .watch
        model.URLText = ""
        model.receiveSharedLink(url, behaviorOverride: .fill)
        #expect(model.selectedTab == .download)
        #expect(model.URLText == url.absoluteString)
        #expect(!model.isAnalyzing && model.pendingSharedLink == nil)
        #expect(model.settings.sharedLinks?.behavior == .presetImmediate)
        model.URLText = "unfinished edit"
        model.receiveSharedLink(url, behaviorOverride: .fill)
        #expect(model.URLText == "unfinished edit")
        #expect(model.pendingSharedLink == url && model.presentsSharedLinkChoice)
    }

    @Test func linksKeepOnlyCanonicalIdentityAndFilterIdentifiedShorts() throws {
        let link = try #require(WatchVideo.link("https://www.youtube.com/shorts/YE7VzlLtp-4?si=discard"))
        #expect(link.identifiedShort)
        #expect(link.url?.absoluteString == "https://www.youtube.com/watch?v=YE7VzlLtp-4")
        #expect(WatchVideo.link("https://youtu.be/YE7VzlLtp-4?t=20")?.id == sample.id)
        #expect(WatchVideo.link("https://youtube.com.other.invalid/watch?v=YE7VzlLtp-4") == nil)
        #expect(WatchVideo.link("https://example.org@www.youtube.com/watch?v=YE7VzlLtp-4") == nil)
        #expect(WatchVideo.link("https://youtube.com/watch?v=YE7VzlLtp-4&v=sampleFilm1") == nil)
        let title = WatchVideo(id: "sampleShort", title: "Making of #SHORTS")
        let bad = WatchVideo(id: "<script>", title: "Invalid")
        #expect(WatchVideo.unique([sample, title, sample, bad], showShorts: true) == [sample, title])
        #expect(WatchVideo.unique([sample, title, bad], showShorts: false) == [sample])
        #expect(WatchVideo.unique([link, title, bad], showShorts: false).isEmpty)
        #expect(!String(decoding: try JSONEncoder().encode(link), as: UTF8.self).contains("discard"))
    }

    @Test func tabletRowsReflowWithoutDroppingItemsOrReorderingVideos() {
        let movies = (10...24).map { WatchVideo(id: "movieTest\($0)", title: "Movie") }
        let clips = (10...23).map { WatchVideo(id: "shortTest\($0)", title: "Clip", isShort: true) }
        for width in [2, 3] {
            let rows = WatchTabletRow.rows(movies + clips, columns: width)
            #expect(rows.first?.items.count == width)
            #expect(rows.dropFirst().first?.shelf == true)
            #expect(rows.filter(\.shelf).map { $0.items.count } == [12, 2])
            #expect(rows.filter(\.shelf).flatMap(\.items) == clips)
            #expect(rows.filter { !$0.shelf }.flatMap(\.items) == movies)
            #expect(WatchTabletRow.rows(movies, columns: width).allSatisfy { !$0.shelf })
            #expect(WatchTabletRow.rows(clips, columns: width).flatMap(\.items) == clips)
        }
    }

    @Test func historyKeepsOldAndCompletedVideosAndResumesOnlyInProgressPlayback() {
        let now = Date.now
        let first = WatchRecord(video: sample, seconds: 22, watchedAt: now)
        let second = WatchRecord(video: sample, seconds: 7, watchedAt: now.addingTimeInterval(-5))
        let expired = WatchRecord(video: .init(id: "sampleFilm1", title: "Older"), seconds: 7,
                                  watchedAt: now.addingTimeInterval(-31 * 86400))
        #expect(WatchRecord.retained([second, first, expired]) == [first, expired])
        #expect(first.resumeAt == 22)
        #expect(!first.finished)
        #expect(WatchRecord(video: sample, seconds: 592, watchedAt: now).finished)
        #expect(!WatchRecord(video: sample, seconds: .infinity, watchedAt: now).finished)
        var brief = sample
        brief.duration = 4
        #expect(!WatchRecord(video: brief, seconds: 1, watchedAt: now).finished)
        #expect(WatchRecord(video: brief, seconds: 4, watchedAt: now).finished)
        #expect(!expired.finished)
        for seconds in [0.0, 4, 592, 600, .infinity, .nan] {
            #expect(WatchRecord(video: sample, seconds: seconds, watchedAt: now).resumeAt == 0)
        }
        let records = (0..<115).map {
            WatchRecord(video: .init(id: String(format: "sample%05d", $0), title: "Video"), seconds: 11, watchedAt: now)
        }
        #expect(WatchRecord.retained(records).count == 115)
    }

    @Test func watchHistorySearchPreservesDatesAndConsecutiveClips() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: -5 * 3600))
        let date = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 20)))
        let a = WatchVideo(id: "shortClip01", title: "Snow", creator: "Studio", isShort: true)
        let b = WatchVideo(id: "shortClip02", title: "Ice", isShort: true)
        let c = WatchVideo(id: "shortClip03", title: "Winter", isShort: true)
        let music = WatchVideo(id: "sampleFilm1", title: "Café", handle: "@studio", genre: .music)
        let podcast = WatchVideo(id: "sampleFilm2", title: "Episode", genre: .podcast)
        let rows = [a, b, sample, c, music, podcast].enumerated().map {
            WatchRecord(video: $0.element, seconds: 30, watchedAt: date.addingTimeInterval(3 - Double($0.offset)))
        }
        func groups(_ filter: WatchHistoryFilter, _ query: String = "") -> [[WatchFeedBlock]] {
            WatchHistoryDay.group(rows, filter: filter, query: query, calendar: calendar).map(\.blocks)
        }
        #expect(groups(.all) == [[.shorts([a, b]), .video(sample), .shorts([c])], [.video(music), .video(podcast)]])
        #expect(groups(.all, " STUDIO ") == [[.shorts([a])], [.video(music)]])
        #expect(groups(.music, "cafe") == [[.video(music)]])
        #expect(groups(.podcasts) == [[.video(podcast)]])
        #expect(groups(.shorts) == [[.shorts([a, b, c])]])
        #expect(groups(.videos, "snow").isEmpty)
        #expect(groups(.all, "  ") == groups(.all))
    }

    @Test func chaptersAndSponsorSkipsHonorDurationAndCategory() {
        let chapters = [60.0, 20, 20, -1, .nan, 100].map {
            ExtractedChapter(title: nil, startTimeSeconds: $0, endTimeSeconds: nil)
        }
        #expect(WatchTimeline.chapters(chapters, duration: 100).map(\.startTimeSeconds) == [20, 60])
        #expect(WatchTimeline.timeLabel(.infinity) == "0:00")
        #expect(WatchTimeline.timeLabel(3661) == "1:01:01")
        func mark(_ start: Double, _ end: Double, _ category: SponsorBlockCategory = .sponsor,
                  _ action: SponsorBlockServerAction = .skip, duration: Double = 100) -> SponsorBlockSegment {
            .init(segmentID: "segment", category: category, startSeconds: start, endSeconds: end, description: nil,
                  submittedVideoDuration: duration, serverAction: action, votes: 2, isLocked: false)
        }
        let segments = [mark(12, 25), mark(5, 15), mark(14, 30, .intro), mark(15, 34, .sponsor, .mute),
                        mark(2, 90, duration: 80), mark(97, 100.25)]
        var settings = WatchSponsorSettings()
        settings.enabled = true
        func target(_ time: Double, duration: Double = 100) -> Double? {
            let marks = WatchTimeline.markers(segments, duration: duration, settings: settings)
            return WatchTimeline.automaticSkip(at: time, in: marks)?.end
        }
        #expect(target(6) == 25)
        #expect(target(25) == nil)
        #expect(target(98) == 100)
        #expect(target(3) == nil)
        #expect(target(20, duration: 0) == nil)
        settings[.intro].mode = .ask
        #expect(target(6) == 25)
        settings[.intro].mode = .skip
        #expect(target(6) == 30)
        settings[.sponsor].mode = .mark
        #expect(target(6) == nil)
        #expect(target(15) == 30)
        settings[.intro].mode = .off
        #expect(target(15) == nil)
        let checked = WatchTimeline.markers(segments, duration: 100, settings: settings)
        #expect(checked.count == 3)
        #expect(checked.map(\.start) == [5, 12, 97])
        #expect(checked.last?.end == 100)
        #expect(checked.allSatisfy { $0.rule.mode == .mark })
        settings[.highlight].mode = .skip
        #expect(settings[.highlight].mode == .mark)
        #expect(SponsorBlockCategory.highlight.watchModes == [.off, .mark])
        settings[.filler].mode = .ask
        let extra = [
            mark(62, 62, .highlight, .pointOfInterest), mark(59, 59, .highlight, .skip),
            mark(9, 12, .highlight, .pointOfInterest), mark(4, 7, .filler),
            mark(3, .nan, .filler), mark(1, 3, .filler, duration: 0), mark(-1, 2, .filler),
            mark(5, 5, .selfPromotion), mark(0, 100.8), mark(13, 50, .intro)
        ]
        let markers = WatchTimeline.markers(extra, duration: 100, settings: settings)
        #expect(markers.map(\.category) == [.filler, .highlight])
        #expect(markers.first?.contains(4) == true && markers.first?.contains(7) == false)
        #expect(WatchTimeline.automaticSkip(at: 5, in: markers) == nil)
        #expect(!settings.categories.contains(.intro))
        settings.enabled = false
        #expect(settings.categories.isEmpty)
        #expect(WatchTimeline.markers(extra, duration: 100, settings: settings).isEmpty)
    }

    @MainActor @Test func independentPlaybackDefaultsSurviveReloadWithoutChangingDownloads() throws {
        let name = "WatchPlayerTests.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        let fresh = WatchLibrary(preferences: store, fixture: true)
        #expect(fresh.playback.videoSpeed == 1 && fresh.playback.shortSpeed == 1)
        #expect(!fresh.playback.sponsors.enabled && fresh.canLockSpeed && fresh.showLockNotice)
        #expect(fresh.playback.holdSpeed == 2 && fresh.playback.jump == 10)
        fresh.selectSpeed(1.5, short: false)
        #expect(fresh.speed(short: false) == 1.5 && fresh.speed(short: true) == 1)
        #expect(fresh.playback.videoSpeed == 1)
        store.set(1.25, forKey: "watch.speed")
        store.set(1.75, forKey: "watch.holdSpeed")
        store.set(true, forKey: "watch.sponsor")
        let library = WatchLibrary(preferences: store, fixture: true)
        #expect(library.playback.shortSpeed == 1.25 && library.playback.videoSpeed == 1.25)
        #expect(library.playback.holdSpeed == 1.75 && library.playback.sponsors.enabled)
        #expect(library.playback.sponsors[.sponsor].mode == .skip && library.playback.sponsors[.filler].mode == .mark)
        library.selectSpeed(1.75, short: true)
        library.selectSpeed(99, short: false)
        #expect(library.speed(short: true) == 1.75 && library.speed(short: false) == 1.25)
        library.playback.shortSpeed = 1.5
        #expect(library.speed(short: true) == 1.5)
        library.playback.shortEnd = .next
        library.playback.jump = 15
        library.playback.seek.diameter = 0
        library.playback.seek.thickness = 6
        library.playback.seek.color = .init(red: 0.1, green: 0.3, blue: 0.4)
        library.playback.sponsors[.filler].color = .init(red: 0.5, green: 0.7, blue: 0)
        library.playback.sponsors[.filler].mode = .ask
        let reloaded = WatchLibrary(preferences: store, fixture: true)
        #expect(reloaded.playback == library.playback)
        #expect(reloaded.playback.shortSpeed == 1.5 && reloaded.playback.videoSpeed == 1.25)
        #expect(reloaded.downloadOutput == WatchDownloadOptions())
        reloaded.playback.seek.thickness = -3
        reloaded.playback.jump = 16
        reloaded.playback.shortSpeed = 99
        let normalized = WatchLibrary(preferences: store, fixture: true)
        #expect(normalized.playback.seek.thickness == 4 && normalized.playback.jump == 10)
        #expect(normalized.playback.shortSpeed == 1 && normalized.playback.videoSpeed == 1.25)
        normalized.playback.sponsors.resetRules()
        #expect(normalized.playback.sponsors[.filler] == .standard(.filler))
        #expect(normalized.playback.sponsors.enabled)
    }

    @MainActor @Test func renderedTrackThicknessIsIndependentOfDotSizeAndPreviewIsFlush() throws {
        func render(bottom: Bool, at position: Double = 50, dragging: Bool = false) throws -> CGImage {
            let style = WatchSeekStyle(diameter: 20, thickness: 4)
            let renderer = ImageRenderer(content:
                WatchSeekTrack(style: style, position: position, duration: 100, compact: bottom, dragging: dragging, bottomAligned: bottom)
                    .frame(width: 100, height: 40).background(Color.black)
            )
            renderer.scale = 1
            return try #require(renderer.cgImage)
        }
        func sample(_ image: CGImage, _ x: Int, _ y: Int) throws -> Data {
            let pixel = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
            return try #require(UIImage(cgImage: pixel).pngData())
        }
        let player = try render(bottom: false)
        let background = try sample(player, 15, 1)
        let played = try sample(player, 15, 20)
        #expect(played != background)
        #expect(try sample(player, 15, 14) == background)
        #expect(try sample(player, 50, 14) == played)
        for bottom in [false, true] {
            for dragging in [false, true] {
                // Sample fully opaque pixels outside the antialiased circumference.
                let y = bottom ? (dragging ? 31 : 33) : (dragging ? 12 : 14)
                let left = try render(bottom: bottom, at: 0, dragging: dragging)
                let right = try render(bottom: bottom, at: 100, dragging: dragging)
                #expect(try sample(left, 16, y) == played)
                #expect(try sample(right, 83, y) == played)
                #expect(try sample(left, 0, y) == background)
                #expect(try sample(right, 99, y) == background)
            }
        }
        let preview = try render(bottom: true)
        #expect(try sample(preview, 15, 39) == played)
        #expect(try sample(preview, 15, 37) == background)
        #expect(try sample(preview, 50, 34) == played)

        func thumbnail(position: Double, duration: Double) throws -> CGImage {
            let renderer = ImageRenderer(content:
                Color.black.frame(width: 300, height: 40)
                    .overlay(alignment: .bottom) {
                        WatchSavedProgress(seconds: position, duration: duration, color: .red)
                    }
            )
            renderer.scale = 1
            return try #require(renderer.cgImage)
        }
        let saved = try thumbnail(position: 88, duration: 596)
        let filled = try sample(saved, 0, 39)
        #expect(filled != background)
        #expect(try sample(saved, 43, 37) == filled)
        #expect(try sample(saved, 43, 36) == background)
        #expect(try sample(saved, 45, 39) != filled)
        let long = try thumbnail(position: 88, duration: 86_400)
        #expect(try sample(long, 1, 39) == filled)
        #expect(try sample(long, 2, 39) != filled)
        #expect(try sample(thumbnail(position: 0, duration: 596), 0, 39) == background)
    }

    #if DEBUG
    @MainActor @Test func previewControlsDoNotChangePositionOrCarrySoundToTheNextVideo() {
        let playback = YouTubePlayback()
        playback.showFixture(duration: 55, start: 13, speed: 1, hold: 2, muted: true, captions: true)
        playback.playPause()
        playback.setMuted(false)
        playback.setCaptions(false)
        #expect(!playback.muted && playback.captions == false)
        playback.setCaptions(true)
        #expect(!playback.muted && playback.captions == true)
        #expect(playback.position == 13 && playback.playing)
        let next = YouTubePlayback()
        next.showFixture(duration: 80, start: 0, speed: 1, hold: 2, muted: true)
        next.setCaptions(true)
        #expect(next.captions == nil && next.muted)
        playback.setMuted(true)
        #expect(playback.muted && playback.position == 13)
    }

    #endif

    @MainActor @Test func shortsArePortraitAndForegroundOnlyEvenWhenUnmuted() throws {
        let stream = WatchStream(url: try #require(URL(string: "https://media.googlevideo.com/videoplayback")),
                                 height: 1080, hls: true, availableAt: nil)
        for mode: YouTubePlayback.Presentation in [.short, .movie, .preview] {
            let item = AVPlayerItem(asset: AVMutableComposition())
            let player = AVPlayer(playerItem: item)
            mode.configure(player, source: stream)
            #expect(player.isMuted == (mode == .preview))
            #expect(player.allowsExternalPlayback == (mode == .movie))
            if mode != .movie {
                #expect(player.audiovisualBackgroundPlaybackPolicy == .pauses)
                #expect(item.preferredForwardBufferDuration == 6)
            }
            switch mode {
            case .short: #expect(item.preferredMaximumResolution == CGSize(width: 1080, height: 1920))
            case .movie: #expect(item.preferredMaximumResolution == .zero)
            case .preview: #expect(item.preferredMaximumResolution.height == 480)
            }
        }
    }

    @Test func nativeCaptionsMustMatchTheVideoAndSeekWithoutRetainingThePreviousLine() throws {
        let prefix = "https://www.youtube.com/api/timedtext?v=\(sample.id)&fmt=vtt"
        var stream = WatchStream(url: try #require(URL(string: "https://media.googlevideo.com/videoplayback")),
                                 height: 360, hls: false, availableAt: nil, captionURL: URL(string: prefix))
        #expect(stream.valid(for: sample.id))
        #expect(!stream.valid(for: "anotherfilm"))
        for invalid in [prefix + "&v=\(sample.id)", prefix + "&fmt=vtt", prefix + "&tlang=fr",
                        prefix.replacingOccurrences(of: "youtube.com", with: "example.invalid"),
                        prefix.replacingOccurrences(of: "/api/timedtext", with: "/watch")] {
            stream.captionURL = URL(string: invalid)
            #expect(!stream.valid(for: sample.id))
        }
        let text = """
        WEBVTT

        00:00:01.000 --> 00:00:02.500
        <b>First line</b>

        00:01:28.000 --> 00:01:31.000
        Second line

        """
        let track = try #require(WatchCaptions(data: Data(text.utf8)))
        #expect(track.text(at: 88) == "Second line")
        #expect(track.text(at: 2) == "First line")
        #expect(track.text(at: 2.5) == nil)
        #expect(track.text(at: 0) == nil && track.text(at: 91) == nil && track.text(at: .nan) == nil)
        #expect(WatchCaptions(data: Data("<html>no video</html>".utf8)) == nil)
    }

    #if DEBUG
    @MainActor @Test func holdingRestoresTheSelectedSpeedEvenWhenPausedDuringAHold() {
        let playback = YouTubePlayback()
        #expect(YouTubePlayback.origin("com.local.illucet")?.absoluteString == "https://com.local.illucet")
        #expect(YouTubePlayback.origin("domain.invalid/unsafe") == nil)
        playback.showFixture(duration: 100, start: 3, speed: 1.25, hold: 2)
        playback.playPause()
        playback.hold(true)
        playback.hold(true)
        #expect(playback.rate == 2)
        playback.hold(false)
        #expect(playback.rate == 1.25)
        playback.holdRate = 1.75
        playback.hold(true)
        #expect(playback.rate == 1.75)
        playback.pause()
        #expect(!playback.held && !playback.playing && playback.rate == 1.25)
        playback.seek(300)
        #expect(playback.position == 100)
        playback.seek(.nan)
        #expect(playback.position == 100)
        playback.seek(-1)
        #expect(playback.position == 0)
    }

    #endif

    @Test func signedFeedUsesReturnedPlaylistsAndRejectsUnrelatedChannels() async throws {
        let owner = "UC0123456789012345678901"
        let service = YouTubeAPI { request in
            let url = try #require(request.url)
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
            #expect(url.host == "www.googleapis.com")
            let payload: String
            switch url.lastPathComponent {
            case "subscriptions":
                #expect(items.contains(.init(name: "mine", value: "true")))
                #expect(items.contains(.init(name: "pageToken", value: "cursor")))
                payload = #"{"items":[{"snippet":{"resourceId":{"channelId":"\#(owner)"}}}],"nextPageToken":"next"}"#
            case "channels":
                #expect(items.contains(.init(name: "id", value: owner)))
                payload = #"{"items":[{"id":"\#(owner)","contentDetails":{"relatedPlaylists":{"uploads":"returned-playlist"}}}]}"#
            case "playlistItems":
                #expect(items.contains(.init(name: "playlistId", value: "returned-playlist")))
                payload = """
                {"items":[
                {"snippet":{"title":"Older","videoOwnerChannelId":"\(owner)"},"contentDetails":{"videoId":"sampleFilm1","videoPublishedAt":"2026-12-01T00:00:00Z"}},
                {"snippet":{"title":"Unrelated","videoOwnerChannelId":"other"},"contentDetails":{"videoId":"sampleFilm2","videoPublishedAt":"2026-12-04T00:00:00Z"}},
                {"snippet":{"title":"Newer","videoOwnerChannelId":"\(owner)"},"contentDetails":{"videoId":"sampleFilm3","videoPublishedAt":"2026-12-02T00:00:00Z"}}]}
                """
            default: throw YouTubeError.denied
            }
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return .init(response: response, data: Data(payload.utf8))
        }
        let page = try await service.subscriptions(token: "fixture", page: "cursor")
        #expect(page.videos.map(\.title) == ["Newer", "Older"])
        #expect(page.next == "next")
    }

    @Test func missingChannelPlaylistsDoNotHideOtherSubscriptionsOrMaskGrantFailures() async throws {
        let owner = "UC0123456789012345678901"
        let missing = "UC0123456789012345678902"
        func service(status: Int, reason: String) -> YouTubeAPI {
            YouTubeAPI { request in
                let url = try #require(request.url)
                var code = 200
                let body: String
                switch url.lastPathComponent {
                case "subscriptions":
                    body = """
                    {"items":[{"snippet":{"resourceId":{"channelId":"\(owner)"}}},
                              {"snippet":{"resourceId":{"channelId":"\(missing)"}}}],"nextPageToken":"next"}
                    """
                case "channels":
                    body = """
                    {"items":[{"id":"\(owner)","contentDetails":{"relatedPlaylists":{"uploads":"open"}}},
                              {"id":"\(missing)","contentDetails":{"relatedPlaylists":{"uploads":"missing"}}}]}
                    """
                case "playlistItems":
                    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                    if query.contains(.init(name: "playlistId", value: "missing")) {
                        code = status
                        body = #"{"error":{"errors":[{"reason":"\#(reason)"}]}}"#
                    } else {
                        body = """
                        {"items":[{"snippet":{"title":"Available","videoOwnerChannelId":"\(owner)"},
                        "contentDetails":{"videoId":"sampleFilm1","videoPublishedAt":"2026-12-01T00:00:00Z"}}]}
                        """
                    }
                default: throw YouTubeError.invalidResponse
                }
                let response = try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
                return .init(response: response, data: Data(body.utf8))
            }
        }
        for (code, reason) in [(403, "playlistItemsNotAccessible"), (404, "playlistNotFound")] {
            let page = try await service(status: code, reason: reason).subscriptions(token: "fixture", page: nil)
            #expect(page.videos.map(\.title) == ["Available"])
            #expect(page.next == "next")
        }
        for (reason, expected) in [("quotaExceeded", YouTubeError.quota), ("insufficientPermissions", .denied)] {
            await #expect(throws: expected) {
                _ = try await service(status: 403, reason: reason).subscriptions(token: "fixture", page: nil)
            }
        }
    }
}

extension WatchTests {
    @Test func discoveryAlternatesFilmsAndGroupsOfFourAndRespectsLocalChoices() throws {
        let films = (0..<16).map { WatchVideo(id: String(format: "sample%05d", $0), title: "Film \($0)") }
        let vertical = (0..<10).map { WatchVideo(id: String(format: "shorts%05d", $0), title: "Clip \($0)", isShort: true) }
        let groups = WatchFeed.blocks(films + vertical, requireFour: true)
        #expect(groups.count == films.count + 2)
        #expect(groups[0] == .video(films[0]))
        #expect(groups[1] == .video(films[1]))
        #expect(groups[2] == .shorts(Array(vertical.prefix(4))))
        #expect(groups[6] == .shorts(Array(vertical[4..<8])))
        #expect(WatchFeed.blocks(vertical, requireFour: false).last == .shorts(Array(vertical.suffix(2))))
        let first = WatchFeed(topic: nil, round: 0, history: [])
        let rows = first.mix(groups: [films], subscriptions: [films[0]], shorts: vertical, excluding: [], hideFinished: false)
        let pinned = first.mix(groups: [films], subscriptions: [films[0]], shorts: vertical,
                               excluding: [], hideFinished: false, keepingFirst: films[2].id)
        #expect(pinned.first == films[2] && Set(pinned.map(\.id)) == Set(rows.map(\.id)))
        let excluded = first.mix(groups: [films], subscriptions: [], shorts: [], excluding: [films[2].id],
                                 hideFinished: false, keepingFirst: films[2].id)
        #expect(!excluded.contains(films[2]))
        #expect(rows.count == 22)
        #expect(Set(rows.map(\.id)).count == rows.count)
        let refreshed = WatchFeed(topic: nil, round: 1, history: [], previous: Set(rows.map(\.id)))
        let second = refreshed.mix(groups: [films], subscriptions: [], shorts: vertical, excluding: [], hideFinished: false)
        #expect(second.first != rows.first)
        #expect(second.first(where: \.isShort) != rows.first(where: \.isShort))
        let firstChanged = try #require(second.first)
        #expect(!Set(rows.map(\.id)).contains(firstChanged.id))
        #expect(!first.mix(groups: [films], subscriptions: [], shorts: [], excluding: [films[0].id], hideFinished: false).contains(films[0]))
        var previous = sample
        previous.topic = WatchTopic.nature.rawValue
        let watched = WatchRecord(video: previous, seconds: 596, watchedAt: .now)
        let personalized = WatchFeed(topic: nil, round: 0, history: [watched])
        #expect(personalized.topics.first == .nature)
        #expect(personalized.mix(groups: [[previous]], subscriptions: [], shorts: [], excluding: [], hideFinished: true).isEmpty)
        let focused = WatchFeed(topic: nil, round: 3, history: [watched], available: [.art])
        #expect(focused.topics == [.art] && focused.shortsTopic == .art)
        #expect(WatchFeed(topic: .film, round: 5, history: [watched]).topics == [.film])
    }

    @MainActor @Test func longHistoryMigratesSearchesAndFiltersAcrossPagesAndProfiles() throws {
        let name = "LocalHistory." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: name))
        let directory = URL.temporaryDirectory.appending(path: name)
        defer {
            prefs.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        }
        let old = Date.now.addingTimeInterval(-86400 * 800)
        let film = WatchVideo(id: "olderfilm01", title: "Ancient forests", creator: "Coast", duration: 1732)
        let clip = WatchVideo(id: "olderclip01", title: "Old clip", duration: 31, isShort: true, genre: .music)
        var records = (0..<156).map { value in
            let video = WatchVideo(id: String(format: "sample%05d", value), title: "Video \(value)", duration: 300)
            return WatchRecord(video: video, seconds: 20, watchedAt: old.addingTimeInterval(Double(value + 2)))
        }
        records.append(.init(video: film, seconds: 94, watchedAt: old))
        records.append(.init(video: clip, seconds: 31, watchedAt: old))
        prefs.set(try JSONEncoder().encode(records), forKey: "watch.history")
        let library = WatchLibrary(preferences: prefs, fixture: false, historyDirectory: directory)
        #expect(!library.historyUnavailable && prefs.data(forKey: "watch.history") == nil)
        #expect(library.watchedIDs.count == 158 && library.history.count == WatchHistoryStore.pageSize)
        #expect(library.record(film.id)?.resumeAt == 94)
        #expect(library.matchingHistory("FORESTS", filter: .all, limit: 4).map(\.id) == [film.id])
        #expect(library.matchingHistory("coast", filter: .videos, limit: 5).map(\.id) == [film.id])
        #expect(library.matchingHistory("clip", filter: .shorts, limit: 5).map(\.id) == [clip.id])
        #expect(library.matchingHistory("", filter: .music, limit: 5).map(\.id) == [clip.id])
        let feed = WatchFeed(topic: nil, round: 0, history: library.history, watched: library.watchedIDs,
                             finished: library.finishedIDs)
        #expect(feed.mix(groups: [[sample]], subscriptions: [film], shorts: [clip],
                         excluding: [], hideFinished: true).map(\.id) == [sample.id, film.id])
        library.earlierWatches()
        library.earlierWatches()
        #expect(!library.hasEarlierWatches && library.history.count == 158)
        library.remember(clip, seconds: 8)
        #expect(library.finishedIDs.contains(clip.id) && library.record(clip.id)?.resumeAt == 8)
        let owner = "UC0123456789012345678901"
        library.selectProfile(channel: owner)
        #expect(library.history.isEmpty && library.watchedIDs.isEmpty && library.finishedIDs.isEmpty)
        library.remember(film, seconds: 240)
        library.selectProfile(channel: "UC0123456789012345678902")
        #expect(library.record(film.id) == nil)
        library.remember(film, seconds: 17)
        library.selectProfile(channel: owner)
        #expect(library.record(film.id)?.resumeAt == 240)
        library.clearHistory()
        library.selectProfile(channel: nil)
        #expect(library.record(film.id)?.resumeAt == 94 && library.finishedIDs.contains(clip.id))
        library.remove(film.id)
        let next = WatchLibrary(preferences: prefs, fixture: false, historyDirectory: directory)
        #expect(next.record(film.id) == nil && next.record(clip.id)?.resumeAt == 8)
        #expect(next.finishedIDs.contains(clip.id) && next.watchedIDs.count == 157)
        next.selectProfile(channel: owner)
        #expect(next.history.isEmpty)
        next.selectProfile(channel: "UC0123456789012345678902")
        #expect(next.record(film.id)?.resumeAt == 17)
    }

    @MainActor @Test func localLibraryRestoresQueuePlaylistsAndFeedbackIndependentlyOfHistory() throws {
        let name = "WatchTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let directory = URL.temporaryDirectory.appending(path: name)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WatchLibrary(preferences: defaults, fixture: false, historyDirectory: directory)
        let channel = "UC0123456789012345678901"
        let film = WatchVideo(id: "sampleFilm1", title: "Sample", duration: 52, channelID: channel)
        store.enqueue(sample)
        store.enqueue(film)
        store.enqueue(film)
        store.enqueue(film, next: true)
        store.toggleSaved(sample)
        store.remember(sample, seconds: 40)
        store.remember(sample, seconds: 54)
        #expect(store.createPlaylist(" ") == nil)
        let playlist = try #require(store.createPlaylist("  Later  ", adding: film))
        store.update(playlist, video: film, add: true)
        store.update(playlist, video: sample, add: true)
        store.block(channel: channel)
        store.hide(sample)
        store.setTopic(.travel, enabled: false)
        let restored = WatchLibrary(preferences: defaults, fixture: false, historyDirectory: directory)
        #expect(restored.queue == [film, sample])
        #expect(restored.saved == [sample])
        #expect(restored.playlists.first?.name == "Later")
        #expect(restored.playlists.first?.videos == [film, sample])
        #expect(restored.record(sample.id)?.resumeAt == 54)
        #expect(!restored.feedback.includes(sample))
        #expect(!restored.feedback.includes(film))
        #expect(!restored.topics.contains(.travel))
        restored.clearHistory()
        defaults.set(false, forKey: "watch.remember")
        restored.remember(sample, seconds: 23)
        #expect(restored.history.isEmpty)
        #expect(restored.isSaved(sample.id))
        #expect(restored.beginDownload(sample.id))
        #expect(!restored.beginDownload(sample.id))
        restored.endDownload(sample.id)
        #expect(restored.downloading.isEmpty)
        restored.dequeue(film)
        restored.update(playlist, video: film, add: false)
        restored.resetFeedback()
        let last = WatchLibrary(preferences: defaults, fixture: false, historyDirectory: directory)
        #expect(last.feedback.includes(sample) && last.feedback.includes(film))
        #expect(last.queue == [sample])
        #expect(last.playlists.first?.videos == [sample])
        last.clearQueue()
        last.deletePlaylist(playlist)
        #expect(last.queue.isEmpty && last.playlists.isEmpty)
    }

    @Test func uploadDaysDoNotShiftToThePreviousYearInNewYork() throws {
        var style = Date.FormatStyle.dateTime.month(.abbreviated).day().year().locale(Locale(identifier: "en_US"))
        style.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        #expect(WatchFormat.uploadDate("2026-01-01T00:00:00Z", format: style) == "Jan 1, 2026")
        #expect(WatchFormat.uploadDate("2026-01-01T03:00:00Z", format: style) == "Dec 31, 2025")
        #expect(WatchFormat.uploadDate("invalid", format: style) == nil)
    }

    @Test func offlineCommentsUseTopLimitsAndKeepOnlyPublicDisplayData() throws {
        var options = WatchOfflineOptions()
        #expect(options.valid && options.top == 25 && options.replies == 3 && !options.includeDislikes)
        let comments = (0..<30).flatMap { index -> [WatchComment] in
            let parent = "top\(index)"
            let row = WatchComment(id: parent, author: "Author", text: "Comment", likes: 3,
                                   publishedAt: "2026-01-02T00:00:00Z", avatarID: "dont-save")
            return [row] + (0..<4).map { WatchComment(id: parent + "_\($0)", parent: parent,
                author: "Viewer", text: "Reply", likes: 2) }
        }
        var video = sample
        video.publishedAt = "2026-01-01T00:00:00Z"
        let page = WatchDetails(video: video, likes: 342, description: "Example", comments: comments)
        let result = WatchOfflineSnapshot(videoID: video.id, options: options, page: page, artwork: nil, dislikes: 75)
        #expect(result.comments.count == 100 && result.comments.filter { $0.parent == nil }.count == 25)
        #expect(result.comments.allSatisfy { $0.avatarID == nil && $0.publishedAt == nil })
        #expect(result.likes == 342 && result.comments.last?.likes == 2 && result.dislikes == nil)
        #expect(result.publishedAt == video.publishedAt)
        options.top = 0
        options.description = false
        options.thumbnail = false
        options.includeDislikes = true
        let none = WatchOfflineSnapshot(videoID: sample.id, options: options, page: page, artwork: Data([5]), dislikes: 75)
        #expect(none.comments.isEmpty && none.artwork == nil && none.description == nil && none.dislikes == 75)
        let wrong = WatchOfflineSnapshot(videoID: "otherVideo1", options: options, page: page, artwork: nil)
        #expect(wrong.comments.isEmpty && wrong.likes == nil)
        let response = Data(#"{"id":"YE7VzlLtp-4","dislikes":120,"deleted":false}"#.utf8)
        #expect(WatchDislikes.decode(response, id: sample.id) == 120)
        #expect(WatchDislikes.decode(response, id: "otherVideo1") == nil)
        #expect(WatchDislikes.decode(Data(#"{"id":"YE7VzlLtp-4","dislikes":-1}"#.utf8), id: sample.id) == nil)
    }

    @MainActor @Test func offlineFeedOnlyListsCompletedResolvableMediaOnce() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let resolver = SavedOutputResolver(documentsURL: root.appending(path: "Documents"))
        try FileManager.default.createDirectory(at: resolver.downloadsURL, withIntermediateDirectories: true)
        let url = resolver.downloadsURL.appending(path: "test.mp4")
        try Data([1, 2, 3]).write(to: url)
        var job = DeveloperFixtures.failedThumbnailOnlyJob
        job.configuration = .standard
        job.configuration.destination = .appDocuments
        job.outputURL = url
        job.outputReferences = resolver.references(for: [url])
        job.state = .failed
        #expect(WatchDownloadFile.available([HistoryRecord(job: job)], resolver: resolver).isEmpty)
        job.state = .completed
        let record = HistoryRecord(job: job)
        let files = WatchDownloadFile.available([record, record], resolver: resolver)
        #expect(files.count == 1 && files.first?.id == job.id)
        try FileManager.default.removeItem(at: url)
        #expect(WatchDownloadFile.available([record], resolver: resolver).isEmpty)
    }

    @MainActor @Test func watchFileCutsAreOptInAndQueueDoesNotRepeatInSuggestions() throws {
        let name = "WatchQueue." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let library = WatchLibrary(preferences: defaults, fixture: true)
        var main = DownloadConfiguration.standard
        main.sponsorBlock = .init(isEnabled: true, selectedCategories: [.intro])
        #expect(!library.downloadConfiguration(using: main).effectiveSponsorBlock.isEnabled)
        library.setDownloadOutput(nil)
        #expect(!library.downloadConfiguration(using: main).effectiveSponsorBlock.isEnabled)
        library.playback.sponsors[.selfPromotion].mode = .skip
        library.playback.sponsors[.sponsor].mode = .ask
        library.removeSkippedSegments = true
        let cuts = library.downloadConfiguration(using: main).effectiveSponsorBlock
        #expect(cuts.isEnabled && cuts.selectedCategories == [.selfPromotion])
        #expect(cuts.action(for: .selfPromotion) == .remove && cuts.action(for: .intro) == .keep)
        #expect(main.sponsorBlock.selectedCategories == [.intro])
        #expect(WatchLibrary(preferences: defaults, fixture: true).removeSkippedSegments)
        let other = WatchVideo(id: "otherVideo1", title: "Next")
        library.enqueue(other)
        library.enqueue(sample, next: true)
        #expect(library.queue.first?.id == sample.id)
        #expect(library.recommendations([sample, other], excluding: "sampleFilm1").isEmpty)
        library.dequeue(other)
        #expect(library.recommendations([sample, other], excluding: "sampleFilm1") == [other])
        #expect(!WatchArtwork.validPoster(status: 404, width: 480, height: 360))
        #expect(!WatchArtwork.validPoster(status: 200, width: 120, height: 90))
        #expect(WatchArtwork.validPoster(status: 200, width: 320, height: 180))
    }

    @MainActor @Test func watchDownloadOutputPersistsOnlyFormatPreferences() throws {
        let name = "WatchDownloads." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let library = WatchLibrary(preferences: defaults, fixture: false)
        #expect(library.downloadOutput == WatchDownloadOptions())
        var output = AppSettings.defaults.configuration()
        output.maximumResolution = 1080
        output.container = .mp4
        output.selectedVideoFormatID = "camera-specific"
        output.thumbnailID = "thumbnail"
        output.accountID = UUID()
        defaults.set(try JSONEncoder().encode(output), forKey: "watch.downloadOutput")
        let restored = WatchLibrary(preferences: defaults, fixture: false)
        let options = try #require(restored.downloadOutput)
        let saved = options.configuration(using: output)
        #expect(saved.maximumResolution == 1080 && saved.container == .mp4)
        #expect(saved.accountID == nil && saved.enginePreferences == nil)
        #expect(saved.selectedVideoFormatID == nil && saved.thumbnailID == nil)
        for format in WatchDownloadOptions.formats {
            let choice = WatchDownloadOptions(container: format, maximumResolution: 1440)
            restored.setDownloadOutput(choice)
            let next = WatchLibrary(preferences: defaults, fixture: false)
            #expect(next.downloadOutput == choice)
            var main = output
            main.destination = .photos
            main.frameRate = .fps24
            let value = choice.configuration(using: main)
            #expect(value.container == format && value.frameRate == .preserve)
            #expect(value.mode == (choice.audioOnly ? .audioOnly : .videoAndAudio))
            #expect(value.maximumResolution == (choice.audioOnly ? nil : 1440))
            #expect(value.destination == .appDocuments)
            let data = try #require(defaults.data(forKey: "watch.downloadOutput"))
            let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(Set(fields.keys) == ["container", "maximumResolution"])
        }
        restored.setDownloadOutput(nil)
        #expect(WatchLibrary(preferences: defaults, fixture: false).downloadOutput == nil)
    }

    @MainActor @Test func aPlayingPreviewCanOnlyHandOffItsOwnSourceOnce() throws {
        let navigation = WatchPresentation()
        let now = ContinuousClock.now
        let stream = WatchStream(url: try #require(URL(string: "https://cdn.googlevideo.com/media")),
                                 height: 720, hls: true, availableAt: nil)
        navigation.stagePreview(stream, for: sample.id, now: now)
        #expect(navigation.takePreview(for: sample.id, now: now)?.source.height == 720)
        #expect(navigation.takePreview(for: sample.id, now: now) == nil)
        navigation.stagePreview(stream, for: sample.id, now: now)
        #expect(navigation.takePreview(for: "NhM-Y89s8yo", now: now) == nil)
        #expect(navigation.takePreview(for: sample.id, now: now) == nil)
        navigation.stagePreview(stream, for: sample.id, now: now)
        #expect(navigation.takePreview(for: sample.id, now: now.advanced(by: .seconds(46))) == nil)
        navigation.stagePreview(stream, for: sample.id, now: now)
        navigation.clear()
        #expect(navigation.takePreview(for: sample.id, now: now) == nil)
        var unrelated = stream
        unrelated.captionURL = URL(string: "https://www.youtube.com/api/timedtext?v=NhM-Y89s8yo&fmt=vtt")
        navigation.stagePreview(unrelated, for: sample.id, now: now)
        #expect(navigation.takePreview(for: sample.id, now: now) == nil)
    }

    @MainActor @Test func replayIsBoundedToTheExactMovieAndDiscussion() async throws {
        let buffer = WatchPlaybackBuffer()
        let stream = WatchStream(url: try #require(URL(string: "https://cdn.googlevideo.com/media")),
                                 height: 720, hls: true, availableAt: nil)
        let start = WatchPlaybackStart(id: sample.id, sources: [stream], summary: WatchDetails(video: sample, commentsAvailable: false))
        var calls = 0
        for _ in 0..<2 {
            let loaded = await buffer.resolve(sample.id) { calls += 1; return start }
            #expect(loaded?.id == sample.id)
        }
        #expect(calls == 1)
        let page = WatchVideoPage()
        page.begin(sample)
        page.received(start.summary, for: sample.id)
        #expect(page.loading && page.value?.video.id == sample.id)
        #expect(page.waitingForInitialDiscussion)
        page.received(WatchDetails(video: sample), for: sample.id)
        #expect(!page.waitingForInitialDiscussion)
        let other = WatchVideo(id: "NhM-Y89s8yo", title: "Short", isShort: true)
        page.begin(other)
        page.received(start.summary, for: sample.id)
        #expect(page.value == nil)
        buffer.discussion(WatchDetails(video: other))
        #expect(buffer.recent(sample.id)?.summary?.commentsAvailable == false)
        buffer.discussion(WatchDetails(video: sample, likes: 24))
        #expect(buffer.recent(sample.id)?.summary?.likes == 24)
        let mismatch = await buffer.resolve(other.id) { start }
        #expect(mismatch == nil)
        #expect(buffer.recent(sample.id, now: .now.advanced(by: .seconds(91))) == nil)
        let empty = await buffer.resolve(sample.id) { WatchPlaybackStart(id: sample.id, sources: []) }
        #expect(empty == nil && buffer.recent(sample.id) == nil)
        _ = await buffer.resolve(sample.id) { start }
        buffer.clear()
        #expect(buffer.recent(sample.id) == nil)
    }

    @MainActor @Test func openingAnUnfinishedPreviewSharesItsPendingRequest() async throws {
        let buffer = WatchPlaybackBuffer()
        let stream = WatchStream(url: try #require(URL(string: "https://cdn.googlevideo.com/media")),
                                 height: 720, hls: true, availableAt: nil)
        let start = WatchPlaybackStart(id: sample.id, sources: [stream])
        var ready = false
        let preview = Task {
            await buffer.resolve(sample.id) {
                ready = true
                try await Task.sleep(for: .milliseconds(50))
                return start
            }
        }
        while !ready { await Task.yield() }
        await buffer.prepareVisible(sample.id) {
            Issue.record("A visible card preempted active playback")
            return start
        }
        preview.cancel()
        let movie = await buffer.resolve(sample.id) {
            Issue.record("A second request was started for the same video")
            return start
        }
        #expect(movie?.id == sample.id)
        let stale = await preview.value
        #expect(stale == nil)
        buffer.discard(sample.id)
        #expect(buffer.recent(sample.id) == nil)
    }

    @Test func preparationOnlyConsidersVisibleMoviesAndPrioritizesTheActivePreview() {
        var candidates = WatchPreviewCandidates()
        let rows = [sample, WatchVideo(id: "NhM-Y89s8yo", title: "Short", isShort: true),
                    WatchVideo(id: "otherVideo1", title: "Next"), WatchVideo(id: "otherVideo2", title: "Last")]
        for item in rows { candidates.show(item.id, visible: true) }
        #expect(candidates.preparationOrder(in: rows, first: rows[3].id, skipping: { _ in false }) == [rows[3].id, sample.id])
        #expect(candidates.preparationOrder(in: rows, first: rows[3].id, columns: 3, skipping: { _ in false }) ==
                [rows[3].id, sample.id, rows[2].id])
        candidates.show(sample.id, visible: false)
        candidates.skip(rows[2].id)
        #expect(candidates.preparationOrder(in: rows, first: nil, skipping: { _ in false }) == [rows[3].id])
        #expect(candidates.preparationOrder(in: rows, first: nil, skipping: { _ in true }).isEmpty)
    }

    @Test func artistPhotoAndChannelStayTogetherWhenAWatchPageCreditsADistributor() {
        var artist = sample
        artist.creator = "Artist"
        artist.channelID = "UC0123456789012345678901"
        artist.avatarID = "PublicArtistPhoto"
        var uploader = sample
        uploader.creator = "Music distributor"
        uploader.channelID = "UC0123456789012345678902"
        uploader.views = 128
        let refreshed = WatchDetails(video: uploader).enriched(artist)
        #expect(refreshed.channelID == artist.channelID && refreshed.avatarID == artist.avatarID)
        #expect(refreshed.creator == artist.creator && refreshed.views == 128)
        uploader.channelID = artist.channelID
        uploader.avatarID = "OtherPicture"
        #expect(WatchDetails(video: uploader).enriched(artist).avatarID == artist.avatarID)
    }

    @Test func unavailablePreviewLeavesThePosterAndTriesTheNextVisibleMovie() {
        var candidates = WatchPreviewCandidates()
        let short = WatchVideo(id: "NhM-Y89s8yo", title: "Vertical", isShort: true)
        let next = WatchVideo(id: "test1234567", title: "Next")
        let rows = [short, sample, next]
        func target() -> String? { candidates.target(in: rows, skipping: { _ in false }) }
        #expect(target() == nil)
        for row in rows { candidates.show(row.id, visible: true) }
        #expect(target() == sample.id)
        candidates.skip(sample.id)
        #expect(target() == next.id)
        candidates.skip(next.id)
        #expect(target() == nil)
        candidates.show(sample.id, visible: false)
        candidates.skip(sample.id)
        candidates.show(sample.id, visible: true)
        #expect(target() == sample.id)
        #expect(candidates.target(in: rows, skipping: { $0.id == sample.id }) == nil)
    }

    @Test func previewRespectsMeteredOfflineAndConstrainedPaths() {
        let wifi = NetworkPathSnapshot(isSatisfied: true, interface: .wifi, isExpensive: false, isConstrained: false)
        let data = NetworkPathSnapshot(isSatisfied: true, interface: .cellular, isExpensive: true, isConstrained: false)
        let restricted = NetworkPathSnapshot(isSatisfied: true, interface: .wifi, isExpensive: false, isConstrained: true)
        #expect(!WatchPreviewMode.off.allows(wifi))
        #expect(WatchPreviewMode.wifi.allows(wifi))
        #expect(!WatchPreviewMode.wifi.allows(data))
        #expect(WatchPreviewMode.all.allows(data))
        for mode in WatchPreviewMode.allCases {
            #expect(!mode.allows(.unavailable))
            #expect(!mode.allows(restricted))
        }
    }

    @Test func picturesAndRepliesMustBelongToThePublicResult() throws {
        let image = "https://yt3.googleusercontent.com/ytc/ABC0123-aBc=s88-c-k-c0x00ffffff-no-rj"
        let id = try #require(WatchPicture.identifier(image))
        #expect(WatchPicture.url(id)?.host == "yt3.ggpht.com")
        #expect(WatchPicture.identifier(image + "?token=bad") == nil)
        #expect(WatchPicture.url("private/../invalid") == nil)
        let root = WatchComment(id: "one", author: "Studio", text: "Public")
        let reply = WatchComment(id: "two", parent: "one", author: "Viewer", text: "Thanks")
        var value = WatchDetails(video: sample, comments: [root, reply])
        #expect(value.valid(for: sample.id, expanded: false))
        #expect(value.threads == [root] && value.replies(to: "one") == [reply])
        #expect(!value.valid(for: "sampleFilm1", expanded: false))
        value.comments = [reply]
        #expect(!value.valid(for: sample.id, expanded: false))
        value.comments = [root, root]
        #expect(!value.valid(for: sample.id, expanded: false))
        var short = sample
        short.isShort = true
        short.portrait = "oar2"
        short.avatarID = id
        let enriched = value.enriched(short)
        #expect(enriched.identifiedShort && enriched.avatarID == id)
        #expect(enriched.thumbnails.first?.lastPathComponent == "oar2.jpg")
        #expect(enriched.thumbnails.allSatisfy { $0.query == nil })
    }
}

private actor WatchServiceFixture {
    static let owner = "UC0123456789012345678901"
    static let target = "UC0123456789012345678902"
    static let video = "YE7VzlLtp-4"
    var actions = [String]()
    var subscribed = false
    var switchChannel = false
    var wrongReceipt = false
    var grantsActions = true
    func changeOwner() { switchChannel = true }
    func mismatch() { wrongReceipt = true }
    func denyActions() { grantsActions = false }

    func respond(_ request: URLRequest) throws -> YouTubeReply {
        let url = try #require(request.url)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let owner = Self.owner, target = Self.target
        let video = wrongReceipt ? "sampleFilm1" : Self.video
        let subscription = #"{"id":"subId=","snippet":{"channelId":"\#(owner)","resourceId":{"channelId":"\#(target)"}}}"#
        let playlistItem = #"{"snippet":{"playlistId":"PL_test","resourceId":{"videoId":"\#(video)"},"title":"Film","videoOwnerChannelId":"\#(target)"}}"#
        func reply(_ body: String, _ status: Int = 200) -> YouTubeReply {
            .init(response: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, data: Data(body.utf8))
        }
        func parameter(_ name: String) -> String? { query.first { $0.name == name }?.value }
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        if url.host == "oauth2.googleapis.com", url.lastPathComponent == "token" {
            let scope = YouTubePurpose.watch.scopes(actions: grantsActions).joined(separator: " ")
            return reply(#"{"access_token":"test-grant","refresh_token":"renew-test","expires_in":3600,"scope":"\#(scope)"}"#)
        }
        #expect(url.host == "www.googleapis.com")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-grant")
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        switch (request.httpMethod, url.lastPathComponent) {
        case ("GET", "channels"):
            #expect(parameter("mine") == "true")
            if parameter("part") == "snippet,contentDetails" {
                return reply(#"""
                {"items":[{"id":"\#(switchChannel ? target : owner)",
                "snippet":{"title":"My channel","customUrl":"@filmlab","thumbnails":{
                "medium":{"url":"https://yt3.googleusercontent.com/Example987654=s240-c-k-c0x00ffffff-no-rj"}}},
                "contentDetails":{"relatedPlaylists":{"likes":"LLTest"}}}]}
                """#)
            }
            return reply(#"{"items":[{"id":"\#(switchChannel ? target : owner)","snippet":{"title":"My channel"}}]}"#)
        case ("GET", "getRating"):
            #expect(parameter("id") == Self.video)
            return reply(#"{"items":[{"videoId":"\#(video)","rating":"like"}]}"#)
        case ("POST", "rate"):
            #expect(parameter("id") == Self.video)
            #expect(body.isEmpty)
            actions.append("rating-" + (parameter("rating") ?? ""))
            return reply("", 204)
        case ("GET", "subscriptions"):
            #expect(parameter("mine") == "true")
            #expect(parameter("forChannelId") == target)
            return reply(#"{"items":[\#(subscribed ? subscription : "")]}"#)
        case ("POST", "subscriptions"):
            #expect(body.contains(target) && body.contains("youtube#channel"))
            actions.append("subscribe")
            subscribed = true
            return reply(subscription)
        case ("DELETE", "subscriptions"):
            #expect(parameter("id") == "subId=")
            actions.append("unsubscribe")
            subscribed = false
            return reply("", 204)
        case ("GET", "playlists"):
            #expect(parameter("mine") == "true")
            #expect(parameter("part") == "snippet,status")
            return reply(#"""
            {"items":[{"id":"PL_test","snippet":{"channelId":"\#(owner)","title":"Private test",
            "thumbnails":{"medium":{"url":"https://i.ytimg.com/vi/YE7VzlLtp-4/mqdefault.jpg"}}},
            "status":{"privacyStatus":"unlisted","podcastStatus":"enabled"}},
            {"id":"Other","snippet":{"channelId":"\#(target)","title":"Other"}}]}
            """#)
        case ("GET", "playlistItems"):
            #expect(parameter("playlistId") == "PL_test")
            return reply(#"{"items":[\#(playlistItem),{"snippet":{"playlistId":"other","resourceId":{"videoId":"sampleFilm1"},"title":"Ignored"}}]}"#)
        case ("POST", "commentThreads"):
            let json = try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]
            let snippet = json?["snippet"] as? [String: Any]
            let comment = snippet?["topLevelComment"] as? [String: [String: String]]
            #expect(snippet?["videoId"] as? String == Self.video)
            #expect(comment?["snippet"]?["textOriginal"] == "Hello")
            actions.append("comment")
            return reply(#"{"id":"fixture","snippet":{"videoId":"\#(Self.video)"}}"#)
        case ("POST", "playlistItems"):
            #expect(body.contains("PL_test") && body.contains("youtube#video") && body.contains(Self.video))
            actions.append("playlist")
            return reply(playlistItem)
        default:
            Issue.record("Unexpected YouTube request")
            throw YouTubeError.unavailable
        }
    }
}

extension WatchTests {
    @MainActor private func connected(to server: WatchServiceFixture, actions: Bool) async throws -> YouTubeAuthorization {
        let account = YouTubeAuthorization(.watch, api: .init(send: { try await server.respond($0) }), storage: TestGrantStorage())
        let request = try YouTubeOAuthRequest(clientID: "123456-test.apps.googleusercontent.com", purpose: .watch, actions: actions)
        let callback = try #require(URL(string: request.redirect + "?code=test&state=" + request.state))
        try await account.authorize(request, callback: callback)
        return account
    }

    @MainActor @Test func profileUsesOnlyTheWatchOwnerAndKeepsPictureURLsOutOfHistory() async throws {
        let server = WatchServiceFixture()
        let owner = WatchServiceFixture.owner
        let account = try await connected(to: server, actions: false)
        let profile = try await account.watchProfile(owner: owner)
        #expect(profile.channel.id == owner && profile.handle == "@filmlab")
        #expect(profile.picture?.absoluteString == "https://yt3.googleusercontent.com/Example987654=s240-c-k-c0x00ffffff-no-rj")
        #expect(profile.likes?.id == "LLTest" && profile.likes?.valid(for: owner) == true)
        #expect(WatchPicture.source("https://yt3.googleusercontent.com/Example987654?token=private") == nil)
        var video = sample
        video.channelPicture = profile.picture
        let data = try JSONEncoder().encode(WatchRecord(video: video, seconds: 4, watchedAt: .now))
        #expect(!String(decoding: data, as: UTF8.self).contains("googleusercontent"))
        #expect(try JSONDecoder().decode(WatchRecord.self, from: data).video.channelPicture == nil)
        await server.changeOwner()
        await #expect(throws: YouTubeError.invalidResponse) { _ = try await account.watchProfile(owner: owner) }
        #expect(await server.actions.isEmpty)
    }

    @MainActor @Test func actionsAreOptionalAndWritesRecheckTheActiveOwner() async throws {
        let server = WatchServiceFixture()
        let owner = WatchServiceFixture.owner, target = WatchServiceFixture.target
        let passive = try await connected(to: server, actions: false)
        #expect(!passive.allowsActions)
        let lists = try await passive.playlists(owner: owner, pageToken: nil)
        #expect(lists.items.count == 1)
        let list = try #require(lists.items.first)
        #expect(list.picture?.absoluteString == "https://i.ytimg.com/vi/YE7VzlLtp-4/mqdefault.jpg")
        #expect(list.subtitle == "Unlisted · Podcast")
        var untrusted = list.snippet
        untrusted.thumbnails = ["medium": .init(url: "https://not.ytimg.com/vi/YE7VzlLtp-4/mqdefault.jpg?key=secret")]
        #expect(YouTubePlaylist(id: list.id, snippet: untrusted).picture == nil)
        let items = try await passive.playlistItems(list, owner: owner, pageToken: nil)
        #expect(items.items.map(\.id) == [sample.id])
        #expect(items.items.first?.genre == .podcast)
        let currentRating = try await passive.rating(video: sample.id, owner: owner)
        #expect(currentRating == .like)
        await #expect(throws: YouTubeError.denied) { try await passive.postComment("Hello", video: sample.id, owner: owner) }
        await #expect(throws: YouTubeError.denied) { try await passive.rate(.like, video: sample.id, owner: owner) }
        await #expect(throws: YouTubeError.denied) { _ = try await passive.subscribe(to: target, owner: owner) }
        await #expect(throws: YouTubeError.denied) { try await passive.addToPlaylist(list, video: sample.id, owner: owner) }
        let account = try await connected(to: server, actions: true)
        #expect(account.allowsActions)
        #expect(await server.actions.isEmpty)
        for rating: WatchRating in [.like, .dislike, .none] {
            try await account.rate(rating, video: sample.id, owner: owner)
        }
        let id = try await account.subscribe(to: target, owner: owner)
        await #expect(throws: YouTubeError.channelChanged) {
            try await account.unsubscribe("wrong", target: target, owner: owner)
        }
        try await account.unsubscribe(id, target: target, owner: owner)
        try await account.addToPlaylist(list, video: sample.id, owner: owner)
        try await account.postComment(" Hello ", video: sample.id, owner: owner)
        await #expect(throws: YouTubeError.invalidResponse) { try await account.postComment("  ", video: sample.id, owner: owner) }
        await server.changeOwner()
        await #expect(throws: YouTubeError.channelChanged) { try await account.postComment("Hello", video: sample.id, owner: owner) }
        await #expect(throws: YouTubeError.channelChanged) {
            try await account.rate(.like, video: sample.id, owner: owner)
        }
        let received = await server.actions
        #expect(received == ["rating-like", "rating-dislike", "rating-none", "subscribe", "unsubscribe", "playlist", "comment"])
    }

    @MainActor @Test func insufficientGrantAndUnrelatedReceiptsNeverReportSuccess() async throws {
        let server = WatchServiceFixture()
        let account = try await connected(to: server, actions: true)
        let owner = WatchServiceFixture.owner
        let lists = try await account.playlists(owner: owner, pageToken: nil)
        let list = try #require(lists.items.first)
        await server.mismatch()
        await #expect(throws: YouTubeError.invalidResponse) { _ = try await account.rating(video: sample.id, owner: owner) }
        await #expect(throws: YouTubeError.invalidResponse) { try await account.addToPlaylist(list, video: sample.id, owner: owner) }
        #expect(await server.actions == ["playlist"])
        await server.denyActions()
        await #expect(throws: YouTubeError.denied) { _ = try await connected(to: server, actions: true) }
        #expect(!YouTubePurpose.upload.scopes(actions: true).contains(where: { $0.contains("force-ssl") }))
    }
}

extension WatchTests {
    @MainActor @Test("Authorized public Shorts buffer",
        .enabled(if: ProcessInfo.processInfo.environment["ILLUCET_SHORTS_LIVE"] == "1"))
    func authorizedShortsBuffer() async throws {
        let runtime = RuntimeEnvironment()
        var filters = WatchSearchFilters()
        filters.choose(.type, "shorts")
        let page = try await runtime.watchResults("mkbhd", filters: filters, page: 0)
        let clips = Array(page.videos.filter(\.isShort).prefix(3))
        try #require(clips.count == 3)
        let buffer = WatchPlaybackBuffer()
        defer { buffer.clear() }
        for (index, clip) in clips.enumerated() {
            let began = ContinuousClock.now
            await buffer.prepareNext(clip, resumeAt: 0, speed: 2, distance: index + 1) {
                try await runtime.watchPlayback(for: clip.id)
            }
            print("Prepared Short \(index + 1) in \(began.duration(to: .now))")
            if index == 0 {
                let count = await buffer.shortDepth(after: clip.id, speed: 2, since: began)
                print("Automatic depth for this sample at 2x was \(count)")
            }
        }
        #expect(buffer.preparedCount == clips.count)
        try await Task.sleep(for: .seconds(2))
        for clip in clips {
            let source = try #require(buffer.recent(clip.id)?.sources.first)
            let player = try #require(buffer.takeNext(clip.id, source: source))
            defer { player.replaceCurrentItem(with: nil) }
            #expect(player.isMuted && player.rate == 0)
            #expect(player.currentItem?.status == .readyToPlay)
            let seconds = player.currentItem?.loadedTimeRanges.first?.timeRangeValue.duration.seconds ?? 0
            print("Short prepared with \(seconds) seconds buffered")
            #expect(seconds > 0)
            if clip.id == clips.first?.id {
                let start = try #require(buffer.recent(clip.id))
                let epoch = buffer.epoch
                buffer.movingToShort(clips[1].id, fromPrevious: clip.id)
                try #require(buffer.retainShort(start, player: player, choice: false, epoch: epoch))
                #expect(buffer.preparedCount == 2)
                buffer.movingToShort(clip.id, fromPrevious: nil)
                #expect(buffer.previousCaptions(for: clip.id) == false)
                let reuse = try #require(buffer.takeNext(clip.id, source: source))
                #expect(reuse === player && reuse.currentItem?.status == .readyToPlay)
                #expect(reuse.currentItem?.loadedTimeRanges.isEmpty == false)
                #expect(buffer.takeNext(clip.id, source: source) == nil)
                buffer.movingToShort(clips[1].id, fromPrevious: clip.id)
                try #require(buffer.retainShort(start, player: reuse, choice: nil, epoch: epoch))
                buffer.endShorts()
                #expect(reuse.currentItem == nil)
            }
        }
        #expect(buffer.preparedCount == 0)
    }

    @MainActor @Test("Authorized public native stream",
        .enabled(if: ProcessInfo.processInfo.environment["ILLUCET_WATCH_STREAM_LIVE"] == "1"))
    func authorizedWatchStream() async throws {
        let runtime = RuntimeEnvironment()
        let began = ContinuousClock.now
        let start = try await runtime.watchPlayback(for: "YE7VzlLtp-4")
        print("Guest playback lookup took \(began.duration(to: .now)).")
        let sources = start.sources
        #expect(start.summary?.video.id == "YE7VzlLtp-4")
        #expect(start.summary?.comments.isEmpty == true)
        let count = sources.count
        print("Public playback sources: \(count)")
        try #require(count > 0)
        let buffer = WatchPlaybackBuffer()
        // Separate lookup time from a displayable frame. Never log media URLs.
        func measure(_ source: WatchStream, prepared: AVPlayer?, label: String) async throws -> YouTubePlayback {
            let began = ContinuousClock.now
            let playback = YouTubePlayback()
            let layer = AVPlayerLayer(player: prepared)
            layer.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.layer.addSublayer(layer)
            let play = Task { await playback.playNative(source, start: 0, speed: 1, hold: 2, presentation: .preview, prepared: prepared) }
            defer { play.cancel(); layer.removeFromSuperlayer() }
            var displayed = false
            for _ in 0..<1100 {
                try await Task.sleep(for: .milliseconds(20))
                if let native = playback.native {
                    if layer.player !== native { layer.player = native }
                    if !displayed && layer.isReadyForDisplay {
                        print("\(label) first frame after \(began.duration(to: .now)).")
                        displayed = true
                    }
                    if playback.position > 1, playback.hasPlayed, playback.duration > 580 {
                        #expect(native.isMuted)
                        let size = native.currentItem?.presentationSize ?? .zero
                        print("Displayed video dimensions \(Int(size.width)) x \(Int(size.height))")
                        print("Native playback advanced, duration \(Int(playback.duration))s.")
                        if prepared != nil {
                            // Feed in the events a volume change would deliver without
                            // changing system volume. A real track settles asynchronously.
                            for _ in 0..<100 where playback.captions == nil {
                                try await Task.sleep(for: .milliseconds(50))
                            }
                            if playback.captions != nil, let item = native.currentItem {
                                let group = try? await item.asset.loadMediaSelectionGroup(for: .legible)
                                func checkTrack(_ on: Bool) async throws {
                                    #expect(playback.captions == on)
                                    if let group, !group.options.isEmpty {
                                        for _ in 0..<80 {
                                            if (item.currentMediaSelection.selectedMediaOption(in: group) != nil) == on { break }
                                            try await Task.sleep(for: .milliseconds(25))
                                        }
                                        #expect((item.currentMediaSelection.selectedMediaOption(in: group) != nil) == on)
                                    }
                                    try await Task.sleep(for: .milliseconds(150))
                                    #expect(playback.captions == on)
                                }
                                playback.captionVolumeChanged(toZero: true)
                                try await checkTrack(true)
                                playback.captionVolumeChanged(toZero: false)
                                try await checkTrack(false)
                                playback.captionVolumeChanged(toZero: true)
                                try await checkTrack(true)
                                playback.setCaptions(false)
                                playback.captionVolumeChanged(toZero: false)
                                playback.captionVolumeChanged(toZero: true)
                                try await checkTrack(false)
                                print("Checked automatic and manual CC against a public caption track.")
                            } else {
                                print("No caption track available on this stream.")
                            }
                            // The feed relinquishes ownership before disappearing.
                            let navigation = WatchPresentation()
                            navigation.stagePreview(source, for: sample.id, owner: playback)
                            navigation.claimPreview(for: sample.id)
                            let handoff = try #require(navigation.takePreview(for: sample.id))
                            play.cancel()
                            await play.value
                            #expect(handoff.player === native)
                            #expect(handoff.player?.currentItem != nil && native.rate == 0)
                            #expect(navigation.takePreview(for: sample.id) == nil)
                        }
                        break
                    }
                } else if displayed { break }
            }
            play.cancel()
            await play.value
            return playback
        }

        _ = try await measure(sources[0], prepared: nil, label: "Resolved stream")
        await buffer.prepareNext(sample, resumeAt: 0, speed: 2) { start }
        try await Task.sleep(for: .seconds(2))
        var advanced = false
        for source in sources {
            print("Testing \(source.hls ? "HLS" : "progressive") at \(source.height)p")
            let prepared = buffer.takeNext(sample.id, source: source)
            if source.url == sources.first?.url {
                let next = try #require(prepared)
                #expect(next.rate == 0 && next.isMuted && next.currentTime().seconds < 0.1)
                let buffered = next.currentItem?.loadedTimeRanges.first?.timeRangeValue.duration.seconds ?? 0
                print("Next video buffered \(buffered)s while paused.")
            }
            let playback = try await measure(source, prepared: prepared, label: prepared == nil ? "Fallback" : "Preloaded")
            if playback.position > 1 && playback.hasPlayed && playback.duration > 580 {
                advanced = true
                break
            }
        }
        #expect(advanced)
    }

    @MainActor @Test("Authorized Watch download",
        .enabled(if: ProcessInfo.processInfo.environment["ILLUCET_WATCH_DOWNLOAD_LIVE"] == "1"))
    func authorizedWatchDownload() async throws {
        let name = "WatchLive." + UUID().uuidString
        let root = URL.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
        let documents = root.appending(path: "Documents", directoryHint: .isDirectory)
        let temporary = root.appending(path: "Temporary", directoryHint: .isDirectory)
        let support = root.appending(path: "Support", directoryHint: .isDirectory)
        for folder in [documents, temporary, support] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let model = IllucetAppModel(
            persistence: IllucetPersistence(rootURL: support), fixtureModeOverride: false,
            storageManager: StorageManager(documentsURL: documents, temporaryURL: temporary, applicationSupportURL: support),
            exporter: ExportManager(documentsRootURL: documents, shareRootURL: root.appending(path: "Share")),
            streamDownloader: StreamDownloadService(sessionIdentifier: "com.local.illucet." + name))
        defer {
            model.updateTask?.cancel()
            model.batchUpdateTask?.cancel()
            model.saveTask?.cancel()
            model.sponsorBlockPreviewTask?.cancel()
        }
        try await model.waitForShortcutStartup()
        await model.coordinator.resumeForegroundJobs()
        model.watchLibrary = WatchLibrary(preferences: defaults, fixture: false)
        model.settings = .defaults
        var engine = EnginePreferences()
        engine.accountAccess = .guestOnly
        model.settings.engines = engine
        model.settings.sponsorBlock = .disabled
        model.selectedAccountID = nil
        let main = model.settings.configuration()
        model.watchLibrary.setDownloadOutput(WatchDownloadOptions())
        model.selectedTab = .watch
        model.URLText = "unfinished edit"
        try #require(model.preferredAccountID(for: .youtube) == nil && model.watchDownloadPreset.configuration.accountID == nil)
        do {
            try await model.downloadFromWatch(sample)
            let jobs = await model.coordinator.currentJobs()
            try #require(jobs.count == 1)
            var job = try #require(jobs.first)
            try #require(job.videoID == sample.id && job.sourceURL == sample.url)
            #expect(job.configuration.maximumResolution == 1080)
            #expect(job.configuration.accountID == nil)
            #expect(job.configuration.enginePreferences?.accountAccess == .guestOnly)
            #expect(model.URLText == "unfinished edit" && model.selectedTab == .watch)
            #expect(model.settings.configuration() == main)
            let stop = Date.now.addingTimeInterval(360)
            while !job.state.isTerminal && Date.now < stop {
                try await Task.sleep(for: .milliseconds(500))
                let latest = await model.coordinator.currentJob(job.id)
                job = try #require(latest)
            }
            if !job.state.isTerminal { await model.coordinator.cancel(job.id) }
            try #require(job.state == .completed, "Watch download stopped at \(job.state) (\(job.errorCode ?? "no code"))")
            let output = try #require(job.outputURL)
            let probe = try #require(job.outputProbe)
            let resolver = SavedOutputResolver(documentsURL: documents)
            let local = try #require(WatchDownloadFile.available([HistoryRecord(job: job)], resolver: resolver).first)
            let asset = AVURLAsset(url: local.url)
            let playable = try await asset.load(.isPlayable)
            #expect(playable && local.url.isFileURL && local.videoID == sample.id)
            let deadline = Date.now.addingTimeInterval(100)
            var snapshot = await model.watchOffline.read(job.id, videoID: sample.id)
            while snapshot == nil && Date.now < deadline {
                try await Task.sleep(for: .milliseconds(500))
                snapshot = await model.watchOffline.read(job.id, videoID: sample.id)
            }
            let extras = try #require(snapshot)
            let roots = extras.comments.filter { $0.parent == nil }
            print("Saved \(roots.count) top comments and \(extras.comments.count - roots.count) replies.")
            #expect(extras.likes != nil && extras.dislikes == nil)
            #expect(extras.publishedAt != nil && extras.description?.isEmpty == false)
            #expect(extras.artwork?.isEmpty == false)
            #expect((1...25).contains(roots.count))
            #expect(extras.comments.allSatisfy { $0.publishedAt == nil })
            for root in roots {
                #expect(extras.comments.filter { $0.parent == root.id }.count <= 3)
            }
            #expect(!job.configuration.effectiveSponsorBlock.isEnabled)
            #expect(output.standardizedFileURL.path.hasPrefix(documents.standardizedFileURL.path + "/"))
            #expect(output.pathExtension.lowercased() == "mp4")
            #expect(FileManager.default.fileExists(atPath: output.path))
            #expect(probe.videoStreamCount > 0 && probe.audioStreamCount > 0)
            let height = probe.streams.compactMap(\.video?.height).max() ?? 0
            #expect(height > 0 && height <= 1080)
            #expect(probe.streams.contains { $0.codecName == "h264" })
            print("Watch MP4 verified • \(height)p • \(probe.fileSize) bytes • \(probe.streams.compactMap(\.codecName))")
        } catch {
            for job in await model.coordinator.currentJobs() where !job.state.isTerminal {
                await model.coordinator.cancel(job.id)
            }
            await model.runtime.shutdown()
            throw error
        }
        await model.runtime.shutdown()
    }
}

extension WatchTests {
    @MainActor @Test func breaksCountOnlyActiveTimeAndResetOnRelaunch() throws {
        let key = "IllucetBreakTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        var seconds = 0.0
        let timer = WatchBreakSession(preferences: defaults, uptime: { seconds })
        let first = UUID(), second = UUID()
        #expect(!timer.enabled && timer.minutes == 180)
        timer.watching(first, active: true)
        seconds += 9 * 3600
        timer.update()
        #expect(timer.accumulated == 0 && timer.status == .counting)
        timer.enabled = true
        seconds += 2 * 3600
        timer.watching(first, active: false)
        seconds += 20 * 3600
        timer.watching(second, active: true)
        timer.watching(first, active: false)
        seconds += 3599
        timer.update()
        #expect(timer.accumulated == 10799 && !timer.blocksAutoplay)
        seconds += 1
        timer.update()
        #expect(timer.status == .reminder && timer.blocksAutoplay)
        timer.hideRecommendations()
        #expect(timer.status == .hidden && timer.blocksAutoplay)
        timer.restart()
        #expect(timer.status == .counting && timer.accumulated == 0)
        timer.mode = .hideRecommendations
        timer.minutes = 30
        seconds += 1800
        timer.update()
        #expect(timer.status == .hidden && timer.blocksAutoplay)
        let relaunched = WatchBreakSession(preferences: defaults, uptime: { seconds })
        #expect(relaunched.enabled && relaunched.minutes == 30 && relaunched.mode == .hideRecommendations)
        #expect(relaunched.accumulated == 0 && !relaunched.blocksAutoplay)
    }

    @MainActor @Test func quietTodayPersistsToCalendarMidnightAndCanBeUndone() throws {
        let key = "IllucetBreakTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        var date = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1)))
        let tomorrow = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 2)))
        let timer = WatchBreakSession(preferences: defaults, date: { date })
        timer.enabled = true
        timer.quietToday(calendar: calendar)
        #expect(timer.status == .quietUntil(tomorrow))
        date = tomorrow.addingTimeInterval(-1)
        let reopened = WatchBreakSession(preferences: defaults, date: { date })
        #expect(reopened.status == .quietUntil(tomorrow))
        reopened.watching(UUID(), active: true)
        date = tomorrow
        reopened.update()
        #expect(reopened.status == .counting && reopened.accumulated == 0)
        reopened.quietToday(calendar: calendar)
        reopened.enabled = false
        #expect(reopened.status == .counting)
        #expect(defaults.object(forKey: "watch.break.quietUntil") == nil)
    }
}

#if DEBUG
extension WatchTests {
    @MainActor @Test func embeddedMenuSpeedsCarryOverButSamplesAndLockEchoesDoNot() throws {
        let name = "EmbeddedSpeed.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: name))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer {
            store.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: folder)
        }
        let library = WatchLibrary(preferences: store, fixture: true, historyDirectory: folder)
        let player = YouTubePlayback()
        player.useSession(library, short: true)
        player.showFixture(duration: 55, start: 0, speed: 1, hold: 2)
        player.playPause()
        player.receiveEmbeddedRate(1.25, changed: false, firstPlay: false)
        #expect(library.speed(short: true) == 1)
        player.receiveEmbeddedRate(1.5, changed: true, firstPlay: false)
        #expect(library.speed(short: true) == 1.5 && library.speed(short: false) == 1)
        player.startHolding(at: 10)
        player.receiveEmbeddedRate(2, changed: true, firstPlay: false)
        player.finishHolding(at: 110)
        player.receiveEmbeddedRate(2, changed: true, firstPlay: false)
        #expect(library.speedLocked(short: true) && library.baseSpeed(short: true) == 1.5)
        player.receiveEmbeddedRate(1.75, changed: true, firstPlay: false)
        #expect(!library.speedLocked(short: true) && library.speed(short: true) == 1.75)
        #expect(library.playback.shortSpeed == 1)
    }

    @MainActor @Test func speedLockIsReversibleAndNeverPersistsAcrossLaunches() throws {
        let name = "WatchSpeed.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: name))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer {
            store.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: folder)
        }
        let library = WatchLibrary(preferences: store, fixture: true, historyDirectory: folder)
        library.playback.videoSpeed = 1.25
        library.playback.shortSpeed = 1.5
        library.playback.holdSpeed = 2
        func makePlayer(_ short: Bool) -> YouTubePlayback {
            let player = YouTubePlayback()
            player.useSession(library, short: short)
            player.showFixture(duration: 100, start: 12, speed: library.speed(short: short), hold: library.playback.holdSpeed)
            player.playPause()
            return player
        }
        let first = makePlayer(false)
        first.chooseSpeed(1.75)
        let second = makePlayer(false)
        #expect(second.rate == 1.75)
        let short = makePlayer(true)
        #expect(short.rate == 1.5)
        short.chooseSpeed(1)
        second.startHolding(at: 8)
        #expect(second.rate == 2)
        second.moveHold(to: 30)
        #expect(second.speedNotice == nil)
        second.moveHold(to: 165)
        #expect(second.speedNotice?.pending == true && second.speedNotice?.locking == true)
        second.moveHold(to: 126)
        #expect(second.speedNotice == nil)
        second.finishHolding(at: 120)
        #expect(!second.held && second.rate == 1.75 && !library.speedLocked(short: false))
        second.startHolding(at: 12)
        second.moveHold(to: 120)
        second.finishHolding(at: 118)
        #expect(second.rate == 2 && second.speedNotice?.locking == true && second.speedNotice?.pending == false)
        #expect(library.speedLocked(short: false) && !library.speedLocked(short: true))
        #expect(library.speed(short: true) == 1 && library.baseSpeed(short: false) == 1.75)
        let third = makePlayer(false)
        #expect(third.rate == 2)
        third.startHolding(at: 0)
        third.moveHold(to: 58)
        #expect(third.speedNotice?.locking == false && third.speedNotice?.speed == 1.75)
        third.moveHold(to: 3)
        third.finishHolding(at: 0)
        #expect(library.speedLocked(short: false) && third.rate == 2)
        third.startHolding(at: 14)
        third.finishHolding(at: 65)
        #expect(third.rate == 1.75 && !library.speedLocked(short: false))
        #expect(third.playing && third.position == 12)
        store.set(false, forKey: "watch.speedLock")
        third.startHolding(at: 20)
        third.finishHolding(at: 100)
        #expect(third.rate == 1.75 && third.speedNotice == nil)
        store.set(true, forKey: "watch.speedLock")
        store.set(false, forKey: "watch.speedLockNotice")
        short.startHolding(at: 20)
        short.moveHold(to: 130)
        short.pause()
        short.finishHolding(at: 130)
        #expect(short.rate == 1 && !library.speedLocked(short: true))
        short.startHolding(at: 30)
        short.moveHold(to: 90)
        #expect(short.speedNotice == nil)
        short.finishHolding(at: 95)
        #expect(short.rate == 2 && short.speedNotice == nil && !short.playing)
        #expect(library.speedLocked(short: true) && !library.speedLocked(short: false))
        let relaunched = WatchLibrary(preferences: store, fixture: true, historyDirectory: folder)
        #expect(relaunched.speed(short: true) == 1.5 && relaunched.speed(short: false) == 1.25)
        #expect(!relaunched.speedLocked(short: true))
        short.chooseSpeed(1.25)
        #expect(library.speed(short: true) == 1.25 && !library.speedLocked(short: true))
        #expect(library.playback.shortSpeed == 1.5 && library.playback.videoSpeed == 1.25)
    }
}
#endif

// Keep the first reply pending until one of two views stops waiting for it.
private actor PosterReplies {
    let data: Data
    var paths: [String] = []
    var pending: CheckedContinuation<Int, Never>?
    private var hold = true

    init(data: Data) { self.data = data }
    func holdNext() { hold = true }

    func response(to url: URL) async throws -> (Data, URLResponse) {
        paths.append(url.lastPathComponent)
        var status = 200
        if hold {
            hold = false
            status = await withCheckedContinuation { pending = $0 }
        }
        try Task.checkCancellation()
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        return (data, response)
    }

    func finish(status: Int) {
        pending?.resume(returning: status)
        pending = nil
    }
}
