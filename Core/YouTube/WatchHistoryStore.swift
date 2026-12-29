import CryptoKit
import Foundation
import SwiftData

/// One row per local Watch profile and video. Updates replace only this row.
/// No credentials, artwork URLs, comments, counts or transport data belong here.
@Model
final class WatchProgress {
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
    var portrait: String?
    var avatarID: String?

    init(profile: String, record: WatchRecord) {
        self.key = profile + "/" + record.id
        self.profile = profile
        self.videoID = record.id
        self.watchedAt = record.watchedAt
        self.seconds = record.seconds
        self.completed = record.finished
        self.short = record.video.identifiedShort
        self.title = "YouTube video"
        self.creator = ""
        self.handle = ""
        update(record)
    }

    func update(_ record: WatchRecord) {
        let video = record.video
        watchedAt = record.watchedAt
        seconds = record.seconds
        duration = video.duration ?? duration
        completed = completed || record.finished
        short = short || video.identifiedShort
        // Account playlist metadata is transient. The public details request
        // supplies a title when available, even for an item opened from a list.
        guard video.accountMetadata != true else { return }
        if video.title != "YouTube video", video.title != title, let clean = WatchVideo.safeText(video.title) { title = clean }
        if video.creator != creator { creator = WatchVideo.safeText(video.creator) ?? creator }
        if video.handle != handle { handle = WatchVideo.safeText(video.handle) ?? handle }
        if let id = video.channelID, id != channel { avatarID = nil }
        channel = video.channelID ?? channel
        portrait = video.portrait ?? portrait
        avatarID = video.avatarID ?? WatchPicture.identifier(video.channelPicture?.absoluteString) ?? avatarID
        genre = video.genre?.rawValue ?? genre
        topic = video.topic ?? topic
    }

    var record: WatchRecord? {
        let video = WatchVideo(id: videoID, title: title, creator: creator.isEmpty ? nil : creator,
                               duration: duration, isShort: short, handle: handle.isEmpty ? nil : handle,
                               channelID: channel, portrait: portrait, topic: topic, avatarID: avatarID,
                               genre: genre.flatMap(WatchVideo.Genre.init))
        guard video.valid, seconds.isFinite, seconds >= 0 else { return nil }
        return WatchRecord(video: video, seconds: seconds, watchedAt: watchedAt)
    }
}

@MainActor
final class WatchHistoryStore {
    static let guest = "guest"
    static let pageSize = 64
    private let context: ModelContext

