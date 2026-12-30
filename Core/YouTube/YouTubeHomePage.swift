import Foundation
import YouTubeKit

extension YouTubeHomePage {
    static func verified(_ data: Data) throws -> JSON {
        guard data.count <= 8_000_000, let root = try? JSON(data: data),
              root["error"].dictionary == nil else { throw YouTubeError.invalidResponse }
        guard let signedOut = root["responseContext", "mainAppWebResponseContext", "loggedOut"].bool else {
            throw YouTubeError.invalidResponse
        }
        if signedOut { throw YouTubeError.signIn }
        return root
    }

    /// Read only the requested feed. Account menus, tracking metadata, ads,
    /// playlists, arbitrary links and unrelated tabs are not video sources.
    static func read(_ data: Data, cursor: Cursor?, collection: YouTubeHomeClient.Collection = .home) throws -> Self {
        guard collection == .home || collection == .subscriptions else { throw YouTubeError.invalidResponse }
        let root = try verified(data)
        let rows: [JSON]
        if cursor != nil {
            let actions = root["onResponseReceivedActions"].array ?? root["onResponseReceivedEndpoints"].arrayValue
            rows = actions.prefix(12).flatMap { $0["appendContinuationItemsAction", "continuationItems"].arrayValue }
        } else {
            let contents = root["contents"]
            let tabs = contents["twoColumnBrowseResultsRenderer", "tabs"].array ??
                contents["singleColumnBrowseResultsRenderer", "tabs"].arrayValue
            guard let tab = tabs.first(where: { $0["tabRenderer", "selected"].bool == true })?["tabRenderer"]
            else { throw YouTubeError.invalidResponse }
            let ids = [tab["endpoint", "browseEndpoint", "browseId"].string, tab["tabIdentifier"].string].compactMap { $0 }
            guard (collection == .home || !ids.isEmpty), ids.allSatisfy({ $0 == collection.rawValue })
            else { throw YouTubeError.invalidResponse }
            // With no subscriptions YouTube sends galleries of suggested
            // channels. None of those channels are subscriptions.
            if collection == .subscriptions,
               let sections = tab["content", "sectionListRenderer", "contents"].array,
               sections.prefix(20).contains(where: { section in
                   section["itemSectionRenderer", "contents"].arrayValue.contains { item in
                       item["shelfRenderer", "content", "gridRenderer", "items"].arrayValue.contains {
                           $0["gridChannelRenderer"].dictionary != nil
                       }
                   }
               }) {
                return Self(videos: [], next: nil)
            }
            guard let items = tab["content", "richGridRenderer", "contents"].array else { throw YouTubeError.invalidResponse }
            rows = items
        }

        var next: Cursor?
        var videos = [WatchVideo]()
        var seen = Set<String>()
        let visitor = root["responseContext", "visitorData"].string ?? cursor?.visitor
        func collect(_ item: JSON, shelf: Bool) {
            let content = item["richItemRenderer", "content"].dictionary == nil ? item : item["richItemRenderer", "content"]
            guard videos.count < 160,
                  let video = Self.card(content, shelf: shelf), seen.insert(video.id).inserted else { return }
            videos.append(video)
        }
        for row in rows.prefix(200) {
            if let token = row["continuationItemRenderer", "continuationEndpoint", "continuationCommand", "token"].string {
                if token != cursor?.continuation { next = Cursor(visitor: visitor, continuation: token) }
                continue
            }
            // Continuations also use grid shelves. Stay inside the requested
            // tab and recognize only explicit Short cards within each shelf.
            let body = row["richSectionRenderer", "content"].dictionary == nil
                ? row : row["richSectionRenderer", "content"]
            if let shelf = body["richShelfRenderer", "contents"].array ??
                body["gridShelfViewModel", "contents"].array ?? body["reelShelfRenderer", "items"].array {
                for item in shelf.prefix(50) { collect(item, shelf: true) }
            } else {
                collect(row, shelf: false)
            }
        }
        return Self(videos: videos, next: next)
    }

