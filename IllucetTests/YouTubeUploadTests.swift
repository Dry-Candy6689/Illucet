import CryptoKit
import Foundation
import Network
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import Illucet

private enum UploadFixture {
    static let clientID = "123456789-illucet.apps.googleusercontent.com"
    static let channel = "UC0123456789012345678901"
    static let otherChannel = "UC1234567890123456789012"
    static let session = URL(string: "https://www.googleapis.com/upload/youtube/v3/videos?uploadType=resumable&upload_id=fixture-secret")!
    static let videoID = "sampleFilm1"
    static let source = UploadSource(id: UUID(), byteCount: 4096, sha256: String(repeating: "a", count: 64),
                                     mediaType: "video/mp4", fileExtension: "mp4")

    static func response(_ status: Int, _ body: String = "", _ headers: [String: String] = [:],
                         url: URL = session) -> YouTubeReply {
        let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        return YouTubeReply(response: http, data: Data(body.utf8))
    }

    static func receipt(_ privacy: String = "unlisted", _ status: String = "processed",
                        owner: String = channel, video: String = videoID) -> String {
        #"{"id":"\#(video)","snippet":{"channelId":"\#(owner)"},"status":{"privacyStatus":"\#(privacy)","uploadStatus":"\#(status)"}}"#
    }

    static func job(privacy: UploadPrivacy = .unlisted, link: Bool = true, notify: Bool = false,
                    source: UploadSource = source) throws -> YouTubeUpload {
        var options = UploadOptions()
        options.privacy = privacy
        options.showPublicLink = link
        options.notify = notify
        return try YouTubeUpload(draft: .init(source: source, title: "Demo movie", description: "A description",
                                              options: options), channelID: channel)
    }

    static func temporaryRoot() throws -> URL {
        let base = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        return base
    }

    static func callback(_ request: YouTubeOAuthRequest) -> URL {
        URL(string: request.redirect + "?code=test-code&state=" + request.state)!
    }
}

final class TestGrantStorage: AccountSecureStorage {
    private let value = Mutex<Data?>(nil)
    func read() throws -> Data? { value.withLock { $0 } }
    func write(_ data: Data) throws { value.withLock { $0 = data.isEmpty ? nil : data } }
}

