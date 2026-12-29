import Foundation

extension YouTubeAPI {
    /// Overlap the first public creator feeds with Home's remaining topic
    /// lookup. The first two seeds of either topic are always among the four
    /// requests made by the final interleaving (including subscriptions).
    /// Hold only the XML so the final ranking still owns the creator metadata.
    struct OpeningShorts: Sendable {
        fileprivate var reads = [String: Task<Data?, Never>]()

        mutating func start(api: YouTubeAPI, topic: [WatchVideo], following: [WatchVideo], turn: Int) {
            guard !Task.isCancelled, reads.count < 4 else { return }
            let seeds = WatchFeed.openingCreators(topics: [topic], following: following, turn: turn)
            for seed in seeds.prefix(2) {
                guard let channel = seed.channelID, reads[channel] == nil, reads.count < 4 else { continue }
                reads[channel] = Task { await api.publicChannelFeed(channel) }
            }
        }

        func cancel() {
            for read in reads.values { read.cancel() }
        }
    }

    private func publicChannelFeed(_ channel: String) async -> Data? {
        guard !Task.isCancelled, YouTubeIdentity.isChannel(channel),
              let url = URL(string: "https://www.youtube.com/feeds/videos.xml?channel_id=" + channel)
        else { return nil }
        let request = URLRequest(url: url, timeoutInterval: 2.5)
        guard let reply = try? await send(request), !Task.isCancelled, reply.data.count <= 256 * 1024,
              reply.response.statusCode == 200, reply.response.url == url else { return nil }
        return reply.data
    }

    /// Public Shorts shelves often omit the creator and publication time.
    /// Use public channel pages only, with no credentials, video history,
    /// or user-entered search terms.
    func recentPublicShorts(from topics: [[WatchVideo]], turn: Int,
                            following: [WatchVideo] = [], opening: OpeningShorts = .init()) async -> [WatchVideo] {
        let seeds = WatchFeed.openingCreators(topics: topics, following: following, turn: turn)
        guard !seeds.isEmpty else { return [] }
        // Four requests at most in flight. Some channels only post movies.
        // Try another creator on fast empty responses, never on a slow path.
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        return await withTaskGroup(of: (Int, [WatchVideo]).self) { tasks in
            var candidates = seeds.enumerated().makeIterator()
            @Sendable func load(_ index: Int, _ seed: WatchVideo) async -> (Int, [WatchVideo]) {
                guard !Task.isCancelled, let channel = seed.channelID else { return (index, []) }
                let data: Data?
                if let read = opening.reads[channel] {
                    data = await withTaskCancellationHandler {
                        await read.value
                    } onCancel: { read.cancel() }
                } else {
                    data = await publicChannelFeed(channel)
                }
                guard let data, !Task.isCancelled else { return (index, []) }
                return (index, WatchChannelFeed.shorts(data, from: seed))
            }
            for _ in 0..<4 {
                guard let (index, seed) = candidates.next() else { break }
                tasks.addTask { await load(index, seed) }
            }
            var results = Array(repeating: [WatchVideo](), count: seeds.count)
            while let (index, rows) = await tasks.next() {
                results[index] = rows
                if rows.isEmpty, !Task.isCancelled, .now < deadline,
                   let (next, seed) = candidates.next() {
                    tasks.addTask { await load(next, seed) }
                }
            }
            return results.flatMap { $0 }
        }
    }
}

/// Read only public Atom entries whose canonical Shorts link, video ID
/// and publisher agree. Never infer a Short from a video's length.
private final class WatchChannelFeed: NSObject, XMLParserDelegate {
    private let seed: WatchVideo
    private var clips = [WatchVideo]()
    private var path = [String]()
    private var text = ""
    private var fields = [String: String]()

    private init(seed: WatchVideo) { self.seed = seed }

    static func shorts(_ data: Data, from seed: WatchVideo) -> [WatchVideo] {
        guard data.count <= 256 * 1024, let xml = String(data: data, encoding: .utf8),
              !xml.contains("\0"), !xml.contains("<!DOCTYPE") else { return [] }
        let feed = WatchChannelFeed(seed: seed)
        let parser = XMLParser(data: data)
        parser.delegate = feed
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        guard parser.parse(), parser.parserError == nil else { return [] }
        return WatchVideo.unique(feed.clips, showShorts: true)
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        guard path.count < 12, !Task.isCancelled else { parser.abortParsing(); return }
        path.append(name)
        text = ""
        if path == ["feed", "entry"] { fields.removeAll(keepingCapacity: true) }
        if path == ["feed", "entry", "link"], attributes["rel"] == "alternate" {
            fields["link"] = attributes["href"]
        }
        if path == ["feed", "entry", "media:group", "media:community", "media:statistics"] {
            fields["views"] = attributes["views"]
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if path.count == 3, text.utf8.count < 1_024 { text.append(string) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        defer { path.removeLast() }
        if path.count == 3, ["yt:videoId", "yt:channelId", "published", "title"].contains(name) {
            fields[name] = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard path == ["feed", "entry"], clips.count < 15,
              let id = fields["yt:videoId"], YouTubeIdentity.isVideo(id),
              let channel = seed.channelID, channel == fields["yt:channelId"],
              fields["link"] == "https://www.youtube.com/shorts/" + id,
              let title = WatchVideo.safeText(fields["title"]),
              let date = fields["published"], let published = try? Date(date, strategy: .iso8601),
              published <= Date.now else { return }
        clips.append(WatchVideo(id: id, title: title, creator: seed.creator, isShort: true,
                                publishedAt: date, views: fields["views"].flatMap(Int64.init),
                                handle: seed.handle, channelID: channel, topic: seed.topic, avatarID: seed.avatarID))
    }
}
