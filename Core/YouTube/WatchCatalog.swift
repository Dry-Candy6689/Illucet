import Foundation

enum WatchPicture {
    static func source(_ url: String?) -> URL? {
        guard let url, identifier(url) != nil else { return nil }
        return URL(string: url)
    }

    static func identifier(_ url: String?) -> String? {
        guard let url, let match = url.wholeMatch(of: /https:\/\/yt3\.(?:ggpht|googleusercontent)\.com\/((?:ytc\/)?[A-Za-z0-9_\-]{8,300})(?:=s[0-9]{1,4}[A-Za-z0-9_\-]{0,90})?/) else { return nil }
        return String(match.1)
    }

    static func url(_ id: String?) -> URL? {
        guard let id, id.wholeMatch(of: /(?:ytc\/)?[A-Za-z0-9_\-]{8,300}/) != nil else { return nil }
        return URL(string: "https://yt3.ggpht.com/\(id)=s88-c-k-c0x00ffffff-no-rj")
    }
}

struct WatchVideo: Codable, Identifiable, Equatable, Sendable {
    enum Genre: String, Codable, Sendable { case music, podcast }
    let id: String
    var title: String
    var creator: String?
    var duration: Double?
    var isShort = false
    var publishedAt: String?
    var views: Int64?
    var handle: String?
    var channelID: String?
    var portrait: String?
    var topic: String?
    var avatarID: String?
    var genre: Genre?
    // Use the exact thumbnail returned by the Data API while the page is
    // active. Records keep only the validated artwork ID.
    var channelPicture: URL?
    var accountMetadata: Bool?

    enum CodingKeys: String, CodingKey {
        case id, title, creator, duration, isShort, publishedAt, views, handle, channelID, portrait, topic, avatarID, genre, accountMetadata
    }

    var valid: Bool {
        YouTubeIdentity.isVideo(id) && !title.isEmpty && title.utf8.count <= 512 &&
        (creator?.utf8.count ?? 0) <= 512 && (duration.map { $0.isFinite && $0 >= 0 } ?? true) &&
        (channelID.map(YouTubeIdentity.isChannel) ?? true) && (views ?? 0) >= 0 &&
        (handle.map { $0.hasPrefix("@") && $0.utf8.count <= 360 && !$0.contains("/") } ?? true) &&
        (portrait.map { Self.portraits.contains($0) } ?? true) &&
        (avatarID == nil || WatchPicture.url(avatarID) != nil) &&
        (publishedAt?.utf8.count ?? 0) <= 60 && (topic?.utf8.count ?? 0) <= 64
    }

    var identifiedShort: Bool {
        isShort || title.lowercased().contains(/#shorts\b/)
    }

    var url: URL? { YouTubeIdentity.watchURL(id) }
    var byline: String { handle ?? creator ?? "YouTube" }

    private static let portraits = ["oar1", "oar2", "oar3", "oardefault", "sardefault"]

    var thumbnails: [URL] {
        guard valid else { return [] }
        var names = identifiedShort ? [portrait ?? "oardefault", "oar2"] : ["hq720"]
        names += ["hqdefault", "mqdefault", "0"]
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }.compactMap { URL(string: "https://i.ytimg.com/vi/\(id)/\($0).jpg") }
    }

    static func link(_ value: String) -> Self? {
        let address = value.contains("://") ? value : "https://" + value
        guard let url = URL(string: address), url.user == nil, url.password == nil, url.port == nil,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              (parts.queryItems ?? []).filter({ $0.name == "v" }).count <= 1,
              let normalized = try? YTDLPExtractorEngine.normalizedYouTubeURL(url),
              let id = LiveExtractionValidator.youtubeVideoID(from: normalized),
              YouTubeIdentity.isVideo(id) else { return nil }
        return .init(id: id, title: "YouTube video", isShort: url.path.hasPrefix("/shorts/"))
    }

    static func unique(_ videos: [Self], showShorts: Bool) -> [Self] {
        var seen = Set<String>()
        return videos.filter { $0.valid && (showShorts || !$0.identifiedShort) && seen.insert($0.id).inserted }
    }
}