private actor TestYouTubeService {
    var channel = UploadFixture.channel
    var offset: Int64 = 512
    var starts = 0
    var refreshes = 0
    var probes = 0
    var completed = false
    private var scope: String?
    func grant(_ scope: String) { self.scope = scope }
    var messages = [JobNotificationMessage]()
    func record(_ message: JobNotificationMessage) { messages.append(message) }
    func changeChannel() { channel = UploadFixture.otherChannel }
    func markCompleted() { completed = true }

    func reply(_ request: URLRequest) throws -> YouTubeReply {
        let url = try #require(request.url)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.url?.query?.contains("token") != true)
        switch (request.httpMethod, url.path) {
        case ("POST", "/token"):
            let fields = String(decoding: try #require(request.httpBody), as: UTF8.self)
            if fields.contains("grant_type=authorization_code") {
                #expect(fields.contains("code_verifier="))
                #expect(fields.contains("code=test-code"))
            } else {
                #expect(fields.contains("refresh_token=fixture-refresh"))
                refreshes += 1
            }
            if let scope {
                return UploadFixture.response(200, #"{"refresh_token":"fixture-refresh","access_token":"fixture-bearer","expires_in":3600,"scope":"\#(scope)"}"#)
            }
            return UploadFixture.response(200, #"{"refresh_token":"fixture-refresh","access_token":"fixture-bearer","expires_in":3600}"#)
        case ("POST", "/revoke"):
            return UploadFixture.response(200)
        case ("GET", "/youtube/v3/channels"):
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-bearer")
            return UploadFixture.response(200, #"{"items":[{"id":"\#(channel)","snippet":{"title":"Fixture channel"}}]}"#)
        case ("GET", "/youtube/v3/videos"):
            return UploadFixture.response(200, #"{"items":[\#(UploadFixture.receipt())]}"#)
        case ("POST", "/upload/youtube/v3/videos"):
            starts += 1
            return UploadFixture.response(200, "", ["Location": UploadFixture.session.absoluteString])
        case ("PUT", "/upload/youtube/v3/videos"):
            #expect(request.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes */") == true)
            #expect(request.value(forHTTPHeaderField: "Content-Length") == "0")
            #expect(url == UploadFixture.session)
            probes += 1
            return completed ? UploadFixture.response(201, UploadFixture.receipt()) :
                UploadFixture.response(308, "", ["Range": "bytes=0-\(offset - 1)"])
        default: throw YouTubeError.denied
        }
    }

    @MainActor static func connected(_ service: TestYouTubeService, storage: TestGrantStorage = TestGrantStorage(),
                                     purpose: YouTubePurpose = .upload, actions: Bool = false) async throws -> YouTubeAuthorization {
        let account = YouTubeAuthorization(purpose, api: .init(send: { try await service.reply($0) }), storage: storage)
        let request = try YouTubeOAuthRequest(clientID: UploadFixture.clientID, purpose: purpose, actions: actions)
        try await account.authorize(request, callback: UploadFixture.callback(request))
        return account
    }
}

@MainActor
private final class VideoTransferSpy: VideoTransferring {
    var receive: ((UploadEvent) -> Void)?
    var requests: [(request: URLRequest, file: URL, attempt: UploadAttempt)] = []
    var cancelled: [UploadAttempt] = []
    var restored = [UploadAttempt: ExpectedUploadRequest]()
    var existing = Set<UploadAttempt>()

    func restore(_ expected: [UploadAttempt: ExpectedUploadRequest]) async -> Set<UploadAttempt> {
        restored = expected
        return existing.intersection(expected.keys)
    }
    func send(_ request: URLRequest, file: URL, attempt: UploadAttempt, after delay: TimeInterval) {
        requests.append((request, file, attempt))
    }
    func cancel(_ attempt: UploadAttempt) { cancelled.append(attempt) }
}

@Suite(.serialized) @MainActor
struct YouTubeUploadTests {
    private typealias Fixture = UploadFixture

    private func waitUntil(timeout: Duration = .seconds(6), _ predicate: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !predicate() && clock.now < deadline { try await Task.sleep(for: .milliseconds(30)) }
        try #require(predicate())
    }

    @Test func oauthUsesPrivatePKCEAndValidatesStateScopesChannelAndLocalRemoval() async throws {
        let request = try YouTubeOAuthRequest(clientID: Fixture.clientID, purpose: .upload)
        #expect(request.callbackScheme == "com.googleusercontent.apps.123456789-illucet")
        let other = try YouTubeOAuthRequest(clientID: "7654321-another.apps.googleusercontent.com", purpose: .watch)
        #expect(other.callbackScheme == "com.googleusercontent.apps.7654321-another")
        #expect(try other.code(from: Fixture.callback(other)) == "test-code")
        let mismatch = try #require(URL(string: request.redirect + "?code=test-code&state=" + other.state))
        #expect(throws: YouTubeError.denied) { try other.code(from: mismatch) }
        let params = try #require(URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(params.contains(.init(name: "code_challenge_method", value: "S256")))
        #expect(params.contains(.init(name: "scope", value: YouTubePurpose.upload.scopes.joined(separator: " "))))
        #expect(!request.url.absoluteString.contains(request.verifier))
        #expect(YouTubePurpose.watch.scopes == ["https://www.googleapis.com/auth/youtube.readonly"])
        #expect(throws: YouTubeError.clientID) { try YouTubeOAuthRequest(clientID: "key", purpose: .upload) }
        for bad in ["?state=wrong&code=wrong", "?state=\(request.state)&code=a&code=b",
                    "?state=\(request.state)&code=a&state=\(request.state)", "?state=\(request.state)&error=denied"] {
            #expect(throws: YouTubeError.denied) { try request.code(from: URL(string: request.redirect + bad)!) }
        }
        let storage = TestGrantStorage()
        let service = TestYouTubeService()
        let account = try await TestYouTubeService.connected(service, storage: storage)
        let saved = try #require(try storage.read())
        #expect(!String(decoding: saved, as: UTF8.self).contains("fixture-bearer"))
        #expect(try await account.accessToken(for: Fixture.channel) == "fixture-bearer")
        #expect(try await account.accessToken(for: Fixture.channel, renew: true) == "fixture-bearer")
        #expect(await service.refreshes == 1)
        let watch = YouTubeAuthorization(.watch, api: account.api, storage: TestGrantStorage())
        #expect(watch.channel == nil)
        await #expect(throws: YouTubeError.denied) { try await watch.authorize(request, callback: Fixture.callback(request)) }
        await service.changeChannel()
        await #expect(throws: YouTubeError.channelChanged) {
            try await account.authorize(request, callback: Fixture.callback(request))
        }
        #expect(account.channel?.id == Fixture.channel)
        #expect(try storage.read() == saved)
        try await account.disconnect()
        #expect(account.channel == nil)
        #expect(try storage.read() == nil)
        await #expect(throws: YouTubeError.signIn) { try await account.accessToken(for: Fixture.channel) }
    }

    @Test func visibilityMustBeExplicitAndConfirmedBeforeShowingLinks() throws {
        #expect(UploadOptions().privacy == .unlisted)
        #expect(!UploadOptions().quickUpload)
        for privacy in UploadPrivacy.allCases {
            for showLink in [true, false] {
                var job = try Fixture.job(privacy: privacy, link: showLink)
                #expect(job.shareURL == nil)
                let request = try YouTubeUploadProtocol.start(job, token: "test")
                #expect(request.httpMethod == "POST")
                #expect(request.url?.absoluteString.contains("embeddable") == true)
                #expect(request.url?.absoluteString.contains("notifySubscribers=false") == true)
                #expect(request.value(forHTTPHeaderField: "X-Upload-Content-Length") == "4096")
                let data = try #require(request.httpBody)
                let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: [String: Any]])
                #expect(body["snippet"]?["title"] as? String == job.title)
                #expect(body["status"]?["privacyStatus"] as? String == privacy.rawValue)
                #expect(body["status"]?["selfDeclaredMadeForKids"] as? Bool == false)
                for actual in UploadPrivacy.allCases {
                    var result = job
                    try result.apply(Fixture.response(201, Fixture.receipt(actual.rawValue)).decode(YouTubeUploadReceipt.self))
                    let linkExpected = actual == privacy && (privacy == .unlisted || (privacy == .everyone && showLink))
                    #expect((result.shareURL != nil) == linkExpected)
                    #expect(result.issue == (actual == privacy ? nil : UploadIssue.visibility))
                    #expect(result.description.isEmpty)
                }
                try job.apply(Fixture.response(200, Fixture.receipt(privacy.rawValue, "rejected")).decode(YouTubeUploadReceipt.self))
                #expect(job.state == .rejected && job.shareURL == nil)
            }
        }
        #expect(!YouTubeUpload.valid(title: "  ", description: "title"))
        #expect(!YouTubeUpload.valid(title: "Test", description: String(repeating: "🎬", count: 1251)))
        #expect(!YouTubeUpload.valid(title: "A<name>", description: ""))
    }

    @Test func uploadCapabilityAndServerRangesAreStrict() throws {
        let good = Fixture.session.absoluteString
        let valid = try YouTubeUploadProtocol.session(good)
        for bad in [good.replacingOccurrences(of: "https:", with: "http:"),
                    good.replacingOccurrences(of: ".com/", with: ".com.evil.invalid/"),
                    good.replacingOccurrences(of: "www.", with: "userinfo@www."),
                    good.replacingOccurrences(of: "/videos?", with: "/channels?"),
                    good + "&upload_id=duplicate", good + "#fragment", "https://www.googleapis.com/upload/youtube/v3/videos"] {
            #expect(throws: UploadIssue.session) { try YouTubeUploadProtocol.session(bad) }
        }
        var job = try Fixture.job()
        job.state = .sending
        job.sessionCreated = true
        job.accepted = 512
        let tag = UploadAttempt(job)
        #expect(UploadAttempt(tag.tag) == tag)
        #expect(UploadAttempt(tag.tag + ".junk") == nil)
        let expected = try ExpectedUploadRequest(job: job, session: valid)
        var request = try YouTubeUploadProtocol.transfer(job.source, session: valid, token: "test", offset: 512)
        #expect(request.value(forHTTPHeaderField: "Content-Range") == "bytes 512-4095/4096")
        #expect(request.value(forHTTPHeaderField: "Content-Length") == "3584")
        #expect(expected.matches(request))
        request.setValue(nil, forHTTPHeaderField: "Content-Range")
        #expect(!expected.matches(request))
        request.setValue("bytes 512-4095/4096", forHTTPHeaderField: "Content-Range")
        request.url = URL(string: good + "Changed")
        #expect(!expected.matches(request))
        #expect(try YouTubeUploadProtocol.outcome(Fixture.response(308), total: 4096) == .resume(offset: 0, after: 0))
        let reply = Fixture.response(308, "", ["Range": "bytes=0-511", "Retry-After": "3"])
        #expect(try YouTubeUploadProtocol.outcome(reply, total: 4096) == .resume(offset: 512, after: 3))
        for range in ["bytes=2-511", "bytes=0-4095", "bytes=0-4096", "bytes=0-1,2-3", "bytes=0-9223372036854775808"] {
            #expect(throws: UploadIssue.receipt) {
                try YouTubeUploadProtocol.outcome(Fixture.response(308, "", ["Range": range]), total: 4096)
            }
        }
        #expect(throws: UploadIssue.expired) { try YouTubeUploadProtocol.outcome(Fixture.response(410), total: 4096) }
        #expect(throws: YouTubeError.quota) { try YouTubeUploadProtocol.outcome(Fixture.response(403, "quotaExceeded"), total: 4096) }
        let badOwner = try Fixture.response(201, Fixture.receipt(owner: Fixture.otherChannel)).decode(YouTubeUploadReceipt.self)
        #expect(throws: UploadIssue.receipt) { try job.apply(badOwner) }
        #expect(job.shareURL == nil)
    }

    @Test func shareLinksDistinguishYouTubeProcessingFromDisabledEmbedding() async throws {
        let record = TestYouTubeService()
        let away = UserNotificationService(deliver: { await record.record($0) })
        var job = try Fixture.job(notify: true)
        try job.apply(Fixture.response(201, Fixture.receipt("unlisted", "uploaded")).decode(YouTubeUploadReceipt.self))
        let confirmed = try #require(job.shareURL)
        #expect(job.state == .processing && job.embeddable == nil)
        await away.notifyUpload(job)
        let message = try #require(await record.messages.first)
        #expect(message.body.contains("processing"))
        #expect(!message.body.contains(confirmed.absoluteString))
        let body = Fixture.receipt().replacingOccurrences(of: #""status":{"#, with: #""status":{"embeddable":false,"#)
        try job.apply(Fixture.response(200, body).decode(YouTubeUploadReceipt.self))
        #expect(job.state == .complete && job.embeddable == false)
        #expect(job.shareURL == confirmed)
        let stored = try JSONDecoder().decode(YouTubeUpload.self, from: JSONEncoder().encode(job))
        #expect(stored.embeddable == false && stored.shareURL == confirmed)
    }

    @Test func customizationSendsOnlySupportedMetadataAndPreservesLegacyDefaults() throws {
        let original = try Fixture.job()
        let encoded = try JSONEncoder().encode(original.options)
        var options = try JSONDecoder().decode(UploadOptions.self, from: encoded)
        #expect(options.category == nil && options.allowEmbedding == nil)
        options.category = .gaming
        options.allowEmbedding = false
        let draft = UploadDraft(source: original.source, title: original.title, options: options)
        let job = try YouTubeUpload(draft: draft, channelID: Fixture.channel)
        let request = try YouTubeUploadProtocol.start(job, token: "test")
        let data = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: [String: Any]])
        #expect(body["snippet"]?["categoryId"] as? String == "20")
        #expect(body["status"]?["embeddable"] as? Bool == false)
        #expect(body["fileDetails"] == nil)
        #expect(job.source == original.source)
        #expect(job.options.privacy == .unlisted)
    }

    @Test func notificationsAreSuppressedInAppAndRevealNoVideoOrChannelDetails() async throws {
        let record = TestYouTubeService()
        let away = UserNotificationService(deliver: { await record.record($0) })
        let active = UserNotificationService(foregroundCompletionTime: { .now }, deliver: { await record.record($0) })
        var job = try Fixture.job(notify: true)
        try job.apply(Fixture.response(201, Fixture.receipt()).decode(YouTubeUploadReceipt.self))
        await active.notifyUpload(job)
        await away.notifyUpload(try Fixture.job(notify: false))
        #expect(await record.messages.isEmpty)
        await away.notifyUpload(job)
        let notices = await record.messages
        #expect(notices.count == 1)
        let notice = try #require(notices.first)
        #expect(notice.uploadID == job.id && notice.jobID == nil)
        #expect(notice.title == "Upload complete")
        #expect(!notice.body.contains(job.title) && !notice.body.contains(Fixture.videoID) && !notice.body.contains(job.channelID))
    }
}

