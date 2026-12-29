import Combine
import Foundation
import UIKit

@MainActor
final class UploadCoordinator: ObservableObject {
    let account: YouTubeAuthorization
    private let flowAccount: @MainActor (_ existingJob: Bool) -> YouTubeAuthorization?
    private var accountChange: AnyCancellable?
    @Published private var quickFlowGrant: UUID?
    private static let flowConsentKey = "youtube.upload.quickFlowGrant"
    let files: UploadFiles
    private let sessions: UploadSessions
    private let transfer: any VideoTransferring
    private let notifications: UserNotificationService
    private let preferences: UserDefaults
    private let fixture: Bool
    private var preparation = [UUID: Task<Void, Never>]()
    private var allowances = [UUID: UIBackgroundTaskIdentifier]()
    private let continued: ContinuedProcessingController?
    private var preparationRequests = [UUID: Task<Void, Never>]()
    private var notices = [UUID: Task<Void, Never>]()
    private var automaticRetries = [UUID: Int]()
    private var lastProgress = [UUID: ContinuousClock.Instant]()
    @Published private(set) var restoring = false
    private var started = false
    private var refreshing = false
    @Published private(set) var jobs: [YouTubeUpload] = []
    @Published private(set) var sent = [UUID: Int64]()
    @Published private(set) var storageBlocked = false
    @Published var draft: UploadDraft?
    @Published var importID: UUID?
    var intakeTask: Task<Void, Never>?
    var providerProgress: Progress?
    var importing: Bool { importID != nil }
    @Published var issue: UploadIssue?
    @Published var focus: UUID?
    @Published var foregroundNotice: UUID?
    @Published var options: UploadOptions {
        didSet {
            if !fixture, let data = try? JSONEncoder().encode(options) {
                preferences.set(data, forKey: "youtube.upload.options")
            }
        }
    }

    init(notifications: UserNotificationService, fixture: Bool = false,
         account: YouTubeAuthorization? = nil, files: UploadFiles? = nil,
         sessions: UploadSessions = .live, transfer: (any VideoTransferring)? = nil,
         preferences: UserDefaults = .standard,
         flowAccount: @escaping @MainActor (_ existingJob: Bool) -> YouTubeAuthorization? = { _ in nil }) {
        self.notifications = notifications
        self.fixture = fixture
        self.account = account ?? YouTubeAuthorization(.upload, storage: fixture ? PreviewAccountStorage() : nil)
        self.files = files ?? (fixture ? .preview : .live)
        self.sessions = fixture ? UploadSessions { _ in PreviewAccountStorage() } : sessions
        self.transfer = transfer ?? BackgroundVideoTransfer()
        continued = !fixture && transfer == nil
            ? ContinuedProcessingController(finishingTime: SystemBackgroundFinishingTime()) : nil
        self.preferences = preferences
        self.flowAccount = flowAccount
        if !fixture {
            quickFlowGrant = preferences.string(forKey: Self.flowConsentKey).flatMap(UUID.init(uuidString:))
        }
        options = !fixture ? preferences.data(forKey: "youtube.upload.options")
            .flatMap { try? JSONDecoder().decode(UploadOptions.self, from: $0) } ?? .init() : .init()
        accountChange = self.account.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
        self.transfer.receive = { [weak self] event in self?.receive(event) }
        #if DEBUG
        if fixture && ProcessInfo.processInfo.arguments.contains("--ui-upload-receipts") {
            jobs = DeveloperFixtures.uploadReceipts
            focus = jobs.first?.id
        }
        #endif
    }

    var canImport: Bool { (started || fixture) && !storageBlocked && !restoring && draft == nil && !importing }
    var busy: Bool { restoring || importing || draft != nil || jobs.contains { $0.state.active } }

    /// Preserve an explicit upload destination. A read-only login or a feed
    /// session never confers permission to upload.
    var publishingAccount: YouTubeAuthorization {
        guard account.channel == nil, !account.connecting, !account.storageFailed,
              let flow = flowAccount(false), flow.purpose == .watch, flow.allowsActions,
              flow.channel != nil, !flow.connecting, !flow.storageFailed else { return account }
        return flow
    }

