import Foundation

enum WatchRating: String, Sendable, Decodable {
    case like, dislike, none
}

struct YouTubePlaylist: Identifiable, Decodable, Equatable, Sendable {
    struct Status: Decodable, Equatable, Sendable {
        let privacyStatus: String?
        let podcastStatus: String?
    }
    struct Snippet: Decodable, Equatable, Sendable {
        struct Image: Decodable, Equatable, Sendable { let url: String }
        let title: String
        let channelId: String
        var publishedAt: String?
        var thumbnails: [String: Image]?
    }
    let id: String
    let snippet: Snippet
    var status: Status?

    var picture: URL? {
        for key in ["medium", "high", "default"] {
            if let text = snippet.thumbnails?[key]?.url,
               text.wholeMatch(of: /https:\/\/i\.ytimg\.com\/(?:vi|vi_webp)\/[a-zA-Z0-9_\-]{11}\/[a-zA-Z0-9_\-]{2,40}\.(?:jpg|webp)/) != nil {
                return URL(string: text)
            }
        }
        return nil
    }

    var subtitle: String {
        let type = status?.podcastStatus == "enabled" ? "Podcast" : "Playlist"
        guard let privacy = status?.privacyStatus, ["public", "private", "unlisted"].contains(privacy) else {
            return "YouTube · " + type
        }
        return privacy.capitalized + " · " + type
    }

    func valid(for owner: String) -> Bool {
        id.wholeMatch(of: /[0-9A-Za-z_\-]{2,128}/) != nil && snippet.channelId == owner &&
            !snippet.title.isEmpty && snippet.title.utf8.count <= 1024
    }
}

struct WatchPage<Item: Decodable & Sendable>: Decodable, Sendable {
    let items: [Item]
    let nextPageToken: String?
}

struct WatchChannelRow: Decodable, Sendable {
    struct Snippet: Decodable, Sendable {
        struct Image: Decodable, Sendable { let url: String }
        let title: String?
        let customUrl: String?
        let thumbnails: [String: Image]?
    }
    struct Content: Decodable, Sendable {
        struct Related: Decodable, Sendable {
            let uploads: String?
            let likes: String?
        }
        let relatedPlaylists: Related?
    }
    let id: String
    let contentDetails: Content?
    let snippet: Snippet?
    var picture: URL? {
        let images = snippet?.thumbnails
        return WatchPicture.source(images?["medium"]?.url) ?? WatchPicture.source(images?["default"]?.url)
    }
}

struct WatchChannelProfile: Sendable, Equatable {
    let channel: YouTubeChannel
    let handle: String?
    let picture: URL?
    let likes: YouTubePlaylist?
}

private struct AccountSubscription: Decodable, Sendable {
    struct Snippet: Decodable, Sendable {
        struct Resource: Decodable, Sendable { let channelId: String }
        let channelId: String
        let resourceId: Resource
    }
    let id: String
    let snippet: Snippet

    func valid(owner: String, target: String) -> Bool {
        snippet.channelId == owner && snippet.resourceId.channelId == target &&
            id.wholeMatch(of: /[A-Za-z0-9_=\-]{1,256}/) != nil
    }
}

private struct PlaylistVideo: Decodable, Sendable {
    struct Snippet: Decodable, Sendable {
        struct Resource: Decodable, Sendable { let videoId: String? }
        let playlistId: String
        let resourceId: Resource
        let title: String?
        let videoOwnerChannelId: String?
        let videoOwnerChannelTitle: String?
    }
    let snippet: Snippet
}

extension YouTubeAuthorization {
    private func readWatch<T: Decodable & Sendable>(_ type: T.Type, _ resource: String,
                                                    _ query: [String: String], owner: String) async throws -> T {
        guard purpose == .watch, owner == channel?.id else { throw YouTubeError.channelChanged }
        let token = try await accessToken(for: owner)
        let result = try await api.list(type, resource, query, token: token)
        guard channel?.id == owner else { throw YouTubeError.channelChanged }
        try Task.checkCancellation()
        return result
    }