    static func card(_ content: JSON, shelf: Bool) -> WatchVideo? {
        var source: YTVideo?
        var duration: String?
        var short = false
        if content["shortsLockupViewModel"].dictionary != nil {
            var info = content["shortsLockupViewModel"]
            // Some Home shelves link to a watch page instead of a reel.
            if info["onTap", "innertubeCommand", "reelWatchEndpoint", "videoId"].string == nil,
               let id = info["onTap", "innertubeCommand", "watchEndpoint", "videoId"].string {
                info["onTap", "innertubeCommand"] = JSON(["reelWatchEndpoint": ["videoId": id]])
            }
            source = YTVideo.decodeShortFromLockupJSON(json: info)
            short = true
        } else if content["reelItemRenderer"].dictionary != nil {
            source = YTVideo.decodeShortFromJSON(json: content["reelItemRenderer"])
            short = true
        } else if !shelf, content["videoRenderer"].dictionary != nil {
            var info = content["videoRenderer"]
            duration = info["lengthText", "simpleText"].string
            // A rounded red bar is not a resume time. Don't ask the decoder
            // to multiply untrusted duration and percentage fields.
            info["thumbnailOverlays"] = JSON([])
            info["lengthText"] = JSON()
            source = YTVideo.decodeJSON(json: info)
        } else if !shelf, content["lockupViewModel"].dictionary != nil {
            var info = content["lockupViewModel"]
            if let type = info["contentType"].string, type != "LOCKUP_CONTENT_TYPE_VIDEO" { return nil }
            for overlay in info["contentImage", "thumbnailViewModel", "overlays"].arrayValue.prefix(8) {
                let badges = overlay["thumbnailOverlayBadgeViewModel", "thumbnailBadges"].array ??
                    overlay["thumbnailBottomOverlayViewModel", "badges"].arrayValue
                if let time = badges.prefix(6).compactMap({ $0["thumbnailBadgeViewModel", "text"].string })
                    .first(where: { seconds($0) != nil }) {
                    duration = time
                    break
                }
            }
            info["contentImage"] = JSON()
            source = YTVideo.decodeLockupJSON(json: info)
        }

        guard let source, source.memberOnly != true, YouTubeIdentity.isVideo(source.videoId),
              let title = WatchVideo.safeText(source.title) else { return nil }
        let channel = source.channel
        let channelID = channel.flatMap { YouTubeIdentity.isChannel($0.channelId) ? $0.channelId : nil }
        let picture = channel?.thumbnails.lazy.compactMap { WatchPicture.source($0.url.absoluteString) }.first
        let video = WatchVideo(id: source.videoId, title: title, creator: WatchVideo.safeText(channel?.name),
                               duration: seconds(duration), isShort: short, channelID: channelID,
                               avatarID: WatchPicture.identifier(picture?.absoluteString), channelPicture: picture,
                               listingViews: countLabel(source.viewCount), listingAge: ageLabel(source.timePosted))
        return video.valid ? video : nil
    }

    private static func seconds(_ text: String?) -> Double? {
        guard let text, text.wholeMatch(of: /[0-9]{1,3}(:[0-5][0-9]){1,2}/) != nil else { return nil }
        let sum = text.split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) }
        return sum > 0 ? Double(sum) : nil
    }

    // YouTube supplies localized rounded labels. Keep them as display strings
    // only. They must not create exact statistics, dates or "New" badges.
    private static func countLabel(_ source: String?) -> String? {
        guard let text = WatchVideo.safeText(source), text.count <= 40,
              let match = text.wholeMatch(of: /([0-9][0-9,.]*[KMBkmb]?)(?: views?)?/) else { return nil }
        return String(match.1)
    }

    private static func ageLabel(_ source: String?) -> String? {
        guard let text = WatchVideo.safeText(source), text.count <= 40,
              let match = text.wholeMatch(of: /([0-9]{1,4}) (second|minute|hour|day|week|month|year)s? ago/) else { return nil }
        let unit = match.2 == "month" ? "mo" : String(match.2.prefix(1))
        return "\(match.1)\(unit) ago"
    }
}