extension YouTubeUploadTests {
    private func coordinator(files: UploadFiles, service: TestYouTubeService, transfer: VideoTransferSpy,
                             storage: TestGrantStorage, account: YouTubeAuthorization,
                             flow: YouTubeAuthorization? = nil) async throws -> UploadCoordinator {
        let preferences = try #require(UserDefaults(suiteName: "UploadTests." + UUID().uuidString))
        let coordinator = UploadCoordinator(
            notifications: .init(deliver: { await service.record($0) }), account: account, files: files,
            sessions: UploadSessions { _ in storage }, transfer: transfer, preferences: preferences,
            flowAccount: { _ in flow }
        )
        coordinator.start()
        try await waitUntil { coordinator.canImport }
        return coordinator
    }

    #if DEBUG
    @Test func flowUploadUsesActionsOnlyAndQuickUploadConsentIsPerGrant() async throws {
        let root = try Fixture.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = UploadFiles(root: root.appending(path: "uploads"))
        let service = TestYouTubeService()
        let separate = YouTubeAuthorization(.upload, storage: TestGrantStorage())
        let flow = try await TestYouTubeService.connected(service, purpose: .watch)
        let manager = try await coordinator(files: files, service: service, transfer: VideoTransferSpy(),
                                            storage: TestGrantStorage(), account: separate, flow: flow)
        manager.options.quickUpload = true
        #expect(manager.publishingAccount === separate)
        #expect(!manager.willSendImmediately)
        await service.grant("https://www.googleapis.com/auth/youtube.force-ssl")
        let request = try YouTubeOAuthRequest(clientID: Fixture.clientID, purpose: .watch, actions: true)
        try await flow.authorize(request, callback: Fixture.callback(request))
        #expect(manager.publishingAccount === flow)
        #expect(!manager.quickUploadEnabled)
        manager.quickUploadEnabled = true
        #expect(manager.willSendImmediately)
        manager.options.privacy = .everyone
        #expect(!manager.willSendImmediately)
        manager.options.privacy = .unlisted
        flow.reload()
        #expect(manager.willSendImmediately)
        var imported = manager.options
        imported.quickUpload = false
        manager.restoreDefaults(imported)
        #expect(manager.willSendImmediately)
        imported.quickUpload = true
        imported.privacy = .onlyMe
        manager.restoreDefaults(imported)
        #expect(!manager.willSendImmediately && !manager.options.quickUpload)
        manager.quickUploadEnabled = true
        try await flow.authorize(request, callback: Fixture.callback(request))
        #expect(!manager.willSendImmediately)
        let publishingService = TestYouTubeService()
        await publishingService.changeChannel()
        let primary = try await TestYouTubeService.connected(publishingService)
        let preferred = try await coordinator(files: files, service: service, transfer: VideoTransferSpy(),
                                              storage: TestGrantStorage(), account: primary, flow: flow)
        #expect(preferred.publishingAccount === primary)
        #expect(preferred.publishingAccount.channel?.id == Fixture.otherChannel)
        #expect(flow.channel?.id == Fixture.channel)
        try await primary.disconnect()
        #expect(preferred.publishingAccount === flow)
        #expect(preferred.publishingAccount.channel?.id == Fixture.channel)
        try await flow.disconnect()
        #expect(preferred.publishingAccount.channel == nil)
    }