/// Decodable only. The transport is used by one AVPlayer and is never part of
/// a catalog result, persisted progress, download descriptor or error message.
struct WatchStream: Decodable, Sendable {
    let url: URL
    let height: Int
    let hls: Bool
    let availableAt: Double?
    var captionURL: URL?

    var valid: Bool {
        guard (144...2160).contains(height), url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, url.fragment == nil, url.absoluteString.utf8.count <= 16_384,
              let host = url.host?.lowercased(), host.hasSuffix(".googlevideo.com") else { return false }
        return host.wholeMatch(of: /[a-z0-9.-]+/) != nil && !host.hasPrefix(".") && !host.contains("..")
    }

    func valid(for videoID: String) -> Bool {
        guard valid, YouTubeIdentity.isVideo(videoID) else { return false }
        guard let captionURL else { return true }
        guard captionURL.absoluteString.utf8.count <= SecureSubtitleTransport.maximumURLBytes,
              let parts = URLComponents(url: captionURL, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.host == "www.youtube.com" || parts.host == "youtube.com",
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443,
              parts.fragment == nil, parts.percentEncodedPath == "/api/timedtext",
              let query = parts.queryItems, !query.contains(where: { $0.name == "tlang" }) else { return false }
        return query.filter { $0.name == "v" }.map(\.value) == [videoID] &&
            query.filter { $0.name == "fmt" }.map(\.value) == ["vtt"]
    }
}

struct WatchPlaybackStart: Decodable, Sendable {
    let id: String
    let sources: [WatchStream]
    var summary: WatchDetails?

    func valid(for expected: String) -> Bool {
        id == expected && YouTubeIdentity.isVideo(expected) && sources.count <= 2 &&
            sources.allSatisfy { $0.valid(for: expected) } &&
            (summary?.valid(for: expected, expanded: false) ?? true)
    }
}

extension RuntimeEnvironment {
    private func watchRequest<T: Decodable & Sendable>(_ type: T.Type, action: String, arguments: [String: Any],
                                            maximum: Int) async throws -> T {
        try Task.checkCancellation()
        var request = arguments
        request["action"] = action
        let data = try JSONSerialization.data(withJSONObject: request)
        let engine = try await startedPython()
        let response = try await engine.execute(requestID: PythonRequestIDAllocator.next(),
                                                requestJSON: String(decoding: data, as: UTF8.self))
        try Task.checkCancellation()
        let payload = Data(response.utf8)
        guard payload.count <= maximum,
              let result = try? JSONDecoder().decode(BridgeEnvelope<T>.self, from: payload),
              result.ok, result.action == action else { throw YouTubeError.unavailable }
        return result.data
    }

    func searchYouTube(_ query: String, page: Int, shorts: Bool = false) async throws -> [WatchVideo] {
        let videos = try await watchRequest([WatchVideo].self, action: "watch_search",
            arguments: ["query": query, "page": page, "shorts": shorts], maximum: 128 * 1024)
        guard videos.count <= (shorts ? 12 : 20), videos.allSatisfy({ $0.valid && (!shorts || $0.isShort) })
        else { throw YouTubeError.invalidResponse }
        return videos
    }

    func watchResults(_ query: String, filters: WatchSearchFilters, page: Int) async throws -> WatchSearchPage {
        guard WatchSearchTerm.allowed(query), (0..<5).contains(page) else { throw YouTubeError.invalidResponse }
        let result = try await watchRequest(WatchSearchPage.self, action: "watch_results",
            arguments: ["query": query, "page": page, "filters": filters.arguments], maximum: 256 * 1024)
        guard result.valid else { throw YouTubeError.invalidResponse }
        return result
    }

    func watchSearchPlaylist(_ id: String, page: Int) async throws -> [WatchVideo] {
        guard WatchCreatorPage.validList(id), (0..<5).contains(page) else { throw YouTubeError.invalidResponse }
        let videos = try await watchRequest([WatchVideo].self, action: "watch_search_playlist",
            arguments: ["playlist": id, "page": page], maximum: 128 * 1024)
        guard videos.count <= 30, videos.allSatisfy(\.valid) else { throw YouTubeError.invalidResponse }
        return videos
    }

