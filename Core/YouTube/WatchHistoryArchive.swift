import Foundation

/// A portable list of public video IDs and local viewing progress. Encoding a
/// projection keeps credentials, profile identifiers, images and player URLs
/// out of backups even if the catalog model changes later.
struct WatchHistoryArchive: Codable, Sendable {
    enum Failure: LocalizedError {
        case invalid, unsupported, tooLarge, empty, profileChanged, unavailable

        var errorDescription: String? {
            switch self {
            case .invalid: "Choose a valid Illucet watch history file. No videos were imported."
            case .unsupported: "This history file needs a different version of Illucet."
            case .tooLarge: "This watch history file is larger than 64 MB."
            case .empty: "There are no watched videos in this history."
            case .profileChanged: "Your Flow profile changed. Choose the file again to use the current profile."
            case .unavailable: "Couldn’t access your watch history. Check available storage and try again."
            }
        }
    }

    struct Entry: Codable, Sendable {
        let videoID: String
        let title: String
        let creator: String?
        let handle: String?
        let channelID: String?
        let genre: WatchVideo.Genre?
        let topic: WatchTopic?
        let short: Bool
        let seconds: Double
        let duration: Double?
        let watchedAt: Date
        let completed: Bool

        init(_ record: WatchRecord, completed: Bool) {
            let video = record.video
            videoID = video.id
            title = Self.clean(video.title) ?? "YouTube video"
            creator = Self.clean(video.creator)
            handle = Self.clean(video.handle)
            channelID = video.channelID
            genre = video.genre
            topic = video.topic.flatMap(WatchTopic.init(rawValue:))
            short = video.identifiedShort
            seconds = record.seconds
            duration = video.duration
            watchedAt = record.watchedAt
            self.completed = completed || record.finished
        }

        private static func clean(_ value: String?) -> String? {
            guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !value.contains("://"), !value.contains("\0"), value == DiagnosticRedactor.redact(value)
            else { return nil }
            return value
        }

        var record: WatchRecord {
            let video = WatchVideo(id: videoID, title: title, creator: creator, duration: duration,
                                   isShort: short, handle: handle, channelID: channelID,
                                   topic: topic?.rawValue, genre: genre)
            return WatchRecord(video: video, seconds: seconds, watchedAt: watchedAt)
        }

        fileprivate func valid(asOf latest: Date) -> Bool {
            guard record.video.valid, Self.clean(title) != nil, Self.clean(creator) == creator,
                  Self.clean(handle) == handle, seconds.isFinite, (0...100_000_000).contains(seconds),
                  watchedAt.timeIntervalSince1970 >= 0, watchedAt <= latest else { return false }
            guard let duration else { return true }
            return duration <= 100_000_000 && seconds <= duration + 1
        }
    }

    static let maximumBytes = 64 * 1024 * 1024
    let format: String
    let version: Int
    let exportedAt: Date
    let entries: [Entry]

    init(entries: [Entry], exportedAt: Date = .now) {
        format = "Illucet.WatchHistory"
        version = 1
        self.exportedAt = exportedAt
        self.entries = entries
    }

    func validate() throws {
        guard format == "Illucet.WatchHistory" else { throw Failure.invalid }
        guard version == 1 else { throw Failure.unsupported }
        guard !entries.isEmpty else { throw Failure.empty }
        let latest = Date.now.addingTimeInterval(24 * 60 * 60)
        guard exportedAt.timeIntervalSince1970 >= 0, exportedAt <= latest else { throw Failure.invalid }
        var seen = Set<String>()
        for entry in entries {
            guard entry.valid(asOf: latest), seen.insert(entry.videoID).inserted else { throw Failure.invalid }
        }
    }

    func encoded() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        guard data.count <= Self.maximumBytes else { throw Failure.tooLarge }
        return data
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximumBytes else { throw Failure.tooLarge }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let archive = try? decoder.decode(Self.self, from: data) else { throw Failure.invalid }
        try archive.validate()
        return archive
    }

    @concurrent static func read(from url: URL) async throws -> Self {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw Failure.invalid
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var data = Data()
        while let chunk = try file.read(upToCount: 256 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            guard data.count + chunk.count <= maximumBytes else { throw Failure.tooLarge }
            data.append(chunk)
        }
        return try decode(data)
    }
}