    static func profile(channel: String?) -> String {
        guard let channel, YouTubeIdentity.isChannel(channel) else { return guest }
        return SHA256.hash(data: Data(("Illucet.Watch/" + channel).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    init(directory: URL? = nil) throws {
        let schema = Schema([WatchProgress.self])
        let config: ModelConfiguration
        if let directory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            config = ModelConfiguration(schema: schema, url: directory.appending(path: "History.store"), cloudKitDatabase: .none)
        } else {
            config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        }
        let container = try ModelContainer(for: schema, configurations: [config])
        context = ModelContext(container)
        context.autosaveEnabled = false
    }

    private func entry(_ id: String, profile: String) throws -> WatchProgress? {
        let key = profile + "/" + id
        var request = FetchDescriptor<WatchProgress>(predicate: #Predicate { $0.key == key })
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    func record(_ id: String, profile: String) throws -> WatchRecord? {
        try entry(id, profile: profile)?.record
    }

    /// The ranking index covers every watch. Full details are read a page at a time.
    func index(profile: String) throws -> (watched: Set<String>, finished: Set<String>) {
        var request = FetchDescriptor<WatchProgress>(predicate: #Predicate { $0.profile == profile })
        request.propertiesToFetch = [\.videoID, \.completed]
        var watched = Set<String>(), finished = Set<String>()
        try context.enumerate(request, batchSize: 1024) { row in
            watched.insert(row.videoID)
            if row.completed { finished.insert(row.videoID) }
        }
        return (watched, finished)
    }

    func records(profile: String, limit: Int, filter: WatchHistoryFilter = .all,
                 query: String = "") throws -> [WatchRecord] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let wantsVideos = filter == .videos
        let wantsShorts = filter == .shorts
        let genre = filter == .music ? "music" : filter == .podcasts ? "podcast" : ""
        let predicate = #Predicate<WatchProgress> { row in
            row.profile == profile &&
            (!wantsVideos || !row.short) && (!wantsShorts || row.short) &&
            (genre == "" || row.genre == genre) &&
            (text == "" || row.title.localizedStandardContains(text) ||
                row.creator.localizedStandardContains(text) || row.handle.localizedStandardContains(text))
        }
        var request = FetchDescriptor(predicate: predicate, sortBy: [
            SortDescriptor(\WatchProgress.watchedAt, order: .reverse), SortDescriptor(\WatchProgress.videoID)
        ])
        request.fetchLimit = max(1, limit)
        return try context.fetch(request).compactMap(\.record)
    }

    func write(_ record: WatchRecord, profile: String) throws {
        do {
            if let row = try entry(record.id, profile: profile) { row.update(record) }
            else { context.insert(WatchProgress(profile: profile, record: record)) }
            try context.save()
        } catch { context.rollback(); throw error }
    }

    func export(profile: String) async throws -> Data {
        try await Self.encode(snapshot(profile: profile))
    }

    func snapshot(profile: String) async throws -> WatchHistoryArchive {
        try await Self.snapshot(container: context.container, profile: profile)
    }

    @concurrent private static func encode(_ history: WatchHistoryArchive) async throws -> Data {
        try history.encoded()
    }

    /// Read every saved row using a separate context so building a large
    /// backup doesn't stall the player or depend on which pages were opened.
    @concurrent private nonisolated static func snapshot(container: ModelContainer, profile: String) async throws -> WatchHistoryArchive {
        let reader = ModelContext(container)
        let request = FetchDescriptor<WatchProgress>(predicate: #Predicate { $0.profile == profile },
            sortBy: [SortDescriptor(\.watchedAt, order: .reverse), SortDescriptor(\.videoID)])
        var rows = [WatchHistoryArchive.Entry]()
        try reader.enumerate(request, batchSize: 512) { row in
            try Task.checkCancellation()
            guard let record = row.record else { throw WatchHistoryArchive.Failure.unavailable }
            rows.append(.init(record, completed: row.completed))
        }
        return WatchHistoryArchive(entries: rows)
    }

    /// Merge the whole file or none of it. Importing the same backup again
    /// never rewinds a newer position or forgets a previous completion.
    func merge(_ archive: WatchHistoryArchive, profile: String) throws -> Int {
        try archive.validate()
        var changed = 0
        do {
            let rows = archive.entries
            for start in stride(from: 0, to: rows.count, by: 400) {
                let batch = rows[start..<min(rows.count, start + 400)]
                let keys = batch.map { profile + "/" + $0.videoID }
                let request = FetchDescriptor<WatchProgress>(predicate: #Predicate { keys.contains($0.key) })
                let existing = Dictionary(uniqueKeysWithValues: try context.fetch(request).map { ($0.videoID, $0) })
                for item in batch {
                    let row: WatchProgress
                    if let saved = existing[item.videoID] {
                        if saved.watchedAt < item.watchedAt {
                            saved.update(item.record)
                        } else if saved.completed || !item.completed {
                            continue
                        }
                        row = saved
                    } else {
                        row = WatchProgress(profile: profile, record: item.record)
                        context.insert(row)
                    }
                    if item.completed { row.completed = true }
                    changed += 1
                }
            }
            try context.save()
            return changed
        } catch { context.rollback(); throw error }
    }

    /// Old builds shared a single, device-local list. It belongs to the guest
    /// profile. A retry after interruption must never overwrite newer playback.
    func migrate(_ records: [WatchRecord]) throws {
        do {
            for record in WatchRecord.retained(records) {
                if let row = try entry(record.id, profile: Self.guest) {
                    if row.watchedAt < record.watchedAt { row.update(record) }
                } else {
                    context.insert(WatchProgress(profile: Self.guest, record: record))
                }
            }
            try context.save()
        } catch { context.rollback(); throw error }
    }

    func remove(_ id: String, profile: String) throws {
        guard let row = try entry(id, profile: profile) else { return }
        context.delete(row)
        do { try context.save() } catch { context.rollback(); throw error }
    }

    func clear(profile: String) throws {
        do {
            try context.delete(model: WatchProgress.self, where: #Predicate { $0.profile == profile })
            try context.save()
        } catch { context.rollback(); throw error }
    }
}
