import Foundation
import Testing
import YouTubeKit
@testable import Illucet

@Suite("Resume from YouTube") @MainActor
struct YouTubeResumeTests {
    private let id = "ABCDE123456"

    private func history(_ endpoints: [[String: Any]], signedIn: Bool = true,
                         page: String = "FEhistory") throws -> Data {
        let badges = [["thumbnailBadgeViewModel": ["text": "9:56"]]]
        let lower: [String: Any] = ["badges": badges, "progressBar":
            ["thumbnailOverlayProgressBarViewModel": ["startPercent": 43]]]
        let rows: [[String: Any]] = endpoints.map { endpoint in
            let tap = ["innertubeCommand": ["watchEndpoint": endpoint]]
            let item: [String: Any] = [
                "contentId": id, "contentType": "LOCKUP_CONTENT_TYPE_VIDEO",
                "metadata": ["lockupMetadataViewModel": ["title": ["content": "A film"]]],
                "rendererContext": ["commandContext": ["onTap": tap]],
                "contentImage": ["thumbnailViewModel": ["overlays": [
                    ["unused": true], ["thumbnailBottomOverlayViewModel": lower]
                ]]]
            ]
            return ["lockupViewModel": item]
        }
        let section = ["itemSectionRenderer": ["contents": rows]]
        let tab: [String: Any] = ["selected": true, "endpoint": ["browseEndpoint": ["browseId": page]],
            "content": ["sectionListRenderer": ["contents": [section]]]]
        return try JSONSerialization.data(withJSONObject: [
            "responseContext": ["mainAppWebResponseContext": ["loggedOut": !signedIn]],
            "contents": ["twoColumnBrowseResultsRenderer": ["tabs": [["tabRenderer": tab]]]]
        ])
    }

    @Test func usesActualPositionWithoutMovingAnActivePlayerOrNewerLocalPlay() throws {
        let snapshot = try YouTubeResume(history([["videoId": id, "startTimeSeconds": 476],
                                                  ["videoId": id, "startTimeSeconds": 12]]))
        #expect(snapshot.rows.count == 1)
        let now = Date()
        let item = try #require(snapshot.progress(for: id, local: nil, since: now))
        #expect(item.resumeAt == 476 && item.video.duration == 596)
        func local(_ time: Double, _ date: Date) -> WatchRecord {
            .init(video: item.video, seconds: time, watchedAt: date)
        }
        let prior = now.addingTimeInterval(-100)
        #expect(snapshot.progress(for: id, local: local(405, prior), since: now)?.resumeAt == 476)
        #expect(snapshot.progress(for: id, local: local(405, now), since: now)?.resumeAt == 405)
        #expect(snapshot.progress(for: id, local: local(501, prior), since: now)?.resumeAt == 501)
        #expect(snapshot.progress(for: id, local: local(595, prior), since: now)?.finished == true)
        #expect(snapshot.progress(for: "ABCDE123457", local: nil, since: now) == nil)
    }

    @Test func rejectsOtherAccountsWrongVideosEstimatesAndOutOfRangeTimes() throws {
        let valid: [[String: Any]] = [["videoId": id, "startTimeSeconds": 102]]
        #expect(throws: YouTubeError.signIn) { try YouTubeResume(history(valid, signedIn: false)) }
        #expect(throws: YouTubeError.invalidResponse) { try YouTubeResume(history(valid, page: "other")) }
        let wrong = try YouTubeResume(history([["videoId": "abcde123456", "startTimeSeconds": 102]]))
        #expect(wrong.rows.isEmpty && wrong.seen.isEmpty)
        for bad in [-10, 0, 1, 596, Int.max] {
            let result = try YouTubeResume(history([["videoId": id, "startTimeSeconds": bad]]))
            #expect(result.rows.isEmpty)
        }
        let noTime = try YouTubeResume(history([["videoId": id]]))
        #expect(noTime.rows.isEmpty && noTime.seen.contains(id))
    }

