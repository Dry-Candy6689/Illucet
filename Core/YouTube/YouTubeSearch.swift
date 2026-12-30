import Foundation
import YouTubeKit

/// Only submitted, unfiltered searches can reach this path. Autocomplete
/// and public creator enrichment never see a website session.
struct YouTubeSearch: Sendable {
    let page: WatchSearchPage
    let next: YouTubeHomePage.Cursor?

    static func request(_ query: String, cursor: YouTubeHomePage.Cursor?) throws -> URLRequest {
        guard WatchSearchTerm.allowed(query), !query.trimmingCharacters(in: .whitespaces).isEmpty
        else { throw YouTubeError.invalidResponse }
        let headers = YouTubeModel().getHeaders(forType: cursor == nil ? .search : .searchContinuationHeaders)
        // Never interpolate user input into the package's JSON template.
        var request = HeadersList.setHeadersAgentFor(content: headers,
            data: cursor.map { [.visitorData: $0.visitor, .continuation: $0.continuation] } ?? [.query:"query"])
        guard let payload = request.httpBody,
              var body = try? JSONSerialization.jsonObject(with: payload) as? [String:Any],
              var context = body["context"] as? [String:Any],
              var client = context["client"] as? [String:Any] else { throw YouTubeError.invalidResponse }
        if let cursor {
            guard body["continuation"] as? String == cursor.continuation else { throw YouTubeError.invalidResponse }
        } else {
            body["query"] = query
        }
        client.removeValue(forKey: "mainAppWebInfo")
        context.removeValue(forKey: "user")
        context["client"] = client
        body["context"] = context
        request.url = URL(string: "https://www.youtube.com/youtubei/v1/search")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.httpShouldHandleCookies = false
        return request
    }

    static func read(_ data: Data, cursor: YouTubeHomePage.Cursor?) throws -> Self {
        try decode(YouTubeHomePage.verified(data), cursor: cursor)
    }

    static func decode(_ root: JSON, cursor: YouTubeHomePage.Cursor?) throws -> Self {
        let rows: [JSON]
        if cursor == nil {
            let contents = root["contents"]
            guard let items = contents["twoColumnSearchResultsRenderer","primaryContents","sectionListRenderer","contents"].array
                ?? contents["sectionListRenderer","contents"].array else { throw YouTubeError.invalidResponse }
            rows = items
        } else {
            let sources = root["onResponseReceivedCommands"].array ?? root["onResponseReceivedActions"].arrayValue
            rows = sources.prefix(12).flatMap { $0["appendContinuationItemsAction","continuationItems"].arrayValue }
        }

        var page = WatchSearchPage()
        var next: YouTubeHomePage.Cursor?
        var seen = Set<String>()
        var clips = [WatchVideo]()
        func collect(_ item: JSON, shelf: Bool = false) {
            if let card = YouTubeHomePage.card(item, shelf: shelf), seen.insert(card.id).inserted {
                if card.identifiedShort {
                    if clips.count < 20 { clips.append(card) }
                } else if page.videos.count < 20 {
                    page.videos.append(card)
                }
            } else if !shelf, page.channels.count < 20,
                      let owner = channel(item["channelRenderer"]), seen.insert(owner.id).inserted {
                page.channels.append(owner)
            } else if !shelf, page.playlists.count < 20,
                      let list = playlist(item), seen.insert(list.id).inserted {
                page.playlists.append(list)
            }
        }
        for row in rows.prefix(80) {
            if let token = row["continuationItemRenderer","continuationEndpoint","continuationCommand","token"].string,
               token != cursor?.continuation {
                next = .init(visitor: root["responseContext","visitorData"].string ?? cursor?.visitor, continuation: token)
            }
            for item in (row["itemSectionRenderer","contents"].array ?? [row]).prefix(100) {
                if let shelf = item["gridShelfViewModel","contents"].array ?? item["reelShelfRenderer","items"].array {
                    for short in shelf.prefix(40) { collect(short, shelf: true) }
                } else if let list = item["shelfRenderer","content","verticalListRenderer","items"].array {
                    for video in list.prefix(20) { collect(video) }
                } else { collect(item) }
            }
        }
        page.videos.append(contentsOf: clips)
        guard page.valid else { throw YouTubeError.invalidResponse }
        return Self(page: page, next: next)
    }

    static func channel(_ item: JSON) -> WatchSearchPage.Channel? {
        guard let owner = YTChannel.decodeJSON(json: item), let name = WatchVideo.safeText(owner.name) else { return nil }
        let canonical = item["navigationEndpoint","browseEndpoint","canonicalBaseUrl"].string
        let handle = owner.handle ?? canonical.flatMap { $0.hasPrefix("/@") ? String($0.dropFirst()) : nil }
        let avatar = owner.thumbnails.lazy.compactMap { WatchPicture.identifier($0.url.absoluteString) }.first
        let channel = WatchSearchPage.Channel(id: owner.channelId, name: name,
            handle: WatchVideo.safeText(handle), avatarID: avatar)
        return channel.valid ? channel : nil
    }

    private static func playlist(_ item: JSON) -> WatchCreatorPage.Playlist? {
        // A mix, course or shopping card isn't an ordinary public playlist.
        let legacy = item["playlistRenderer"]
        if let id = legacy["playlistId"].string, WatchCreatorPage.validList(id),
           let title = WatchVideo.safeText(legacy["title","simpleText"].string) {
            return .init(id: id, title: title)
        }
        let lockup = item["lockupViewModel"]
        guard lockup["contentType"].string == "LOCKUP_CONTENT_TYPE_PLAYLIST",
              let id = lockup["contentId"].string, WatchCreatorPage.validList(id),
              let title = WatchVideo.safeText(lockup["metadata","lockupMetadataViewModel","title","content"].string)
        else { return nil }
        return .init(id: id, title: title)
    }
}

extension YouTubeHomeClient {
    func search(_ query: String, cursor: YouTubeHomePage.Cursor?, session: HomeSession) async throws -> YouTubeSearch {
        try Task.checkCancellation()
        let request = try session.authenticated(YouTubeSearch.request(query, cursor: cursor), to: .search)
        let response = try await transport.send(request)
        try Task.checkCancellation()
        guard response.response.url == request.url else { throw YouTubeError.invalidResponse }
        return try YouTubeSearch.read(response.checked().data, cursor: cursor)
    }
}