    @Test func flowUploadMustNotChangeLoginOnRestoreOrRetry() async throws {
        let root = try Fixture.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = UploadFiles(root: root.appending(path: "uploads"))
        let input = try NativeMediaFixtures.generate(in: root)
        let service = TestYouTubeService()
        await service.grant("https://www.googleapis.com/auth/youtube.force-ssl")
        let flow = try await TestYouTubeService.connected(service, purpose: .watch, actions: true)
        let separate = YouTubeAuthorization(.upload, storage: TestGrantStorage())
        let session = TestGrantStorage()
        let transfer = VideoTransferSpy()
        let manager = try await coordinator(files: files, service: service, transfer: transfer,
                                            storage: session, account: separate, flow: flow)
        manager.options.notify = false
        manager.selectFile(input.video)
        try await waitUntil { manager.draft != nil }
        let draft = try #require(manager.draft)
        try await manager.confirm(draft, channelID: Fixture.channel)
        try await waitUntil { transfer.requests.count == 1 }
        let job = try #require(try files.load().first)
        #expect(job.usesFlowAccount == true)
        #expect(await service.starts == 1)
        let independent = try await TestYouTubeService.connected(TestYouTubeService())
        let wrongTransfer = VideoTransferSpy()
        let wrongLogin = try await coordinator(files: files, service: service, transfer: wrongTransfer,
                                               storage: session, account: independent)
        #expect(wrongTransfer.restored.isEmpty)
        #expect(wrongLogin.jobs.first?.state == .interrupted)
        wrongLogin.resume(job.id)
        #expect(wrongLogin.issue == .signIn)
        #expect(wrongTransfer.requests.isEmpty)
        wrongLogin.forgetChannel()
        #expect(wrongLogin.jobs.first?.id == job.id)
        let sameLogin = try await coordinator(files: files, service: service, transfer: transfer,
                                              storage: session, account: independent, flow: flow)
        sameLogin.resume(job.id)
        try await waitUntil { transfer.requests.count == 2 }
        #expect(await service.probes == 1)
        #expect(await service.starts == 1)
        sameLogin.remove(job.id)
    }