    /// A backup can change visibility or audience. Never carry a previous
    /// opt-in over to different upload defaults, even on a hidden account.
    func restoreDefaults(_ defaults: UploadOptions) {
        var imported = defaults
        imported.quickUpload = false
        var current = options
        current.quickUpload = false
        guard imported != current else { return }
        quickFlowGrant = nil
        if !fixture { preferences.removeObject(forKey: Self.flowConsentKey) }
        options = imported
    }

    var quickUploadEnabled: Bool {
        get {
            let destination = publishingAccount
            if destination.purpose == .upload { return options.quickUpload }
            return quickFlowGrant != nil && quickFlowGrant == destination.authorizationID
        }
        set {
            let destination = publishingAccount
            if destination.purpose == .upload {
                options.quickUpload = newValue
            } else {
                quickFlowGrant = newValue ? destination.authorizationID : nil
                if !fixture { preferences.set(quickFlowGrant?.uuidString, forKey: Self.flowConsentKey) }
            }
        }
    }

    private func authorization(for job: YouTubeUpload) -> YouTubeAuthorization? {
        let fromFlow = job.usesFlowAccount == true
        guard let owner = fromFlow ? flowAccount(true) : account,
              !owner.connecting, !owner.storageFailed, owner.channel?.id == job.channelID,
              fromFlow ? owner.purpose == .watch && owner.allowsActions : owner.purpose == .upload
        else { return nil }
        return owner
    }

    func start() {
        guard !fixture, !started, !restoring else { return }
        restoring = true
        do {
            jobs = try files.load()
            storageBlocked = false
        } catch {
            restoring = false
            storageBlocked = true
            return
        }
        started = true
        let retained = jobs.filter { !$0.state.uploaded && $0.state != .rejected }
        files.cleanOrphans(keeping: Set(retained.map(\.id)))
        for finished in jobs where finished.state.uploaded || finished.state == .rejected {
            try? sessions.clear(finished.id)
        }
        Task {
            var expected: [UploadAttempt: ExpectedUploadRequest] = [:]
            for job in jobs where job.state == .sending {
                do {
                    guard let location = try sessions.get(job.id) else { throw UploadIssue.receipt }
                    guard authorization(for: job) != nil else { throw UploadIssue.signIn }
                    expected[UploadAttempt(job)] = try ExpectedUploadRequest(job: job, session: location)
                } catch {
                    interrupt(job, issue: error as? UploadIssue ?? .session, notify: false)
                }
            }
            let active = await transfer.restore(expected)
            for attempt in active where !jobs.contains(where: { UploadAttempt($0) == attempt && $0.state == .sending }) {
                transfer.cancel(attempt)
            }
            for job in jobs where job.state.active && !active.contains(UploadAttempt(job)) {
                interrupt(job, issue: .connection, notify: false)
            }
            restoring = false
            prune()
        }
    }

    func submit(_ draft: UploadDraft, channelID: String) throws {
        let destination = publishingAccount
        guard !fixture, !destination.connecting, !destination.storageFailed, destination.channel?.id == channelID,
              destination.purpose == .upload || destination.allowsActions else { throw YouTubeError.signIn }
        guard started, !restoring, !storageBlocked, !jobs.contains(where: { $0.id == draft.id }) else { throw UploadIssue.disk }
        var job = try YouTubeUpload(draft: draft, channelID: channelID)
        if destination.purpose == .watch { job.usesFlowAccount = true }
        guard authorization(for: job) === destination else { throw YouTubeError.signIn }
        try commit([job] + jobs)
        self.draft = nil
        focus = job.id
        prepare(job)
    }

    func resume(_ id: UUID) {
        automaticRetries[id] = nil
        retry(id)
    }

    private func retry(_ id: UUID, delay: TimeInterval = 0) {
        guard !fixture, !storageBlocked, !restoring, var job = jobs.first(where: { $0.id == id }),
              job.state == .interrupted else { return }
        guard authorization(for: job) != nil else { issue = .signIn; return }
        let renew = job.issue == .signIn
        job.attempt = UUID()
        job.state = .preparing
        job.issue = nil
        if save(job) { prepare(job, renew: renew, delay: delay) }
    }

    func discardDraft() {
        if let draft { files.remove(draft.id) }
        draft = nil
    }

    func remove(_ id: UUID) {
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        do {
            try commit(jobs.filter { $0.id != id })
        } catch { issue = .disk; return }
        stop(job)
        clean(job)
    }

