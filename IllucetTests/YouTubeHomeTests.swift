import Foundation
import Synchronization
import Testing
@testable import Illucet

@Suite("Personal Home") @MainActor
struct YouTubeHomeTests {
    private final class CallCount: Sendable {
        let value = Mutex(0)
    }

    private final class Memory: AccountSecureStorage {
        let data = Mutex<Data?>(nil)
        func read() -> Data? { data.withLock { $0 } }
        func write(_ data: Data) { self.data.withLock { $0 = data.isEmpty ? nil : data } }
    }

    private var cookies: [YouTubeAccountCookie] {
        ["LOGIN_INFO", "SAPISID"].map { name in
            YouTubeAccountCookie(domain: ".youtube.com", path: "/", name: name, value: "example",
                                 secure: true, expires: nil)
        }
    }
    private let id = "ABCDE123456"
    private let owner = "UCabcdefghijklmnopqrstuv"

    private func response(signedIn: Bool? = true, next: String? = nil, continuation: Bool = false,
                          mobile: Bool = false, empty: Bool = false) throws -> Data {
        let video: [String: Any] = [
            "title": ["simpleText":"A regular video"], "videoId": continuation ? "ABCDE123457" : id,
            "lengthText":["simpleText":"1:02:03"], "publishedTimeText":["simpleText":"3 hours ago"],
            "shortViewCountText":["simpleText":"1.2M views"],
            "ownerText":["runs":[["text":continuation ? "Another channel" : "The channel",
                                  "navigationEndpoint":["browseEndpoint":["browseId":continuation ? "UCzyxwvutsrqponmlkjihgfe" : owner]]]]]
        ]
        let shorts: [[String:Any]] = (1...4).map { index in
            let endpoint = index == 1 ? "watchEndpoint" : "reelWatchEndpoint"
            let short: [String:Any] = [
                "onTap":["innertubeCommand":[endpoint:["videoId":"clip000000\(index)"]]],
                "overlayMetadata":["primaryText":["content":"Clip \(index)"]]
            ]
            return ["richItemRenderer":["content":["shortsLockupViewModel":short]]]
        }
        let movie = ["richItemRenderer":["content":["videoRenderer":video]]]
        var items: [[String:Any]] = empty ? [] : [
            movie, movie,
            ["adSlotRenderer":movie],
            ["richSectionRenderer":["content":["richShelfRenderer":["contents":shorts]]]],
            ["richItemRenderer":["content":["videoRenderer":["videoId":"bad", "title":["simpleText":"Ignore"]]]]]
        ]
        if let next { items.append(["continuationItemRenderer":["continuationEndpoint":["continuationCommand":["token":next]]]]) }
        var context: [String:Any] = ["visitorData":"visitor-1"]
        if let signedIn { context["mainAppWebResponseContext"] = ["loggedOut": !signedIn] }
        var page: [String:Any] = ["responseContext":context]
        if continuation {
            page["onResponseReceivedActions"] = [["appendContinuationItemsAction":["continuationItems":items]]]
        } else {
            let tab: [String:Any] = ["selected":true,"content":["richGridRenderer":["contents":items]]]
            let type = mobile ? "singleColumnBrowseResultsRenderer" : "twoColumnBrowseResultsRenderer"
            page["contents"] = [type:["tabs":[["tabRenderer":tab]]]]
        }
        return try JSONSerialization.data(withJSONObject: page)
    }

    @Test func onlyMatchingVerifiedChannelsCanBatchMissingShortsCounters() {
        let owner = "UC" + String(repeating: "a", count: 22)
        let other = "UC" + String(repeating: "b", count: 22)
        let buffer = WatchPlaybackBuffer()
        let rows = (0..<6).map { WatchVideo(id: "shortClip0\($0)", title: "Test", isShort: $0 != 0) }
        func batch(_ google: String?, _ home: String?) -> [WatchVideo] {
            WatchBrowser.homeStatsBatch(rows, owner: google, homeChannel: home,
                                        pending: [rows[1].id], buffer: buffer)
        }
        #expect(batch(nil, nil).isEmpty && batch(owner, nil).isEmpty && batch(nil, owner).isEmpty)
        #expect(batch(owner, other).isEmpty && batch("bad", "bad").isEmpty)
        buffer.countUpdate(for: rows[2].id)(13, 0)
        buffer.countUpdate(for: rows[3].id)(15, nil)
        let pending = batch(owner, owner)
        #expect(pending.map(\.id) == Array(rows.suffix(3)).map(\.id))
        // The first screen can provide the missing count while account access is pending.
        buffer.countUpdate(for: rows[3].id)(nil, 42)
        let missing = WatchBrowser.homeStatsBatch(pending, owner: owner, homeChannel: owner,
                                                  pending: [], buffer: buffer)
        #expect(missing.map(\.id) == Array(rows.suffix(2)).map(\.id))
    }

    @Test func limitsRequestsToOneService() throws {
        let stray = YouTubeAccountCookie(domain: ".google.com", path: "/", name: "other", value: "private",
                                         secure: true, expires: nil)
        let session = try HomeSession(cookies: cookies + [stray])
        let request = try session.authenticated(YouTubeHomeClient.request(cursor: nil))
        #expect(request.url?.host == "www.youtube.com")
        #expect(request.url?.path == "/youtubei/v1/browse")
        #expect(request.httpShouldHandleCookies == false)
        #expect(request.value(forHTTPHeaderField: "Authorization") != nil)
        #expect(request.value(forHTTPHeaderField: "Cookie")?.contains("other") == false)
        #expect(!String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("lockedSafetyMode"))
        var wrong = request
        wrong.url = URL(string: "https://www.youtube.com.evil.example/youtubei/v1/browse")
        #expect(throws: YouTubeError.invalidResponse) { try session.authenticated(wrong) }
        wrong.url = URL(string: "https://www.youtube.com/youtubei/v1/like")
        #expect(throws: YouTubeError.invalidResponse) { try session.authenticated(wrong) }
        #expect(throws: (any Error).self) { try HomeSession(cookies: Array(cookies.prefix(1))) }
        #expect(!String(reflecting: session).contains("example"))
    }

