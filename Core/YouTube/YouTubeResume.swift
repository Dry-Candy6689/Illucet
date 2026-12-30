import Foundation
import YouTubeKit

/// A snapshot of the first page of YouTube history. Neither the response nor
/// its contents are added to Flow's local history or exported as local plays.
struct YouTubeResume: Sendable {
    private(set) var rows: [WatchRecord] = []
    private var positions: [String: WatchRecord] = [:]
    private(set) var seen = Set<String>()

    init() {}

    /// YouTube may keep a video in History without a usable timestamp while
    /// another player is still open. Never estimate a position from the bar.
    enum Change {
        case updated, unchanged, missingTimestamp

        func retryDelay(attempt: Int, viewingContinue: Bool) -> Duration? {
            switch (self, attempt) {
            case (.unchanged, 0), (.missingTimestamp, 0): .seconds(8)
            case (.missingTimestamp, 1) where viewingContinue: .seconds(22)
            default: nil
            }
        }
    }
    func change(since prior: WatchRecord) -> Change {
        guard let current = positions[prior.id] else { return .missingTimestamp }
        return current.seconds == prior.seconds && rows.first?.id == prior.id ? .unchanged : .updated
    }

    init(_ data: Data) throws {
        let root = try YouTubeHomePage.verified(data)
        let contents = root["contents"]
        let tabs = contents["twoColumnBrowseResultsRenderer", "tabs"].array ??
            contents["singleColumnBrowseResultsRenderer", "tabs"].arrayValue
        guard let tab = tabs.first(where: { $0["tabRenderer", "selected"].bool == true })?["tabRenderer"],
              let sections = tab["content", "sectionListRenderer", "contents"].array else {
            throw YouTubeError.invalidResponse
        }
        let ids = [tab["endpoint", "browseEndpoint", "browseId"].string, tab["tabIdentifier"].string].compactMap { $0 }
        if ids.contains(where: { $0 != "FEhistory" }) {
            throw YouTubeError.invalidResponse
        }
        for section in sections.prefix(20) {
            for item in section["itemSectionRenderer", "contents"].arrayValue.prefix(80) {
                if let shelf = item["reelShelfRenderer", "items"].array ?? item["gridShelfViewModel", "contents"].array {
                    for clip in shelf.prefix(32) { add(clip, shelf: true) }
                } else { add(item, shelf: false) }
            }
        }
    }

    private mutating func add(_ item: JSON, shelf: Bool) {
        guard seen.count < 80, let video = YouTubeHomePage.card(item, shelf: shelf) else { return }
        let endpoint: JSON
        if item["lockupViewModel"].dictionary != nil {
            endpoint = item["lockupViewModel", "rendererContext", "commandContext", "onTap", "innertubeCommand", "watchEndpoint"]
        } else {
            endpoint = item["videoRenderer", "navigationEndpoint", "watchEndpoint"]
        }
        if let id = endpoint["videoId"].string, id != video.id { return }
        guard seen.insert(video.id).inserted, !video.identifiedShort, let duration = video.duration,
              let raw = endpoint["startTimeSeconds"].int ?? Int(endpoint["startTimeSeconds"].stringValue),
              raw > 0, Double(raw) <= duration else { return }
        // No inferred seconds from a rounded progress bar or fabricated watch date.
        let record = WatchRecord(video: video, seconds: Double(raw), watchedAt: .distantPast)
        guard record.resumeAt > 0 else { return }
        positions[video.id] = record
        rows.append(record)
    }

    /// YouTube's history cards do not provide a reliable last-played time.
    /// Never move backwards, reopen a finished video or replace a local play
    /// that happened while this snapshot was loading or on screen.
    func progress(for id: String, local: WatchRecord?, since requestStart: Date) -> WatchRecord? {
        guard let other = positions[id] else { return local }
        guard let local else { return other }
        guard local.id == id, local.watchedAt < requestStart, !local.finished,
              other.seconds > local.seconds + 1 else { return local }
        if let left = local.video.duration, let right = other.video.duration,
           abs(left - right) > max(2, left * 0.002) { return local }
        return other
    }
}

extension YouTubeHomeClient {
    func resumePoints(session: HomeSession) async throws -> YouTubeResume {
        let data = try await browse(.history, session: session, cursor: nil)
        return try YouTubeResume(data)
    }
}
