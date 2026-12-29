import AVFoundation
import Foundation
import SwiftUI
import Testing
@testable import Illucet

struct WatchTests {
    private let sample = WatchVideo(id: "YE7VzlLtp-4", title: "Big Buck Bunny", duration: 596)

    @MainActor @Test func shortShelfOpensBeforeStatsAndOnePageRequestSurvivesSwipes() {
        let clips = (0..<6).map { WatchVideo(id: "shortClip0\($0)", title: "Clip", isShort: true) }
        #expect(!WatchView.hasOpeningShelf([sample] + clips.prefix(3)))
        #expect(WatchView.hasOpeningShelf([sample] + clips.prefix(4)))
        let pages = clips.compactMap { WatchSelection(video: $0, nextShortPage: 4).shortPageToLoad(in: clips) }
        #expect(pages == [4, 4, 4, 4, 4])
        let more = (0..<20).map { WatchVideo(id: String(format: "more%07d", $0), title: "Clip", isShort: true) }
        #expect(WatchSelection(video: more[4]).shortPageToLoad(in: more, lead: 10) == nil)
        #expect(WatchSelection(video: more[5]).shortPageToLoad(in: more, lead: 10) == 0)
        #expect(WatchSelection(video: sample).shortPageToLoad(in: clips) == nil)
    }

    @MainActor @Test func earlyCountsFollowAShortThroughTheTapButNeverAcrossSessions() {
        let buffer = WatchPlaybackBuffer()
        let a = WatchVideo(id: "shortClip01", title: "One", isShort: true)
        let b = WatchVideo(id: "shortClip02", title: "Two", isShort: true)
        let first = buffer.countUpdate(for: a.id), second = buffer.countUpdate(for: b.id)
        first(99, 0)
        let listed = buffer.preparedListing(a)
        #expect(listed.rankingLikes == 99 && listed.listingComments == 0)
        #expect(buffer.preparedListing(b).rankingLikes == nil)
        #expect(buffer.preparedListing(a, now: .now.advanced(by: .seconds(121))).rankingLikes == nil)
        let player = YouTubePlayback(), page = WatchVideoPage()
        page.attach(player, for: b.id)
        page.begin(b)
        buffer.follow(player, short: true, page: page)
        first(22, 10)
        #expect(page.value == nil)
        second(120, nil)
        second(nil, 36)
        #expect(buffer.preparedListing(b).rankingLikes == 120 && buffer.preparedListing(b).listingComments == 36)
        #expect(page.value?.likes == 120 && page.value?.commentCount == 36 && page.loading)
        page.received(WatchDetails(video: b, likes: 123, commentsAvailable: false), for: b.id)
        #expect(page.value?.likes == 123 && page.value?.commentCount == 36)
        buffer.clear()
        first(100, 2)
        second(10, 20)
        #expect(buffer.preparedListing(a).rankingLikes == nil && buffer.preparedListing(b).listingComments == nil)
    }