    @Test func bothLayoutsKeepNativeCardsAndOnlyGenuineShorts() throws {
        for mobile in [false, true] {
            let page = try YouTubeHomePage.read(response(mobile: mobile), cursor: nil)
            #expect(page.videos.map(\.id) == [id,"clip0000001","clip0000002","clip0000003","clip0000004"])
            let movie = try #require(page.videos.first)
            #expect(movie.creator == "The channel")
            #expect(movie.channelID == owner)
            #expect(movie.duration == 3723)
            #expect(movie.viewLabel == "1.2M")
            #expect(movie.ageLabel == "3h ago")
            #expect(movie.views == nil && movie.publishedAt == nil)
            let encoded = String(decoding: try JSONEncoder().encode(movie), as: UTF8.self)
            #expect(!encoded.contains("1.2M") && !encoded.contains("visitor-1"))
            #expect(page.videos.dropFirst().allSatisfy { $0.identifiedShort })
        }
    }

    @Test func unverifiedSessionsAndCorruptPagesAreRejected() throws {
        let signedOut = try response(signedIn: false)
        let missing = try response(signedIn: nil)
        #expect(throws: YouTubeError.signIn) { try YouTubeHomePage.read(signedOut, cursor: nil) }
        #expect(throws: YouTubeError.invalidResponse) { try YouTubeHomePage.read(missing, cursor: nil) }
        #expect(throws: YouTubeError.invalidResponse) { try YouTubeHomePage.read(Data(), cursor: nil) }
        #expect(YouTubeHomePage.Cursor(visitor:"ok", continuation:"bad\"input") == nil)
    }