    func watchChannel(_ id: String, tab: WatchCreatorTab, order: WatchCreatorSort = .latest,
                      page: Int = 0, list: String? = nil) async throws -> WatchCreatorPage {
        guard YouTubeIdentity.isChannel(id), (0..<5).contains(page),
              (tab == .playlist) == (list != nil), list.map(WatchCreatorPage.validList) ?? true,
              order == .latest || tab.sorts.contains(order) else { throw YouTubeError.invalidResponse }
        var arguments: [String: Any] = ["channel": id, "page": page, "tab": tab.rawValue, "sort": order.rawValue]
        arguments["playlist"] = list
        let result = try await watchRequest(WatchCreatorPage.self, action: "watch_channel",
                                            arguments: arguments, maximum: 512 * 1024)
        guard result.valid(for: id, section: tab, order: order, list: list) else {
            throw YouTubeError.invalidResponse
        }
        return result
    }

    func watchDetails(for id: String, sort: WatchCommentOrder = .top, expanded: Bool = false) async throws -> WatchDetails {
        guard YouTubeIdentity.isVideo(id) else { throw YouTubeError.invalidResponse }
        let page = try await watchRequest(WatchDetails.self, action: "watch_details",
            arguments: ["id": id, "sort": sort.rawValue, "expanded": expanded], maximum: 2 * 1024 * 1024)
        guard page.valid(for: id, expanded: expanded) else { throw YouTubeError.invalidResponse }
        return page
    }

    func watchOfflineDetails(for id: String, top: Int, replies: Int) async throws -> WatchDetails {
        guard YouTubeIdentity.isVideo(id), [0, 10, 25, 50, 100].contains(top), [0, 1, 3, 5].contains(replies)
        else { throw YouTubeError.invalidResponse }
        let page = try await watchRequest(WatchDetails.self, action: "watch_details",
            arguments: ["id": id, "sort": "top", "topCount": top, "replyCount": replies], maximum: 5 * 1024 * 1024)
        guard page.valid(for: id, expanded: false, offlineLimit: top * (replies + 1)) else { throw YouTubeError.invalidResponse }
        return page
    }

    func watchPlayback(for id: String) async throws -> WatchPlaybackStart {
        guard YouTubeIdentity.isVideo(id) else { throw YouTubeError.invalidResponse }
        let preferred = Locale.current.language.languageCode?.identifier.lowercased() ?? "en"
        let language = preferred.wholeMatch(of: /[a-z]{2,3}/) == nil ? "en" : preferred
        let value = try await watchRequest(WatchPlaybackStart.self, action: "watch_stream",
                                           arguments: ["id": id, "language": language], maximum: 352 * 1024)
        guard value.valid(for: id) else { throw YouTubeError.invalidResponse }
        return value
    }
}

struct SubscriptionPage: Sendable {
    let videos: [WatchVideo]
    let next: String?
}

extension YouTubeAPI {
    private struct SubscriptionList: Decodable {
        struct Item: Decodable {
            struct Snippet: Decodable {
                struct Resource: Decodable { let channelId: String }
                let resourceId: Resource
            }
            let snippet: Snippet
        }
        let items: [Item]
        let nextPageToken: String?
    }

    private struct Playlist: Decodable {
        struct Entry: Decodable {
            struct Snippet: Decodable {
                let title: String
                let videoOwnerChannelId: String?
                let videoOwnerChannelTitle: String?
            }
            struct Content: Decodable {
                let videoId: String
                let videoPublishedAt: String?
            }
            let snippet: Snippet
            let contentDetails: Content
        }
        let items: [Entry]
    }

