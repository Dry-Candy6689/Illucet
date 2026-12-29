import Foundation

enum UploadPrivacy: String, CaseIterable, Codable, Identifiable, Sendable {
    case unlisted, everyone = "public", onlyMe = "private"
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .unlisted: "link"
        case .everyone: "globe"
        case .onlyMe: "lock"
        }
    }

    func offersLink(showPublicLink: Bool) -> Bool {
        self == .unlisted || (self == .everyone && showPublicLink)
    }
}

enum UploadCategory: String, Codable, CaseIterable, Sendable {
    case people = "22", gaming = "20", entertainment = "24", education = "27", sports = "17", music = "10", technology = "28"
    var label: String {
        switch self {
        case .people: "People & Blogs"
        case .gaming: "Gaming"
        case .entertainment: "Entertainment"
        case .education: "Education"
        case .sports: "Sports"
        case .music: "Music"
        case .technology: "Science & Technology"
        }
    }
}

struct UploadOptions: Codable, Equatable, Sendable {
    var privacy: UploadPrivacy = .unlisted
    var showPublicLink = true
    var madeForKids = false
    var notify = true
    var allowCellular = true
    var quickUpload = false
    // Missing values preserve the request sent by previous builds.
    var category: UploadCategory?
    var allowEmbedding: Bool?
}

struct UploadSource: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let byteCount: Int64
    let sha256: String
    let mediaType: String
    let fileExtension: String
    var quality: Quality?

    struct Quality: Codable, Equatable, Sendable {
        var dimensions: String?
        var frameRate: Double?
        var transfer: String?
        var primaries: String?
    }
}

struct UploadDraft: Identifiable, Equatable, Sendable {
    let source: UploadSource
    var title: String
    var description = ""
    var options: UploadOptions
    var id: UUID { source.id }
}

struct YouTubeUpload: Identifiable, Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case preparing, sending, interrupted, processing, complete, rejected, unknown

        var active: Bool { self == .preparing || self == .sending }
        var uploaded: Bool { self == .processing || self == .complete }
    }

    let source: UploadSource
    let channelID: String
    /// Older jobs belong to the separate Upload connection.
    var usesFlowAccount: Bool?
    let title: String
    var description: String
    let options: UploadOptions
    let createdAt: Date
    var state = State.preparing
    var attempt = UUID()
    var sessionCreated = false
    var accepted: Int64 = 0
    var videoID: String?
    var returnedPrivacy: UploadPrivacy?
    var embeddable: Bool?
    var issue: UploadIssue?
    var id: UUID { source.id }

    init(draft: UploadDraft, channelID: String) throws {
        guard YouTubeIdentity.isChannel(channelID) else { throw YouTubeError.noChannel }
        guard Self.valid(title: draft.title, description: draft.description) else { throw UploadIssue.metadata }
        source = draft.source
        title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        description = draft.description
        options = draft.options
        self.channelID = channelID
        createdAt = .now
    }

    static func valid(title: String, description: String) -> Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.count <= 100 &&
        description.utf8.count <= 5_000 && !title.contains(where: { "<>".contains($0) }) &&
        !description.contains(where: { "<>".contains($0) })
    }

    var shareURL: URL? {
        guard state.uploaded, returnedPrivacy == options.privacy,
              options.privacy.offersLink(showPublicLink: options.showPublicLink),
              let videoID, YouTubeIdentity.isVideo(videoID) else { return nil }
        return URL(string: "https://youtu.be/\(videoID)")
    }

    mutating func apply(_ receipt: YouTubeUploadReceipt) throws {
        guard YouTubeIdentity.isVideo(receipt.id), videoID == nil || videoID == receipt.id,
              receipt.snippet.channelId == channelID else { throw UploadIssue.receipt }
        switch receipt.status.uploadStatus {
        case "processed": state = .complete
        case "uploaded": state = .processing
        case "failed", "rejected", "deleted": state = .rejected
        default: throw UploadIssue.receipt
        }
        accepted = source.byteCount
        videoID = receipt.id
        returnedPrivacy = receipt.status.privacyStatus
        embeddable = receipt.status.embeddable
        issue = options.privacy == returnedPrivacy ? nil : .visibility
        description = ""
    }
}

enum UploadIssue: String, Error, Codable, LocalizedError, Sendable {
    case source, invalidVideo, disk, metadata, connection, signIn, rejected, quota, receipt, expired, visibility, session, importExpired, selectOne

    var errorDescription: String? {
        switch self {
        case .source: "The selected video is missing or changed. Choose it again."
        case .invalidVideo: "Choose a playable movie from Photos or Files."
        case .selectOne: "Drop one video at a time."
        case .importExpired: "Video preparation stopped before anything was sent. Choose it again and keep Illucet open until sending starts."
        case .disk: "Couldn’t save the upload. Check free space and try again."
        case .metadata: "Use a title of 1–100 characters and up to 5,000 bytes of description. Remove < and >."
        case .connection: "Transfer interrupted. Resume to check the bytes YouTube received."
        case .signIn: "Reconnect the same YouTube channel to continue."
        case .rejected: "YouTube denied this upload. Check project settings and channel permissions."
        case .quota: "YouTube’s upload or API limit was reached. Try again later."
        case .receipt: "Couldn’t confirm the result. Check YouTube Studio before uploading again."
        case .expired: "This session expired. Check YouTube Studio before starting a new upload."
        case .visibility: "YouTube returned a different visibility. Review this video in YouTube Studio."
        case .session: "Couldn’t secure the upload session. Unlock your device and try again."
        }
    }