    @Test func verifiesSessionOnceAndDropsItOnSignOut() async throws {
        let memory = Memory()
        let count = CallCount()
        let response = try response(next:"next-page")
        let client = YouTubeHomeClient(transport:.init { request in
            if request.url?.path != HomeSession.Destination.profile.rawValue { count.value.withLock { $0 += 1 } }
            let http = HTTPURLResponse(url:request.url!, statusCode:200, httpVersion:nil, headerFields:nil)!
            return .init(response:http, data:response)
        })
        let home = YouTubeHome(storage: memory, client: client)
        #expect(home.connection == nil)
        try await home.connect(cookies)
        let source = try #require(home.connection)
        let movies = try await home.recommendations(source:source, start:0, after:[], feedback:.init(),
                                                    hidden:[], showShorts:false)
        #expect(movies.rows.map(\.id) == [id])
        #expect(movies.next == 1)
        let shelf = try await home.recommendations(source:source, start:0, after:[], feedback:.init(hidden:[id]),
                                                   hidden:["clip0000002"], showShorts:true, clipsOnly:true)
        #expect(shelf.rows.map(\.id) == ["clip0000001","clip0000003","clip0000004"])
        #expect(count.value.withLock { $0 } == 1)
        let restored = YouTubeHome(storage:memory, client:client)
        #expect(restored.connection == source)
        try home.disconnect()
        #expect(home.connection == nil && memory.read() == nil)
        await #expect(throws: CancellationError.self) {
            try await home.recommendations(source:source, start:0, after:[], feedback:.init(), hidden:[], showShorts:true)
        }
    }

    @Test func nextPageAcceptsAnotherRealShortShelfWithoutRepeatingTheFirst() async throws {
        let first = try response(next: "new-shelf")
        let second = Data(String(decoding: try response(continuation: true), as: UTF8.self)
            .replacingOccurrences(of: "richShelfRenderer", with: "gridShelfViewModel")
            .replacingOccurrences(of: "clip000000", with: "clip000001").utf8)
        let client = YouTubeHomeClient(transport: .init { request in
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return .init(response: http, data: body.contains("new-shelf") ? second : first)
        })
        let home = YouTubeHome(storage: Memory(), client: client)
        try await home.connect(cookies)
        let source = try #require(home.connection)
        let a = try await home.recommendations(source: source, start: 0, after: [], feedback: .init(), hidden: [], showShorts: true)
        let b = try await home.recommendations(source: source, start: 1, after: a.rows, feedback: .init(), hidden: [], showShorts: true)
        let clips = (a.rows + b.rows).filter(\.identifiedShort).map(\.id)
        #expect(clips.count == 8 && Set(clips).count == 8)
        #expect(clips.contains("clip0000014"))
    }

    @Test func aShortfallCanReadPastAMoviesOnlyPageWithoutLosingTheMovie() async throws {
        let first = try response(next: "more-movies")
        let duplicateClips = try response(next: "more-shorts", continuation: true)
        let next = Data(String(decoding: try response(continuation: true), as: UTF8.self)
            .replacingOccurrences(of: "clip000000", with: "clip000001").utf8)
        let client = YouTubeHomeClient(transport: .init { request in
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return .init(response: http, data: body.contains("more-movies") ? duplicateClips :
                body.contains("more-shorts") ? next : first)
        })
        let home = YouTubeHome(storage: Memory(), client: client)
        try await home.connect(cookies)
        let source = try #require(home.connection)
        let a = try await home.recommendations(source: source, start: 0, after: [], feedback: .init(), hidden: [], showShorts: true)
        let b = try await home.recommendations(source: source, start: 1, after: a.rows, feedback: .init(),
                                              hidden: ["clip0000001"], showShorts: true, neededClips: 4)
        #expect(b.next == nil)
        #expect(b.rows.filter(\.identifiedShort).count == 4)
        #expect(b.rows.contains(where: { $0.id == "ABCDE123457" }))
        #expect(!b.rows.contains(where: { $0.id == "clip0000001" }))
    }

    @Test func continuationSkipsDuplicatesAndStopsOnRepeatedCursor() async throws {
        let first = try response(next:"next-page")
        let second = try response(next:"next-page", continuation:true)
        let client = YouTubeHomeClient(transport: .init { request in
            let body = String(decoding:request.httpBody ?? Data(), as:UTF8.self)
            let http = HTTPURLResponse(url:request.url!, statusCode:200, httpVersion:nil, headerFields:nil)!
            return .init(response:http, data:body.contains("next-page") ? second : first)
        })
        let home = YouTubeHome(storage:Memory(), client:client)
        try await home.connect(cookies)
        let source = try #require(home.connection)
        let a = try await home.recommendations(source:source, start:0, after:[], feedback:.init(), hidden:[], showShorts:true)
        let b = try await home.recommendations(source:source, start:1, after:a.rows, feedback:.init(), hidden:[], showShorts:true)
        #expect(b.next == nil)
        #expect(b.rows.map(\.id) == ["ABCDE123457"])
    }

    @Test func refreshReadsHomeAgainThenUsesOnlyItsNewCursor() async throws {
        let reads = CallCount()
        let first = try response(next: "old-page")
        let repeated = try response(next: "fresh-page")
        let more = try response(next: "after-fresh", continuation: true)
        let client = YouTubeHomeClient(transport: .init { request in
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if request.url?.path == HomeSession.Destination.profile.rawValue { return .init(response: http, data: first) }
            #expect(request.url?.path == "/youtubei/v1/browse")
            #expect(request.cachePolicy == .reloadIgnoringLocalCacheData)
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            let number = reads.value.withLock { count in count += 1; return count }
            if number.isMultiple(of: 2) || number == 1 {
                #expect(body.contains("FEwhat_to_watch"))
                return .init(response: http, data: number == 1 ? first : repeated)
            }
            #expect(body.contains("fresh-page"))
            return .init(response: http, data: more)
        })
        let home = YouTubeHome(storage: Memory(), client: client)
        try await home.connect(cookies)
        let source = try #require(home.connection)
        var page = try await home.recommendations(source: source, start: 0, after: [], feedback: .init(),
                                                  hidden: [], showShorts: true)
        for _ in 0..<3 {
            let prior = page.rows
            page = try await home.recommendations(source: source, start: 0, after: [], feedback: .init(),
                                                  hidden: [], showShorts: true, refresh: true, replacing: prior)
            #expect(page.rows.first?.id != prior.first?.id)
            #expect(page.rows.first(where: \.identifiedShort)?.id != prior.first(where: \.identifiedShort)?.id)
            #expect(page.rows.count == 6 && Set(page.rows.map(\.id)).count == 6)
            #expect(page.next == 2)
        }
        #expect(reads.value.withLock { $0 } == 7)
    }

    @Test func freshOpeningDoesNotUseAnExtraPage() async throws {
        let reads = CallCount()
        let first = try response(next: "more")
        let home = YouTubeHome(storage: Memory(), client: .init(transport: .init { request in
            if request.url?.path != HomeSession.Destination.profile.rawValue { reads.value.withLock { $0 += 1 } }
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return .init(response: http, data: first)
        }))
        try await home.connect(cookies)
        let page = try await home.recommendations(source: #require(home.connection), start: 0, after: [],
              feedback: .init(), hidden: ["clip0000002"], showShorts: true, refresh: true,
              replacing: [.init(id: "ABCDE123457", title: "Old", creator: "Old channel")])
        #expect(reads.value.withLock { $0 } == 2)
        #expect(page.next == 1 && page.rows.first?.id == id)
        #expect(!page.rows.contains { $0.id == "clip0000002" })
    }

    @Test func extraReadFailureKeepsTheRefreshedShelfAndCanRetryTheCursor() async throws {
        let continuations = CallCount()
        let first = try response(next: "more")
        let next = try response(continuation: true)
        let home = YouTubeHome(storage: Memory(), client: .init(transport: .init { request in
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            let following = body.contains("continuation")
            if following, continuations.value.withLock({ count in count += 1; return count }) == 1 {
                throw URLError(.timedOut)
            }
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return .init(response: http, data: following ? next : first)
        }))
        try await home.connect(cookies)
        let source = try #require(home.connection)
        let old = try await home.recommendations(source: source, start: 0, after: [], feedback: .init(),
                                                 hidden: [], showShorts: true)
        let fresh = try await home.recommendations(source: source, start: 0, after: [], feedback: .init(),
                                                   hidden: [], showShorts: true, refresh: true, replacing: old.rows)
        #expect(fresh.rows.count == 5 && fresh.next == 1 && home.problem == nil)
        #expect(fresh.rows.first(where: \.identifiedShort)?.id != old.rows.first(where: \.identifiedShort)?.id)
        let retry = try await home.recommendations(source: source, start: 1, after: fresh.rows, feedback: .init(),
                                                   hidden: [], showShorts: true)
        #expect(retry.rows.map(\.id) == ["ABCDE123457"])
    }

    @Test func noSessionRetainedAfterEmptyFeedOrServerError() async throws {
        for status in [200,403,429,500] {
            let empty = try response(empty:true)
            let memory = Memory()
            let home = YouTubeHome(storage:memory, client:.init(transport:.init { request in
                .init(response: HTTPURLResponse(url:request.url!, statusCode:status, httpVersion:nil, headerFields:nil)!, data:empty)
            }))
            await #expect(throws: YouTubeHome.Failure.self) { try await home.connect(cookies) }
            #expect(memory.read() == nil && home.connection == nil)
            #expect(home.historyConnection == nil && home.searchConnection == nil)
        }
    }

    @Test func newSignInsEnableSearchAndProgressAndRestoresKeepEachChoice() async throws {
        let storage = Memory()
        let home = try connection(profile: menu(owner), storage: storage)
        #expect(home.searchConnection == nil && home.historyConnection == nil)
        try await home.connect(cookies)
        let source = try #require(home.connection)
        #expect(home.searchConnection == source && home.historyConnection == source)

        let restored = YouTubeHome(storage: storage)
        #expect(restored.searchConnection == source && restored.historyConnection == source)
        try restored.savePlays(false)
        let searchOnly = YouTubeHome(storage: storage)
        #expect(searchOnly.searchConnection == source && searchOnly.historyConnection == nil)
        try searchOnly.usePersonalSearch(false)
        let disabled = YouTubeHome(storage: storage)
        #expect(disabled.connection == source)
        #expect(disabled.searchConnection == nil && disabled.historyConnection == nil)
        try disabled.disconnect()
        #expect(storage.read() == nil)

        // Sessions saved before these switches existed never granted access.
        let previous = try HomeSession(cookies: cookies)
        storage.write(try JSONEncoder().encode(previous))
        let legacy = YouTubeHome(storage: storage)
        #expect(legacy.connection == previous.id)
        #expect(legacy.searchConnection == nil && legacy.historyConnection == nil)
    }

    @Test func signedSearchRequiresItsOwnPermissionAndEscapesText() async throws {
        let again = Memory()
        let count = CallCount()
        let page = try response()
        let results = try searchResponse()
        let client = YouTubeHomeClient(transport:.init { request in
            if request.url?.path != HomeSession.Destination.profile.rawValue { count.value.withLock { $0 += 1 } }
            let http = HTTPURLResponse(url:request.url!, statusCode:200, httpVersion:nil, headerFields:nil)!
            if request.url?.path == HomeSession.Destination.search.rawValue {
                #expect(request.value(forHTTPHeaderField: "Authorization") != nil)
                return .init(response: http, data: results)
            }
            return .init(response:http, data:page)
        })
        let home = YouTubeHome(storage:again, client:client)
        try await home.connect(cookies)
        let key = try #require(home.connection)
        let first = try await home.search("test", cursor: nil, source: key)
        #expect(first.page.videos.first?.id == id)
        try home.usePersonalSearch(false)
        #expect(home.searchConnection == nil && home.historyConnection == key)
        await #expect(throws: CancellationError.self) { try await home.search("test",cursor:nil,source:key) }
        #expect(count.value.withLock { $0 } == 2)
        try home.usePersonalSearch(true)
        let restored = YouTubeHome(storage:again, client:client)
        #expect(restored.searchConnection == key)
        try restored.usePersonalSearch(false)
        #expect(YouTubeHome(storage:again, client:client).searchConnection == nil)
        try await home.connect(cookies)
        let next = try #require(home.connection)
        #expect(next != key && home.searchConnection == next && home.historyConnection == next)
        await #expect(throws: CancellationError.self) { try await home.search("test",cursor:nil,source:key) }
        try home.disconnect()
        #expect(home.searchConnection == nil)
        let term = #"a "word" \ emoji 🐋"#
        let request = try YouTubeSearch.request(term, cursor:nil)
        let body = try #require(JSONSerialization.jsonObject(with:request.httpBody!) as? [String:Any])
        #expect(body["query"] as? String == term)
        #expect(request.url?.query == nil)
        let session = try HomeSession(cookies:cookies)
        #expect(throws: YouTubeError.denied) { try session.authenticated(request,to:.search) }
        #expect(throws: YouTubeError.invalidResponse) { try YouTubeSearch.request("https://example.org",cursor:nil) }
        #expect(throws: YouTubeError.invalidResponse) { try session.authenticated(request) }
    }

    private func searchResponse() throws -> Data {
        let short = ["onTap":["innertubeCommand":["reelWatchEndpoint":["videoId":"clip0000001"]]],
                     "overlayMetadata":["primaryText":["content":"A Short"]]]
        let creator: [String:Any] = ["channelId":owner,"title":["simpleText":"Creator"],"subscriberCountText":["simpleText":"@c"]]
        let ordinary = ["videoRenderer":["videoId":id,"title":["simpleText":"Long form"]] as [String:Any]]
        let rows: [[String:Any]] = [
            ["channelRenderer":creator], ["channelRenderer":creator],
            ["shelfRenderer":["content":["verticalListRenderer":["items":[ordinary]]]]],
            ["gridShelfViewModel":["contents":[["shortsLockupViewModel":short]]]],
            ["reelShelfRenderer":["items":[["shortsLockupViewModel":short]]]],
            ["playlistRenderer":["playlistId":"PL12345678","title":["simpleText":"My list"]] as [String:Any]],
            ["adSlotRenderer":ordinary]
        ]
        let contents = ["sectionListRenderer":["contents":[["itemSectionRenderer":["contents":rows]]]]]
        return try JSONSerialization.data(withJSONObject:[
            "responseContext":["mainAppWebResponseContext":["loggedOut":false]], "contents":contents
        ] as [String:Any])
    }

    @Test func searchHandlesModernGridAndLegacyRows() throws {
        let result = try YouTubeSearch.read(searchResponse(), cursor:nil)
        #expect(result.page.videos.map(\.id) == [id, "clip0000001"])
        #expect(result.page.videos.last?.identifiedShort == true)
        #expect(result.page.channels.map(\.id) == [owner])
        #expect(result.page.playlists.map(\.id) == ["PL12345678"])
        let signedOut = try response(signedIn:false)
        #expect(throws: YouTubeError.signIn) { try YouTubeSearch.read(signedOut, cursor:nil) }
    }
}