    @Test func revokedActionsDuringRefreshCannotStartUpload() async throws {
        let root = try Fixture.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = UploadFiles(root: root.appending(path: "uploads"))
        let input = try NativeMediaFixtures.generate(in: root)
        let service = TestYouTubeService()
        await service.grant("https://www.googleapis.com/auth/youtube.force-ssl")
        let flow = try await TestYouTubeService.connected(service, purpose: .watch, actions: true)
        let transfer = VideoTransferSpy()
        let manager = try await coordinator(files: files, service: service, transfer: transfer,
            storage: TestGrantStorage(), account: YouTubeAuthorization(.upload, storage: TestGrantStorage()), flow: flow)
        manager.options.notify = false
        manager.selectFile(input.video)
        try await waitUntil { manager.draft != nil }
        let draft = try #require(manager.draft)
        flow.reload()
        await service.grant("https://www.googleapis.com/auth/youtube.readonly")
        try await manager.confirm(draft, channelID: Fixture.channel)
        try await waitUntil { manager.jobs.first?.state == .interrupted }
        #expect(manager.jobs.first?.issue == .signIn)
        #expect(!flow.allowsActions)
        #expect(manager.publishingAccount.channel == nil)
        #expect(transfer.requests.isEmpty)
        #expect(await service.starts == 0)
        manager.remove(draft.id)
    }