    init(_ error: Error) {
        switch error {
        case let issue as UploadIssue: self = issue
        case YouTubeError.signIn, YouTubeError.channelChanged, YouTubeError.noChannel: self = .signIn
        case YouTubeError.quota: self = .quota
        case YouTubeError.denied: self = .rejected
        case YouTubeError.storage: self = .session
        default: self = .connection
        }
    }
}

struct YouTubeUploadReceipt: Decodable, Sendable, Equatable {
    struct Snippet: Decodable, Sendable, Equatable { let channelId: String }
    struct Status: Decodable, Sendable, Equatable {
        let privacyStatus: UploadPrivacy
        let uploadStatus: String
        var embeddable: Bool?
    }
    let id: String
    let snippet: Snippet
    let status: Status
}

/// Only the server's Range acknowledgement can advance a retry.
enum YouTubeUploadProtocol {
    enum Outcome: Equatable {
        case resume(offset: Int64, after: TimeInterval)
        case uploaded(YouTubeUploadReceipt)
    }

    static func start(_ upload: YouTubeUpload, token: String) throws -> URLRequest {
        let url = URL(string: "https://www.googleapis.com/upload/youtube/v3/videos?uploadType=resumable&part=snippet,status&notifySubscribers=false&fields=id,snippet(channelId),status(privacyStatus,uploadStatus,embeddable)")!
        var request = URLRequest(url: url)
        request.allowsCellularAccess = upload.options.allowCellular
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue(String(upload.source.byteCount), forHTTPHeaderField: "X-Upload-Content-Length")
        request.setValue(upload.source.mediaType, forHTTPHeaderField: "X-Upload-Content-Type")
        var status: [String: Any] = ["privacyStatus": upload.options.privacy.rawValue,
                                     "selfDeclaredMadeForKids": upload.options.madeForKids]
        if let embedding = upload.options.allowEmbedding { status["embeddable"] = embedding }
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "snippet": ["title": upload.title, "description": upload.description,
                        "categoryId": (upload.options.category ?? .people).rawValue],
            "status": status
        ])
        return request
    }

    static func session(_ value: String?) throws -> URL {
        guard let value, value.utf8.count <= 8192, let parts = URLComponents(string: value),
              parts.scheme == "https", let host = parts.host,
              ["www.googleapis.com", "youtube.googleapis.com", "upload.youtube.com"].contains(host),
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              parts.percentEncodedPath == "/upload/youtube/v3/videos",
              let ids = parts.queryItems?.filter({ $0.name == "upload_id" }), ids.count == 1,
              ids.first?.value?.isEmpty == false, let url = parts.url else { throw UploadIssue.session }
        return url
    }

    static func contentRange(offset: Int64, total: Int64) -> String? {
        offset == 0 ? nil : "bytes \(offset)-\(total - 1)/\(total)"
    }

    static func transfer(_ source: UploadSource, session: URL, token: String, offset: Int64?) throws -> URLRequest {
        var request = URLRequest(url: try self.session(session.absoluteString))
        request.httpMethod = "PUT"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let total = source.byteCount
        guard total > 0 else { throw UploadIssue.invalidVideo }
        if let offset {
            guard (0..<total).contains(offset) else { throw UploadIssue.receipt }
            request.setValue(source.mediaType, forHTTPHeaderField: "Content-Type")
            request.setValue(String(total - offset), forHTTPHeaderField: "Content-Length")
            request.setValue(contentRange(offset: offset, total: total), forHTTPHeaderField: "Content-Range")
        } else {
            request.setValue("0", forHTTPHeaderField: "Content-Length")
            request.setValue("bytes */\(total)", forHTTPHeaderField: "Content-Range")
        }
        return request
    }

    static func outcome(_ reply: YouTubeReply, total: Int64) throws -> Outcome {
        guard total > 0 else { throw UploadIssue.receipt }
        switch reply.response.statusCode {
        case 200, 201:
            guard let receipt = try? reply.decode(YouTubeUploadReceipt.self) else { throw UploadIssue.receipt }
            return .uploaded(receipt)
        case 308:
            var offset: Int64 = 0
            if let range = reply.response.value(forHTTPHeaderField: "Range") {
                guard let match = range.wholeMatch(of: /bytes=0-([0-9]+)/),
                      let last = Int64(match.1), last < total - 1 else { throw UploadIssue.receipt }
                offset = last + 1
            }
            let wait = reply.response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? 0
            guard wait.isFinite, wait >= 0, wait <= 86400 else { throw UploadIssue.connection }
            return .resume(offset: offset, after: wait)
        case 404, 410: throw UploadIssue.expired
        default:
            _ = try reply.checked()
            throw UploadIssue.receipt
        }
    }
}
