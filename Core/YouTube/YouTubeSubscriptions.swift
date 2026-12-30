import Foundation
import YouTubeKit

/// Website subscriptions are navigation targets only. They do not contain
/// the Google API receipts required to change or remove a subscription.
struct YouTubeDirectory: Sendable {
    private(set) var channels = [WatchSearchPage.Channel]()
    private(set) var ids = Set<String>()
    var next: YouTubeHomePage.Cursor?
    private(set) var hasAppendedPages = false

    static func read(_ data: Data, cursor: YouTubeHomePage.Cursor?) throws -> Self {
        let root = try YouTubeHomePage.verified(data)
        let rows: [JSON]
        if cursor != nil {
            let actions = root["onResponseReceivedActions"].array ?? root["onResponseReceivedEndpoints"].arrayValue
            rows = actions.prefix(12).flatMap { $0["appendContinuationItemsAction", "continuationItems"].arrayValue }
        } else {
            let contents = root["contents"]
            let tabs = contents["twoColumnBrowseResultsRenderer", "tabs"].array ??
                contents["singleColumnBrowseResultsRenderer", "tabs"].arrayValue
            guard let tab = tabs.first(where: { $0["tabRenderer", "selected"].bool == true })?["tabRenderer"],
                  tab["content", "sectionListRenderer"].dictionary != nil else {
                throw YouTubeError.invalidResponse
            }
            let ids = [tab["endpoint", "browseEndpoint", "browseId"].string, tab["tabIdentifier"].string].compactMap { $0 }
            guard !ids.isEmpty, ids.allSatisfy({ $0 == "FEchannels" }) else { throw YouTubeError.invalidResponse }
            // The signed-in, empty "All subscriptions" page omits contents.
            rows = tab["content", "sectionListRenderer", "contents"].arrayValue
        }
        let visitor = root["responseContext", "visitorData"].string ?? cursor?.visitor
        var page = Self()
        var emptyMessage = false
        func collect(_ item: JSON) {
            if let token = item["continuationItemRenderer", "continuationEndpoint", "continuationCommand", "token"].string {
                if token != cursor?.continuation { page.next = .init(visitor: visitor, continuation: token) }
            } else if item["messageRenderer"].dictionary != nil || item["backgroundPromoRenderer"].dictionary != nil {
                emptyMessage = true
            } else if let channel = YouTubeSearch.channel(item["channelRenderer"]), page.ids.insert(channel.id).inserted {
                page.channels.append(channel)
            }
        }
        for section in rows.prefix(200) {
            for block in (section["itemSectionRenderer", "contents"].array ?? [section]).prefix(200) {
                if let shelf = block["shelfRenderer", "content", "expandedShelfContentsRenderer", "items"].array {
                    for item in shelf.prefix(500) { collect(item) }
                } else { collect(block) }
            }
        }
        guard !page.channels.isEmpty || rows.isEmpty || emptyMessage else { throw YouTubeError.invalidResponse }
        return page
    }

    mutating func append(_ page: Self) {
        hasAppendedPages = true
        channels.append(contentsOf: page.channels.filter { !ids.contains($0.id) })
        ids.formUnion(page.ids)
        next = next == page.next ? nil : page.next
    }
}

extension YouTubeHomeClient {
    func subscribedChannels(session: HomeSession, cursor: YouTubeHomePage.Cursor?) async throws -> YouTubeDirectory {
        let data = try await browse(.channels, session: session, cursor: cursor)
        return try YouTubeDirectory.read(data, cursor: cursor)
    }
}