    func forgetChannel() {
        guard !busy else { return }
        let old = jobs.filter { $0.usesFlowAccount != true }
        do { try commit(jobs.filter { $0.usesFlowAccount == true }) } catch { issue = .disk; return }
        old.forEach { clean($0) }
        options.quickUpload = false
    }

    private func commit(_ newJobs: [YouTubeUpload]) throws {
        guard !storageBlocked else { throw UploadIssue.disk }
        if !fixture { try files.save(newJobs) }
        jobs = newJobs
    }

    @discardableResult private func save(_ job: YouTubeUpload) -> Bool {
        guard let index = jobs.firstIndex(where: { $0.id == job.id }) else { return false }
        var updated = jobs
        updated[index] = job
        do { try commit(updated); return true }
        catch {
            issue = .disk
            if jobs[index].state.active {
                jobs[index].state = .interrupted
                jobs[index].issue = .disk
            }
            return false
        }
    }

    private func current(_ job: YouTubeUpload) -> Bool {
        jobs.contains { $0.id == job.id && $0.attempt == job.attempt && $0.state.active }
    }

    private func prepare(_ job: YouTubeUpload, renew: Bool = false, delay: TimeInterval = 0) {
        let attempt = job.attempt
        beginVideoWork(attempt, extended: job.source.byteCount >= 64 * 1024 * 1024) { [weak self] in
            guard let self, let current = self.jobs.first(where: { $0.attempt == attempt && $0.state == .preparing }) else { return }
            self.interrupt(current, issue: .connection)
        }
        preparation[attempt] = Task {
            defer {
                preparation[attempt] = nil
                let state = jobs.first(where: { $0.attempt == attempt })?.state
                endVideoWork(attempt, success: state == .sending || state?.uploaded == true)
            }
            do {
                if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                try await launch(job, renew: renew)
            }
            catch {
                if let job = jobs.first(where: { $0.attempt == attempt && $0.state.active }) {
                    interrupt(job, issue: UploadIssue(error))
                }
            }
        }
    }

    private func launch(_ input: YouTubeUpload, renew: Bool) async throws {
        var job = input
        guard let account = authorization(for: job), let grant = account.authorizationID else { throw YouTubeError.signIn }
        func verifyOwner() throws {
            guard account.authorizationID == grant, authorization(for: input) === account else {
                throw YouTubeError.signIn
            }
        }
        let token = try await account.accessToken(for: job.channelID, renew: renew)
        guard current(job) else { return }
        try verifyOwner()
        guard try await account.api.channel(token: token).id == job.channelID else { throw YouTubeError.channelChanged }
        guard current(job) else { return }
        try verifyOwner()

        let location: URL
        var delay: TimeInterval = 0
        if let existing = try sessions.get(job.id) {
            location = existing
            var probe = try YouTubeUploadProtocol.transfer(job.source, session: existing, token: token, offset: nil)
            probe.allowsCellularAccess = job.options.allowCellular
            let reply = try await account.api.send(probe)
            guard current(job) else { return }
            switch try YouTubeUploadProtocol.outcome(reply, total: job.source.byteCount) {
            case .uploaded(let receipt):
                try finish(job, receipt: receipt)
                return
            case let .resume(offset, after):
                guard offset >= job.accepted else { throw UploadIssue.receipt }
                job.accepted = offset
                delay = after
            }
        } else {
            guard !job.sessionCreated else { throw UploadIssue.receipt }
            let request = try YouTubeUploadProtocol.start(job, token: token)
            let reply = try await account.api.send(request).checked()
            guard current(job) else { return }
            location = try YouTubeUploadProtocol.session(reply.response.value(forHTTPHeaderField: "Location"))
            try sessions.put(location, for: job.id)
        }
        job.sessionCreated = true
        guard save(job) else { return }
        let source = job.source, offset = job.accepted, attempt = job.attempt
        let work = Task.detached(priority: .userInitiated) { [files] in
            try files.body(source, offset: offset, attempt: attempt)
        }
        let file = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        guard current(job), !Task.isCancelled else {
            files.removeBody(job.id, attempt: attempt)
            return
        }
        try verifyOwner()
        var request = try YouTubeUploadProtocol.transfer(source, session: location, token: token, offset: offset)
        request.allowsCellularAccess = job.options.allowCellular
        job.state = .sending
        guard save(job) else {
            files.removeBody(job.id, attempt: attempt)
            return
        }
        transfer.send(request, file: file, attempt: UploadAttempt(job), after: delay)
    }