    @Test func cancellationAndRelaunchProbeBeforeSendingOnlyTheMissingSuffix() async throws {
        let root = try Fixture.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let input = try NativeMediaFixtures.generate(in: root)
        let original = try Data(contentsOf: input.video)
        let files = UploadFiles(root: root.appending(path: "uploads"))
        let service = TestYouTubeService()
        let storage = TestGrantStorage()
        let account = try await TestYouTubeService.connected(service)
        let transfer = VideoTransferSpy()
        let first = try await coordinator(files: files, service: service, transfer: transfer, storage: storage, account: account)
        first.selectFile(input.video)
        try await waitUntil { first.draft != nil || first.issue != nil }
        var draft = try #require(first.draft)
        draft.options.notify = false
        draft.options.allowCellular = false
        try await first.confirm(draft, channelID: Fixture.channel)
        try await waitUntil { transfer.requests.count == 1 }
        let sent = try #require(transfer.requests.first)
        #expect(sent.file != input.video)
        #expect(try Data(contentsOf: sent.file) == original)
        #expect(!sent.request.allowsCellularAccess)
        #expect(try storage.read() != nil)
        #expect(try files.load() == first.jobs)
        let index = try String(contentsOf: files.root.appending(path: "uploads.json"), encoding: .utf8)
        for secret in ["fixture-secret", "upload_id", "fixture-bearer", "fixture-refresh", "Authorization", input.video.path] {
            #expect(!index.contains(secret))
        }
        transfer.receive?(.sent(sent.attempt, 1024))
        #expect(first.sent[draft.id] == 1024 && first.jobs.first?.accepted == 0)
        #expect(first.jobs.first?.shareURL == nil)
        // A running transfer is adopted on system relaunch. A cancelled one stays
        // stopped until the user requests a server probe.
        let recovered = VideoTransferSpy()
        recovered.existing.insert(sent.attempt)
        let next = try await coordinator(files: files, service: service, transfer: recovered, storage: storage, account: account)
        #expect(next.jobs.first?.state == .sending)
        #expect(recovered.restored[sent.attempt]?.matches(sent.request) == true)
        #expect(recovered.requests.isEmpty)
        recovered.receive?(.cancelled(sent.attempt))
        #expect(next.jobs.first?.state == .interrupted)
        #expect(recovered.requests.isEmpty)
        next.resume(draft.id)
        try await waitUntil { recovered.requests.count == 1 }
        let retry = try #require(recovered.requests.first)
        #expect(retry.attempt != sent.attempt)
        #expect(next.jobs.first?.accepted == 512)
        #expect(try Data(contentsOf: retry.file) == Data(original.dropFirst(512)))
        #expect(await service.starts == 1)
        #expect(await service.probes == 1)
        recovered.receive?(.finished(sent.attempt, Fixture.response(201, Fixture.receipt())))
        #expect(next.jobs.first?.state == .sending)
        recovered.receive?(.finished(retry.attempt, Fixture.response(201, Fixture.receipt("unlisted", "uploaded"))))
        #expect(next.jobs.first?.state == .processing)
        #expect(next.jobs.first?.shareURL?.absoluteString == "https://youtu.be/sampleFilm1")
        #expect(!FileManager.default.fileExists(atPath: retry.file.path))
        #expect(!FileManager.default.fileExists(atPath: sent.file.path))
        #expect(try storage.read() == nil)
        await next.refreshProcessing()
        #expect(next.jobs.first?.state == .complete)
        #expect(try files.load() == next.jobs)
        next.remove(draft.id)
        #expect(try files.load().isEmpty)
        #expect(try Data(contentsOf: input.video) == original)
    }

    #endif

    @Test func lostReceiptDoesNotCreateADuplicateAndRemovedJobsIgnoreLateEvents() async throws {
        let root = try Fixture.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = UploadFiles(root: root.appending(path: "uploads"))
        let storage = TestGrantStorage()
        let service = TestYouTubeService()
        let account = try await TestYouTubeService.connected(service)
        var job = try Fixture.job()
        job.state = .sending
        job.sessionCreated = true
        try files.save([job])
        let sessions = UploadSessions { _ in storage }
        try sessions.put(Fixture.session, for: job.id)
        let transfer = VideoTransferSpy()
        let manager = try await coordinator(files: files, service: service, transfer: transfer, storage: storage, account: account)
        #expect(manager.jobs.first?.state == .interrupted)
        await service.markCompleted()
        manager.resume(job.id)
        try await waitUntil { manager.jobs.first?.state == .complete }
        #expect(transfer.requests.isEmpty)
        #expect(await service.starts == 0)
        #expect(await service.probes == 1)
        manager.remove(job.id)
        transfer.receive?(.finished(UploadAttempt(job), Fixture.response(201, Fixture.receipt())))
        #expect(manager.jobs.isEmpty)
        try files.save([job])
        let missing = try await coordinator(files: files, service: service, transfer: transfer, storage: storage, account: account)
        #expect(missing.jobs.first?.state == .unknown)
        missing.resume(job.id)
        #expect(await service.starts == 0)
    }