extension YouTubeHomeTests {
    private func menu(_ id: String) throws -> Data {
        let run = ["navigationEndpoint": ["browseEndpoint": ["browseId": id]]]
        let header: [String: Any] = ["accountName": ["simpleText": "Example"],
                                     "channelHandle": ["simpleText": "@example"],
                                     "manageAccountTitle": ["runs": [run]]]
        let popup = ["multiPageMenuRenderer": ["header": ["activeAccountHeaderRenderer": header]]]
        let action = ["openPopupAction": ["popup": popup]]
        return try JSONSerialization.data(withJSONObject: [
            "responseContext": ["mainAppWebResponseContext": ["loggedOut": false]],
            "actions": [action]
        ])
    }

    private func page(_ kind: String, content: [String: Any]) throws -> Data {
        let tab: [String: Any] = ["tabIdentifier": kind, "selected": true, "content": content]
        return try JSONSerialization.data(withJSONObject: [
            "responseContext": ["mainAppWebResponseContext": ["loggedOut": false], "visitorData": "visitor-1"] as [String: Any],
            "contents": ["twoColumnBrowseResultsRenderer": ["tabs": [["tabRenderer": tab]]]]
        ])
    }

    private func connection(profile: Data?, other: Data? = nil, storage: Memory = Memory()) throws -> YouTubeHome {
        let home = try response()
        let client = YouTubeHomeClient(transport: .init { request in
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let data: Data
            if request.url?.path == HomeSession.Destination.profile.rawValue {
                data = profile ?? home
            } else {
                let body = try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any]
                data = body?["browseId"] as? String == "FEwhat_to_watch" ? home : other ?? Data()
            }
            return .init(response: http, data: data)
        })
        return YouTubeHome(storage: storage, client: client)
    }

    @Test func incognitoDetachesHomeSearchSubscriptionsAndProgressWithoutSigningOut() async throws {
        let key = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: key))
        defer { prefs.removePersistentDomain(forName: key) }
        let storage = Memory()
        let home = try connection(profile: menu(owner), storage: storage)
        try await home.connect(cookies)
        let original = try #require(storage.read())
        let sessions = WatchSessions(preferences: prefs, fixture: true, homeStorage: storage)
        let signedIn = sessions.current.home
        let source = try #require(signedIn.connection)
        #expect(sessions.current.account.channel == nil && sessions.current.connected)
        #expect(sessions.current.settingsScope.recommendationTitle == "Up next")
        #expect(WatchSettingsSearch.results("feed", scope: sessions.current.settingsScope).allSatisfy { !$0.path.contains("For you") })
        #expect(signedIn.historyConnection == source && signedIn.searchConnection == source)
        sessions.setIncognito(true)
        let guest = sessions.current.home
        #expect(sessions.current.incognito && guest !== signedIn)
        #expect(sessions.current.settingsScope.recommendationTitle == "For you")
        #expect(WatchSettingsSearch.results("feed topics", scope: sessions.current.settingsScope).contains { $0.title == "Feed topics" })
        #expect(guest.identity == nil && guest.connection == nil && guest.directory == nil)
        #expect(guest.historyConnection == nil && guest.searchConnection == nil)
        #expect(guest.subscriptionsSource(google: nil) == nil)
        #expect(sessions.current.library.continueFromYouTube.isEmpty)
        let resumed = WatchSessions(preferences: prefs, fixture: true, homeStorage: storage)
        #expect(resumed.current.incognito && resumed.current.home.connection == nil)
        sessions.setIncognito(false)
        #expect(sessions.current.home === signedIn && signedIn.connection == source)
        #expect(sessions.current.settingsScope.usesYouTubeHome)
        #expect(signedIn.historyConnection == source && signedIn.searchConnection == source)
        #expect(storage.read() == original)
    }

    @Test func subscriptionsRequireMatchingChannelAndRetireGoogleReceipts() async throws {
        let alt = "UCzyxwvutsrqponmlkjihgfe"
        let video = ["videoRenderer": ["videoId": id, "title": ["simpleText": "A genuine upload"]] as [String: Any]]
        let content = ["richGridRenderer": ["contents": [["richItemRenderer": ["content": video]]]]]
        let data = try page("FEsubscriptions", content: content)
        #expect(throws: YouTubeError.invalidResponse) { try YouTubeHomePage.read(data, cursor: nil) }
        let home = try connection(profile: menu(owner), other: data)
        let key = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: key))
        defer { prefs.removePersistentDomain(forName: key) }
        let library = WatchLibrary(preferences: prefs, fixture: true)
        library.usePersonalHome(home)
        library.recordSearch("guest entry")
        try await home.connect(cookies)
        let source = try #require(home.connection)
        #expect(home.subscriptionsSource(google: nil) == source)
        #expect(home.subscriptionsSource(google: owner) == source)
        #expect(home.subscriptionsSource(google: alt) == nil)
        #expect(library.profile == WatchHistoryStore.profile(channel: owner))
        #expect(library.recentSearches.isEmpty)
        library.recordSearch("owner entry")
        let feed = try await home.subscriptionFeed(source: source, cursor: nil)
        #expect(feed.videos.map(\.id) == [id])
        library.selectProfile(channel: alt)
        #expect(library.profile == WatchHistoryStore.profile(channel: alt))
        #expect(library.recentSearches.isEmpty)
        library.selectProfile(channel: owner)
        library.engagement.subscription("receipt", for: alt)
        library.selectProfile(channel: nil)
        #expect(library.recentSearches == ["owner entry"])
        #expect(library.engagement.subscriptions.isEmpty)
        try home.disconnect()
        #expect(library.recentSearches == ["guest entry"])
        #expect(home.identity == nil && home.subscriptionsSource(google: nil) == nil)
        await #expect(throws: CancellationError.self) { try await home.subscriptionFeed(source: source, cursor: nil) }
    }

    @Test func missingChannelHeaderDoesNotUseGuestOrGrantCrossAccountAccess() async throws {
        let key = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: key))
        defer { prefs.removePersistentDomain(forName: key) }
        let library = WatchLibrary(preferences: prefs, fixture: true)
        let home = try connection(profile: nil)
        library.usePersonalHome(home)
        library.recordSearch("guest")
        try await home.connect(cookies)
        #expect(home.identity == nil && home.subscriptionsSource(google: owner) == nil)
        let privateProfile = library.profile
        #expect(privateProfile != WatchHistoryStore.guest)
        #expect(library.recentSearches.isEmpty)
        library.recordSearch("channel-less")
        try await home.connect(cookies)
        #expect(library.profile != privateProfile && library.recentSearches.isEmpty)
        try home.disconnect()
        #expect(library.recentSearches == ["guest"])
    }

    @Test func channelDirectoryIsReadOnlyAndDisappearsOnDisconnect() async throws {
        let row: [String: Any] = ["channelRenderer": ["channelId": owner, "title": ["simpleText": "Creator"]] as [String: Any]]
        let shelf = ["shelfRenderer": ["content": ["expandedShelfContentsRenderer": ["items": [row, row]]]]]
        let section = ["itemSectionRenderer": ["contents": [shelf]]]
        let data = try page("FEchannels", content: ["sectionListRenderer": ["contents": [section]]])
        let home = try connection(profile: menu(owner), other: data)
        try await home.connect(cookies)
        let source = try #require(home.connection)
        try home.usePersonalSearch(false)
        try home.savePlays(false)
        try await home.loadDirectory(source: source, reset: true)
        #expect(home.directory?.channels.map(\.id) == [owner])
        #expect(home.directory?.ids == Set([owner]))
        #expect(home.directory?.next == nil)
        #expect(home.historyConnection == nil && home.searchConnection == nil)
        try home.disconnect()
        #expect(home.directory == nil)
        await #expect(throws: CancellationError.self) { try await home.loadDirectory(source: source, reset: true) }
    }

    @Test func visibleBadgesShareOneDirectoryAndKeepLoadedPages() async throws {
        let other = "UCzyxwvutsrqponmlkjihgfe"
        func creator(_ value: String) -> [String: Any] {
            ["channelRenderer": ["channelId": value, "title": ["simpleText": "Creator"]] as [String: Any]]
        }
        let next = ["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": "next"]]]]
        let first = try page("FEchannels", content: ["sectionListRenderer": ["contents": [creator(other), next]]])
        let action = ["appendContinuationItemsAction": ["continuationItems": [creator(other), creator(owner)]]]
        let second = try JSONSerialization.data(withJSONObject: [
            "responseContext": ["mainAppWebResponseContext": ["loggedOut": false]],
            "onResponseReceivedActions": [action]
        ] as [String: Any])
        let homePage = try response()
        let account = try menu(owner)
        let reads = CallCount()
        let home = YouTubeHome(storage: Memory(), client: .init(transport: .init { request in
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if request.url?.path == HomeSession.Destination.profile.rawValue { return .init(response: http, data: account) }
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any]
            if body?["browseId"] as? String == "FEwhat_to_watch" { return .init(response: http, data: homePage) }
            reads.value.withLock { $0 += 1 }
            return .init(response: http, data: body?["continuation"] == nil ? first : second)
        }))
        await home.prepareSubscriptionLabels()
        #expect(reads.value.withLock { $0 } == 0)
        try await home.connect(cookies)
        let source = try #require(home.connection)
        let lookup = Task { await home.prepareSubscriptionLabels() }
        await home.prepareSubscriptionLabels()
        await lookup.value
        await home.prepareSubscriptionLabels()
        #expect(reads.value.withLock { $0 } == 1)
        #expect(home.directory?.ids == Set([other]))
        #expect(home.directory?.hasAppendedPages == false)
        try await home.loadDirectory(source: source, reset: false)
        await home.prepareSubscriptionLabels()
        #expect(home.directory?.channels.map(\.id) == [other, owner])
        #expect(home.directory?.ids == Set([other, owner]))
        #expect(home.directory?.next == nil && home.directory?.hasAppendedPages == true)
        #expect(reads.value.withLock { $0 } == 2)
        try await home.loadDirectory(source: source, reset: true)
        #expect(home.directory?.ids == Set([other]))
        try home.disconnect()
        #expect(home.directory == nil)
    }

    @Test func suggestionsAndOtherTabsAreNeverSubscriptions() throws {
        let rows = [["gridChannelRenderer": ["channelId": owner]]]
        let shelf = ["shelfRenderer": ["content": ["gridRenderer": ["items": rows]]]]
        let suggestions = ["itemSectionRenderer": ["contents": [shelf]]]
        let data = try page("FEsubscriptions", content: ["sectionListRenderer": ["contents": [suggestions]]])
        let empty = try YouTubeHomePage.read(data, cursor: nil, collection: .subscriptions)
        #expect(empty.videos.isEmpty && empty.next == nil)
        let blank = try page("FEchannels", content: ["sectionListRenderer": [:] as [String: Any]])
        #expect(try YouTubeDirectory.read(blank, cursor: nil).channels.isEmpty)
        #expect(throws: YouTubeError.invalidResponse) { try YouTubeDirectory.read(data, cursor: nil) }
        #expect(throws: YouTubeError.invalidResponse) {
            try YouTubeHomePage.read(response(), cursor: nil, collection: .subscriptions)
        }
        for source in [YouTubeHomeClient.Collection.channels, .subscriptions] {
            let req = try HomeSession(cookies: cookies).authenticated(YouTubeHomeClient.request(cursor: nil, collection: source))
            let body = try #require(JSONSerialization.jsonObject(with: req.httpBody!) as? [String: Any])
            #expect(body["browseId"] as? String == source.rawValue)
            #expect(!String(decoding: req.httpBody!, as: UTF8.self).contains("lockedSafetyMode"))
        }
    }
}