    @Test func countMessagesAreNumericRequestLocalAndNeverBecomeDiagnostics() async {
        let recorder = PythonEventRecorder()
        let updates = AsyncStream<[Int64?]>.makeStream()
        recorder.observeWatchCounts(12) { _, likes, comments in updates.continuation.yield([likes, comments]) }
        let data = Data(#"{"kind":"watch_counts","payload":{"id":"shortClip01","likes":32,"comments":0}}"#.utf8)
        recorder.record(requestID: 14, data: data)
        recorder.record(requestID: 12, data: Data(#"{"kind":"watch_counts","payload":{"id":"shortClip01","likes":-1,"comments":1.2}}"#.utf8))
        recorder.record(requestID: 12, data: data)
        recorder.observeWatchCounts(12, receive: nil)
        recorder.record(requestID: 12, data: data)
        updates.continuation.finish()
        var seen = [[Int64?]]()
        for await item in updates.stream { seen.append(item) }
        #expect(seen == [[32, 0]])
        #expect(recorder.allEvents.isEmpty)
    }

    @MainActor @Test func shortCountersKeepPublicHistoryAndDeferOnlyUnrequestedCompleteThreads() throws {
        let listing = WatchVideo(id: "shortClip01", title: "Account title", isShort: true,
                                 accountMetadata: true, rankingLikes: 21, listingComments: 0)
        let clip = WatchVideo(id: listing.id, title: "Public title", creator: "Public creator")
        let summary = WatchDetails(video: clip, likes: 30, description: "Public description", commentsAvailable: false)
        let page = WatchVideoPage()
        page.begin(listing)
        page.received(summary, for: listing.id, deferThreads: true)
        let details = try #require(page.value)
        #expect(details.likes == 30 && details.commentCount == 0 && !page.waitingForInitialDiscussion)
        #expect(!details.commentsAvailable && !page.failed && details.description == summary.description)
        let stored = details.historyVideo(for: details.enriched(listing))
        #expect(stored.title == clip.title && stored.creator == clip.creator)
        #expect(stored.accountMetadata != true && stored.identifiedShort)
        page.begin(listing)
        page.received(summary, for: listing.id, deferThreads: false)
        #expect(page.waitingForInitialDiscussion)

        let bare = WatchVideo(id: listing.id, title: "Opening clip", isShort: true)
        page.begin(bare)
        page.received(summary, for: bare.id, deferThreads: true)
        #expect(page.waitingForInitialDiscussion)
        page.supplyShortCounts(.init(id: "shortClip02", title: "Other clip", isShort: true, listingComments: 83))
        #expect(page.value?.commentCount == nil)
        page.supplyShortCounts(listing)
        #expect(page.value?.likes == 30 && page.value?.commentCount == 0 && page.value?.video.title == clip.title)
        #expect(!page.waitingForInitialDiscussion)
        page.begin(listing)
        page.received(nil, for: listing.id, deferThreads: true)
        #expect(!page.waitingForInitialDiscussion && page.value?.likes == 21)
        page.begin(listing)
        page.received(nil, for: listing.id)
        #expect(page.waitingForInitialDiscussion)
    }

    @Test func shortWindowTracksCurrentPageAndOnlyCommitsSettlingPositions() {
        let clips = (0...6).map { WatchVideo(id: "shortClip0\($0)", title: "Clip", isShort: true,
                                              channelID: "UC" + String(format: "%022d", $0)) }
        let selection = WatchSelection(video: clips[2], collection: clips)
        #expect(selection.shortWindow(limit: 3, feedback: .init()) == Array(clips[3...5]))
        #expect(selection.shortWindow(limit: 0, feedback: .init()).isEmpty)
        #expect(selection.shortWindow(limit: 2, feedback: .init(hidden: [clips[3].id])) == Array(clips[4...5]))
        #expect(WatchSelection.landingShort(offset: 500, height: 1000, total: 3) == nil)
        #expect(WatchSelection.landingShort(offset: 571, height: 1000, total: 3) == 1)
        #expect(WatchSelection.landingShort(offset: 2001, height: 1000, total: 3) == 2)
        #expect(WatchSelection.landingShort(offset: 2900, height: 1000, total: 3) == nil)
        #expect(WatchSelection.landingShort(offset: -80, height: 1000, total: 3) == nil)
        #expect(WatchSelection.landingShort(offset: .infinity, height: 1000, total: 3) == nil)
        #expect(WatchSelection.landingShort(offset: .nan, height: 0, total: 3) == nil)
    }

    @Test func homePostersCoverTheOpeningScrollWithoutLoadingTheFullFeed() {
        let movies = (0...8).map { WatchVideo(id: "sampleFilm\($0)", title: "Movie") }
        let clips = (0...7).map { WatchVideo(id: "shortClip0\($0)", title: "Clip", isShort: true) }
        for columns in [1, 2, 3] {
            let lead = 2
            let output = WatchFeed.openingPosters(movies + clips, columns: columns, requireFour: true)
            #expect(output.count == lead + 7)
            #expect(output.prefix(lead) == movies.prefix(lead))
            #expect(output.dropFirst(lead).prefix(4) == clips.prefix(4))
            #expect(output.suffix(3) == movies.dropFirst(lead).prefix(3))
        }
        #expect(WatchFeed.openingPosters(movies + clips.prefix(3), columns: 1, requireFour: true) == Array(movies.prefix(5)))
    }

    @Test(arguments: [1, 2, 3])
    func homeKeepsShelfRhythmAcrossPageBoundaries(columns: Int) throws {
        let movies = (0..<24).map { WatchVideo(id: String(format: "film%07d", $0), title: "Movie") }
        let clips = (0..<27).map { WatchVideo(id: String(format: "clip%07d", $0), title: "Clip", isShort: true) }
        let page = WatchHomeLayout(movies + clips, columns: columns, requireFour: true)
        var filmCount = 0
        var stops = [Int]()
        for (offset, row) in page.ordered.enumerated() {
            if !row.identifiedShort { filmCount += 1 }
            else if offset == 0 || !page.ordered[offset - 1].identifiedShort { stops.append(filmCount) }
        }
        #expect(stops == [2, 7, 12, 17, 22])
        if columns > 1 {
            let waiting = WatchHomeLayout(movies, columns: columns, requireFour: true)
            let loaded = page.groups.filter { !$0.shelf }
            #expect(waiting.groups.map(\.movieColumns) == loaded.map(\.movieColumns))
            #expect(waiting.groups.map(\.items) == loaded.map(\.items))
            #expect(waiting.groups.first?.movieColumns == 2)
            let first = WatchHomeLayout(Array(movies.prefix(1)), columns: columns, requireFour: true)
            #expect(first.groups.first?.movieColumns == 2)
        }
        #expect(page.ordered.filter { !$0.identifiedShort } == movies)
        #expect(page.ordered.filter(\.identifiedShort) == Array(clips.prefix(20)))
        #expect(page.rows.count == movies.count + clips.count)
        let partial = WatchHomeLayout(Array(movies.prefix(9)) + clips, columns: columns, requireFour: true)
        #expect(Array(page.ordered.prefix(partial.ordered.count)) == partial.ordered)
        let scarce = WatchHomeLayout(movies + clips.prefix(7), columns: columns, requireFour: true)
        #expect(scarce.ordered.filter(\.identifiedShort) == Array(clips.prefix(4)))
        #expect(WatchFeed.homeClipCount(movies: 12) == 12)
        #expect(WatchFeed.homeClipCount(movies: 11) == 8)
    }

    @Test func homeWindowFollowsVisibleRowsAndRecoversMissedPagingTriggers() {
        let movies = (0..<12).map { WatchVideo(id: String(format: "film%07d", $0), title: "Movie") }
        let clips = (0..<12).map { WatchVideo(id: String(format: "clip%07d", $0), title: "Clip", isShort: true) }
        let wifi = NetworkPathSnapshot(isSatisfied: true, interface: .wifi, isExpensive: false, isConstrained: false)
        let mobile = NetworkPathSnapshot(isSatisfied: true, interface: .cellular, isExpensive: true, isConstrained: false)
        let limited = NetworkPathSnapshot(isSatisfied: true, interface: .wifi, isExpensive: false, isConstrained: true)
        let phone = WatchHomeLayout(movies + clips, columns: 1, requireFour: true)
        #expect(phone.blocks.count == 15)
        let first = phone.ahead(of: [movies[0].id, movies[1].id], path: wifi)
        #expect(!first.nextPage && first.posters.count == 9)
        #expect(first.posters.prefix(4) == clips.prefix(4))
        #expect(first.posters.dropFirst(4).prefix(3) == movies[2...4])
        let extended = phone.ahead(of: [movies[1].id], path: wifi, openings: 36)
        #expect(extended.nextPage && extended.posters.count == 22)
        let full = phone.ahead(of: [movies[1].id], path: wifi, openings: 12)
        #expect(!full.nextPage && full.posters == Array(extended.posters.prefix(12)))
        #expect(!phone.ahead(of: [movies[1].id], path: mobile, openings: 36).nextPage)
        #expect(!phone.ahead(of: [], path: wifi, openings: 36).nextPage)
        #expect(phone.ahead(of: [movies[6].id], path: wifi).posters.first == clips[4])
        let middle = phone.ahead(of: [clips[4].id], path: wifi)
        #expect(middle.nextPage && middle.posters.first == movies[7])
        #expect(!phone.ahead(of: [movies[6].id], path: mobile).nextPage)
        #expect(phone.ahead(of: [movies[6].id], path: mobile).posters.isEmpty)
        #expect(phone.ahead(of: [movies[11].id], path: mobile).nextPage)
        #expect(phone.ahead(of: [movies[11].id], path: wifi).nextPage)
        #expect(!phone.ahead(of: [movies[11].id], path: limited).nextPage)
        #expect(!phone.ahead(of: [movies[11].id], path: .unavailable).nextPage)
        #expect(!phone.ahead(of: [sample.id], path: wifi).nextPage)
        let partial = WatchHomeLayout(movies + clips.prefix(3), columns: 1, requireFour: true)
        #expect(partial.ahead(of: [movies[1].id], path: wifi).posters == Array(movies[2...7]))
        for width in [1, 2, 3] {
            let sparse = WatchHomeLayout(movies + clips.prefix(4), columns: width, requireFour: true)
            #expect(sparse.ahead(of: [clips[0].id], path: wifi).missingShelf == 8)
            #expect(sparse.ahead(of: [movies[6].id], path: wifi).missingShelf == 12)
            #expect(sparse.ahead(of: [clips[0].id], path: limited).missingShelf == 0)
            #expect(sparse.ahead(of: [clips[0].id], path: mobile).missingShelf == 0)
            let replenished = WatchHomeLayout(movies + clips.prefix(8), columns: width, requireFour: true)
            #expect(replenished.ahead(of: [clips[0].id], path: wifi).missingShelf == 0)
        }
        for columns in [2, 3] {
            let tablet = WatchHomeLayout(movies + clips, columns: columns, requireFour: true)
            let posters = tablet.ahead(of: [movies[0].id], path: wifi).posters
            #expect(posters.filter(\.identifiedShort) == Array(clips.prefix(4)))
            #expect(posters.count <= 10)
            #expect(tablet.ahead(of: [movies[7].id], path: wifi).nextPage)
            #expect(tablet.ahead(of: [movies[11].id], path: wifi).nextPage)
        }
    }

    @MainActor @Test func homeTopicReuseIsBoundedAndFreshByQueryPageAndKind() async throws {
        let cache = WatchHomeTopics()
        let start = ContinuousClock.now
        var calls = 0
        func load(_ query: String = "art", page: Int = 0, shorts: Bool = false, age: Int = 0) async throws -> [WatchVideo] {
            try await cache.rows(query, page: page, shorts: shorts, now: start.advanced(by: .seconds(age))) {
                calls += 1
                return [WatchVideo(id: "sampleFilm1", title: "Result \(calls)", isShort: shorts)]
            }
        }
        let first = try await load()
        #expect(try await load() == first)
        #expect(try await load(page: 1) != first)
        #expect(try await load(shorts: true) != first)
        #expect(try await load("science") != first)
        #expect(calls == 4)
        #expect(try await load(age: 120) != first)
        cache.clear()
        _ = try await load()
        #expect(calls == 6)
        for i in 0..<20 { _ = try await load("query \(i)") }
        _ = try await load()
        #expect(calls == 27)
    }

    @MainActor @Test func openingQueriesOverlapWithoutChangingRankingOrLosingTheOtherTopic() async throws {
        let topics = WatchHomeTopics()
        var started = Set<String>()
        var results = [Int]()
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        try await topics.listings(["a", "b", "c", "d", "e"], page: 0, shorts: false) { query in
            started.insert(query)
            if query == "a" {
                while !started.contains("b"), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
                #expect(started == ["a", "b"])
            }
            if query == "c" { throw URLError(.timedOut) }
            return [WatchVideo(id: "shortClip01", title: query)]
        } receive: { index, _ in results.append(index) }
        #expect(results == [0, 1, 3, 4])
        #expect(started.count == 5)
    }

    @MainActor @Test func homeAndShortsCanShareAnOpeningQueryEvenIfOneTabLeaves() async throws {
        let cache = WatchHomeTopics()
        let (began, signal) = AsyncStream<Void>.makeStream()
        let (wait, finish) = AsyncStream<Void>.makeStream()
        let result = WatchVideo(id: "shortClip01", title: "Space experiment", isShort: true)
        var requests = 0
        func fetch() async throws -> [WatchVideo] {
            try await cache.rows("science", page: 0, shorts: true) {
                requests += 1
                signal.finish()
                for await _ in wait {}
                try Task.checkCancellation()
                return [result]
            }
        }
        let home = Task { try await fetch() }
        for await _ in began {}
        let (joining, joined) = AsyncStream<Void>.makeStream()
        let shorts = Task { @MainActor in
            joined.finish()
            return try await fetch()
        }
        for await _ in joining {}
        home.cancel()
        finish.finish()
        let clips = try await shorts.value
        #expect(clips == [result] && requests == 1)
        await #expect(throws: CancellationError.self) { try await home.value }
        #expect(try await fetch() == clips && requests == 1)
    }

    @MainActor @Test func homeCountersPublishBeforeChannelPicturesWithoutChangingRank() async throws {
        let clips = (0..<4).map { WatchVideo(id: "shortClip0\($0)", title: "Clip", isShort: true) }
        var updated = clips[1]
        updated.listingComments = 0
        updated.rankingLikes = 42
        var displayed = [WatchVideo]()
        let final = try await WatchBrowser.illustrate(clips, enriched: [clips[2], updated]) { counted in
            displayed = counted
        } pictures: { batch in
            #expect(displayed.map(\.id) == clips.map(\.id))
            #expect(displayed[1].listingComments == 0 && displayed[1].rankingLikes == 42)
            #expect(displayed[1].avatarID == nil)
            var pictured = batch[1]
            pictured.avatarID = "ChannelPicture"
            return [pictured]
        }
        #expect(final.map(\.id) == clips.map(\.id))
        #expect(final[1].avatarID == "ChannelPicture" && final[1].rankingLikes == 42)
        do {
            _ = try await WatchBrowser.illustrate(clips, enriched: [updated]) { _ in
                throw CancellationError()
            } pictures: { _ in
                Issue.record("A superseded Home request should stop before channel pictures")
                return []
            }
            Issue.record("Superseded result was published")
        } catch is CancellationError {}
    }

    @MainActor @Test func firstHomeShelfStartsAllSixPostersBeforeDistantCards() async {
        actor Gate {
            var paths: [String] = []
            private var paused = true
            private var held = [CheckedContinuation<Void, Never>]()

            func visit(_ url: URL) async {
                paths.append(url.path)
                if paused { await withCheckedContinuation { held.append($0) } }
            }

            func release() -> [String] {
                paused = false
                for wait in held { wait.resume() }
                held.removeAll()
                return paths
            }
        }
        let gate = Gate()
        let data = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 180)).jpegData(withCompressionQuality: 0.8) {
            UIColor.blue.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
        }
        let loader = WatchArtworkLoader { url in
            await gate.visit(url)
            return (data, try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
        let rows = (0..<7).map { WatchVideo(id: "homePoster\($0)", title: "Card", isShort: (2..<6).contains($0)) }
        let task = Task { await loader.prefetch(rows, visibleCount: 6) }
        for _ in 0..<200 where await gate.paths.count < 6 { try? await Task.sleep(for: .milliseconds(5)) }
        let first = await gate.release()
        #expect(first.count == 6)
        for row in rows.prefix(6) { #expect(first.contains { $0.contains(row.id) }) }
        await task.value
        #expect(await gate.paths.contains { $0.contains(rows[6].id) })
        for row in rows { #expect(loader.cached(WatchArtworkLoader.key(for: row)) != nil) }
    }

    @MainActor @Test func movingHomeWindowKeepsOverlappingPosterRequests() async throws {
        let data = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 180)).jpegData(withCompressionQuality: 0.8) {
            UIColor.orange.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
        }
        let replies = PosterReplies(data: data)
        let loader = WatchArtworkLoader { try await replies.response(to: $0) }
        let window = WatchArtworkLoader.Window()
        let first = Task { await loader.prefetch([sample], in: window) }
        defer { window.cancel(); first.cancel() }
        for _ in 0..<200 where await replies.pending == nil { try await Task.sleep(for: .milliseconds(5)) }
        try #require(await replies.pending != nil)
        first.cancel()
        let movie = WatchVideo(id: "sampleFilm1", title: "Movie")
        let next = Task { await loader.prefetch([sample, movie, movie], in: window) }
        for _ in 0..<100 where await replies.paths.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        await replies.finish(status: 200)
        await first.value
        await next.value
        #expect(await replies.paths.count == 2)
        #expect(loader.cached(WatchArtworkLoader.key(for: sample)) != nil)
        #expect(loader.cached(WatchArtworkLoader.key(for: movie)) != nil)
    }

    @MainActor @Test func subscriptionsRetainLoadedPagesAndRejectUnrelatedResponses() {
        let state = WatchEngagement()
        let a = WatchSubscription(id: "UC0123456789012345678901", subscriptionID: "s1", title: "A", picture: nil)
        let b = WatchSubscription(id: "UC0123456789012345678902", subscriptionID: "s2", title: "B", picture: nil)
        state.receiveChannels(([a], "more"), after: nil)
        state.receiveChannels(([a, b], "next"), after: "more")
        state.receiveChannels(([a], nil), after: "more")
        #expect(state.directory?.rows.map(\.id) == [a.id, b.id])
        #expect(state.directory?.next == "next")
        state.subscription(nil, for: a.id)
        #expect(state.directory?.rows.map(\.id) == [b.id])
        state.refreshDirectoryOnReturn()
        #expect(state.directoryNeedsRefresh)
        state.receiveChannels(([b], nil), after: nil)
        #expect(!state.directoryNeedsRefresh && state.directory?.next == nil)
        #expect(WatchEngagement().directory == nil)
    }

    @MainActor @Test func homeSurvivesSearchWithMetadataAndRespectsProfileAndMemoryChanges() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = IllucetAppModel(persistence: IllucetPersistence(rootURL: root), fixtureModeOverride: true)
        defer { model.saveTask?.cancel(); model.sponsorBlockPreviewTask?.cancel() }
        try await model.waitForShortcutStartup()
        let browser = WatchBrowser()
        let home = WatchBrowseRequest(section: .discover, search: "", topic: nil, shorts: true,
                                      personalized: true, hideFinished: false, owner: nil)
        await browser.load(home, model: model)
        let items = browser.results(for: home)
        try #require(!items.isEmpty)
        var search = home
        search.search = "Blender"
        let refresh = browser.requestPage(home, model: model)
        #expect(browser.requestPage(home, model: model, next: true, automatic: true) == refresh)
        browser.stopPagingAhead()
        #expect(!refresh.isCancelled)
        browser.suspendBrowsing()
        await refresh.value
        #expect(refresh.isCancelled)
        #expect(!browser.loading && !browser.refreshing)
        #expect(browser.results(for: home) == items)
        await browser.load(search, model: model)
        #expect(!browser.isOpening(home))
        #expect(browser.results(for: home) == items)
        var other = home
        other.owner = "UC0123456789012345678901"
        #expect(browser.results(for: other).isEmpty)
        await browser.load(home, model: model)
        #expect(browser.results(for: home) == items)
        await browser.load(search, model: model)
        browser.releaseHome()
        #expect(browser.results(for: home).isEmpty)
        #expect(browser.isOpening(home))
        var movies = home
        movies.shorts = false
        await browser.load(movies, model: model)
        #expect(browser.results(for: movies).map(\.id) == items.filter { !$0.identifiedShort }.map(\.id))
        let pending = browser.requestPage(movies, model: model, next: true, automatic: true)
        #expect(browser.requestPage(movies, model: model, next: true, automatic: true) == pending)
        browser.stopPagingAhead()
        #expect(pending.isCancelled)
        await pending.value
        #expect(browser.results(for: home).isEmpty)
    }

    @MainActor @Test func missingChannelArtReservesOnlyANeutralCircle() throws {
        // Render the actual avatar, including the interval before the first
        // request finishes. Compare to an empty system gray disk in both themes.
        for scheme in [ColorScheme.dark, .light] {
            let size: CGFloat = 37
            let expected = ImageRenderer(content: Color(uiColor: .systemGray5)
                .frame(width: size, height: size).clipShape(Circle()).environment(\.colorScheme, scheme))
            let pixels = try #require(expected.uiImage?.pngData())
            for token: String? in [nil, "PendingChannelArt"] {
                let view = WatchAvatar(avatarID: token, size: size).environment(\.colorScheme, scheme)
                let result = try #require(ImageRenderer(content: view).uiImage)
                #expect(result.size == CGSize(width: size, height: size))
                #expect(result.pngData() == pixels)
            }
        }
    }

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
        await loader.prefetch([sample, sample])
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

    @MainActor @Test func scrollingBackThroughSubscriptionsAndHomeReusesArtWithoutRequests() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: CGSize(width: 640, height: 360), format: format)
            .jpegData(withCompressionQuality: 0.8) {
                UIColor.orange.setFill()
                $0.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
            }
        let replies = PosterReplies(data: data, hold: false)
        let loader = WatchArtworkLoader { try await replies.response(to: $0) }
        let firstChannel = "UC0123456789012345678901"
        let portraits = (0..<180).compactMap { WatchPicture.url("ChannelPicture\($0)") }
        let posters = (0..<100).map {
            WatchVideo(id: String(format: "feed%07d", $0), title: "Fixture \($0)",
                       avatarID: "ChannelPicture\($0)")
        }
        #expect(portraits.count == 180)
        for (index, url) in portraits.enumerated() {
            let image = await loader.avatar(url, channelID: index == 0 ? firstChannel : nil)
            try #require(image != nil)
        }
        await loader.prefetch(posters)
        #expect(await replies.paths.count == 280)
        // Far larger than either decoded image cache. Scroll back through all
        // rows and ask for the same avatars from the other thumbnail host.
        for url in portraits.reversed() {
            let alternate = try #require(URL(string: url.absoluteString.replacingOccurrences(
                of: "yt3.ggpht.com", with: "yt3.googleusercontent.com")))
            try #require(loader.cachedAvatar(alternate) != nil)
            _ = await loader.avatar(alternate)
        }
        for video in posters.reversed() {
            try #require(loader.cached(WatchArtworkLoader.key(for: video)) != nil)
            _ = await loader.image(for: video)
        }
        let replacement = try #require(WatchPicture.url("UpdatedPicture"))
        #expect(loader.cachedAvatar(replacement, channelID: firstChannel) != nil)
        #expect(loader.cachedAvatar(replacement, channelID: "UC0123456789012345678902") == nil)
        #expect(await replies.paths.count == 280)
        loader.releaseMemory()
        #expect(loader.avatarURL(for: firstChannel) == nil)
        #expect(loader.cachedAvatar(portraits[0]) == nil)
        #expect(loader.cached(WatchArtworkLoader.key(for: posters[0])) == nil)
        #expect(await loader.image(for: posters[0]) != nil)
        #expect(await replies.paths.count == 281)
    }

    @MainActor @Test func activeMovieSurvivesPressureWhileOldPicturesAndPagesAreReleased() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 180), format: format)
            .jpegData(withCompressionQuality: 0.8) {
                UIColor.blue.setFill()
                $0.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
            }
        let replies = PosterReplies(data: data, hold: false)
        let loader = WatchArtworkLoader { try await replies.response(to: $0) }
        var movie = sample
        movie.channelID = "UC0123456789012345678901"
        movie.avatarID = "MyMovieIcon"
        movie.views = 7820
        let icon = try #require(WatchPicture.url(movie.avatarID))
        var current = loader.retainMovie(movie)
        let other = WatchVideo(id: "sampleFilm1", title: "Second")
        let short = WatchVideo(id: "shortClip07", title: "Short", isShort: true)
        #expect(loader.retainMovie(short) == nil)
        #expect(await loader.image(for: movie) != nil)
        #expect(await loader.avatar(icon, channelID: movie.channelID) != nil)
        #expect(await loader.image(for: other) != nil)
        let discussions = WatchDiscussionCache()
        let playback = YouTubePlayback()
        let page = WatchVideoPage()
        page.attach(playback, for: movie.id, discussions: discussions)
        page.begin(movie)
        page.received(WatchDetails(video: movie, likes: 352, commentCount: 14, description: "Keep this",
                                   commentsAvailable: false), for: movie.id)
        page.received(WatchDetails(video: sample, commentsAvailable: true), for: movie.id)
        _ = discussions.store(WatchDetails(video: short, likes: 7))
        let count = await replies.paths.count
        discussions.clear()
        loader.releaseMemory()
        page.begin(movie)
        #expect(discussions.cached(short.id) == nil)
        #expect(page.value?.video.views == 7820 && page.value?.video.title == sample.title)
        #expect(page.value?.likes == 352 && page.value?.description == "Keep this" && page.value?.commentCount == 14)
        #expect(current?.poster != nil && current?.avatar != nil)
        #expect(loader.cached(WatchArtworkLoader.key(for: other)) == nil)
        #expect(loader.avatarURL(for: movie.channelID) == icon)
        #expect(await loader.image(for: movie) != nil)
        #expect(await loader.avatar(icon, channelID: movie.channelID) != nil)
        #expect(await replies.paths.count == count)
        current = loader.retainMovie(other)
        page.begin(other)
        #expect(page.value == nil)
        #expect(loader.cached(WatchArtworkLoader.key(for: movie)) == nil)
        #expect(loader.cachedAvatar(icon, channelID: movie.channelID) == nil)
        #expect(current?.avatar == nil && current?.poster == nil)
    }

    @MainActor @Test func playingPageExtendsItsPreparedTopThreadsOnceAndNeverClearsThemOnError() async throws {
        let cache = WatchDiscussionCache(available: { 2_048 * 1_048_576 })
        let page = WatchVideoPage()
        let playback = YouTubePlayback()
        let rows = (0..<36).map { WatchComment(id: "row\($0)", author: "Someone", text: "Post \($0)") }
        let start = WatchDetails(video: sample, likes: 287, commentCount: 300,
                                 comments: Array(rows.prefix(24)), hasMoreTop: true)
        let first = try #require(cache.store(start))
        page.attach(playback, for: sample.id, discussions: cache)
        page.begin(sample)
        let anchor = try #require(page.nextTop)
        #expect(anchor == "row23")
        let extra = WatchTopPage(id: sample.id, afterTop: anchor, comments: Array(rows.suffix(12)))
        let extended = try #require(extra.appending(to: start))
        #expect(cache.store(extended) == nil)
        #expect(WatchTopPage(id: "anotherfilm", afterTop: anchor, comments: []).appending(to: start) == nil)
        #expect(WatchTopPage(id: sample.id, afterTop: "wrong", comments: []).appending(to: start) == nil)
        #expect(WatchTopPage(id: sample.id, afterTop: anchor, comments: Array(rows.suffix(13))).appending(to: start) == nil)
        #expect(WatchTopPage(id: sample.id, afterTop: anchor, comments: [rows[1], rows[24], rows[24]])
            .appending(to: start)?.comments.count == 25)
        await page.readAhead(sample.id, after: anchor) { throw YouTubeError.unavailable }
        #expect(page.value == start && !page.loading && !page.failed)
        var requests = 0
        await page.readAhead(sample.id, after: anchor) { requests += 1; return extra }
        #expect(requests == 0 && page.value == start)
        page.begin(sample)
        let started = AsyncStream<Void>.makeStream()
        let held = AsyncStream<Void>.makeStream()
        let cancelled = Task {
            await page.readAhead(sample.id, after: anchor) {
                started.continuation.finish()
                for await _ in held.stream { break }
                return extra
            }
            started.continuation.finish()
        }
        for await _ in started.stream { break }
        cancelled.cancel()
        held.continuation.finish()
        await cancelled.value
        #expect(page.value == start && !page.loading)
        await page.readAhead(sample.id, after: anchor) {
            requests += 1
            #expect(page.value == start && !page.loading)
            await page.readAhead(sample.id, after: anchor) { requests += 1; return extra }
            return extra
        }
        await page.readAhead(sample.id, after: anchor) { requests += 1; return extra }
        #expect(requests == 1 && page.nextTop == nil)
        #expect(page.value?.comments == rows && page.value?.likes == 287)
        #expect(cache.cached(sample.id)?.page.comments == rows && page.pictures === first.pictures)
        #expect(cache.cached(sample.id)?.refreshAfter == first.refreshAfter)
        page.begin(sample)
        #expect(page.value?.comments == rows && page.nextTop == nil)

        let other = WatchVideo(id: "anotherfilm", title: "Different")
        page.begin(other) // An uninterrupted movie keeps its live page across a repeated begin.
        cache.store(start)
        page.begin(sample)
        try #require(page.nextTop == anchor)
        await page.readAhead(sample.id, after: anchor) {
            page.didPost(to: sample.id)
            return extra
        }
        #expect(page.value == start && cache.cached(sample.id) == nil)
        cache.store(start)
        page.begin(sample)
        try #require(page.nextTop == anchor)
        await page.readAhead(sample.id, after: anchor) {
            page.begin(other)
            return extra
        }
        #expect(page.value == nil && cache.cached(sample.id)?.page == start)
    }

    @MainActor @Test func discussionPicturesFollowMemoryPressureRatherThanSwipeCount() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: CGSize(width: 96, height: 96), format: format)
            .jpegData(withCompressionQuality: 0.8) {
                UIColor.blue.setFill()
                $0.fill(CGRect(x: 0, y: 0, width: 96, height: 96))
            }
        let replies = PosterReplies(data: data, hold: false)
        let loader = WatchArtworkLoader { try await replies.response(to: $0) }
        let subscription = try #require(WatchPicture.url("SubscribedChannel"))
        _ = await loader.avatar(subscription)
        final class Memory { var bytes = 2_048 * 1_048_576 }
        let memory = Memory()
        let cache = WatchDiscussionCache(available: { memory.bytes })
        let rows = (0..<18).map { index in
            let movie = WatchVideo(id: String(format: "film%07d", index), title: "Fixture", isShort: index != 17)
            return WatchDetails(video: movie, comments: [
                WatchComment(id: "post", author: "User", text: "Hello", avatarID: "AvatarUser\(index)"),
                WatchComment(id: "reply", parent: "post", author: "Reply", text: "Thanks", avatarID: "AnotherUser")
            ])
        }
        for row in rows {
            let entry = try #require(cache.store(row))
            await loader.prepareComments(row, pictures: entry.pictures, count: 3)
            cache.trim()
        }
        #expect(await replies.paths.count == 19)
        let first = rows[0].video.id
        let last = rows[17].video.id
        let now = ContinuousClock.now
        let earlier = try #require(cache.cached(first))
        let icon = try #require(WatchPicture.url(earlier.page.comments.first?.avatarID))
        #expect(loader.cachedAvatar(icon) == nil)
        #expect(loader.cachedAvatar(icon, discussion: earlier.pictures) != nil)
        #expect(cache.cached(first, now: now.advanced(by: .seconds(121))) == nil)
        #expect(cache.cached(first, allowStale: true, now: now.advanced(by: .seconds(121))) != nil)
        for row in rows.reversed() {
            let entry = try #require(cache.cached(row.video.id))
            await loader.prepareComments(row, pictures: entry.pictures, count: 3)
        }
        #expect(await replies.paths.count == 19)
        _ = cache.cached(last)
        memory.bytes = 202 * 1_048_576
        cache.trim()
        #expect(cache.cached(last) != nil && cache.cached(first) != nil)
        #expect(cache.cached(rows[10].video.id) == nil)
        memory.bytes = 110 * 1_048_576
        cache.trim()
        #expect(cache.cached(last) == nil && cache.cached(first) == nil)
        #expect(loader.cachedAvatar(icon, discussion: earlier.pictures) == nil)
        #expect(loader.cachedAvatar(subscription) != nil)
        #expect(!WatchMemory.canPrepare(bytes: memory.bytes))
        memory.bytes = 2_048 * 1_048_576
        #expect(cache.store(rows[0]) != nil)
        cache.clear()
        #expect(cache.cached(first) == nil)
    }

    @MainActor @Test func pagingDoesNotCancelThePlayingPreviewDiscussion() async throws {
        let cache = WatchDiscussionCache(available: { 1_024 * 1_048_576 })
        let sample = self.sample
        let started = AsyncStream<Void>.makeStream()
        let first = Task {
            await cache.prepare(sample.id) {
                started.continuation.finish()
                try await Task.sleep(for: .milliseconds(400))
                return WatchDetails(video: sample, commentCount: 7)
            }
        }
        for await _ in started.stream { break }
        first.cancel()
        let afterPaging = await cache.prepare(sample.id) {
            Issue.record("A tail page should adopt the current preview request")
            return WatchDetails(video: sample)
        }
        _ = await first.value
        #expect(afterPaging?.page.commentCount == 7)
        #expect(cache.cached(sample.id)?.page.commentCount == 7)
    }

    @MainActor @Test func preparedDiscussionIsSharedAndUnavailablePagesAreRetried() async throws {
        let cache = WatchDiscussionCache(available: { 1_024 * 1_048_576 })
        let sample = self.sample
        let started = AsyncStream<Void>.makeStream()
        var requests = 0
        let job = Task {
            await cache.prepare(sample.id) {
                requests += 1
                started.continuation.finish()
                try await Task.sleep(for: .milliseconds(60))
                return WatchDetails(video: sample, commentCount: 3)
            }
        }
        for await _ in started.stream { break }
        job.cancel()
        let loaded = try await cache.load(sample.id) {
            requests += 1
            return WatchDetails(video: sample)
        }
        _ = await job.value
        #expect(requests == 1 && loaded.page.commentCount == 3)
        let page = WatchVideoPage()
        let playback = YouTubePlayback()
        page.attach(playback, for: sample.id, discussions: cache)
        page.begin(sample)
        page.received(WatchDetails(video: sample, commentsAvailable: false), for: sample.id)
        #expect(!page.loading && page.value == loaded.page && page.pictures === loaded.pictures)
        page.didPost(to: "anotherID11")
        #expect(cache.cached(sample.id) != nil)
        page.didPost(to: sample.id)
        #expect(cache.cached(sample.id) == nil)
        let stale = try await cache.load(sample.id) { WatchDetails(video: sample, commentsAvailable: false) }
        #expect(!stale.page.commentsAvailable && cache.cached(sample.id) == nil)
        let wrong = await cache.prepare("sampleFilm1") { WatchDetails(video: sample) }
        #expect(wrong == nil && cache.cached(sample.id) == nil)
        let other = try await cache.load(sample.id) { WatchDetails(video: sample, commentCount: 4) }
        #expect(other.page.commentCount == 4)
        let copy = try await cache.load(sample.id) { throw YouTubeError.unavailable }
        #expect(copy.pictures === other.pictures)
    }

    @MainActor @Test func lateCountersCannotFinishAnActiveShortDiscussion() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = IllucetAppModel(persistence: IllucetPersistence(rootURL: root), fixtureModeOverride: true)
        defer { model.saveTask?.cancel(); model.sponsorBlockPreviewTask?.cancel() }
        try await model.waitForShortcutStartup()
        let cache = WatchDiscussionCache(available: { 1_024 * 1_048_576 })
        let clip = WatchVideo(id: "shortClip01", title: "First clip", isShort: true)
        let started = AsyncStream<Void>.makeStream()
        let gate = AsyncStream<Void>.makeStream()
        let warming = Task {
            await cache.prepare(clip.id) {
                started.continuation.finish()
                for await _ in gate.stream { break }
                return WatchDetails(video: clip, comments: [
                    WatchComment(id: "first", author: "Viewer", text: "Ready")
                ])
            }
        }
        for await _ in started.stream { break }
        let page = WatchVideoPage()
        let player = YouTubePlayback()
        page.attach(player, for: clip.id, discussions: cache)
        page.begin(clip)
        page.received(.init(video: clip, likes: 17, commentsAvailable: false), for: clip.id, deferThreads: true)
        let tapped = AsyncStream<Void>.makeStream()
        let reading = Task {
            tapped.continuation.finish()
            await page.load(clip, model: model)
        }
        for await _ in tapped.stream { break }
        #expect(page.waitingForInitialDiscussion)
        page.supplyPublicCounts(for: clip.id, likes: nil, comments: 1)
        #expect(page.value?.commentCount == 1 && page.value?.likes == 17)
        #expect(page.waitingForInitialDiscussion)
        page.received(.init(video: clip, likes: 17, commentsAvailable: false), for: clip.id, deferThreads: true)
        #expect(page.waitingForInitialDiscussion)
        gate.continuation.finish()
        _ = await warming.value
        await reading.value
        #expect(!page.loading && !page.failed && page.value?.threads.first?.text == "Ready")
        #expect(page.value?.commentCount == 1 && page.value?.likes == 17)
    }

    @MainActor @Test func returningDuringAClaimedDiscussionSharesTheRequest() async throws {
        let cache = WatchDiscussionCache(available: { 1_024 * 1_048_576 })
        let movie = sample
        let started = AsyncStream<Void>.makeStream()
        let gate = AsyncStream<Void>.makeStream()
        let warming = Task {
            await cache.prepare(movie.id) {
                started.continuation.finish()
                for await _ in gate.stream { break }
                return WatchDetails(video: movie, commentCount: 18)
            }
        }
        for await _ in started.stream { break }
        let tapped = AsyncStream<Void>.makeStream()
        let first = Task {
            tapped.continuation.finish()
            return try await cache.load(movie.id) { throw YouTubeError.invalidResponse }
        }
        for await _ in tapped.stream { break }
        first.cancel()
        cache.prioritize("shortClip02")
        let returned = Task {
            try await cache.load(movie.id) {
                Issue.record("Swiping back repeated an in-flight thread request")
                throw YouTubeError.unavailable
            }
        }
        gate.continuation.finish()
        _ = await warming.value
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(try await returned.value.page.commentCount == 18)
        #expect(cache.cached(movie.id)?.page.commentCount == 18)
    }

    @MainActor @Test func unavailableDiscussionHandoffDoesNotRepeatTheVideoRequest() async throws {
        let cache = WatchDiscussionCache(available: { 1_024 * 1_048_576 })
        let movie = sample
        let metadata = WatchDetails(video: movie, likes: 100, commentCount: 42, commentsAvailable: false)
        _ = await cache.prepare(movie.id) { metadata }
        let opening = try await cache.load(movie.id) {
            Issue.record("An unavailable discussion was fetched twice")
            throw YouTubeError.unavailable
        }
        #expect(opening.page == metadata && cache.cached(movie.id, now: .now.advanced(by: .seconds(13))) == nil)
        cache.invalidate(movie.id)
        let retry = try await cache.load(movie.id) { WatchDetails(video: movie, commentCount: 42) }
        #expect(retry.page.commentsAvailable)
    }

    @MainActor @Test func avatarsReuseValidatedChannelArtAndOldMetadataCannotBlockPosters() async throws {
        let owner = "UC0123456789012345678901"
        let other = "UC0123456789012345678902"
        let picture = try #require(WatchPicture.url("CreatorAvatar"))
        let larger = try #require(WatchCreatorPage.art("CreatorAvatar", width: 224))
        let data = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).jpegData(withCompressionQuality: 0.8) {
            UIColor.blue.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        let replies = PosterReplies(data: data)
        let loader = WatchArtworkLoader { try await replies.response(to: $0) }
        let first = Task { await loader.avatar(larger, channelID: owner) }
        for _ in 0..<200 where await replies.pending == nil { try await Task.sleep(for: .milliseconds(5)) }
        try #require(await replies.pending != nil)
        await replies.finish(status: 404)
        #expect(await first.value != nil)
        #expect(loader.avatarURL(for: owner) == picture)
        #expect(loader.avatarURL(for: other) == nil)
        #expect(loader.cachedAvatar(picture) != nil)
        #expect(await loader.avatar(picture) != nil)
        #expect(await replies.paths.count == 2)
        #expect(await loader.avatar(picture.appending(queryItems: [.init(name: "token", value: "invalid")])) == nil)
        var row = sample
        row.isShort = true
        row.avatarID = "invalid/../art"
        row.portrait = "untrusted/../art"
        #expect(!row.valid)
        #expect(row.thumbnails.first?.lastPathComponent == "oardefault.jpg")
        #expect(WatchVideo(id: "invalid/../id", title: "Test").thumbnails.isEmpty)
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

    @Test func automaticMoviePreparationStaysOffCellularAndConstrainedNetworks() {
        let cellular = NetworkPathSnapshot(isSatisfied: true, interface: .cellular, isExpensive: true, isConstrained: false)
        let lowData = NetworkPathSnapshot(isSatisfied: true, interface: .cellular, isExpensive: true, isConstrained: true)
        #expect(!cellular.isUnmeteredLocalNetwork)
        #expect(!lowData.isUnmeteredLocalNetwork)
        let wifi = NetworkPathSnapshot(isSatisfied: true, interface: .wifi, isExpensive: false, isConstrained: false)
        #expect(wifi.isUnmeteredLocalNetwork)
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
        #expect(!queued.followsList([]))
        #expect(queued.nextForAutoplay(queue: [], suggestions: [other], played: [])?.id == other.id)
        #expect(queued.nextForAutoplay(queue: [], suggestions: [other], played: [other.id]) == nil)
        let fromQueue = browse.nextForAutoplay(queue: [last], suggestions: [other], played: [])
        #expect(fromQueue?.nextForAutoplay(queue: [], suggestions: fromQueue?.collection ?? [], played: [])?.id == other.id)
    }

    @MainActor @Test func quickMovieBackKeepsTheSameAudioSessionUntilPlaybackStops() async throws {
        actor Recorder {
            var calls = [Bool]()
            func record(_ playing: Bool) { calls.append(playing) }
        }
        let recorder = Recorder()
        let audio = WatchMovieAudio { await recorder.record($0) }
        let first = UUID(), second = UUID(), previous = UUID()
        #expect(await audio.prepareToPlay(first))
        audio.request(first, playing: false)
        #expect(await audio.prepareToPlay(second))
        audio.request(second, playing: false)
        #expect(await audio.prepareToPlay(previous))
        audio.request(first, playing: false)
        audio.request(second, playing: false)
        try await Task.sleep(for: .milliseconds(390))
        #expect(await recorder.calls == [true])
        audio.request(previous, playing: false)
        for _ in 0..<100 where await recorder.calls.count < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await recorder.calls == [true, false])
    }

    @MainActor @Test func aWarmShortCanOnlyClaimThePreviousIdleAudioSession() async {
        actor Route {
            var transitions = [Bool]()
            func apply(_ active: Bool) { transitions.append(active) }
        }
        let route = Route()
        let audio = WatchMovieAudio { await route.apply($0) }
        let outgoing = UUID(), incoming = UUID(), other = UUID()
        #expect(!audio.claimWarmSession(incoming))
        #expect(await audio.prepareToPlay(outgoing))
        #expect(!audio.claimWarmSession(incoming))
        audio.request(outgoing, playing: false)
        #expect(audio.claimWarmSession(incoming))
        audio.request(outgoing, playing: false)
        #expect(!audio.claimWarmSession(other))
        audio.request(incoming, playing: false)
        #expect(await audio.prepareToPlay(other))
        #expect(await route.transitions == [true])
        audio.request(other, playing: false)
    }

    @MainActor @Test func unavailableShortDoesNotStrandTheWindowOrRepeatTheForegroundLookup() async {
        let buffer = WatchPlaybackBuffer()
        let clips = (0...2).map { WatchVideo(id: "shortClip0\($0)", title: "Clip", isShort: true) }
        var requested = [String]()
        await buffer.prepareShorts(clips, current: clips[0].id, speed: 1, resume: { _ in 0 }) { id, _ in
            requested.append(id)
            if id == clips[1].id { throw WatchStreamRefusal.restricted }
            return .init(id: id, sources: [])
        }
        #expect(requested == [clips[1].id, clips[2].id])
        #expect(buffer.preparedCount == 0)
        buffer.clear()
        let limited = WatchPlaybackBuffer()
        requested = []
        await limited.prepareShorts(clips, current: clips[0].id, speed: 1, resume: { _ in 0 }) { id, _ in
            requested.append(id)
            throw WatchStreamRefusal.limited
        }
        #expect(requested == [clips[1].id])
        limited.clear()
    }

    @MainActor @Test func movieStartRetriesAnAudioRouteWhichWasStillClosing() async {
        actor Session {
            var attempts = 0
            func apply(_ enable: Bool) throws {
                guard enable else { return }
                attempts += 1
                if attempts == 1 { throw CocoaError(.userCancelled) }
            }
        }
        let session = Session()
        let audio = WatchMovieAudio { try await session.apply($0) }
        let id = UUID()
        #expect(await audio.prepareToPlay(id))
        #expect(await session.attempts == 2)
        audio.request(id, playing: false)
    }

    @MainActor @Test func deniedAudioActivationDoesNotReportReadyAfterRetry() async {
        actor Session {
            var attempts = 0
            func apply(_ enable: Bool) throws {
                guard enable else { return }
                attempts += 1
                if attempts <= 2 { throw CocoaError(.userCancelled) }
            }
        }
        let session = Session()
        let audio = WatchMovieAudio { try await session.apply($0) }
        let first = UUID(), next = UUID()
        #expect(await !audio.prepareToPlay(first))
        #expect(await session.attempts == 2)
        audio.request(first, playing: false)
        #expect(await audio.prepareToPlay(next))
        #expect(await session.attempts == 3)
        audio.request(next, playing: false)
    }

    @MainActor @Test func previousWaitsForAnInFlightAudioShutdownBeforeResuming() async throws {
        actor DelayedSession {
            var events = [String]()
            var releasing: CheckedContinuation<Void, Never>?
            func apply(_ playing: Bool) async {
                if !playing && events.count == 1 {
                    events.append("shutting down")
                    await withCheckedContinuation { releasing = $0 }
                }
                events.append(playing ? "on" : "off")
            }
            func finishShutdown() {
                releasing?.resume()
                releasing = nil
            }
        }
        let session = DelayedSession()
        let audio = WatchMovieAudio(releaseDelay: .zero) { await session.apply($0) }
        let first = UUID(), second = UUID(), previous = UUID()
        #expect(await audio.prepareToPlay(first))
        audio.request(first, playing: false)
        for _ in 0..<100 where await session.events.count < 2 {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await session.events == ["on", "shutting down"])
        // Both calls run on the main actor up to their first suspension.
        var started = false
        let abandoned = Task {
            started = true
            return await audio.prepareToPlay(second)
        }
        while !started { await Task.yield() }
        let finish = Task {
            audio.request(second, playing: false)
            await session.finishShutdown()
        }
        let ready = await audio.prepareToPlay(previous)
        #expect(ready)
        #expect(await session.events == ["on", "shutting down", "off", "on"])
        #expect(await abandoned.value == false)
        await finish.value
        audio.request(previous, playing: false)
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

    @Test @MainActor func featuredChannelsStayOnHomeAndKeepTheirBackPath() throws {
        let owner = "UC" + String(repeating: "A", count: 22)
        let other = "UC" + String(repeating: "B", count: 22)
        let data = Data("""
        {"channel":"\(owner)","tab":"home","sort":"latest","items":[],"shelves":{},"more":false,
         "featuredChannels":[{"title":"Team","after":0,"channels":[{"id":"\(other)","name":"Studio",
         "handle":"@Studio","followers":1310000,"avatarID":"studio_image"}]}]}
        """.utf8)
        var home = try JSONDecoder().decode(WatchCreatorPage.self, from: data)
        func accepts(_ page: WatchCreatorPage) -> Bool {
            page.valid(for: owner, section: page.tab, order: .latest, list: nil)
        }
        #expect(accepts(home))
        let shelf = try #require(home.featuredChannels?.first)
        let studio = try #require(shelf.channels.first)
        let root = WatchSearchPage.Channel(id: owner, name: "Creator")
        #expect(studio.followers == 1_310_000)
        #expect(studio.destination.channelID == other)
        #expect(!studio.destination.valid)
        home.featuredChannels = [shelf, shelf]
        #expect(!accepts(home))
        for bad in [root, .init(id: "other", name: "Bad"),
                    .init(id: other, name: "Bad", avatarID: "https://example.org/unsafe"),
                    .init(id: other, name: "Bad", followers: -1)] {
            home.featuredChannels = [.init(title: nil, after: 0, channels: [bad])]
            #expect(!accepts(home))
        }
        for position in [-1, 1] {
            home.featuredChannels = [.init(title: nil, after: position, channels: [studio])]
            #expect(!accepts(home))
        }
        home.featuredChannels = [shelf]
        #expect(!accepts(WatchCreatorPage(channel: owner, tab: .videos, sort: .latest, featuredChannels: [shelf])))
        let navigation = WatchPresentation()
        navigation.showChannel(root.destination)
        navigation.followChannel(studio)
        #expect(navigation.channel?.channelID == owner && navigation.linkedChannels.map(\.id) == [other])
        navigation.channelInFront = false
        navigation.returnToChannel()
        #expect(navigation.channelInFront && navigation.linkedChannels.last?.id == other)
        navigation.backFromChannel()
        #expect(navigation.channel?.channelID == owner && navigation.linkedChannels.isEmpty)
        navigation.followChannel(studio)
        navigation.followChannel(root)
        #expect(navigation.channel?.channelID == owner && navigation.linkedChannels.isEmpty)
        navigation.backFromChannel()
        #expect(navigation.channel == nil && navigation.linkedChannels.isEmpty && !navigation.channelInFront)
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
        #expect(!policy.needsPictureController(manual: false, covered: false))
        #expect(policy.needsPictureController(manual: true, covered: false))
        #expect(!policy.needsPictureController(manual: true, covered: true))
        policy.pip = false
        policy.automatic = true
        #expect(!policy.automaticPicture && !policy.canContinue(pictureActive: true))
        #expect(!policy.needsPictureController(manual: true, covered: false))
        #expect(policy.playerPolicy(pictureActive: true) == .pauses)
        policy.audio = true
        #expect(policy.canContinue(pictureActive: false))
        #expect(policy.playerPolicy(pictureActive: false) == .continuesIfPossible)
        policy.pip = true
        policy.automatic = false
        #expect(policy.playerPolicy(pictureActive: true) == .automatic)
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
        #expect(WatchTimeline.timerLabel(elapsed: 4.9, duration: 1030, remaining: false) == "0:04")
        #expect(WatchTimeline.timerLabel(elapsed: 4.9, duration: 1030, remaining: true) == "-17:06")
        #expect(WatchTimeline.timerLabel(elapsed: 60.5, duration: 1545, remaining: true) == "-24:45")
        #expect(WatchTimeline.timerLabel(elapsed: 5, duration: 3666.3, remaining: true) == "-1:01:01")
        #expect(WatchTimeline.timerLabel(elapsed: 5, duration: 4.8, remaining: true) == "0:00")
        #expect(WatchTimeline.timerLabel(elapsed: 0, duration: .nan, remaining: true) == "0:00")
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
                #expect(item.preferredForwardBufferDuration == (mode == .short ? 6 : 4))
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
        let link = WatchCaptionLink(id: sample.id, url: URL(string: prefix))
        #expect(link.valid(for: sample.id))
        #expect(!link.valid(for: "anotherfilm"))
        #expect(!String(reflecting: link).contains("timedtext"))
        for invalid in [prefix + "&v=\(sample.id)", prefix + "&fmt=vtt", prefix + "&tlang=fr",
                        prefix.replacingOccurrences(of: "youtube.com", with: "example.invalid"),
                        prefix.replacingOccurrences(of: "/api/timedtext", with: "/watch")] {
            #expect(!WatchCaptionLink(id: sample.id, url: URL(string: invalid)).valid(for: sample.id))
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
        #expect(groups[8] == .shorts(Array(vertical[4..<8])))
        #expect(WatchFeed.blocks(vertical, requireFour: false).last == .shorts(Array(vertical.suffix(2))))
        let first = WatchFeed(topic: nil, round: 0, history: [])
        let rows = first.mix(groups: [films], subscriptions: [films[0]], shorts: vertical, excluding: [], hideFinished: false)
        let pinned = first.mix(groups: [films], subscriptions: [films[0]], shorts: vertical,
                               excluding: [], hideFinished: false, leadingIDs: [films[2].id, films[1].id])
        #expect(pinned.prefix(2).map(\.id) == [films[2].id, films[1].id] && Set(pinned.map(\.id)) == Set(rows.map(\.id)))
        let excluded = first.mix(groups: [films], subscriptions: [], shorts: [], excluding: [films[2].id],
                                 hideFinished: false, leadingIDs: [films[2].id])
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

    @Test func settingsSearchMatchesNamesHeadingsHelpAndOnlyActiveAccounts() throws {
        typealias Search = WatchSettingsSearch
        let guest = Search.Scope(incognito: false, google: false, youtube: false)
        let videos = Search.results("  VÍDEOS ", scope: guest)
        #expect(videos.contains { $0.page == .playback && $0.title == "Videos" })
        #expect(videos.contains { $0.title == "Show captions on long videos" })
        #expect(Set(videos.filter { $0.section == "When a video ends" }.map(\.title)) ==
                ["After a Short", "Autoplay queue and playlists", "Autoplay suggested videos"])
        #expect(Search.results("Wi-Fi memory", scope: guest).map(\.title) == ["Aggressive preloading"])
        #expect(Search.results("speed video", scope: guest).first?.title == "Videos")
        #expect(Search.results("offline replies", scope: guest).map(\.title) == ["Save description and comments"])
        #expect(Search.results("play next", scope: guest).contains { $0.page == .shortcuts })
        #expect(Search.results("bundle id", scope: guest).first?.title == "Google sign-in setup")
        #expect(Search.results("shorts", scope: guest).contains { $0.title == "After a Short" })
        #expect(Search.results("clear notifications", scope: guest).allSatisfy { $0.page != .notifications })
        #expect(Search.results("clear notifications", scope: guest, available: .init(alerts: true)).contains { $0.page == .notifications })
        #expect(Search.results("incognito", scope: guest).allSatisfy { $0.page != .account })
        #expect(Search.results("unrelated words", scope: guest).isEmpty)
        #expect(Search.results(" \n  ", scope: guest).isEmpty)
        for google in [false, true] {
            for youtube in [false, true] {
                for incognito in [false, true] {
                    let scope = Search.Scope(incognito: incognito, google: google, youtube: youtube)
                    let subscription = Search.results("include subscriptions", scope: scope)
                    #expect(subscription.isEmpty == (!google || incognito || youtube))
                    #expect(Search.results("remember watched videos", scope: scope).isEmpty == incognito)
                    #expect(Search.results("play in feed", scope: scope).contains { $0.page == .feed })
                    #expect(Search.results("topics", scope: scope).contains { $0.title == scope.topicsTitle })
                    #expect(Search.results("for you", scope: scope).contains { $0.section == "For you" } == !scope.usesYouTubeHome)
                    #expect(Search.results("history for", scope: scope).contains { $0.title == scope.personalizeTitle } == !incognito)
                    #expect(Search.results("hidden channels", scope: scope, available: .init(hidden: true)).contains { $0.page == .feed })
                    #expect(Search.results("save recent searches", scope: scope).isEmpty == incognito)
                }
            }
        }
    }

    @MainActor @Test func oldDownloadSettingsMigrateWithoutChangingPendingChoices() throws {
        let name = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: name))
        defer { prefs.removePersistentDomain(forName: name) }
        let old = Data(#"{"thumbnail":false,"description":true,"top":25,"replies":3}"#.utf8)
        prefs.set(old, forKey: "watch.offline")
        let library = WatchLibrary(preferences: prefs, fixture: true)
        #expect(library.offline == WatchOfflineOptions())
        let pending = try JSONDecoder().decode(WatchOfflineOptions.self, from: old)
        #expect(pending.valid && !pending.thumbnail && pending.top == 25 && pending.replies == 3)
        for raw in [#"{"thumbnail":false,"description":true,"top":0,"replies":3}"#,
                    #"{"thumbnail":true,"description":false,"top":100,"replies":1}"#] {
            prefs.set(Data(raw.utf8), forKey: "watch.offline")
            library.reloadSettings()
            #expect(library.offline == WatchOfflineOptions(includeDetails: false))
            #expect(library.offline.thumbnail && library.offline.top == 0 && library.offline.replies == 0)
        }
        library.saveOfflineDetails = true
        #expect(WatchLibrary(preferences: prefs, fixture: true).offline == WatchOfflineOptions())
        #expect(!WatchOfflineOptions.supports(top: 35, replies: 6))

        var main = DownloadConfiguration.standard
        main.container = .mov
        main.maximumResolution = 720
        prefs.set(true, forKey: "watch.followDownload")
        library.setDownloadOutput(.fromLegacyDefaults(main))
        #expect(!prefs.bool(forKey: "watch.followDownload"))
        main.container = .mkv
        main.maximumResolution = 1440
        let restored = WatchLibrary(preferences: prefs, fixture: true)
        #expect(restored.downloadOutput == WatchDownloadOptions(container: .mov, maximumResolution: 720))
        #expect(restored.downloadConfiguration(using: main).maximumResolution == 720)
        #expect(main.container == .mkv && main.maximumResolution == 1440)
        main.mode = .audioOnly
        main.container = .mp3
        #expect(WatchDownloadOptions.fromLegacyDefaults(main).container == .mp3)
    }

    @Test func offlineCommentsUseTopLimitsAndKeepOnlyPublicDisplayData() throws {
        let options = WatchOfflineOptions()
        #expect(options.valid && options.top == 35 && options.replies == 5)
        let comments = (0..<40).flatMap { index -> [WatchComment] in
            let parent = "top\(index)"
            let row = WatchComment(id: parent, author: "Author", text: "Comment", likes: 3,
                                   publishedAt: "2026-01-02T00:00:00Z", avatarID: "dont-save")
            return [row] + (0..<7).map { WatchComment(id: parent + "_\($0)", parent: parent,
                author: "Viewer", text: "Reply", likes: 2) }
        }
        var video = sample
        video.publishedAt = "2026-01-01T00:00:00Z"
        let page = WatchDetails(video: video, likes: 342, description: "Example", comments: comments)
        let result = WatchOfflineSnapshot(videoID: video.id, options: options, page: page, artwork: nil)
        #expect(result.comments.count == 210 && result.comments.filter { $0.parent == nil }.count == 35)
        #expect(result.comments.allSatisfy { $0.avatarID == nil && $0.publishedAt == nil })
        #expect(result.likes == 342 && result.comments.last?.likes == 2)
        #expect(result.publishedAt == video.publishedAt)
        #expect(result.comments.last?.id == "top34_4")
        let basic = WatchOfflineOptions(includeDetails: false)
        let none = WatchOfflineSnapshot(videoID: sample.id, options: basic, page: page, artwork: Data([5]))
        #expect(none.comments.isEmpty && none.artwork == Data([5]) && none.description == nil)
        let wrong = WatchOfflineSnapshot(videoID: "otherVideo1", options: options, page: page, artwork: nil)
        #expect(wrong.comments.isEmpty && wrong.likes == nil)
        // Older offline indexes may include an estimate. Keep all other metadata.
        var legacy = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any])
        legacy["dislikes"] = 120
        let restored = try JSONDecoder().decode(WatchOfflineSnapshot.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(restored.likes == 342 && restored.videoID == video.id)
    }

    @Test(arguments: [true, false])
    func offlineCaptureKeepsArtworkAndOnlyRequestsTheSelectedDetails(includeDetails: Bool) async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WatchOfflineStore(folder: root)
        let video = sample
        var job = DownloadJob(id: UUID(), sourceURL: try #require(video.url), videoID: video.id, title: video.title,
            createdAt: .now, updatedAt: .now, configuration: .standard, state: .completed, stage: .complete,
            progress: .zero, priority: 0, retryCount: 0, maximumRetries: 0, selectedFormatIDs: [], fromFlow: true)
        job.outputURL = root.appending(path: "video.mp4")
        try await store.reserve(job.id, videoID: video.id, options: .init(includeDetails: includeDetails))
        try Data([0]).write(to: try #require(job.outputURL))
        let record = HistoryRecord(job: job)
        let saved = await store.capture(record, detailsForID: { id, top, replies in
            #expect(includeDetails && id == video.id && top == 35 && replies == 5)
            return WatchDetails(video: video, description: "Saved details",
                                comments: [WatchComment(id: "one", author: "A", text: "Hi", likes: 1)])
        }) { id in
            #expect(id == video.id)
            return Data([5, 4, 3])
        }
        #expect(saved)
        let reopened = WatchOfflineStore(folder: root)
        let copy = try #require(await reopened.read(job.id, videoID: video.id))
        #expect(record.title == video.title && copy.artwork == Data([5, 4, 3]))
        #expect(copy.requested == (includeDetails ? 35 : 0))
        #expect(copy.description == (includeDetails ? "Saved details" : nil))
        #expect(copy.comments.count == (includeDetails ? 1 : 0))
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

    @MainActor @Test func flowDownloadManagementPreservesUnrelatedAndLegacyOriginals() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let resolver = SavedOutputResolver(documentsURL: root)
        let storage = StorageManager(documentsURL: root, temporaryURL: root.appending(path: "Temp"),
                                     applicationSupportURL: root.appending(path: "Support"))
        let model = IllucetAppModel(persistence: IllucetPersistence(rootURL: root), fixtureModeOverride: true,
                                    storageManager: storage, outputResolver: resolver)
        await model.startupTask?.value
        defer { model.saveTask?.cancel() }
        model.jobs = []
        model.batches = []
        func record(_ file: String, flow: Bool) throws -> HistoryRecord {
            let folder = flow ? resolver.downloadsURL.appending(path: "Flow") : resolver.downloadsURL
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: file + ".mp4")
            try Data(file.utf8).write(to: url)
            var job = DownloadJob(id: UUID(), sourceURL: try #require(sample.url), videoID: sample.id, title: file,
                createdAt: .now, updatedAt: .now, configuration: .standard, state: .completed, stage: .complete,
                progress: .zero, priority: 0, retryCount: 0, maximumRetries: 0, selectedFormatIDs: [], fromFlow: flow)
            job.outputURL = url
            return HistoryRecord(job: job)
        }
        let a = try record("first", flow: true), b = try record("second", flow: true)
        let shared = try record("shared", flow: false), wrong = try record("wrong", flow: false)
        let ordinary = try record("unrelated", flow: false)
        model.history = [a, shared, b, wrong, ordinary]
        let order = [b.id.uuidString, b.id.uuidString, UUID().uuidString, a.id.uuidString, "bad"]
        #expect(WatchDownloadOrder.sorted([a, shared, b], saved: order) == [shared, b, a])
        try await model.watchOffline.reserve(shared.jobID, videoID: sample.id, options: .init())
        try await model.watchOffline.reserve(wrong.jobID, videoID: sample.id == "YE7VzlLtp-4" ? "aqz-KE-bpKQ" : "YE7VzlLtp-4", options: .init())
        let restored = await model.watchOffline.reconcile(records: model.history, active: [])
        model.legacyFlowDownloads = restored.legacy
        #expect(restored.legacy == [shared.jobID])
        #expect(model.flowDownloadHistory == [a, shared, b])
        var stale = b
        stale.fileURL = ordinary.fileURL
        await model.removeFlowFiles([stale, ordinary, wrong], deleteOriginals: true)
        #expect(model.history.count == 5)
        await model.removeFlowFiles([a, shared, b, ordinary])
        #expect(model.flowDownloadHistory.isEmpty)
        #expect(model.history == [shared, wrong, ordinary])
        #expect(await !model.watchOffline.hasSnapshot(for: shared))
        for record in [a, b] {
            #expect(!FileManager.default.fileExists(atPath: try #require(record.fileURL).path))
        }
        for record in model.history {
            #expect(try Data(contentsOf: #require(record.fileURL)) == Data(record.title.utf8))
        }
        try await model.watchOffline.reserve(shared.jobID, videoID: sample.id, options: .init())
        model.legacyFlowDownloads = [shared.jobID]
        #expect(model.flowDownloadStatus(sample.id)?.id == shared.jobID)
        await model.removeFlowFiles([shared, wrong, ordinary], deleteOriginals: true)
        #expect(model.history == [wrong, ordinary] && model.legacyFlowDownloads.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: try #require(shared.fileURL).path))
    }

    @MainActor @Test func flowRefreshDistinguishesUnavailableFilesAndProtectsOverwrittenOriginals() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let resolver = SavedOutputResolver(documentsURL: root)
        let storage = StorageManager(documentsURL: root, temporaryURL: root.appending(path: "Temp"),
                                     applicationSupportURL: root.appending(path: "Support"))
        let model = IllucetAppModel(persistence: IllucetPersistence(rootURL: root), fixtureModeOverride: true,
                                    storageManager: storage, outputResolver: resolver)
        await model.startupTask?.value
        defer { model.saveTask?.cancel() }
        model.jobs = []
        let folder = resolver.downloadsURL.appending(path: "Flow")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func record(_ url: URL, flow: Bool, completedAt: Date = .now) throws -> HistoryRecord {
            var job = DownloadJob(id: UUID(), sourceURL: try #require(sample.url), videoID: sample.id, title: sample.title,
                createdAt: completedAt, updatedAt: completedAt, configuration: .standard, state: .completed, stage: .complete,
                progress: .zero, priority: 0, retryCount: 0, maximumRetries: 0, selectedFormatIDs: [], fromFlow: flow)
            job.outputURL = url
            job.outputReferences = resolver.references(for: [url])
            return HistoryRecord(job: job)
        }
        let body = Data("audio".utf8)
        for ext in ["opus", "ogg"] {
            let url = folder.appending(path: "audio." + ext)
            let copy = try record(url, flow: true)
            model.history = [copy]
            let records = model.flowMediaRecords
            model.updateFlowAvailability(records: records, files: WatchDownloadFile.available(records, resolver: resolver))
            #expect(model.flowDownloadStatus(sample.id) == nil && model.history == [copy])
            try body.write(to: url)
            let files = WatchDownloadFile.available(records, resolver: resolver)
            #expect(files.map(\.id) == [copy.jobID])
            model.updateFlowAvailability(records: records, files: files)
            #expect(model.flowDownloadStatus(sample.id)?.phase == .saved)
            await model.forgetUnavailableDownload(copy)
            #expect(model.history == [copy])
            try FileManager.default.removeItem(at: url)
            model.updateFlowAvailability(records: records, files: [])
            // A provider can restore the file while the confirmation is visible.
            try body.write(to: url)
            await model.forgetUnavailableDownload(copy)
            #expect(model.history.isEmpty)
            #expect(try Data(contentsOf: url) == body)
        }
        let reused = folder.appending(path: "reused.mp4")
        let missing = try record(reused, flow: true, completedAt: .now.addingTimeInterval(-60))
        model.history = [missing]
        model.updateFlowAvailability(records: [missing], files: [])
        let replacement = try record(reused, flow: true)
        try body.write(to: reused)
        model.history = [replacement, missing]
        #expect(model.flowMediaRecords == [replacement])
        #expect(model.flowDownloadStatus(sample.id)?.id == replacement.jobID)
        await model.removeFlowFile(replacement)
        #expect(model.history == [replacement, missing])
        await model.forgetUnavailableDownload(missing)
        #expect(model.history == [replacement])
        #expect(model.sharedFlowFiles.isEmpty)
        #expect(try Data(contentsOf: reused) == body)
        let url = resolver.downloadsURL.appending(path: "shared.mp4")
        let old = try record(url, flow: false), newer = try record(url, flow: false)
        try body.write(to: url)
        try await model.watchOffline.reserve(old.jobID, videoID: sample.id, options: .init())
        model.history = [old]
        model.legacyFlowDownloads = [old.jobID]
        let beforeOverwrite = model.flowMediaRecords
        model.history = [newer, old]
        model.updateFlowAvailability(records: beforeOverwrite, files: WatchDownloadFile.available(beforeOverwrite, resolver: resolver))
        #expect(model.flowMediaRecords.isEmpty && model.flowDownloadStatus(sample.id) == nil)
        await model.removeFlowFiles([old], deleteOriginals: true)
        #expect(model.history == [newer, old])
        await model.forgetUnavailableDownload(old)
        #expect(model.flowDownloadHistory.isEmpty && model.history == [newer, old])
        #expect(try Data(contentsOf: url) == body)
    }

    @MainActor @Test func flowSeparatesDownloadsAndRejectsStaleCancellation() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let resolver = SavedOutputResolver(documentsURL: root)
        let model = IllucetAppModel(persistence: IllucetPersistence(rootURL: root), fixtureModeOverride: true, outputResolver: resolver)
        await model.startupTask?.value
        defer { model.saveTask?.cancel(); model.sponsorBlockPreviewTask?.cancel() }
        model.jobs = []
        model.batches = []
        model.history = []
        model.selectedTab = .watch
        model.startupState = .ready
        let actions = WatchActions()
        var errors = 0
        model.startFlowDownload(sample) { errors += 1 }
        let preparing = try #require(model.flowDownloadStatus(sample.id))
        model.startFlowDownload(sample) { errors += 1 }
        #expect(model.pendingFlowDownloads == [preparing] && preparing.phase == .preparing)
        model.cancelFlowDownload(preparing)
        await model.preparingFlowDownloads[sample.id]?.task.value
        #expect(model.pendingFlowDownloads.isEmpty && errors == 0)
        var job = DeveloperFixtures.failedThumbnailOnlyJob
        job.configuration = .standard
        job.fromFlow = true
        job.state = .running
        job.stage = .downloadingVideo
        job.progress.overallFraction = 0.1
        job.progress.bytesDownloaded = 365
        job.progress.totalBytes = 1_000
        model.jobs = [job]
        let active = try #require(model.flowDownloadStatus(job.videoID))
        let video = WatchVideo(id: job.videoID, title: job.title)
        #expect(active.percent == "36%" && active.canStop && active.detail.contains("Downloading video"))
        #expect(model.regularJobs.isEmpty && model.queueTabBadge == nil && !model.hasCancellableWork)
        job.state = .completed
        job.stage = .complete
        let folder = resolver.downloadsURL.appending(path: "Flow")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "sample.mp4")
        let regular = resolver.downloadsURL.appending(path: "sample.mp4")
        try Data("Flow".utf8).write(to: file)
        try Data("Illucet".utf8).write(to: regular)
        job.outputURL = file
        let record = HistoryRecord(job: job)
        model.jobs = [job]
        var main = DeveloperFixtures.failedSubtitlesOnlyJob
        main.configuration = .standard
        main.state = .completed
        main.outputURL = regular
        let original = HistoryRecord(job: main)
        model.history = [record, original]
        #expect(model.flowDownloadHistory == [record] && model.regularHistory == [original])
        #expect(model.queueTabBadge == nil && model.queueSelectableItems.isEmpty)
        #expect(model.pendingFlowDownloads.isEmpty && model.flowDownloadStatus(video.id)?.phase == .saved)
        actions.download(video, status: active, model: model)
        #expect(actions.downloadToRemove == nil && model.stoppingFlowDownloads.isEmpty)
        let saved = try #require(model.flowDownloadStatus(video.id))
        actions.download(video, status: saved, model: model)
        #expect(actions.downloadToRemove == record && FileManager.default.fileExists(atPath: file.path))
        await model.removeFlowFile(original)
        #expect(model.history.count == 2)
        await model.removeFlowFile(record)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(model.history == [original] && model.flowDownloadStatus(video.id) == nil)
        #expect(try Data(contentsOf: regular) == Data("Illucet".utf8))
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        #expect(try decoder.decode(DownloadJob.self, from: encoder.encode(job)).isFlowDownload)
        #expect(try decoder.decode(HistoryRecord.self, from: encoder.encode(record)).isFlowDownload)
        #expect(try !decoder.decode(HistoryRecord.self, from: encoder.encode(original)).isFlowDownload)
    }

    @MainActor @Test func watchFileCutsAreOptInAndQueueDoesNotRepeatInSuggestions() throws {
        let name = "WatchQueue." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let library = WatchLibrary(preferences: defaults, fixture: true)
        var main = DownloadConfiguration.standard
        main.sponsorBlock = .init(isEnabled: true, selectedCategories: [.intro])
        #expect(!library.downloadConfiguration(using: main).effectiveSponsorBlock.isEnabled)
        main.destination = .photos
        main.duplicateHandlingOverride = .overwrite
        let followed = library.downloadConfiguration(using: main)
        #expect(followed.destination == .appDocuments && followed.duplicateHandlingOverride == .addNumber)
        #expect(main.destination == .photos && main.duplicateHandlingOverride == .overwrite)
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
        let suggested = WatchVideo(id: "otherVideo2", title: "Related")
        let related = library.recommendations([other, sample], related: [suggested, sample, other], excluding: "sampleFilm1")
        #expect(related == [suggested, other])
        #expect(WatchSelection(video: sample).nextForAutoplay(queue: [], suggestions: related, played: [])?.id == suggested.id)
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
        let options = restored.downloadOutput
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
        restored.setDownloadOutput(.init(container: .mov, maximumResolution: 720))
        let reloaded = WatchLibrary(preferences: defaults, fixture: false)
        #expect(reloaded.downloadOutput.container == .mov && reloaded.downloadOutput.maximumResolution == 720)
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
        unrelated.captionHint = WatchCaptionHint(id: "NhM-Y89s8yo", catalog: .quick)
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
            let loaded = await buffer.resolve(sample.id) { _ in calls += 1; return start }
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
        buffer.discussions.store(WatchDetails(video: other))
        #expect(buffer.recent(sample.id)?.summary?.commentsAvailable == false)
        buffer.discussions.store(WatchDetails(video: sample, likes: 24))
        #expect(buffer.recent(sample.id)?.summary?.likes == 24)
        let mismatch = await buffer.resolve(other.id) { _ in start }
        #expect(mismatch == nil)
        #expect(buffer.recent(sample.id, now: .now.advanced(by: .seconds(91))) == nil)
        let empty = await buffer.resolve(sample.id) { _ in WatchPlaybackStart(id: sample.id, sources: []) }
        #expect(empty == nil && buffer.recent(sample.id) == nil)
        _ = await buffer.resolve(sample.id) { _ in start }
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
            await buffer.resolve(sample.id) { _ in
                ready = true
                try await Task.sleep(for: .milliseconds(50))
                return start
            }
        }
        while !ready { await Task.yield() }
        await buffer.prepareVisible(sample.id) { _ in
            Issue.record("A visible card preempted active playback")
            return start
        }
        preview.cancel()
        let movie = await buffer.resolve(sample.id) { _ in
            Issue.record("A second request was started for the same video")
            return start
        }
        #expect(movie?.id == sample.id)
        let stale = await preview.value
        #expect(stale == nil)
        buffer.discard(sample.id)
        #expect(buffer.recent(sample.id) == nil)
    }

    @Test func preparationOnlyConsidersVisibleVideosAndPrioritizesTheActivePreview() {
        var candidates = WatchPreviewCandidates()
        let rows = [sample, WatchVideo(id: "NhM-Y89s8yo", title: "Short", isShort: true),
                    WatchVideo(id: "otherVideo1", title: "Next"), WatchVideo(id: "otherVideo2", title: "Last")]
        for item in rows { candidates.show(item.id, visible: true) }
        #expect(candidates.preparationOrder(in: rows, first: rows[3].id, skipping: { _ in false }) == [rows[3].id, rows[1].id])
        #expect(candidates.preparationOrder(in: rows, first: rows[3].id, columns: 3, skipping: { _ in false }) ==
                [rows[3].id, rows[1].id, sample.id])
        candidates.show(sample.id, visible: false)
        candidates.skip(rows[2].id)
        #expect(candidates.preparationOrder(in: rows, first: nil, skipping: { _ in false }) == [rows[3].id, rows[1].id])
        candidates.show(rows[1].id, visible: false)
        #expect(candidates.preparationOrder(in: rows, first: nil, skipping: { _ in false }) == [rows[3].id])
        #expect(candidates.preparationOrder(in: rows, first: nil, skipping: { _ in true }).isEmpty)
        let withTab = candidates.preparationOrder(in: rows, first: nil, includeShortsTab: true, skipping: { _ in false })
        #expect(withTab == [rows[3].id, rows[1].id])
        candidates.show(sample.id, visible: true)
        let visible = candidates.preparationOrder(in: rows, first: nil, includeShortsTab: true, skipping: { _ in false })
        #expect(visible == [sample.id, rows[3].id])
        let previewing = candidates.preparationOrder(in: rows, first: sample.id, includeShortsTab: true, skipping: { _ in false })
        #expect(previewing == [sample.id, rows[3].id, rows[1].id])
        let expiredPreview = candidates.preparationOrder(in: rows, first: rows[2].id, includeShortsTab: true, skipping: { _ in false })
        #expect(expiredPreview == visible)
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
    var groupedReads = 0
    var switchChannel = false
    var wrongReceipt = false
    var inPlaylist = false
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
        let playlistItem = #"{"id":"item_01=","snippet":{"playlistId":"PL_test","resourceId":{"videoId":"\#(video)"},"title":"Film","videoOwnerChannelId":"\#(target)"}}"#
        func reply(_ body: String, _ status: Int = 200) -> YouTubeReply {
            .init(response: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, data: Data(body.utf8))
        }
        func parameter(_ name: String) -> String? { query.first { $0.name == name }?.value }
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        if url.host == "oauth2.googleapis.com", url.lastPathComponent == "token" {
            let scope = YouTubePurpose.watch.scopes(actions: grantsActions).joined(separator: " ")
            return reply(#"{"access_token":"test-grant","refresh_token":"renew-test","expires_in":3600,"scope":"\#(scope)"}"#)
        }
        if url.host == "oauth2.googleapis.com", url.lastPathComponent == "revoke" {
            #expect(request.httpMethod == "POST")
            return reply("{}")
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
            if parameter("order") == "alphabetical" {
                #expect(parameter("maxResults") == "50")
                if parameter("pageToken") == "next" { return reply(#"{"items":[]}"#) }
                return reply(#"""
                {"nextPageToken":"next","items":[
                   {"id":"subId=","snippet":{"title":"Studio","channelId":"\#(owner)","resourceId":{"channelId":"\#(target)"}}},
                   {"id":"foreign","snippet":{"title":"Wrong account","channelId":"\#(target)","resourceId":{"channelId":"\#(owner)"}}}
                ]}
                """#)
            }
            if let list = parameter("forChannelId"), list.contains(",") {
                groupedReads += 1
                #expect(parameter("maxResults") == "50")
                #expect(list.split(separator: ",").count == 12)
                if wrongReceipt {
                    return reply(#"{"items":[\#(subscription),\#(subscription)]}"#)
                }
                return reply(#"{"items":[\#(subscription)]}"#)
            }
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
        case ("DELETE", "playlistItems"):
            #expect(parameter("id") == "item_01=")
            #expect(inPlaylist)
            inPlaylist = false
            actions.append("remove-playlist-item")
            return reply("", 204)
        case ("GET", "playlistItems"):
            #expect(parameter("playlistId") == "PL_test")
            if let requested = parameter("videoId") {
                #expect(requested == Self.video && parameter("maxResults") == "1")
                return reply(inPlaylist ? #"{"items":[\#(playlistItem)]}"# : #"{"items":[]}"#)
            }
            return reply(#"{"items":[\#(playlistItem),{"snippet":{"playlistId":"other","resourceId":{"videoId":"sampleFilm1"},"title":"Ignored"}}]}"#)
        case ("POST", "commentThreads"):
            let json = try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]
            let snippet = json?["snippet"] as? [String: Any]
            let comment = snippet?["topLevelComment"] as? [String: [String: String]]
            #expect(snippet?["videoId"] as? String == Self.video)
            #expect(comment?["snippet"]?["textOriginal"] == "Hello 1:23")
            actions.append("comment")
            return reply(#"{"id":"fixture","snippet":{"videoId":"\#(Self.video)"}}"#)
        case ("POST", "playlistItems"):
            #expect(body.contains("PL_test") && body.contains("youtube#video") && body.contains(Self.video))
            #expect(!inPlaylist)
            inPlaylist = true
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

    @MainActor @Test func lockedKeychainDoesNotEndAnIncognitoSession() throws {
        struct Locked: AccountSecureStorage {
            func read() throws -> Data? { throw YouTubeError.storage }
            func write(_ data: Data) throws { throw YouTubeError.storage }
        }
        let suite = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set(true, forKey: "watch.incognito")
        let account = YouTubeAuthorization(.watch, storage: Locked())
        let sessions = WatchSessions(preferences: prefs, fixture: true, account: account)
        #expect(account.storageFailed && sessions.current.incognito && prefs.bool(forKey: "watch.incognito"))
        #expect(sessions.current.account !== account && sessions.current.library.incognito)
    }

    @MainActor @Test func incognitoKeepsGoogleConnectedAndNeverUsesEitherSavedLibrary() async throws {
        let suite = UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let guest = WatchSessions(preferences: preferences, fixture: true)
        guest.setIncognito(true)
        #expect(!guest.current.incognito)
        guest.current.library.recordSearch("old guest search")
        let account = try await connected(to: WatchServiceFixture(), actions: true)
        let sessions = WatchSessions(preferences: preferences, fixture: true, account: account)
        let normal = sessions.current
        let library = normal.library
        let browser = normal.browser
        library.recordSearch("turbines")
        library.remember(sample, seconds: 47)
        library.toggleSaved(sample)
        library.enqueue(sample)
        library.hide(sample)
        _ = library.createPlaylist("Ordinary", adding: sample)
        let stored = preferences.persistentDomain(forName: suite) ?? [:]
        sessions.setIncognito(true)
        let temporary = sessions.current.library
        #expect(sessions.current.incognito && !sessions.current.connected && temporary.incognito)
        #expect(!sessions.current.account.allowsActions && sessions.current.account.channel == nil)
        #expect(temporary.recentSearches.isEmpty && temporary.history.isEmpty && temporary.feedback.isEmpty)
        #expect(temporary.saved.isEmpty && temporary.queue.isEmpty && temporary.playlists.isEmpty)
        let film = WatchVideo(id: "sampleFilm1", title: "Guest film", duration: 70)
        temporary.remember(film, seconds: 30)
        temporary.recordSearch("private search")
        temporary.enqueue(film)
        temporary.toggleSaved(film)
        temporary.hide(film)
        _ = temporary.createPlaylist("Temporary", adding: film)
        #expect(temporary.history.isEmpty && temporary.recentSearches.isEmpty && !temporary.hasWatched(film.id))
        #expect(temporary.saved == [film] && temporary.queue == [film] && temporary.playlists.count == 1)
        temporary.clearHistory()
        temporary.forgetSearch()
        temporary.resetFeedback()
        temporary.clearQueue()
        let onDisk = preferences.persistentDomain(forName: suite) ?? [:]
        #expect((stored as NSDictionary).isEqual(to: onDisk.filter { $0.key != "watch.incognito" }))
        let restart = WatchSessions(preferences: preferences, fixture: true, account: account)
        #expect(restart.current.incognito && restart.current.library.saved.isEmpty)
        temporary.playback.aggressivePreloading = true
        sessions.setIncognito(false)
        #expect(sessions.current === normal && sessions.current.browser !== browser)
        #expect(sessions.current.account === account && account.allowsActions)
        #expect(sessions.current.library === library && library.playback.aggressivePreloading)
        #expect(library.saved == [sample] && library.queue == [sample] && library.playlists.count == 1)
        #expect(library.recentSearches == ["turbines"] && library.hasWatched(sample.id))
        #expect(!library.feedback.isEmpty && !library.hasWatched(film.id))
        #expect(WatchSessions(preferences: preferences, fixture: true).current.library.recentSearches == ["old guest search"])
        sessions.setIncognito(true)
        #expect(sessions.current.library !== temporary && sessions.current.library.saved.isEmpty)
        // A persisted switch cannot strand someone if the connected grant is gone.
        let disconnected = WatchSessions(preferences: preferences, fixture: true)
        #expect(!disconnected.current.incognito && !preferences.bool(forKey: "watch.incognito"))
    }

    @MainActor @Test func ratingsAreSharedWithoutAToastAndUnsubscribingStopsTheBell() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: root)
            preferences.removePersistentDomain(forName: suite)
        }
        let model = IllucetAppModel(persistence: IllucetPersistence(rootURL: root), fixtureModeOverride: true)
        defer { model.saveTask?.cancel(); model.sponsorBlockPreviewTask?.cancel() }
        try await model.waitForShortcutStartup()
        let server = WatchServiceFixture()
        let account = try await connected(to: server, actions: true)
        model.watchSessions = WatchSessions(preferences: preferences, fixture: true, account: account)
        let library = model.watchLibrary
        let home = WatchActions()
        let player = WatchActions()
        let target = WatchServiceFixture.target
        let clip = WatchVideo(id: WatchServiceFixture.video, title: "Film", creator: "Studio", channelID: target)
        let before = library.engagement.version(for: clip.id)
        let tapped = home.rate(.like, video: clip, model: model)
        #expect(tapped && library.engagement.ratings[clip.id] == .like)
        let limit = ContinuousClock.now.advanced(by: .seconds(5))
        while library.engagement.version(for: clip.id) < before + 2, ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(home.notice == nil && home.failure == nil)
        await player.loadStatus(for: clip, model: model)
        #expect(library.engagement.ratings[clip.id] == .like)
        player.subscribe(clip, model: model)
        while player.writing, ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
        #expect(library.engagement.subscriptions[target] == "subId=")
        library.alerts.set(.all, channel: target, name: "Studio")
        #expect(library.alerts.hasRules)
        home.subscribe(clip, model: model, remove: true)
        while home.writing, ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
        #expect(library.engagement.subscriptions[target] == nil && !library.alerts.hasRules)
        #expect(await server.actions == ["rating-like", "subscribe", "unsubscribe"])
    }

    @MainActor @Test func featuredChannelsCheckSubscriptionStatusInOneRead() async throws {
        let server = WatchServiceFixture()
        let account = try await connected(to: server, actions: false)
        let owner = WatchServiceFixture.owner
        let targets = (2...13).map { "UC01234567890123456789" + String(format: "%02d", $0) }
        let found = try await account.subscriptions(targets: targets, owner: owner)
        #expect(found == [WatchServiceFixture.target: "subId="])
        #expect(await server.groupedReads == 1)
        for list in [[], [targets[0], targets[0]], ["not-a-channel"]] {
            await #expect(throws: YouTubeError.self) {
                try await account.subscriptions(targets: list, owner: owner)
            }
        }
        #expect(await server.groupedReads == 1)
        await #expect(throws: YouTubeError.self) {
            try await account.subscriptions(targets: Array(targets.dropFirst()) + ["UC0123456789012345678999"], owner: owner)
        }
        await server.mismatch()
        await #expect(throws: YouTubeError.self) {
            try await account.subscriptions(targets: targets, owner: owner)
        }
        #expect(await server.actions.isEmpty)
    }

    @MainActor @Test func subscriptionDirectoryUsesAlphabeticalChannelPagesAndRejectsForeignRows() async throws {
        let server = WatchServiceFixture()
        let account = try await connected(to: server, actions: false)
        let page = try await account.subscribedChannels(owner: WatchServiceFixture.owner, pageToken: nil)
        #expect(page.rows.count == 1 && page.rows.first?.title == "Studio" && page.next == "next")
        #expect(page.rows.first?.target.channelID == WatchServiceFixture.target)
        let last = try await account.subscribedChannels(owner: WatchServiceFixture.owner, pageToken: page.next)
        #expect(last.rows.isEmpty && last.next == nil)
        #expect(await server.actions.isEmpty)
    }

    @MainActor @Test func portraitRestoresBeforeNetworkAndIsRemovedOnSignOut() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = TestGrantStorage()
        let server = WatchServiceFixture()
        let owner = WatchServiceFixture.owner
        let api = YouTubeAPI(send: { try await server.respond($0) })
        func launch() -> YouTubeAuthorization {
            YouTubeAuthorization(.watch, api: api, storage: storage, portraitDirectory: root)
        }
        func signIn(_ account: YouTubeAuthorization) async throws {
            let request = try YouTubeOAuthRequest(clientID: "123456-test.apps.googleusercontent.com", purpose: .watch)
            let callback = try #require(URL(string: request.redirect + "?code=test&state=" + request.state))
            try await account.authorize(request, callback: callback)
        }
        func render(_ account: YouTubeAuthorization, size: CGFloat, incognito: Bool = false) throws -> Data {
            let renderer = ImageRenderer(content: WatchProfilePicture(account: account, size: size, incognito: incognito))
            return try #require(renderer.uiImage?.pngData())
        }
        let account = launch()
        try await signIn(account)
        let profile = try await account.watchProfile(owner: owner)
        let portrait = try #require(account.portrait)
        let initial = try render(account, size: 27)
        let source = UIGraphicsImageRenderer(size: CGSize(width: 340, height: 260)).image { context in
            UIColor.systemOrange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 340, height: 260))
        }
        await portrait.refresh(from: profile) { url in
            #expect(url == profile.picture)
            return source
        }
        let expected = try render(account, size: 27)
        #expect(expected != initial)
        let disguised = try render(account, size: 27, incognito: true)
        #expect(disguised != expected && disguised != initial)
        #expect(try render(account, size: 27) == expected)
        let large = try render(account, size: 74)
        let stored = try #require(portrait.image(for: owner))
        #expect(stored.cgImage?.width == 224 && stored.cgImage?.height == 224)
        let file = root.appending(path: "portrait.plist")
        let bytes = try Data(contentsOf: file)
        #expect(bytes.count < 256 * 1024)
        for forbidden in ["https://", owner, "test-grant", "renew-test", "googleusercontent.com"] {
            #expect(bytes.range(of: Data(forbidden.utf8)) == nil)
        }
        // No profile call or image loader runs between construction and these two renders.
        let restored = launch()
        #expect(try render(restored, size: 27) == expected)
        #expect(try render(restored, size: 74) == large)
        let saved = try #require(restored.portrait)
        #expect(saved.image(for: WatchServiceFixture.target) == nil)
        let same = WatchChannelProfile(channel: profile.channel, handle: nil,
                                       picture: WatchPicture.url("Example987654"), likes: nil)
        await saved.refresh(from: same) { _ in Issue.record("A size or host change fetched the same portrait"); return nil }
        let fresh = WatchChannelProfile(channel: profile.channel, handle: nil,
                                        picture: WatchPicture.url("NewPicture123"), likes: nil)
        await saved.refresh(from: fresh) { _ in nil }
        #expect(try Data(contentsOf: file) == bytes)
        #expect(try render(restored, size: 27) == expected)
        let replacement = UIGraphicsImageRenderer(size: CGSize(width: 85, height: 85)).image { context in
            UIColor.cyan.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 85, height: 85))
        }
        await saved.refresh(from: fresh) { _ in replacement }
        #expect(try render(restored, size: 27) != expected)
        #expect(try render(launch(), size: 27) == render(restored, size: 27))
        try await restored.disconnect()
        #expect(restored.channel == nil && saved.image(for: owner) == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try await signIn(restored)
        #expect(saved.image(for: owner) == nil)
        await saved.refresh(from: fresh) { _ in replacement }
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @MainActor @Test func latePortraitsNeverCrossSessionsOrOwners() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "portrait.plist")
        let portrait = WatchAccountPortrait(directory: root)
        let owner = WatchServiceFixture.owner, other = WatchServiceFixture.target
        let profile = WatchChannelProfile(channel: .init(id: owner, title: "Studio"), handle: nil,
                                          picture: WatchPicture.url("ChannelPicture"), likes: nil)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 60, height: 60)).image { _ in }
        portrait.restore(for: owner)
        await portrait.refresh(from: profile) { _ in
            portrait.disconnect()
            portrait.restore(for: owner)
            return image
        }
        #expect(portrait.image(for: owner) == nil && !FileManager.default.fileExists(atPath: file.path))
        await portrait.refresh(from: profile) { _ in image }
        portrait.restore(for: other)
        #expect(portrait.image(for: owner) == nil && portrait.image(for: other) == nil)
        await portrait.refresh(from: profile) { _ in Issue.record("A previous channel should not fetch"); return image }
        try Data("corrupt".utf8).write(to: file)
        portrait.restore(for: owner)
        #expect(portrait.image(for: owner) == nil)
        await portrait.refresh(from: profile) { _ in image }
        #expect(portrait.image(for: owner) != nil)
        portrait.disconnect()
        #expect(!FileManager.default.fileExists(atPath: file.path))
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
        try await account.postComment(" Hello 1:23 ", video: sample.id, owner: owner)
        await #expect(throws: YouTubeError.invalidResponse) { try await account.postComment("  ", video: sample.id, owner: owner) }
        await server.changeOwner()
        await #expect(throws: YouTubeError.channelChanged) { try await account.postComment("Hello", video: sample.id, owner: owner) }
        await #expect(throws: YouTubeError.channelChanged) {
            try await account.rate(.like, video: sample.id, owner: owner)
        }
        let received = await server.actions
        #expect(received == ["rating-like", "rating-dislike", "rating-none", "subscribe", "unsubscribe", "playlist", "comment"])
    }

    @MainActor @Test func quickSaveIsPerLaunchAndProfileAndNeverDeletesAnotherItem() async throws {
        let suite = "FlowSave." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let server = WatchServiceFixture()
        let account = try await connected(to: server, actions: true)
        let owner = WatchServiceFixture.owner
        let lists = try await account.playlists(owner: owner, pageToken: nil)
        let list = try #require(lists.items.first)
        let library = WatchLibrary(preferences: prefs, fixture: true, account: account)
        let remote = WatchSaveDestination.youtube(list)
        #expect(library.engagement.destination == nil)
        try await library.setSaved(true, video: sample, in: remote, account: account)
        #expect(library.engagement.destination == remote && library.contains(sample.id, in: remote))
        let entry = try #require(library.engagement.playlistEntries[list.id]?[sample.id])
        #expect(!entry.alreadyPresent)
        await #expect(throws: YouTubeError.invalidResponse) {
            try await account.removeFromPlaylist(list, video: "sampleFilm1", owner: owner, entry: entry)
        }
        let reopened = WatchLibrary(preferences: prefs, fixture: true, account: account)
        #expect(reopened.engagement.destination == nil && reopened.engagement.playlistEntries.isEmpty)
        try await reopened.setSaved(true, video: sample, in: remote, account: account)
        #expect(reopened.engagement.playlistEntries[list.id]?[sample.id]?.alreadyPresent == true)
        #expect(await server.actions == ["playlist"])
        try await reopened.setSaved(false, video: sample, in: remote, account: account)
        #expect(reopened.engagement.destination == nil && !reopened.contains(sample.id, in: remote))
        #expect(await server.actions == ["playlist", "remove-playlist-item"])
        library.selectProfile(channel: nil)
        #expect(library.engagement.destination == nil && library.engagement.playlistEntries.isEmpty)
        let first = try #require(library.createPlaylist("Road trip", adding: sample))
        let next = WatchVideo(id: "sampleFilm1", title: "Test")
        #expect(library.engagement.destination == .local(first))
        try await library.setSaved(true, video: next, in: .local(first), account: account)
        #expect(library.playlists.first?.videos.map(\.id) == [sample.id, next.id])
        try await library.setSaved(false, video: next, in: .local(first), account: account)
        #expect(library.engagement.destination == nil && library.contains(sample.id, in: .local(first)))
        try await library.setSaved(true, video: next, in: .saved, account: account)
        #expect(library.engagement.destination == .saved)
        library.toggleSaved(next)
        #expect(library.engagement.destination == nil)
        try await library.setSaved(true, video: next, in: .local(first), account: account)
        library.deletePlaylist(first)
        #expect(library.engagement.destination == nil)
        #expect(await server.actions.count == 2)
    }

    @Test func googlePermissionsFollowActualConsentAndNeverExceedTheLocalChoice() throws {
        let watch = YouTubePurpose.watch
        let read = watch.scopes[0], write = watch.scopes(actions: true)[1]
        #expect(try watch.grantedActions(scope: write, requested: true, refreshing: false))
        #expect(try watch.grantedActions(scope: read + " " + write, requested: true, refreshing: false))
        #expect(try !watch.grantedActions(scope: read, requested: true, refreshing: false))
        #expect(try !watch.grantedActions(scope: write, requested: false, refreshing: false))
        #expect(try !watch.grantedActions(scope: nil, requested: true, refreshing: false))
        #expect(try watch.grantedActions(scope: nil, requested: true, refreshing: true))
        #expect(throws: YouTubeError.denied) { try watch.grantedActions(scope: "openid", requested: true, refreshing: false) }
        #expect(throws: YouTubeError.denied) {
            try YouTubePurpose.upload.grantedActions(scope: read, requested: false, refreshing: false)
        }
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
        let restricted = try await connected(to: server, actions: true)
        #expect(restricted.channel?.id == owner && !restricted.allowsActions)
        restricted.reload()
        #expect(!restricted.allowsActions)
        await #expect(throws: YouTubeError.denied) { try await restricted.rate(.like, video: sample.id, owner: owner) }
        _ = try await account.accessToken(for: owner, renew: true)
        #expect(!account.allowsActions)
        account.reload()
        #expect(account.channel?.id == owner && !account.allowsActions)
        await #expect(throws: YouTubeError.denied) { try await account.rate(.like, video: sample.id, owner: owner) }
        #expect(!YouTubePurpose.upload.scopes(actions: true).contains(where: { $0.contains("force-ssl") }))
    }
}

extension WatchTests {
    @MainActor @Test("Authorized public Shorts buffer",
        .enabled(if: ProcessInfo.processInfo.environment["ILLUCET_SHORTS_LIVE"] == "1"))
    func authorizedShortsBuffer() async throws {
        let runtime = RuntimeEnvironment()
        let channel = "UCBJycsmduvYEL83R_U4JriQ"
        let page = try await runtime.watchChannel(channel, tab: .shorts)
        let clips = Array(page.items.filter {
            $0.identifiedShort && ($0.channelID == nil || $0.channelID == channel)
        }.prefix(3))
        try #require(clips.count == 3)
        let buffer = WatchPlaybackBuffer()
        defer { buffer.clear() }
        let began = ContinuousClock.now
        var lookups = [String: Int]()
        @MainActor func load(_ id: String, _ catalog: WatchStreamCatalog) async throws -> WatchPlaybackStart {
            lookups[id, default: 0] += 1
            let start = try await runtime.watchPlayback(for: id, catalog: catalog)
            print("Short metadata after \(began.duration(to: .now)), likes \(start.summary?.likes != nil), comments \(start.summary?.commentCount != nil)")
            return start
        }
        await buffer.prepareShorts(clips, speed: 2, resume: { _ in 0 }, load: load)
        let automatic = buffer.preparedCount
        print("Automatic depth \(automatic) at 2x after \(began.duration(to: .now))")
        try #require(automatic > 0)
        // Exercise all three handoffs even if the network sample only supported one.
        if automatic < clips.count {
            for (index, clip) in clips.enumerated().dropFirst(automatic) {
                await buffer.prepareNext(clip, resumeAt: 0, speed: 2, distance: index + 1) {
                    try await load(clip.id, $0)
                }
            }
        }
        let prepared = buffer.preparedCount
        let limited = !buffer.canSpeculate()
        print("Prepared \(prepared)/\(clips.count) Shorts in \(began.duration(to: .now)) after \(lookups.values.reduce(0, +)) lookups. Service limit \(limited).")
        try #require(prepared == clips.count, "All three clips must be ready before checking reuse. Service limit \(limited).")
        #expect(lookups.count == clips.count)
        #expect(buffer.still(for: "sampleFilm1") == nil)
        for clip in clips {
            let warm = try #require(buffer.still(for: clip.id))
            let start = try #require(buffer.recent(clip.id))
            #expect(start.summary?.video.id == clip.id)
            let source = try #require(start.sources.first)
            let player = try #require(buffer.takeNext(clip.id, source: source))
            #expect(warm === player && buffer.still(for: clip.id) == nil)
            defer { player.replaceCurrentItem(with: nil) }
            #expect(player.isMuted && player.rate == 0)
            #expect(player.currentItem?.status == .readyToPlay)
            let ready = ContinuousClock.now
            while player.currentItem?.loadedTimeRanges.isEmpty == true, ready.duration(to: .now) < .seconds(5) {
                try await Task.sleep(for: .milliseconds(25))
            }
            let seconds = player.currentItem?.loadedTimeRanges.first?.timeRangeValue.duration.seconds ?? 0
            print("Short prepared with \(seconds) seconds buffered")
            #expect(seconds > 0)
            let layer = AVPlayerLayer(player: player)
            layer.frame = CGRect(x: 0, y: 0, width: 180, height: 320)
            let requested = ContinuousClock.now
            player.playImmediately(atRate: 1)
            while !layer.isReadyForDisplay && requested.duration(to: .now) < .seconds(4) {
                try await Task.sleep(for: .milliseconds(10))
            }
            player.pause()
            print("Short first frame ready \(layer.isReadyForDisplay) after \(requested.duration(to: .now))")
            #expect(layer.isReadyForDisplay)
            layer.player = nil
            if clip.id == clips.first?.id {
                let start = try #require(buffer.recent(clip.id))
                let epoch = buffer.epoch
                buffer.movingToShort(clips[1].id, fromPrevious: clip.id)
                try #require(buffer.retainShort(start, player: player, choice: false, epoch: epoch))
                #expect(buffer.preparedCount == 2)
                let other = clips[1].id
                let forward = try #require(buffer.recent(other))
                let nextSource = try #require(forward.sources.first)
                let next = try #require(buffer.takeNext(other, source: nextSource))
                buffer.keepPrepared([other, clips[2].id], transferring: clip.id)
                buffer.movingToShort(clip.id, fromPrevious: nil, fromNext: other)
                // A limit on an unrelated lookup must not throw away either
                // of the two players a back-and-forth swipe already owns.
                buffer.suspendLookup("sampleFilm1", .limited)
                let retained = buffer.retainShort(forward, player: next, choice: true, epoch: epoch)
                try #require(retained)
                #expect(!buffer.canSpeculate())
                #expect(buffer.still(for: other) === next && buffer.previousCaptions(for: other) == true)
                #expect(buffer.preparedCount == 2)
                #expect(buffer.previousCaptions(for: clip.id) == false)
                #expect(buffer.still(for: clip.id) === player)
                let reuse = try #require(buffer.takeNext(clip.id, source: source))
                #expect(reuse === player && reuse.currentItem?.status == .readyToPlay)
                #expect(reuse.currentItem?.loadedTimeRanges.isEmpty == false)
                #expect(buffer.takeNext(clip.id, source: source) == nil)
                buffer.movingToShort(clips[1].id, fromPrevious: clip.id)
                try #require(buffer.retainShort(start, player: reuse, choice: nil, epoch: epoch))
                buffer.beginShort(clip.id)
                let reopened = try #require(buffer.takeNext(clip.id, source: source))
                buffer.leaveShorts(clip.id)
                try #require(buffer.retainShort(start, player: reopened, choice: nil, epoch: epoch))
                buffer.beginShort(clip.id)
                let homeReturn = try #require(buffer.takeNext(clip.id, source: source))
                #expect(homeReturn === player && homeReturn.currentItem?.loadedTimeRanges.isEmpty == false)
                // The view task can be cancelled first on a quick back gesture.
                try #require(buffer.retainShort(start, player: homeReturn, choice: nil, epoch: epoch))
                buffer.leaveShorts(clip.id)
                buffer.endShorts()
                #expect(reuse.currentItem == nil)
            }
        }
        #expect(buffer.preparedCount == 0)
    }

    @MainActor @Test("Public first comment page and individual reply requests",
        .enabled(if: ProcessInfo.processInfo.environment["ILLUCET_DISCUSSION_LIVE"] == "1"))
    func authorizedWatchDiscussion() async throws {
        let runtime = RuntimeEnvironment()
        _ = try await runtime.startedPython()
        let lookup = WatchPlaybackBuffer()
        defer { lookup.clear() }
        var fulfilled = 0
        for (index, id) in ["NhM-Y89s8yo", "zHRSYjrXkb4", "_9Jn2j6tcO0"].enumerated() {
            let opened = ContinuousClock.now
            let stream = await lookup.resolve(id, playback: true) { catalog in
                let reply = try await lookup.opening(id, catalog: catalog, runtime: runtime, short: true)
                print("Discussion \(index) \(catalog == .quick ? "quick" : "full") routes \(reply.sources.count), " +
                      "eligible \(reply.retryable == true), summary \(reply.summary != nil)")
                return reply
            }
            if let refusal = lookup.refusal(for: id) { throw refusal.reason }
            if let stream { #expect(stream.valid(for: id) && !stream.sources.isEmpty) }
            let resolved = ContinuousClock.now
            let page = try await runtime.watchDetails(for: id, firstPage: true)
            let parents = page.threads.filter { $0.hasReplies == true }
            print("Discussion \(index) lookup \(opened.duration(to: resolved)), roots \(resolved.duration(to: .now)), " +
                  "\(page.threads.count) threads, \(parents.count) expandable, stream \(stream?.sources.count ?? 0), totals \(page.likes != nil && page.commentCount != nil)")
            #expect(page.commentsAvailable && !page.threads.isEmpty)
            #expect(page.video.id == id && page.comments.count <= 24)
            for (number, parent) in parents.prefix(3).enumerated() {
                let started = ContinuousClock.now
                let replies = try await runtime.watchReplies(for: id, parent: parent.id)
                print("Discussion \(index) thread \(number) received \(replies.count) replies in \(started.duration(to: .now))")
                #expect(replies.allSatisfy { $0.parent == parent.id })
                if !replies.isEmpty { fulfilled += 1; break }
            }
        }
        #expect(fulfilled > 0)
    }

    @MainActor @Test("Authorized public native stream",
        .enabled(if: ProcessInfo.processInfo.environment["ILLUCET_WATCH_STREAM_LIVE"] == "1"))
    func authorizedWatchStream() async throws {
        let runtime = RuntimeEnvironment()
        let began = ContinuousClock.now
        let lookup = WatchPlaybackBuffer()
        var lookups = [WatchStreamCatalog]()
        let found = await lookup.resolve(sample.id, playback: true) { catalog in
            lookups.append(catalog)
            let response: WatchPlaybackStart
            do { response = try await runtime.watchPlayback(for: sample.id, catalog: catalog) }
            catch let failure as WatchStreamFailure {
                print("Playback catalog returned \(failure).")
                throw failure
            }
            print("Playback catalog \(catalog == .quick ? "quick" : "full"), \(response.sources.count) sources, retryable \(response.retryable == true)")
            return response
        }
        #expect(lookups.filter { $0 == .quick }.count <= 2 && lookups.filter { $0 == .full }.count <= 1)
        if let refusal = lookup.refusal(for: sample.id) { throw refusal.reason }
        let start = try #require(found)
        lookup.clear()
        print("Guest playback lookup took \(began.duration(to: .now)).")
        let related = start.related
        let movies = related.filter { !$0.identifiedShort }
        let labeled = movies.filter { $0.duration != nil && $0.publishedAt != nil && $0.views != nil }
        let named = movies.filter { $0.creator != nil && $0.channelID != nil }
        print("Public cards with a channel \(named.count), length \(movies.filter { $0.duration != nil }.count), " +
              "age \(movies.filter { $0.publishedAt != nil }.count), views \(movies.filter { $0.views != nil }.count)")
        print("Public watch-next yielded \(movies.count) videos (\(labeled.count) with length, age and views) and \(related.count - movies.count) Shorts.")
        #expect(related.count <= 24 && Set(related.map(\.id)).count == related.count)
        #expect(related.allSatisfy { $0.valid && $0.id != start.id && $0.accountMetadata != true })
        let sources = start.sources
        #expect(start.summary?.video.id == "YE7VzlLtp-4")
        #expect(start.summary?.comments.isEmpty == true)
        let count = sources.count
        print("Public playback sources: \(count)")
        try #require(count > 0)
        let buffer = WatchPlaybackBuffer()
        // Separate lookup time from a displayable frame. Never log media URLs.
        func measure(_ source: WatchStream, prepared: AVPlayer?, label: String,
                     remaining: ArraySlice<WatchStream> = []) async throws -> YouTubePlayback {
            let began = ContinuousClock.now
            let backup = source.hasReadyBackup(in: remaining)
            let route = source.audioURL == nil ? (source.hls ? "HLS" : "combined") : "paired"
            print("\(label) trying \(route) at \(source.height)p, backup ready \(backup).")
            let playback = YouTubePlayback()
            let layer = AVPlayerLayer(player: prepared)
            layer.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.layer.addSublayer(layer)
            let play = Task {
                await playback.playNative(source, start: 0, speed: 1, hold: 2, presentation: .preview,
                                          hasBackup: backup, prepared: prepared,
                                          captionLoader: WatchCaptions.loader(for: source, id: sample.id, runtime: runtime))
            }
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
                        #expect((590...603).contains(playback.duration))
                        if source.audioURL != nil, let item = native.currentItem {
                            let isIndexed = item is WatchIndexedItem
                            print("\(label) indexed playback \(isIndexed).")
                            let sought = await native.seek(to: CMTime(seconds: 81, preferredTimescale: 600),
                                                           toleranceBefore: .zero, toleranceAfter: .zero)
                            try #require(sought)
                            for _ in 0..<150 where native.currentTime().seconds < 81.08 {
                                try await Task.sleep(for: .milliseconds(20))
                            }
                            let seconds = native.currentTime().seconds
                            let audio = item.tracks.contains { $0.isEnabled && $0.assetTrack?.mediaType == .audio }
                            #expect(audio && layer.isReadyForDisplay && seconds >= 81.08 && seconds < 84.5)
                            print("\(label) after seek \(seconds)s, enabled audio \(audio).")
                        }
                        let size = native.currentItem?.presentationSize ?? .zero
                        print("Displayed video dimensions \(Int(size.width)) x \(Int(size.height))")
                        print("Native playback advanced, duration \(Int(playback.duration))s.")
                        if prepared != nil {
                            // An idle CC button no longer means a track was discovered.
                            // Exercise native selection only when the stream contains one.
                            #expect(playback.captions == false)
                            if let item = native.currentItem,
                               let group = try? await item.asset.loadMediaSelectionGroup(for: .legible),
                               !group.options.isEmpty {
                                func checkTrack(_ on: Bool) async throws {
                                    #expect(playback.captions == on)
                                    for _ in 0..<80 {
                                        if (item.currentMediaSelection.selectedMediaOption(in: group) != nil) == on { break }
                                        try await Task.sleep(for: .milliseconds(25))
                                    }
                                    #expect((item.currentMediaSelection.selectedMediaOption(in: group) != nil) == on)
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
                                print("No embedded caption track, remote CC left off.")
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
                } else if displayed || playback.startIssue != nil { break }
            }
            play.cancel()
            await play.value
            if let issue = playback.startIssue {
                print("\(label) \(issue) after \(began.duration(to: .now)).")
                if let reason = issue.refusal { throw reason }
            }
            return playback
        }

        _ = try await measure(sources[0], prepared: nil, label: "Resolved stream", remaining: sources.dropFirst())
        let preparation = ContinuousClock.now
        await buffer.prepareNext(sample, resumeAt: 0, speed: 2) { _ in start }
        print("Preparation before immediate tap \(preparation.duration(to: .now)).")
        var played: WatchStream?
        for (index, source) in sources.enumerated() {
            let prepared = buffer.takeNext(sample.id, source: source)
            if source.url == sources.first?.url {
                let next = try #require(prepared)
                #expect(next.rate == 0 && next.isMuted && next.currentTime().seconds < 0.1)
                let buffered = next.currentItem?.loadedTimeRanges.first?.timeRangeValue.duration.seconds ?? 0
                print("Next video buffered \(buffered)s while paused.")
            }
            let playback = try await measure(source, prepared: prepared, label: prepared == nil ? "Fallback" : "Preloaded",
                                             remaining: sources.dropFirst(index + 1))
            if played == nil && playback.position > 1 && playback.hasPlayed && playback.duration > 580 {
                played = source
            }
        }

        // Use separate items and the same guest source to isolate the rapid
        // recommendation → Previous handoff from extraction and CDN variance.
        let source = try #require(played)
        var previous: Task<Void, Never>?
        defer { previous?.cancel() }
        for offset in [37.0, 81.0, 37.25] {
            let playback = YouTubePlayback()
            let outgoing = previous
            outgoing?.cancel()
            previous = Task {
                await playback.playNative(source, start: offset, speed: 1, hold: 2, presentation: .movie)
            }
            await outgoing?.value
            var resumed = false
            let deadline = ContinuousClock.now.advanced(by: .seconds(17))
            while ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(15))
                guard let player = playback.native, player.timeControlStatus == .playing,
                      let item = player.currentItem, player.currentTime().seconds >= offset + 0.08 else { continue }
                #expect(!player.isMuted && !playback.muted && player.volume > 0)
                #expect(AVAudioSession.sharedInstance().category == .playback)
                let audible = item.tracks.contains { $0.isEnabled && $0.assetTrack?.mediaType == .audio }
                if audible {
                    let elapsed = player.currentTime().seconds - offset
                    #expect(elapsed < 2)
                    print("Movie handoff at \(offset)s advanced \(elapsed)s with audio enabled.")
                    resumed = true
                    break
                }
            }
            try #require(resumed)
        }
        previous?.cancel()
        await previous?.value

        // Treat a proven, eligible first catalog as exhausted. An actual
        // refusal must never trigger this exercise or another stream attempt.
        guard start.canExpand == true else { return }
        let beganRecovery = ContinuousClock.now
        let recovered = await lookup.resolve(sample.id, playback: true, afterFailure: start) { catalog in
            #expect(catalog == .full)
            let reply = try await lookup.opening(sample.id, catalog: catalog, runtime: runtime)
            print("Playback catalog recovery returned \(reply.sources.count) sources in \(beganRecovery.duration(to: .now)).")
            return reply
        }
        defer { lookup.clear() }
        if let refused = lookup.refusal(for: sample.id) { throw refused.reason }
        guard let recovered else {
            print("Playback catalog offered no distinct alternative.")
            return
        }
        #expect(recovered.canExpand != true && recovered.valid(for: sample.id))
        var advanced = false
        for (index, next) in recovered.sources.enumerated() {
            try #require(!sources.contains { $0.sameMedia(as: next) })
            let playback = try await measure(next, prepared: nil, label: "Recovery",
                                             remaining: recovered.sources.dropFirst(index + 1))
            if playback.hasPlayed && playback.position > 1 && playback.duration > 580 {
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
            exporter: ExportManager(documentsRootURL: documents.appending(path: "Downloads"), shareRootURL: root.appending(path: "Share")),
            streamDownloader: StreamDownloadService(sessionIdentifier: "com.local.illucet." + name),
            outputResolver: SavedOutputResolver(documentsURL: documents, temporaryURL: temporary))
        defer {
            model.updateTask?.cancel()
            model.batchUpdateTask?.cancel()
            model.saveTask?.cancel()
            model.sponsorBlockPreviewTask?.cancel()
        }
        try await model.waitForShortcutStartup()
        await model.coordinator.resumeForegroundJobs()
        model.watchSessions = WatchSessions(preferences: defaults, fixture: true)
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
            #expect(job.isFlowDownload && job.relativeOutputDirectory == "Flow")
            #expect(model.regularJobs.isEmpty && model.queueTabBadge == nil)
            #expect(model.flowDownloadStatus(sample.id)?.id == job.id)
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
            #expect(extras.likes != nil)
            #expect(extras.publishedAt != nil && extras.description?.isEmpty == false)
            #expect(extras.artwork?.isEmpty == false)
            #expect(extras.requested == 35 && (1...35).contains(roots.count))
            #expect(extras.comments.allSatisfy { $0.publishedAt == nil })
            for root in roots {
                #expect(extras.comments.filter { $0.parent == root.id }.count <= 5)
            }
            #expect(!job.configuration.effectiveSponsorBlock.isEnabled)
            #expect(output.standardizedFileURL.path.hasPrefix(documents.standardizedFileURL.path + "/Downloads/Flow/"))
            #expect(model.regularJobs.isEmpty && model.regularHistory.isEmpty && model.queueTabBadge == nil)
            let finished = try #require(model.flowDownloadHistory.first)
            #expect(finished.jobID == job.id && model.flowDownloadStatus(sample.id)?.phase == .saved)
            #expect(output.pathExtension.lowercased() == "mp4")
            #expect(FileManager.default.fileExists(atPath: output.path))
            #expect(probe.videoStreamCount > 0 && probe.audioStreamCount > 0)
            let height = probe.streams.compactMap(\.video?.height).max() ?? 0
            #expect(height > 0 && height <= 1080)
            #expect(probe.streams.contains { $0.codecName == "h264" })
            print("Watch MP4 verified • \(height)p • \(probe.fileSize) bytes • \(probe.streams.compactMap(\.codecName))")
            await model.removeFlowFile(finished)
            #expect(!FileManager.default.fileExists(atPath: output.path))
            #expect(model.flowDownloadHistory.isEmpty && model.flowDownloadStatus(sample.id) == nil)
            #expect(await model.watchOffline.read(job.id, videoID: sample.id) == nil)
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

    init(data: Data, hold: Bool = true) { self.data = data; self.hold = hold }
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