    /// Continued processing covers provider export and expensive file checks only.
    /// End the request as soon as the system background session takes the file.
    func beginVideoWork(_ attempt: UUID, extended: Bool, expire: @escaping @MainActor @Sendable () -> Void) {
        if extended, let continued, UIApplication.shared.applicationState == .active {
            preparationRequests[attempt] = Task {
                guard !Task.isCancelled else { return }
                await continued.begin(jobID: attempt, attempt: attempt, title: "Prepare YouTube upload",
                                      subtitle: "Checking the video") { await expire() }
            }
        } else {
            allowances[attempt] = UIApplication.shared.beginBackgroundTask(
                withName: "Prepare YouTube upload", expirationHandler: expire)
        }
    }

    func endVideoWork(_ attempt: UUID, success: Bool) {
        if let request = preparationRequests.removeValue(forKey: attempt), let continued {
            request.cancel()
            Task { await continued.finish(jobID: attempt, attempt: attempt, success: success) }
        }
        if let allowance = allowances.removeValue(forKey: attempt), allowance != .invalid {
            UIApplication.shared.endBackgroundTask(allowance)
        }
    }

    private func stop(_ job: YouTubeUpload) {
        preparation[job.attempt]?.cancel()
        preparation[job.attempt] = nil
        endVideoWork(job.attempt, success: false)
        transfer.cancel(UploadAttempt(job))
        lastProgress[job.id] = nil
        sent[job.id] = nil
        files.removeBody(job.id, attempt: job.attempt)
    }

    private func clean(_ job: YouTubeUpload) {
        lastProgress[job.id] = nil
        if foregroundNotice == job.id { foregroundNotice = nil }
        try? sessions.clear(job.id)
        files.remove(job.id)
        sent[job.id] = nil
        automaticRetries[job.id] = nil
    }

    private func receive(_ event: UploadEvent) {
        switch event {
        case .cancelled(let attempt):
            guard let job = jobs.first(where: { UploadAttempt($0) == attempt && $0.state == .sending }) else { return }
            interrupt(job, issue: .connection, notify: false)
        case let .sent(attempt, bytes):
            guard let job = jobs.first(where: { UploadAttempt($0) == attempt && $0.state == .sending }),
                  bytes >= 0, bytes <= job.source.byteCount - job.accepted else { return }
            let now = ContinuousClock.now
            if let previous = lastProgress[job.id], previous.duration(to: now) < .milliseconds(200),
               bytes < job.source.byteCount - job.accepted { return }
            lastProgress[job.id] = now
            sent[job.id] = job.accepted + bytes
        case let .finished(attempt, reply):
            guard var job = jobs.first(where: { UploadAttempt($0) == attempt && $0.state == .sending }) else { return }
            files.removeBody(job.id, attempt: job.attempt)
            sent[job.id] = nil
            var delay: TimeInterval = 0
            do {
                guard let reply else { throw UploadIssue.connection }
                delay = reply.response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? 0
                switch try YouTubeUploadProtocol.outcome(reply, total: job.source.byteCount) {
                case .uploaded(let receipt): try finish(job, receipt: receipt)
                case let .resume(offset, _):
                    guard offset >= job.accepted else { throw UploadIssue.receipt }
                    job.accepted = offset
                    throw UploadIssue.connection
                }
            } catch {
                let issue = UploadIssue(error)
                let count = automaticRetries[job.id, default: 0]
                let shouldRetry = !restoring && delay.isFinite && (0...15).contains(delay)
                    && (issue == .connection && count < 2 || issue == .signIn && count == 0)
                interrupt(job, issue: issue, notify: !shouldRetry)
                if shouldRetry {
                    automaticRetries[job.id] = count + 1
                    retry(job.id, delay: max(delay, count == 0 ? 1 : 3))
                }
            }
        case .drained:
            let pending = Array(notices.values)
            Task {
                for notice in pending { await notice.value }
                BackgroundSessionEventBroker.shared.finishEvents(sessionIdentifier: AppIdentity.uploadSessionIdentifier)
            }
        }
    }

    private func finish(_ input: YouTubeUpload, receipt: YouTubeUploadReceipt) throws {
        var job = input
        try job.apply(receipt)
        guard save(job) else { return }
        clean(job)
        notice(job)
        prune()
    }