    @Test func onlyRecheckPendingTimesAndBoundRequestsAwayFromContinue() throws {
        let original = try YouTubeResume(history([["videoId": id, "startTimeSeconds": 307]]))
        let prior = try #require(original.rows.first)
        let incomplete = try YouTubeResume(history([["videoId": id]]))
        let newer = try YouTubeResume(history([["videoId": id, "startTimeSeconds": 319]]))
        #expect(original.change(since: prior) == .unchanged)
        #expect(incomplete.seen.contains(id) && incomplete.change(since: prior) == .missingTimestamp)
        #expect(YouTubeResume().change(since: prior) == .missingTimestamp)
        #expect(newer.change(since: prior) == .updated)
        for onScreen in [true, false] {
            #expect(original.change(since: prior).retryDelay(attempt: 0, viewingContinue: onScreen) != nil)
            #expect(original.change(since: prior).retryDelay(attempt: 1, viewingContinue: onScreen) == nil)
            #expect(newer.change(since: prior).retryDelay(attempt: 0, viewingContinue: onScreen) == nil)
            #expect(incomplete.change(since: prior).retryDelay(attempt: 0, viewingContinue: onScreen) != nil)
            #expect((incomplete.change(since: prior).retryDelay(attempt: 1, viewingContinue: onScreen) != nil) == onScreen)
            #expect(incomplete.change(since: prior).retryDelay(attempt: 2, viewingContinue: onScreen) == nil)
        }
    }

    @Test func temporaryGapDoesNotUndoALocalRestartOrRestoreDeletedRows() async throws {
        let snapshot = try history([["videoId": id, "startTimeSeconds": 307]])
        let incomplete = try history([["videoId": id]])
        let advanced = try history([["videoId": id, "startTimeSeconds": 319]])
        var session = try HomeSession(cookies: ["LOGIN_INFO", "SAPISID"].map {
            YouTubeAccountCookie(domain: ".youtube.com", path: "/", name: $0, value: "sample", secure: true, expires: nil)
        })
        session.savePlays = true
        let sync = YouTubeHistorySync()
        func refresh(_ data: Data) async {
            let client = YouTubeHomeClient(transport: .init { request in
                let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return .init(response: http, data: data)
            })
            await sync.refresh(client: client, session: session, force: true)
        }
        await refresh(snapshot)
        let video = try #require(sync.recent.rows.first?.video)
        let restart = WatchRecord(video: video, seconds: 10, watchedAt: .now)
        await refresh(incomplete)
        #expect(sync.recent.rows.isEmpty && sync.progress(for: id, local: nil) == nil)
        await refresh(snapshot)
        #expect(sync.progress(for: id, local: restart)?.seconds == 10)
        await refresh(advanced)
        #expect(sync.progress(for: id, local: restart)?.seconds == 319)
        sync.cancel()
        #expect(sync.progress(for: id, local: nil) == nil)
    }

    @Test func readsOnlyTheActiveChannelsHeader() throws {
        let owner = "UCabcdefghijklmnopqrstuv"
        let other = "UCzyxwvutsrqponmlkjihgfe"
        let run = ["navigationEndpoint": ["browseEndpoint": ["browseId": owner]]]
        let header: [String: Any] = ["accountName": ["simpleText": "Studio"],
                                     "channelHandle": ["simpleText": "@studio"],
                                     "manageAccountTitle": ["runs": [run]]]
        let menu: [String: Any] = ["header": ["activeAccountHeaderRenderer": header],
                                   "links": [["browseId": other]]]
        let action = ["openPopupAction": ["popup": ["multiPageMenuRenderer": menu]]]
        let response = JSON(["responseContext": ["mainAppWebResponseContext": ["loggedOut": false]],
                             "actions": [action]] as [String: Any])
        let identity = try #require(HomeIdentity(menu: response))
        #expect(identity.channel.id == owner && identity.handle == "@studio")
        #expect(HomeIdentity(menu: JSON(["other": action])) == nil)
    }

    @Test func neverReadsHistoryWithOnlyHomeOrSearchPermission() async throws {
        let cookies = ["LOGIN_INFO", "SAPISID"].map {
            YouTubeAccountCookie(domain: ".youtube.com", path: "/", name: $0, value: "example", secure: true, expires: nil)
        }
        var session = try HomeSession(cookies: cookies)
        session.personalSearch = true
        let client = YouTubeHomeClient(transport: .init { _ in
            Issue.record("No network request is allowed")
            throw YouTubeError.unavailable
        })
        await #expect(throws: YouTubeError.denied) { try await client.resumePoints(session: session) }
        var request = try YouTubeHomeClient.request(cursor: nil)
        request.httpBody = try JSONSerialization.data(withJSONObject: ["browseId": "FEhistory"])
        #expect(throws: YouTubeError.denied) { try session.authenticated(request) }
    }
}