extension YouTubeHomeTests {
    @Test func continueContainsOnlyRecentPlayableBookmarksAndDoesNotImportTheFeed() async throws {
        let endpoint = ["videoId": id, "startTimeSeconds": 223] as [String: Any]
        let video: [String: Any] = ["title": ["simpleText": "Bookmark"], "videoId": id,
            "lengthText": ["simpleText": "9:56"], "navigationEndpoint": ["watchEndpoint": endpoint]]
        let section = ["itemSectionRenderer": ["contents": [["videoRenderer": video], ["videoRenderer": video]]]]
        let snapshot = try page("FEhistory", content: ["sectionListRenderer": ["contents": [section]]])
        let key = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: key))
        defer { prefs.removePersistentDomain(forName: key) }
        let home = try connection(profile: menu(owner), other: snapshot)
        let library = WatchLibrary(preferences: prefs, fixture: true)
        library.usePersonalHome(home)
        try await home.connect(cookies)
        let source = try #require(home.connection)
        #expect(home.historyConnection == source)
        await home.refreshProgress(force: true)
        let movie = try #require(library.continueFromYouTube.first)
        #expect(library.continueFromYouTube.count == 1)
        #expect(library.playbackRecord(id)?.resumeAt == 223)
        #expect(library.record(id) == nil && library.history.isEmpty)
        let feed = try await home.recommendations(source: source, start: 0, after: [], feedback: .init(),
                                                  hidden: [], showShorts: false)
        #expect(feed.rows.count == 1 && feed.rows.first?.title == "A regular video")
        prefs.set(false, forKey: "watch.remember")
        #expect(library.playbackRecord(id) == nil && library.continueFromYouTube.isEmpty)
        prefs.set(true, forKey: "watch.remember")
        library.remember(movie, seconds: 34)
        await home.refreshProgress(force: true)
        #expect(library.playbackRecord(id)?.resumeAt == 34)
        library.remember(movie, seconds: 595)
        #expect(library.continueFromYouTube.isEmpty && library.playbackRecord(id)?.finished == true)
        try home.savePlays(false)
        await home.refreshProgress(force: true)
        #expect(home.history.recent.rows.isEmpty && library.continueFromYouTube.isEmpty)
        #expect(library.history.count == 1)
        try home.disconnect()
        #expect(library.history.isEmpty && library.continueFromYouTube.isEmpty)
    }

    @Test func concurrentHomeAndShortsRequestsReusePagesAndRespectNetworkBudget() async throws {
        let calls = CallCount()
        let firstPage = try response(next: "start")
        let responses = try (0..<6).map { try response(next: "page-\($0)", continuation: true) }
        let client = YouTubeHomeClient(transport: .init { request in
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if request.url?.path == HomeSession.Destination.profile.rawValue { return .init(response: http, data: firstPage) }
            let index = calls.value.withLock { count in
                count += 1
                return count - 1
            }
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any]
            try await Task.sleep(for: .milliseconds(5))
            return .init(response: http, data: body?["continuation"] == nil ? firstPage : responses[min(index, responses.count - 1)])
        })
        let home = YouTubeHome(storage: Memory(), client: client)
        try await home.connect(cookies)
        let source = try #require(home.connection)
        let first = try await home.recommendations(source: source, start: 0, after: [], feedback: .init(),
                                                    hidden: [], showShorts: true)
        home.discardPages()
        let movies = Task { try await home.recommendations(source: source, start: 1, after: first.rows,
            feedback: .init(), hidden: [], showShorts: true) }
        let shorts = Task { try await home.recommendations(source: source, start: 0, after: [],
            feedback: .init(), hidden: [], showShorts: true, clipsOnly: true) }
        let next = try await movies.value
        let shelf = try await shorts.value
        #expect(shelf.rows.count == 4 && shelf.rows.allSatisfy(\.identifiedShort))
        #expect(next.rows.map(\.id) == ["ABCDE123457"])
        #expect(calls.value.withLock { $0 } == 3)
        home.discardPages()
        let noReplay = try await home.recommendations(source: source, start: 19, after: first.rows + next.rows,
            feedback: .init(), hidden: [], showShorts: true)
        #expect(noReplay.rows.isEmpty && noReplay.next == 3)
        #expect(calls.value.withLock { $0 } == 6)
        try home.disconnect()
    }
}