    private func interrupt(_ input: YouTubeUpload, issue: UploadIssue, notify: Bool = true) {
        guard current(input) else { return }
        stop(input)
        var job = input
        job.state = issue == .expired || issue == .receipt ? .unknown : .interrupted
        job.issue = issue
        if save(job), notify { notice(job) }
    }

    private func notice(_ job: YouTubeUpload) {
        if UIApplication.shared.applicationState == .active { foregroundNotice = job.id }
        let id = UUID()
        notices[id] = Task {
            await notifications.notifyUpload(job)
            notices[id] = nil
        }
    }

    private func prune() {
        let completed = jobs.filter { $0.state.uploaded || $0.state == .rejected }
        let expired = Set(completed.enumerated().compactMap { index, job in
            index >= 50 || Date.now.timeIntervalSince(job.createdAt) >= 30 * 86400 ? job.id : nil
        })
        if !expired.isEmpty { try? commit(jobs.filter { !expired.contains($0.id) }) }
    }

    func refreshProcessing() async {
        guard !fixture, !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        let pending = jobs.filter { $0.state == .processing }
        for group in Dictionary(grouping: pending, by: { $0.usesFlowAccount == true }).values {
            guard let job = group.first(where: { authorization(for: $0) != nil }),
                  let owner = authorization(for: job) else { continue }
            await refreshProcessing(group.filter { $0.channelID == job.channelID }, using: owner)
        }
    }

    private func refreshProcessing(_ pending: [YouTubeUpload], using account: YouTubeAuthorization) async {
        let ids = pending.compactMap(\.videoID).filter(YouTubeIdentity.isVideo)
        guard let channel = account.channel, let grant = account.authorizationID, !ids.isEmpty else { return }
        struct Videos: Decodable { let items: [YouTubeUploadReceipt] }
        do {
            let token = try await account.accessToken(for: channel.id)
            guard account.authorizationID == grant, let job = pending.first, authorization(for: job) === account else { return }
            let videos = try await account.api.list(Videos.self, "videos", [
                "id": ids.joined(separator: ","), "part": "snippet,status",
                "fields": "items(id,snippet/channelId,status(privacyStatus,uploadStatus,embeddable))"
            ], token: token)
            for receipt in videos.items {
                if var job = jobs.first(where: {
                    $0.videoID == receipt.id && $0.state == .processing && authorization(for: $0) === account
                }) {
                    try job.apply(receipt)
                    save(job)
                }
            }
        } catch { /* The last confirmed server state remains visible until a later refresh. */ }
    }
}

struct PreviewAccountStorage: AccountSecureStorage {
    func read() throws -> Data? { nil }
    func write(_ data: Data) throws { throw YouTubeError.storage }
}

#if DEBUG && targetEnvironment(simulator)
extension UploadCoordinator {
    /// Exercise the system transfer and notification path using only a newly
    /// generated file. No grant, user media or external destination is accepted.
    func simulateBackgroundUpload(port: UInt16) async {
        guard fixture, !busy, jobs.isEmpty, port > 1024,
              let local = URL(string: "http://127.0.0.1:\(port)/fixture") else { return }
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: root) }
            _ = await notifications.requestAuthorization()
            let copy = try await Task.detached { [files] in
                let video = try NativeMediaFixtures.generate(in: root).video
                // A 16 MiB free box keeps the upload larger than the TCP buffers
                // until the test server begins consuming the body after Home.
                let handle = try FileHandle(forWritingTo: video)
                try handle.seekToEnd()
                try handle.write(contentsOf: Data([1, 0, 0, 8, 102, 114, 101, 101]))
                try handle.write(contentsOf: Data(repeating: 0, count: 16 * 1_048_576))
                try handle.close()
                return try files.copy(video, coordinate: false)
            }.value
            let source = try await files.inspect(copy)
            let draft = UploadDraft(source: source, title: "Simulator sample", options: .init())
            var job = try YouTubeUpload(draft: draft, channelID: "UC0123456789012345678901")
            let file = try files.body(source, offset: 0, attempt: job.attempt)
            job.state = .sending
            try commit([job])
            var request = URLRequest(url: local)
            request.httpMethod = "PUT"
            request.setValue(source.mediaType, forHTTPHeaderField: "Content-Type")
            request.setValue(String(source.byteCount), forHTTPHeaderField: "Content-Length")
            transfer.send(request, file: file, attempt: UploadAttempt(job), after: 0)
        } catch { issue = .source }
    }
}
#endif