    #if DEBUG
    @Test func droppedFileIsInspectedBeforeQuickUploadAndPublicAlwaysGetsReview() async throws {
        let root = try Fixture.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let input = try NativeMediaFixtures.generate(in: root)
        let files = UploadFiles(root: root.appending(path: "uploads"))
        let service = TestYouTubeService()
        let transfer = VideoTransferSpy()
        let manager = try await coordinator(files: files, service: service, transfer: transfer, storage: TestGrantStorage(),
                                            account: TestYouTubeService.connected(service))
        manager.options.notify = false
        manager.options.quickUpload = true
        manager.options.privacy = .everyone
        let provider = NSItemProvider()
        provider.registerFileRepresentation(forTypeIdentifier: UTType.mpeg4Movie.identifier, fileOptions: [], visibility: .all) {
            completion in completion(input.video, false, nil); return nil
        }
        manager.acceptDrop(provider)
        try await waitUntil { manager.draft != nil || manager.issue != nil }
        #expect(manager.draft?.options.privacy == .everyone)
        #expect(transfer.requests.isEmpty)
        manager.discardDraft()
        manager.options.privacy = .unlisted
        manager.selectFile(input.video)
        manager.options.privacy = .onlyMe
        try await waitUntil { manager.draft != nil || manager.issue != nil }
        #expect(manager.draft?.options.privacy == .unlisted)
        #expect(transfer.requests.isEmpty)
        manager.discardDraft()
        manager.acceptDrop(provider)
        try await waitUntil { transfer.requests.count == 1 }
        let sent = try #require(transfer.requests.first)
        #expect(manager.jobs.first?.options.privacy == .onlyMe)
        manager.remove(sent.attempt.id)
        #expect(transfer.cancelled.contains(sent.attempt))
        transfer.receive?(.finished(sent.attempt, Fixture.response(201, Fixture.receipt())))
        #expect(manager.jobs.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: sent.file.path))
        manager.selectFile(input.video)
        manager.cancelImport()
        #expect(manager.canImport && manager.draft == nil)
        manager.selectFile(input.audio)
        try await waitUntil { !manager.importing }
        #expect(manager.issue == .invalidVideo)
        #expect(transfer.requests.count == 1)
    }

    @Test func malformedCatalogInvalidVideoAndChangedBytesFailClosed() async throws {
        let root = try Fixture.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = UploadFiles(root: root.appending(path: "uploads"))
        let input = root.appending(path: "bad.mp4")
        try Data("this is not a video".utf8).write(to: input)
        let bad = try files.copy(input)
        await #expect(throws: UploadIssue.invalidVideo) { try await files.inspect(bad) }
        #expect(!FileManager.default.fileExists(atPath: files.root.appending(path: bad.id.uuidString).path))
        let video = try NativeMediaFixtures.generate(in: root).video
        let source = try await files.inspect(files.copy(video))
        let file = try files.body(source, offset: 0, attempt: UUID())
        #expect(source.quality?.dimensions != nil)
        #expect((source.quality?.frameRate ?? 0) > 0)
        let original = try Data(contentsOf: video)
        var mutated = try Data(contentsOf: file)
        #expect(original == mutated)
        let suffix = try files.body(source, offset: 16, attempt: UUID())
        let tail = try Data(contentsOf: suffix)
        #expect(original.dropFirst(16) == tail)
        mutated[0] ^= 1
        try mutated.write(to: file, options: .atomic)
        #expect(throws: UploadIssue.source) { try files.body(source, offset: 16, attempt: UUID()) }
        let symlink = root.appending(path: "linked.mp4")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: video)
        #expect(throws: UploadIssue.source) { try files.copy(symlink, coordinate: false) }
        let job = try Fixture.job(source: source)
        try files.save([job, job])
        #expect(throws: UploadIssue.disk) { try files.load() }
        #expect(FileManager.default.fileExists(atPath: video.path))
    }
    #endif
}

