import Foundation

struct WatchOfflineOptions: Codable, Equatable, Sendable {
    // Keep the original wire format so already admitted jobs finish with
    // exactly the choices they had when the user tapped Download.
    let thumbnail: Bool
    let description: Bool
    let top: Int
    let replies: Int

    init(includeDetails: Bool = true) {
        thumbnail = true
        description = includeDetails
        top = includeDetails ? 35 : 0
        replies = includeDetails ? 5 : 0
    }

    // Don't opt someone who disabled descriptions or comments back in.
    var includeDetails: Bool { description && top > 0 }
    var valid: Bool { Self.supports(top: top, replies: replies) }
    static func supports(top: Int, replies: Int) -> Bool {
        if top == 35 { return replies == 5 }
        return [0, 10, 25, 50, 100].contains(top) && [0, 1, 3, 5].contains(replies)
    }
}

/// Public text and an image only. Never serialize a stream, account, request or media URL.
struct WatchOfflineSnapshot: Codable, Sendable {
    let videoID: String
    let likes: Int64?
    let publishedAt: String?
    let artwork: Data?
    let description: String?
    let comments: [WatchComment]
    let requested: Int
    let commentsAvailable: Bool

    init(videoID: String, options: WatchOfflineOptions, page: WatchDetails?, artwork: Data?) {
        self.videoID = videoID
        self.artwork = options.thumbnail ? artwork : nil
        requested = options.top
        let matched = page?.video.id == videoID ? page : nil
        likes = matched?.likes
        publishedAt = matched?.video.publishedAt
        description = options.description ? matched?.description : nil
        commentsAvailable = matched?.commentsAvailable == true
        var result = [WatchComment]()
        if let matched, options.valid, options.top > 0 {
            for thread in matched.threads.prefix(options.top) {
                result.append(thread)
                result.append(contentsOf: matched.replies(to: thread.id).prefix(options.replies))
            }
        }
        comments = result.map { item in
            var clean = item
            clean.avatarID = nil
            clean.publishedAt = nil
            return clean
        }
    }
}

/// A pending marker ties a snapshot to an exact admitted job, even across
/// relaunch. Fetching the extras is separate from publishing the media file.
actor WatchOfflineStore {
    private struct Request: Codable {
        let videoID: String
        let options: WatchOfflineOptions
    }
    private let folder: URL
    private var fetching = Set<UUID>()

    init(folder: URL) {
        self.folder = folder
    }

    private func file(_ id: UUID, pending: Bool = false) -> URL {
        folder.appending(path: id.uuidString + (pending ? ".pending" : ".json"))
    }

    func reserve(_ id: UUID, videoID: String, options: WatchOfflineOptions) throws {
        guard YouTubeIdentity.isVideo(videoID), options.valid else { throw YouTubeError.invalidResponse }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(Request(videoID: videoID, options: options))
        try data.write(to: file(id, pending: true), options: .atomic)
    }

    func read(_ id: UUID, videoID: String) -> WatchOfflineSnapshot? {
        guard let data = try? Data(contentsOf: file(id)),
              let value = try? JSONDecoder().decode(WatchOfflineSnapshot.self, from: data),
              value.videoID == videoID else { return nil }
        return value
    }

    // Older versions attached an offline snapshot to a regular export. A
    // matching filename alone is insufficient authority to delete that export.
    func hasSnapshot(for record: HistoryRecord) -> Bool {
        struct Identity: Decodable { let videoID: String }
        for url in [file(record.jobID), file(record.jobID, pending: true)] {
            if let data = try? Data(contentsOf: url, options: .mappedIfSafe),
               let identity = try? JSONDecoder().decode(Identity.self, from: data),
               identity.videoID == record.videoID { return true }
        }
        return false
    }

    func remove(_ ids: [UUID]) {
        for id in ids {
            try? FileManager.default.removeItem(at: file(id, pending: true))
            try? FileManager.default.removeItem(at: file(id))
        }
    }

    func reconcile(records: [HistoryRecord], active: Set<UUID>) -> (pending: [HistoryRecord], legacy: Set<UUID>) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let keep = Set(records.map(\.jobID)).union(active)
        var pending = Set<UUID>()
        var owned = Set<UUID>()
        for url in files where ["json", "pending"].contains(url.pathExtension) {
            guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { continue }
            if !keep.contains(id) { try? FileManager.default.removeItem(at: url) }
            else {
                owned.insert(id)
                if url.pathExtension == "pending" { pending.insert(id) }
            }
        }
        // Builds before separate destinations attached these snapshots to the
        // original Illucet export. Keep them playable without moving or deleting it.
        let legacy = Set(records.compactMap {
            !$0.isFlowDownload && owned.contains($0.jobID) && hasSnapshot(for: $0) ? $0.jobID : nil
        })
        return (records.filter { pending.contains($0.jobID) && $0.status == .completed }, legacy)
    }

    func capture(_ record: HistoryRecord,
                 detailsForID: @Sendable (String, Int, Int) async throws -> WatchDetails,
                 artworkForID: @Sendable (String) async -> Data?) async -> Bool {
        let id = record.jobID
        let marker = file(id, pending: true)
        guard record.status == .completed, record.fileURL?.isFileURL == true,
              let data = try? Data(contentsOf: marker), let request = try? JSONDecoder().decode(Request.self, from: data),
              request.videoID == record.videoID, request.options.valid, YouTubeIdentity.isVideo(record.videoID),
              fetching.insert(id).inserted else { return false }
        defer { fetching.remove(id) }
        let options = request.options
        let artwork = options.thumbnail ? await artworkForID(record.videoID) : nil
        guard !Task.isCancelled, (try? Data(contentsOf: marker)) == data else { return false }
        let page = options.description || options.top > 0
            ? try? await detailsForID(record.videoID, options.top, options.replies)
            : nil
        guard !Task.isCancelled, (try? Data(contentsOf: marker)) == data else { return false }
        let value = WatchOfflineSnapshot(videoID: record.videoID, options: options, page: page, artwork: artwork)
        do {
            try JSONEncoder().encode(value).write(to: file(id), options: .atomic)
            try FileManager.default.removeItem(at: marker)
            return true
        } catch { return false }
    }
}