    /// Account writes only occur on a discrete button or confirmation. Never
    /// automatically retry a write whose result might not have reached us.
    private func changeWatch(_ resource: String, query: [String: String], method: String = "POST",
                             owner: String, body: Data? = nil) async throws -> YouTubeReply {
        let token = try await actionToken(owner: owner)
        var request = try api.resourceRequest(resource, query, token: token)
        request.httpMethod = method
        if let body {
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let reply = try await api.send(request).checked()
        guard channel?.id == owner else { throw YouTubeError.channelChanged }
        return reply
    }

    func watchProfile(owner: String) async throws -> WatchChannelProfile {
        let page = try await readWatch(WatchPage<WatchChannelRow>.self, "channels", [
            "mine": "true", "part": "snippet,contentDetails",
            "fields": "items(id,snippet(title,customUrl,thumbnails(default/url,medium/url)),contentDetails/relatedPlaylists/likes)"
        ], owner: owner)
        guard page.items.count == 1, let row = page.items.first, row.id == owner,
              let title = row.snippet?.title, !title.isEmpty, title.utf8.count <= 512 else {
            throw YouTubeError.invalidResponse
        }
        let handle = row.snippet?.customUrl.flatMap { value in
            value.hasPrefix("@") && value.utf8.count <= 360 && !value.contains("/") ? value : nil
        }
        let likes = row.contentDetails?.relatedPlaylists?.likes.map {
            YouTubePlaylist(id: $0, snippet: .init(title: "Liked videos", channelId: owner))
        }
        return WatchChannelProfile(channel: .init(id: owner, title: title), handle: handle, picture: row.picture,
                                   likes: likes?.valid(for: owner) == true ? likes : nil)
    }

    func rating(video: String, owner: String) async throws -> WatchRating {
        struct Item: Decodable, Sendable { let videoId: String; let rating: WatchRating }
        guard YouTubeIdentity.isVideo(video) else { throw YouTubeError.invalidResponse }
        let page = try await readWatch(WatchPage<Item>.self, "videos/getRating", ["id": video], owner: owner)
        guard page.items.count == 1, let item = page.items.first, item.videoId == video else {
            throw YouTubeError.invalidResponse
        }
        return item.rating
    }

    func postComment(_ text: String, video: String, owner: String) async throws {
        struct Receipt: Decodable {
            struct Snippet: Decodable { let videoId: String }
            let id: String
            let snippet: Snippet
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard YouTubeIdentity.isVideo(video), (1...10_000).contains(trimmed.utf16.count) else {
            throw YouTubeError.invalidResponse
        }
        let snippet: [String: Any] = ["videoId": video, "topLevelComment": ["snippet": ["textOriginal": trimmed]]]
        let body = try JSONSerialization.data(withJSONObject: ["snippet": snippet])
        let reply = try await changeWatch("commentThreads", query: ["part": "snippet", "fields": "id,snippet/videoId"],
                                          owner: owner, body: body)
        guard let receipt = try? JSONDecoder().decode(Receipt.self, from: reply.data),
              !receipt.id.isEmpty, receipt.snippet.videoId == video else { throw YouTubeError.invalidResponse }
    }

    func rate(_ rating: WatchRating, video: String, owner: String) async throws {
        guard YouTubeIdentity.isVideo(video) else { throw YouTubeError.invalidResponse }
        let reply = try await changeWatch("videos/rate", query: ["id": video, "rating": rating.rawValue], owner: owner)
        guard reply.response.statusCode == 204 else { throw YouTubeError.invalidResponse }
    }

    func subscription(target: String, owner: String) async throws -> String? {
        guard YouTubeIdentity.isChannel(target) else { throw YouTubeError.invalidResponse }
        let page = try await readWatch(WatchPage<AccountSubscription>.self, "subscriptions", [
            "mine": "true", "forChannelId": target, "part": "snippet",
            "fields": "items(id,snippet(channelId,resourceId/channelId))"
        ], owner: owner)
        guard let first = page.items.first else { return nil }
        guard page.items.count == 1, first.valid(owner: owner, target: target) else { throw YouTubeError.invalidResponse }
        return first.id
    }

    func subscribe(to target: String, owner: String) async throws -> String {
        guard YouTubeIdentity.isChannel(target), target != owner else { throw YouTubeError.invalidResponse }
        let body = try JSONSerialization.data(withJSONObject: [
            "snippet": ["resourceId": ["kind": "youtube#channel", "channelId": target]]
        ])
        let reply = try await changeWatch("subscriptions", query: ["part": "snippet"], owner: owner, body: body)
        let item = try reply.decode(AccountSubscription.self)
        guard item.valid(owner: owner, target: target) else { throw YouTubeError.invalidResponse }
        return item.id
    }

    func unsubscribe(_ id: String, target: String, owner: String) async throws {
        guard try await subscription(target: target, owner: owner) == id else { throw YouTubeError.channelChanged }
        let result = try await changeWatch("subscriptions", query: ["id": id], method: "DELETE", owner: owner)
        guard result.response.statusCode == 204 else { throw YouTubeError.invalidResponse }
    }

    func playlists(owner: String, pageToken: String?) async throws -> WatchPage<YouTubePlaylist> {
        var query = ["mine": "true", "part": "snippet,status", "maxResults": "50",
                     "fields": "nextPageToken,items(id,snippet(channelId,title,publishedAt,thumbnails(default/url,medium/url,high/url)),status(privacyStatus,podcastStatus))"]
        if let pageToken { query["pageToken"] = pageToken }
        let page = try await readWatch(WatchPage<YouTubePlaylist>.self, "playlists", query, owner: owner)
        return .init(items: page.items.filter { $0.valid(for: owner) }, nextPageToken: page.nextPageToken)
    }

    func playlistItems(_ list: YouTubePlaylist, owner: String, pageToken: String?, coverOnly: Bool = false) async throws -> WatchPage<WatchVideo> {
        guard list.valid(for: owner) else { throw YouTubeError.channelChanged }
        var query = ["playlistId": list.id, "part": "snippet", "maxResults": coverOnly ? "1" : "50",
                     "fields": "nextPageToken,items/snippet(playlistId,title,resourceId/videoId,videoOwnerChannelId,videoOwnerChannelTitle)"]
        if let pageToken { query["pageToken"] = pageToken }
        let page = try await readWatch(WatchPage<PlaylistVideo>.self, "playlistItems", query, owner: owner)
        let videos: [WatchVideo] = page.items.compactMap { value in
            let item = value.snippet
            guard item.playlistId == list.id, let id = item.resourceId.videoId, let title = item.title,
                  let creator = item.videoOwnerChannelId else { return nil }
            return .init(id: id, title: title, creator: item.videoOwnerChannelTitle, channelID: creator,
                         genre: list.status?.podcastStatus == "enabled" ? .podcast : nil, accountMetadata: true)
        }
        return .init(items: WatchVideo.unique(videos, showShorts: true), nextPageToken: page.nextPageToken)
    }

    func addToPlaylist(_ list: YouTubePlaylist, video: String, owner: String) async throws {
        guard list.valid(for: owner), YouTubeIdentity.isVideo(video) else { throw YouTubeError.invalidResponse }
        let body = try JSONSerialization.data(withJSONObject: [
            "snippet": ["playlistId": list.id, "resourceId": ["kind": "youtube#video", "videoId": video]] as [String: Any]
        ])
        let reply = try await changeWatch("playlistItems", query: ["part": "snippet"], owner: owner, body: body)
        let result = try reply.decode(PlaylistVideo.self).snippet
        guard result.playlistId == list.id, result.resourceId.videoId == video else { throw YouTubeError.invalidResponse }
    }
}