#if DEBUG
/// A real file-backed background URLSession on loopback. No Google requests,
/// signed URLs, cookies or account data are involved.
private final class LoopbackUploadServer: Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "Illucet.test.upload")
    private let expected: Data
    private let checked = Mutex(false)
    var receivedExpectedBytes: Bool { checked.withLock { $0 } }

    init(expected: Data) throws {
        self.expected = expected
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: params)
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self] state in
                guard let listener = self?.listener else { return }
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: listener.port!.rawValue)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                connection.start(queue: queue)
                receive(connection, previous: Data())
            }
            listener.start(queue: queue)
        }
    }

    private func receive(_ connection: NWConnection, previous: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 128_000) { [weak self] data, _, done, error in
            guard let self, let data, error == nil else { connection.cancel(); return }
            let buffer = previous + data
            let separator = Data("\r\n\r\n".utf8)
            guard buffer.count <= expected.count + 16384 else { connection.cancel(); return }
            if let split = buffer.range(of: separator) {
                let headers = String(decoding: buffer[..<split.lowerBound], as: UTF8.self).lowercased()
                let body = buffer[split.upperBound...]
                if headers.contains("expect: 100-continue") && previous.range(of: separator) == nil {
                    connection.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .idempotent)
                }
                if body.count >= expected.count {
                    let ok = headers.hasPrefix("put /upload ") && headers.contains("content-length: \(expected.count)")
                        && body == expected
                    checked.withLock { $0 = ok }
                    let receipt = UploadFixture.receipt()
                    let header = "HTTP/1.1 201 Created\r\nContent-Type: application/json\r\nContent-Length: \(receipt.utf8.count)\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data((header + receipt).utf8),
                                    completion: .contentProcessed { _ in connection.cancel() })
                    return
                }
            }
            if done { connection.cancel() }
            else { receive(connection, previous: buffer) }
        }
    }

    func stop() { listener.cancel() }
}

extension YouTubeUploadTests {
    @Test func completedTasksAwaitQueuedDelegateEventsOnlyDuringSystemRelaunch() async throws {
        let identifier = "com.local.illucet.test.restore." + UUID().uuidString
        let transfer = BackgroundVideoTransfer(identifier: identifier)
        defer { transfer.invalidateForTesting() }
        var job = try Fixture.job()
        job.state = .sending
        job.sessionCreated = true
        let tag = UploadAttempt(job)
        let expected = [tag: try ExpectedUploadRequest(job: job, session: Fixture.session)]
        // A foreground relaunch with an empty task list must allow a manual resume.
        #expect(await transfer.restore(expected).isEmpty)

        let broker = BackgroundSessionEventBroker.shared
        broker.register(sessionIdentifier: identifier) {}
        defer { broker.finishEvents(sessionIdentifier: identifier) }
        var events = [String]()
        transfer.receive = { event in
            switch event {
            case .finished(let attempt, _) where attempt == tag: events.append("finished")
            case .cancelled(let attempt) where attempt == tag: events.append("missing")
            case .drained: events.append("drained")
            default: break
            }
        }
        #expect(await transfer.restore(expected) == [tag])
        let local = URLSession(configuration: .ephemeral)
        defer { local.invalidateAndCancel() }
        let request = try YouTubeUploadProtocol.transfer(job.source, session: Fixture.session, token: "fixture", offset: 0)
        // These suspended tasks never issue a network request. A mismatched
        // request may not claim even an exact tag during the drain window.
        var wrong = request
        wrong.setValue("5", forHTTPHeaderField: "Content-Length")
        let unrelated = local.uploadTask(with: wrong, from: Data())
        unrelated.taskDescription = tag.tag
        transfer.urlSession(local, task: unrelated, didCompleteWithError: URLError(.timedOut))
        #expect(events.isEmpty)
        let late = local.uploadTask(with: request, from: Data())
        late.taskDescription = tag.tag
        transfer.urlSession(local, task: late, didCompleteWithError: URLError(.timedOut))
        transfer.urlSessionDidFinishEvents(forBackgroundURLSession: local)
        #expect(events == ["finished", "drained"])

        events = []
        #expect(await transfer.restore(expected) == [tag])
        transfer.urlSessionDidFinishEvents(forBackgroundURLSession: local)
        transfer.urlSession(local, task: late, didCompleteWithError: URLError(.timedOut))
        #expect(events == ["missing", "drained"])
    }

    @Test func realBackgroundSessionSendsAFileAndDeliversTheReceipt() async throws {
        let root = try Fixture.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let video = try NativeMediaFixtures.generate(in: root).video
        let data = try Data(contentsOf: video)
        let server = try LoopbackUploadServer(expected: data)
        defer { server.stop() }
        let port = try await server.start()
        let url = try #require(URL(string: "http://127.0.0.1:\(port)/upload"))
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
        request.setValue(String(data.count), forHTTPHeaderField: "Content-Length")
        let transfer = BackgroundVideoTransfer(identifier: "com.local.illucet.test.upload." + UUID().uuidString)
        defer { transfer.invalidateForTesting() }
        let tag = UploadAttempt(try Fixture.job())
        var done = false
        var receipt: YouTubeReply?
        transfer.receive = { event in
            if case let .finished(attempt, reply) = event, attempt == tag { done = true; receipt = reply }
            if case .cancelled = event { done = true }
        }
        transfer.send(request, file: video, attempt: tag, after: 0)
        try await waitUntil(timeout: .seconds(20)) { done }
        #expect(server.receivedExpectedBytes)
        let reply = try #require(receipt)
        #expect(reply.response.statusCode == 201)
        #expect(try reply.decode(YouTubeUploadReceipt.self).id == Fixture.videoID)
    }
}
#endif