    /// Read the most recently active channels in bounded pages. Use YouTube's returned
    /// uploads playlists, never a guessed playlist ID or a download account.
    func subscriptions(token: String, page: String?) async throws -> SubscriptionPage {
        var query = ["mine": "true", "part": "snippet", "maxResults": "8", "order": "unread",
                     "fields": "nextPageToken,items/snippet/resourceId/channelId"]
        if let page { query["pageToken"] = page }
        let subscriptions = try await list(SubscriptionList.self, "subscriptions", query, token: token)
        let ids = subscriptions.items.prefix(8).map(\.snippet.resourceId.channelId).filter(YouTubeIdentity.isChannel)
        guard !ids.isEmpty else { return .init(videos: [], next: subscriptions.nextPageToken) }
        let channels = try await list(WatchPage<WatchChannelRow>.self, "channels", [
            "id": ids.joined(separator: ","), "part": "contentDetails,snippet",
            "fields": "items(id,contentDetails/relatedPlaylists/uploads,snippet/thumbnails/default/url)"
        ], token: token)
        let videos = try await withThrowingTaskGroup(of: [WatchVideo].self) { group in
            for channel in channels.items.prefix(8) where ids.contains(channel.id) {
                guard let playlist = channel.contentDetails?.relatedPlaylists?.uploads,
                      !playlist.isEmpty, playlist.utf8.count <= 128 else { continue }
                let picture = channel.picture
                let avatar = WatchPicture.identifier(picture?.absoluteString)
                group.addTask {
                    let entries: Playlist
                    do {
                        entries = try await list(Playlist.self, "playlistItems", [
                            "playlistId": playlist, "part": "snippet,contentDetails", "maxResults": "5",
                            "fields": "items(snippet(title,videoOwnerChannelId,videoOwnerChannelTitle),contentDetails(videoId,videoPublishedAt))"
                        ], token: token)
                    } catch YouTubeError.playlistUnavailable {
                        // A removed or private playlist shouldn't discard other
                        // subscriptions. Authorization and quota errors still surface.
                        return []
                    }
                    return entries.items.prefix(5).compactMap { item in
                        guard item.snippet.videoOwnerChannelId == channel.id,
                              let date = item.contentDetails.videoPublishedAt else { return nil }
                        return WatchVideo(id: item.contentDetails.videoId, title: item.snippet.title,
                                          creator: item.snippet.videoOwnerChannelTitle, publishedAt: date,
                                          channelID: channel.id, avatarID: avatar, channelPicture: picture, accountMetadata: true)
                    }
                }
            }
            var all = [WatchVideo]()
            for try await items in group { all.append(contentsOf: items) }
            return all.sorted { ($0.publishedAt ?? "") > ($1.publishedAt ?? "") }
        }
        return SubscriptionPage(videos: WatchVideo.unique(videos, showShorts: true), next: subscriptions.nextPageToken)
    }
}

struct WatchRecord: Codable, Identifiable, Equatable, Sendable {
    var video: WatchVideo
    let seconds: Double
    let watchedAt: Date
    var id: String { video.id }

    var finished: Bool {
        guard let duration = video.duration, duration.isFinite, duration > 0,
              seconds.isFinite else { return false }
        return seconds >= duration - min(5, duration * 0.05)
    }

    var resumeAt: Double {
        guard let duration = video.duration, duration.isFinite, duration > 0, seconds.isFinite,
              seconds > 5, !finished else { return 0 }
        return seconds
    }

    static func retained(_ records: [Self]) -> [Self] {
        var ids = Set<String>()
        var recent = [Self]()
        for record in records.sorted(by: { $0.watchedAt > $1.watchedAt }) {
            guard record.video.valid, record.seconds.isFinite, record.seconds >= 0,
                  record.watchedAt.timeIntervalSinceReferenceDate.isFinite,
                  ids.insert(record.id).inserted else { continue }
            recent.append(record)
        }
        return recent
    }
}

enum WatchTimeline {
    static let rates = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    static func chapters(_ values: [ExtractedChapter], duration: Double) -> [ExtractedChapter] {
        guard duration.isFinite, duration > 0 else { return [] }
        var seen = Set<Double>()
        return values.prefix(500).filter {
            $0.startTimeSeconds.isFinite && $0.startTimeSeconds >= 0 &&
            $0.startTimeSeconds < duration && seen.insert($0.startTimeSeconds).inserted
        }.sorted { $0.startTimeSeconds < $1.startTimeSeconds }
    }

    static func timeLabel(_ seconds: Double) -> String {
        let value = seconds.isFinite ? Int(min(max(seconds, 0), 100_000_000)) : 0
        return value >= 3600
            ? String(format: "%d:%02d:%02d", value / 3600, value % 3600 / 60, value % 60)
            : String(format: "%d:%02d", value / 60, value % 60)
    }

    static func speedLabel(_ rate: Double) -> String {
        rate.formatted(.number.precision(.fractionLength(0...2))) + "×"
    }
}
