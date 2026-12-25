import Foundation

/// Upload session capabilities live in their own device-only Keychain entries. Neither
/// the upload index nor task descriptions carry transport URLs or OAuth credentials.
struct UploadSessions: Sendable {
    let storage: @Sendable (UUID) -> any AccountSecureStorage

    static let live = UploadSessions { id in
        KeychainAccountStorage(service: AppIdentity.uploadSessionIdentifier + "." + id.uuidString)
    }

    func get(_ id: UUID) throws -> URL? {
        guard let data = try storage(id).read(), !data.isEmpty else { return nil }
        return try YouTubeUploadProtocol.session(String(data: data, encoding: .utf8))
    }

    func put(_ session: URL, for id: UUID) throws {
        let verified = try YouTubeUploadProtocol.session(session.absoluteString)
        try storage(id).write(Data(verified.absoluteString.utf8))
    }

    func clear(_ id: UUID) throws { try storage(id).write(Data()) }
}

struct UploadAttempt: Hashable, Sendable {
    let id: UUID
    let generation: UUID
    var tag: String { id.uuidString + "." + generation.uuidString }

    init(_ job: YouTubeUpload) { id = job.id; generation = job.attempt }
    init?(_ tag: String?) {
        guard let parts = tag?.split(separator: ".", omittingEmptySubsequences: false), parts.count == 2,
              let id = UUID(uuidString: String(parts[0])), let generation = UUID(uuidString: String(parts[1]))
        else { return nil }
        self.id = id
        self.generation = generation
    }
}

enum UploadEvent {
    case sent(UploadAttempt, Int64)
    case finished(UploadAttempt, YouTubeReply?)
    case cancelled(UploadAttempt)
    case drained
}

/// Ephemeral proof of ownership for a restored task. Never encoded or logged.
struct ExpectedUploadRequest {
    let url: URL
    let bytes: Int64
    let range: String?
    let allowCellular: Bool

    init(job: YouTubeUpload, session: URL) throws {
        guard job.state == .sending, job.sessionCreated, (0..<job.source.byteCount).contains(job.accepted)
        else { throw UploadIssue.session }
        url = try YouTubeUploadProtocol.session(session.absoluteString)
        bytes = job.source.byteCount - job.accepted
        range = YouTubeUploadProtocol.contentRange(offset: job.accepted, total: job.source.byteCount)
        allowCellular = job.options.allowCellular
    }

    func matches(_ request: URLRequest?) -> Bool {
        guard let request else { return false }
        return request.httpMethod == "PUT" && request.url == url &&
            request.value(forHTTPHeaderField: "Content-Length") == String(bytes) &&
            request.value(forHTTPHeaderField: "Content-Range") == range &&
            request.allowsCellularAccess == allowCellular
    }
}

@MainActor
protocol VideoTransferring: AnyObject {
    var receive: ((UploadEvent) -> Void)? { get set }
    func restore(_ expected: [UploadAttempt: ExpectedUploadRequest]) async -> Set<UploadAttempt>
    func send(_ request: URLRequest, file: URL, attempt: UploadAttempt, after delay: TimeInterval)
    func cancel(_ attempt: UploadAttempt)
}

/// The session delegate is delivered on the main queue in order, including the final
/// drain. Never use a completion-handler-only upload for a background session.
@MainActor
final class BackgroundVideoTransfer: NSObject, VideoTransferring, @preconcurrency URLSessionDataDelegate {
    private enum RestorePhase { case idle, enumerating, draining }
    var receive: ((UploadEvent) -> Void)?
    private var responses = [Int: Data]()
    private var tasks = [UploadAttempt: URLSessionTask]()
    private var restoring = [UploadAttempt: ExpectedUploadRequest]()
    private var restorePhase = RestorePhase.idle
    private let identifier: String

    init(identifier: String = AppIdentity.uploadSessionIdentifier) {
        self.identifier = identifier
        super.init()
    }

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.timeoutIntervalForResource = 24 * 60 * 60
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
    }()

    func restore(_ expected: [UploadAttempt: ExpectedUploadRequest]) async -> Set<UploadAttempt> {
        restoring = expected
        restorePhase = .enumerating
        for task in await session.allTasks {
            guard let attempt = UploadAttempt(task.taskDescription), task is URLSessionUploadTask,
                  task.state == .running || task.state == .suspended,
                  restoring[attempt]?.matches(task.originalRequest) == true,
                  tasks[attempt] == nil || tasks[attempt]?.taskIdentifier == task.taskIdentifier
            else { task.cancel(); continue }
            tasks[attempt] = task
            if task.state == .suspended { task.resume() }
        }
        // On a system relaunch a completed task can be absent from allTasks
        // while its response is still queued on the delegate. Retain only
        // those exact missing requests until iOS delivers the end-of-events
        // callback. A normal launch after force-quit has no pending handler.
        if restorePhase == .enumerating,
           BackgroundSessionEventBroker.shared.pendingCompletionCount(sessionIdentifier: identifier) > 0 {
            restoring = restoring.filter { tasks[$0.key] == nil }
            restorePhase = .draining
        } else {
            restoring.removeAll()
            restorePhase = .idle
        }
        return Set(tasks.keys).union(restoring.keys)
    }

    func send(_ request: URLRequest, file: URL, attempt: UploadAttempt, after delay: TimeInterval) {
        let task = session.uploadTask(with: request, fromFile: file)
        task.taskDescription = attempt.tag
        if delay > 0 { task.earliestBeginDate = Date.now.addingTimeInterval(delay) }
        tasks[attempt] = task
        task.resume()
    }

    func cancel(_ attempt: UploadAttempt) {
        restoring[attempt] = nil
        tasks.removeValue(forKey: attempt)?.cancel()
    }

    private func owner(of task: URLSessionTask) -> UploadAttempt? {
        guard let attempt = UploadAttempt(task.taskDescription) else { return nil }
        if let known = tasks[attempt] { return known.taskIdentifier == task.taskIdentifier ? attempt : nil }
        // iOS can deliver a completion while getAllTasks is still in flight.
        guard task is URLSessionUploadTask, restoring[attempt]?.matches(task.originalRequest) == true
        else { return nil }
        return attempt
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard let attempt = owner(of: task) else { return }
        receive?(.sent(attempt, totalBytesSent))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard owner(of: dataTask) != nil else { return }
        let id = dataTask.taskIdentifier
        guard data.count <= 128_000 - (responses[id]?.count ?? 0) else {
            dataTask.cancel()
            return
        }
        responses[id, default: Data()].append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let data = responses.removeValue(forKey: task.taskIdentifier) ?? Data()
        guard let attempt = owner(of: task) else { return }
        tasks[attempt] = nil
        restoring[attempt] = nil
        if (error as? URLError)?.code == .cancelled {
            receive?(.cancelled(attempt))
            return
        }
        guard error == nil, let response = task.response as? HTTPURLResponse,
              response.url == task.originalRequest?.url else {
            receive?(.finished(attempt, nil))
            return
        }
        receive?(.finished(attempt, YouTubeReply(response: response, data: data)))
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        if restorePhase == .draining {
            let missing = Array(restoring.keys)
            restoring.removeAll()
            for attempt in missing { receive?(.cancelled(attempt)) }
        }
        restorePhase = .idle
        receive?(.drained)
    }

    #if DEBUG
    func invalidateForTesting() {
        session.invalidateAndCancel()
    }
    #endif
}