extension YouTubeHomeTests {
    /// Simulate a server that still returns a response after a session has
    /// been retired. Wait for the requests to arrive before changing accounts.
    private actor DelayedRequests {
        private var pending = [CheckedContinuation<Void, Never>]()
        private var released = false

        func pause() async {
            guard !released else { return }
            await withCheckedContinuation { pending.append($0) }
        }

        func waitFor(_ total: Int) async -> Bool {
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while pending.count < total && .now < deadline {
                try? await Task.sleep(for: .milliseconds(2))
            }
            return pending.count == total
        }

        func release() {
            released = true
            for request in pending { request.resume() }
            pending.removeAll()
        }
    }

    @Test func disconnectDiscardsLateHistoryDirectoryAndIdentity() async throws {
        let gate = DelayedRequests()
        defer { Task { await gate.release() } }
        let calls = CallCount()
        let memory = Memory()
        let homePage = try response()
        let original = try menu(owner)
        let replacement = "UCzyxwvutsrqponmlkjihgfe"
        let other = try menu(replacement)
        let row: [String: Any] = ["channelRenderer": ["channelId": owner, "title": ["simpleText": "Creator"]] as [String: Any]]
        let section = ["itemSectionRenderer": ["contents": [row]]]
        let directory = try page("FEchannels", content: ["sectionListRenderer": ["contents": [section]]])
        let endpoint: [String: Any] = ["videoId": id, "startTimeSeconds": 124]
        let movie: [String: Any] = ["title": ["simpleText": "Film"], "videoId": id,
            "lengthText": ["simpleText": "9:56"], "navigationEndpoint": ["watchEndpoint": endpoint]]
        let cards = ["itemSectionRenderer": ["contents": [["videoRenderer": movie]]]]
        let history = try page("FEhistory", content: ["sectionListRenderer": ["contents": [cards]]])
        let home = YouTubeHome(storage: memory, client: .init(transport: .init { request in
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if request.url?.path == HomeSession.Destination.profile.rawValue {
                let index = calls.value.withLock { value in value += 1; return value }
                if index == 2 { await gate.pause() }
                return .init(response: http, data: index > 2 ? other : original)
            }
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any]
            let tab = body?["browseId"] as? String
            if tab == "FEwhat_to_watch" { return .init(response: http, data: homePage) }
            await gate.pause()
            return .init(response: http, data: tab == "FEchannels" ? directory : history)
        }))
        try await home.connect(cookies)
        let source = try #require(home.connection)
        #expect(home.historyConnection == source && home.searchConnection == source)
        let read = Task { await home.refreshProgress(force: true) }
        let list = Task { try await home.loadDirectory(source: source, reset: true) }
        let profile = Task { await home.refreshIdentity() }
        try #require(await gate.waitFor(3))
        #expect(home.history.reading)
        try home.disconnect()
        #expect(memory.read() == nil)
        try await home.connect(cookies)
        let newSource = try #require(home.connection)
        #expect(newSource != source)
        await gate.release()
        await read.value
        await profile.value
        await #expect(throws: CancellationError.self) { try await list.value }
        #expect(home.directory == nil && home.history.recent.rows.isEmpty)
        #expect(!home.history.reading && !home.history.readFailed && home.problem == nil)
        #expect(home.identity?.channel.id == replacement && home.connection == newSource)
        #expect(home.historyConnection == newSource && home.searchConnection == newSource)
        let restored = YouTubeHome(storage: memory)
        #expect(restored.identity?.channel.id == replacement && restored.connection == newSource)
        #expect(restored.historyConnection == newSource && restored.searchConnection == newSource)
        try home.disconnect()
    }

    @Test func optingOutStopsPendingAndFuturePlaybackReports() async throws {
        let gate = DelayedRequests()
        defer { Task { await gate.release() } }
        let fetches = CallCount()
        let reports = CallCount()
        let homePage = try response()
        let account = try menu(owner)
        let finish = AsyncStream<Void>.makeStream()
        let player = try JSONSerialization.data(withJSONObject: [
            "responseContext": ["mainAppWebResponseContext": ["loggedOut": false]],
            "playabilityStatus": ["status": "OK"],
            "videoDetails": ["videoId": id, "lengthSeconds": "500"],
            "playbackTracking": [
                "videostatsPlaybackUrl": ["baseUrl": "https://s.youtube.com/api/stats/playback?docid=" + id],
                "videostatsWatchtimeUrl": ["baseUrl": "https://s.youtube.com/api/stats/watchtime?docid=" + id]
            ]
        ] as [String: Any])
        let home = YouTubeHome(storage: Memory(), client: .init(transport: .init { request in
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            switch request.url?.path {
            case HomeSession.Destination.profile.rawValue: return .init(response: http, data: account)
            case HomeSession.Destination.browse.rawValue: return .init(response: http, data: homePage)
            case HomeSession.Destination.player.rawValue:
                fetches.value.withLock { $0 += 1 }
                await gate.pause()
                #expect(Task.isCancelled)
                finish.continuation.finish()
                return .init(response: http, data: player)
            default:
                reports.value.withLock { $0 += 1 }
                return .init(response: http, data: Data())
            }
        }))
        try await home.connect(cookies)
        let source = try #require(home.connection)
        let viewing = YouTubeViewing(source: source, video: id, length: 500)
        let play = try #require(YouTubeWatchedPortion(start: 5, end: 10))
        #expect(home.historyConnection == source)
        home.record(play, for: YouTubeViewing(source: UUID(), video: id, length: 500))
        #expect(home.history.status == .idle)
        home.record(play, for: viewing)
        try #require(await gate.waitFor(1))
        try home.savePlays(false)
        await gate.release()
        for await _ in finish.stream { break }
        home.record(play, for: viewing)
        #expect(home.history.status == .idle && home.connection == source)
        #expect(fetches.value.withLock { $0 } == 1 && reports.value.withLock { $0 } == 0)
        try home.disconnect()
    }

    @Test func sessionThatExpiresDuringSignInIsNeverStored() async throws {
        let home = try connection(profile: response(signedIn: false))
        await #expect(throws: YouTubeHome.Failure.signedOut) { try await home.connect(cookies) }
        #expect(!home.stored && home.connection == nil)
    }
}
