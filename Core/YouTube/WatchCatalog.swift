import Foundation

enum WatchPicture {
    static func source(_ url: String?) -> URL? {
        guard let url, identifier(url) != nil else { return nil }
        return URL(string: url)
    }

    static func identifier(_ url: String?) -> String? {
        guard let url, let match = url.wholeMatch(of: /https:\/\/yt3\.(?:ggpht|googleusercontent)\.com\/((?:ytc\/)?[A-Za-z0-9_\-]{8,300})(?:=[sw][0-9][A-Za-z0-9_,=\-]{0,180})?/) else { return nil }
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
    // Public counters supplied with the feed. Paint the Shorts rail while
    // opening the player, without persisting account-derived statistics.
    var rankingLikes: Int64?
    var listingComments: Int64?
    var madeForKids: Bool?
    // Rounded listing labels are for the visible page only.
    var listingViews: String?
    var listingAge: String?
    var viewLabel: String? { views.map(WatchFormat.compact) ?? listingViews }
    var ageLabel: String? { WatchFormat.age(publishedAt) ?? listingAge }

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

    static func safeText(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !value.contains("://"), !value.contains("\0"), value == DiagnosticRedactor.redact(value)
        else { return nil }
        return value
    }

    var identifiedShort: Bool {
        isShort || (title.utf8.contains(UInt8(ascii: "#")) && title.lowercased().contains(/#shorts\b/))
    }

    var url: URL? { YouTubeIdentity.watchURL(id) }

    func shareURL(at seconds: Double) -> URL? {
        guard let url, seconds.isFinite, seconds >= 1, seconds < Double(Int.max) else { return url }
        return url.appending(queryItems: [URLQueryItem(name: "t", value: String(Int(seconds)))])
    }
    var byline: String { handle ?? creator ?? "YouTube" }

    private static let portraits = ["oar1", "oar2", "oar3", "oardefault", "sardefault"]

    var thumbnails: [URL] {
        // A stale avatar or a partial title should never suppress a public
        // poster. Only the validated video ID and rendition enter these URLs.
        guard YouTubeIdentity.isVideo(id) else { return [] }
        let preferred = portrait.flatMap { Self.portraits.contains($0) ? $0 : nil }
        var names = identifiedShort ? [preferred ?? "oardefault", "oar2"] : ["hq720"]
        names += ["hqdefault", "mqdefault", "0"]
        var seen = Set<String>()
        let posters = names.filter { seen.insert($0).inserted }.compactMap { URL(string: "https://i.ytimg.com/vi/\(id)/\($0).jpg") }
        return posters + [URL(string: "https://img.youtube.com/vi/\(id)/hqdefault.jpg")].compactMap { $0 }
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

    /// A public watch page or a later shelf batch can contain the first
    /// usable byline. Preserve the card's title, rank and original credit.
    func fillingOwner(from source: Self) -> Self {
        guard id == source.id, let owner = source.channelID,
              channelID == nil || channelID == owner else { return self }
        var result = self
        result.channelID = owner
        result.creator = creator ?? source.creator
        result.handle = handle ?? source.handle
        if avatarID == nil && channelPicture == nil {
            result.avatarID = source.avatarID
            result.channelPicture = source.channelPicture
        }
        return result
    }

    /// A partial search hit can arrive before a richer listing. Retain
    /// its position and recover missing fields by ID, never by display name.
    static func withKnownOwners(_ rows: [Self], from others: [Self] = []) -> [Self] {
        var owners = [String: Self]()
        var identity = [String: String]()
        var ambiguous = Set<String>()
        for row in rows + others {
            guard let channel = row.channelID, row.valid else { continue }
            if let previous = identity[row.id], previous != channel { ambiguous.insert(row.id) }
            identity[row.id] = channel
            if var source = owners[channel] {
                source.creator = source.creator ?? row.creator
                source.handle = source.handle ?? row.handle
                if source.avatarID == nil && source.channelPicture == nil {
                    source.avatarID = row.avatarID
                    source.channelPicture = row.channelPicture
                }
                owners[channel] = source
            } else { owners[channel] = row }
        }
        return rows.map { row in
            guard let owner = row.channelID ?? identity[row.id],
                  row.channelID != nil || !ambiguous.contains(row.id),
                  let source = owners[owner] else { return row }
            var updated = row
            updated.channelID = owner
            updated.creator = row.creator ?? source.creator
            updated.handle = row.handle ?? source.handle
            if row.avatarID == nil && row.channelPicture == nil {
                updated.avatarID = source.avatarID
                updated.channelPicture = source.channelPicture
            }
            return updated
        }
    }

    static func unique(_ videos: [Self], showShorts: Bool) -> [Self] {
        var seen = Set<String>()
        return videos.filter { $0.valid && (showShorts || !$0.identifiedShort) && seen.insert($0.id).inserted }
    }
}

/// Decodable only. The transport is used by one AVPlayer and is never part of
/// a catalog result, persisted progress, download descriptor or error message.
enum WatchStreamCatalog: String, Decodable, Sendable { case quick, full }

/// The opening may advertise captions. It never needs a subtitle URL.
struct WatchCaptionHint: Decodable, Sendable {
    let id: String
    let catalog: WatchStreamCatalog
}

struct WatchStream: Decodable, Sendable, CustomReflectable {
    let url: URL
    let height: Int
    let hls: Bool
    let availableAt: Double?
    var captionHint: WatchCaptionHint?
    var audioURL: URL?
    var allowsEmbedding: Bool?

    // A failed assertion may recursively print the entire playback buffer.
    // Keep session URLs out of reflection as well as saved media records.
    var customMirror: Mirror {
        Mirror(self, children: ["height": height, "hls": hls, "paired": audioURL != nil], displayStyle: .struct)
    }

    func sameMedia(as other: Self) -> Bool { url == other.url && audioURL == other.audioURL && hls == other.hls }

    /// Only count untried routes from this same validated response.
    func hasReadyBackup(in remaining: ArraySlice<Self>, now: TimeInterval = Date.now.timeIntervalSince1970) -> Bool {
        remaining.contains { !sameMedia(as: $0) && ($0.availableAt ?? 0) <= now }
    }

    var valid: Bool {
        guard (144...2160).contains(height), Self.mediaURL(url) else { return false }
        guard let audioURL else { return true }
        guard !hls, url != audioURL, Self.mediaURL(audioURL) else { return false }
        let tracks = [url, audioURL].map { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems ?? [] }
        let identities = tracks.map { $0.filter { $0.name == "id" }.map(\.value) }
        return identities[0] == identities[1] && identities[0].count <= 1 &&
            !identities[0].contains(where: { $0?.isEmpty != false }) &&
            !tracks.contains(where: { $0.contains { $0.name == "range" } })
    }

    private static func mediaURL(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, url.fragment == nil, url.absoluteString.utf8.count <= 16_384,
              let host = url.host?.lowercased(), host.hasSuffix(".googlevideo.com") else { return false }
        return host.wholeMatch(of: /[a-z0-9.-]+/) != nil && !host.hasPrefix(".") && !host.contains("..")
    }

    func valid(for videoID: String) -> Bool {
        guard valid, YouTubeIdentity.isVideo(videoID) else { return false }
        if let audioURL {
            for track in [url, audioURL] {
                let values = URLComponents(url: track, resolvingAgainstBaseURL: false)?.queryItems?.filter { $0.name == "v" } ?? []
                if !values.isEmpty && values.map(\.value) != [videoID] { return false }
            }
        }
        return captionHint == nil || captionHint?.id == videoID
    }
}

struct WatchCaptionLink: Decodable, Sendable, CustomReflectable {
    let id: String
    let url: URL?
    var customMirror: Mirror { Mirror(self, children: ["available": url != nil], displayStyle: .struct) }

    func valid(for videoID: String) -> Bool {
        guard id == videoID, YouTubeIdentity.isVideo(id) else { return false }
        guard let captionURL = url else { return true }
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
    var sources: [WatchStream]
    var summary: WatchDetails?
    var retryable: Bool?
    // Only the public quick catalog can mark its nonempty result eligible.
    var canExpand: Bool?
    var related = [WatchVideo]()

    func valid(for expected: String) -> Bool {
        id == expected && YouTubeIdentity.isVideo(expected) && sources.count <= 2 &&
            (retryable != true || sources.isEmpty) && (canExpand != true || !sources.isEmpty) &&
            sources.allSatisfy { $0.valid(for: expected) } &&
            (summary?.valid(for: expected, expanded: false) ?? true)
    }
}

extension WatchPlaybackStart {
    // A format change in optional watch-next cards must never cost us a
    // playable stream. Accept public listings only, within the bridge budget.
    private enum Keys: String, CodingKey { case id, sources, summary, retryable, canExpand, related }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        let id = try values.decode(String.self, forKey: .id)
        // Optional card metadata changes independently of native formats.
        // Validate both identities and discard only the unusable side data.
        let details = try? values.decode(WatchDetails.self, forKey: .summary)
        self.init(id: id, sources: try values.decode([WatchStream].self, forKey: .sources),
                  summary: details?.valid(for: id, expanded: false) == true ? details : nil,
                  retryable: try values.decodeIfPresent(Bool.self, forKey: .retryable),
                  canExpand: try values.decodeIfPresent(Bool.self, forKey: .canExpand))
        guard !sources.isEmpty, let rows = try? values.decode([WatchVideo].self, forKey: .related),
              rows.count <= 24 else { return }
        var seen: Set<String> = [id]
        related = rows.filter { row in
            row.valid && row.accountMetadata != true && WatchVideo.safeText(row.title) != nil &&
                (row.creator == nil || WatchVideo.safeText(row.creator) != nil) && seen.insert(row.id).inserted
        }
    }
}

/// Independent public reads share network waits. A tap and the initial
/// screen of Home can exceed the ordinary preloading budget.
/// Hold other work here so a tap can pass distant predictions. Search,
/// downloads and account operations retain exclusive interpreter access.
actor WatchRequestQueue {
    #if DEBUG && targetEnvironment(simulator)
    @MainActor static var probe: ((String, String, ContinuousClock.Instant) -> Void)?
    #endif

    static let homeLimit = PythonEngine.publicReadLimit - 1
    static let regularLimit = min(3, homeLimit)
    static let aggressiveLimit = min(5, homeLimit)

    enum Priority: Int, Sendable {
        case playback, discussion, firstScreen, aggressiveOpening, opening, browse, moreTop, homeDiscussion
        case aggressiveAhead, ahead, captions, distant

        var isOpening: Bool { self == .opening || self == .aggressiveOpening || self == .firstScreen }
        var planned: Bool { isOpening || self == .ahead || self == .aggressiveAhead }

        var limit: Int {
            switch self {
            case .firstScreen: WatchRequestQueue.homeLimit
            case .aggressiveOpening, .aggressiveAhead: WatchRequestQueue.aggressiveLimit
            case .opening, .ahead: WatchRequestQueue.regularLimit
            default: 2
            }
        }
    }
    enum Work: Sendable {
        case exclusive, topic, stream, expandedStream, comments, offlineComments, captions

        var isStream: Bool { self == .stream || self == .expandedStream }
        var canPromote: Bool { isStream || self == .exclusive }
    }

    private struct Read {
        let id = UUID()
        let video: String?
        var priority: Priority
        let work: Work
        var cancelling = false

        func canOverlap(_ next: Read) -> Bool {
            // Home uses a fixed, flat public listing with no player, cookie,
            // download or comment state. It can wait on the network while a
            // second topic loads or the user starts a video.
            if work == .topic || next.work == .topic {
                let other = work == .topic ? next : self
                return other.work == .topic || other.work.isStream || other.work == .comments
            }
            // After a file is saved, its public discussion can take multiple
            // round trips. Only one such reader runs, and even a tap on the
            // very same video can use a stream worker while it finishes.
            if work == .offlineComments {
                return next.work.isStream || next.work == .comments || next.work == .captions
            }
            // A low priority CC read owns no shared video state. Even a
            // switch to another quality on this very item goes straight in.
            if work == .captions && (next.work.isStream && next.priority == .playback || next.work == .comments) {
                return true
            }
            if next.work == .captions && (work == .captions || priority == .firstScreen) { return false }
            guard work != .exclusive, next.work != .exclusive, let video, let nextID = next.video,
                  video != nextID else { return false }
            // A wider public catalog still has no account or file access.
            // Admit only one at a time, even when a tap promotes a prediction.
            if work == .expandedStream && next.work == .expandedStream { return false }
            if next.priority == .playback { return true }
            if work.isStream && next.work.isStream {
                // A previous scroll can still have a distant read draining
                // when Home refreshes. It counts against the burst budget.
                if priority == .distant && next.priority == .firstScreen && next.work == .stream { return true }
                // A new on-screen item need not wait behind an in-flight
                // prediction. Only the bounded adaptive window may fan out.
                if next.work == .stream, priority.planned && next.priority.planned { return true }
                return (priority.isOpening || priority == .playback) && next.priority.isOpening
            }
            return priority != .playback || next.priority == .discussion
        }
    }
    private struct Waiting {
        var read: Read
        let turn: CheckedContinuation<Void, Error>
    }
    private var running = [Read]()
    private var waiting = [Waiting]()
    private var consecutiveStreams = 0
    var waitingCount: Int { waiting.count }

    /// Promote the exact job in place, including one already using the
    /// network. A second distant prediction never gets a simultaneous turn.
    func promote(_ video: String, to priority: Priority) {
        for index in waiting.indices where waiting[index].read.video == video && waiting[index].read.work.canPromote &&
            waiting[index].read.priority.rawValue > priority.rawValue {
            waiting[index].read.priority = priority
        }
        for index in running.indices where running[index].video == video && running[index].work.canPromote &&
            running[index].priority.rawValue > priority.rawValue {
            running[index].priority = priority
        }
        advance()
    }

    /// A just-opened item may already own a queued Home discussion.
    /// It can now take the same turn as a fresh foreground request.
    func promoteDiscussion(_ video: String) {
        if let index = waiting.firstIndex(where: {
            $0.read.video == video && $0.read.work == .comments &&
                ($0.read.priority == .homeDiscussion || $0.read.priority == .distant)
        }) {
            waiting[index].read.priority = .discussion
            advance()
        }
    }

    typealias Permission = @MainActor @Sendable () -> Bool

    func perform<Value: Sendable>(_ priority: Priority, video: String? = nil, onlyIfIdle: Bool = false,
                                  work kind: Work = .exclusive, permitted: Permission? = nil,
                                  _ work: @Sendable () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        if !running.isEmpty && onlyIfIdle { throw CancellationError() }
        let read = Read(video: video, priority: priority, work: kind)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { turn in
                waiting.append(Waiting(read: read, turn: turn))
                advance()
            }
            defer {
                running.removeAll { $0.id == read.id }
                advance()
            }
            try Task.checkCancellation()
            // A service pause may have begun while this job was in line.
            // Already dispatched requests are allowed to return independently.
            if let permitted, !(await permitted()) { throw CancellationError() }
            try Task.checkCancellation()
            return try await work()
        } onCancel: {
            Task { await self.cancel(read.id) }
        }
    }

    private func canAdmit(_ next: Read) -> Bool {
        guard running.allSatisfy({ $0.canOverlap(next) }) else { return false }
        if next.work == .topic {
            return running.count < Self.homeLimit && running.filter { $0.work == .topic }.count < 2
        }
        if running.count < 2 { return true }
        // Only bounded, independent stream predictions may use extra
        // readers. The last reader is always reserved for the active video.
        if next.work.isStream, next.priority == .playback,
           !running.contains(where: { $0.work.isStream && $0.priority == .playback && !$0.cancelling }) {
            return true
        }
        if next.work == .stream && next.priority.planned {
            return running.count < next.priority.limit
        }
        guard running.contains(where: { $0.work == .stream && $0.priority.planned }) else { return false }
        return next.priority == .discussion && next.work == .comments && running.count < Self.homeLimit
    }

    private func advance() {
        while running.count < PythonEngine.publicReadLimit && !waiting.isEmpty {
            // Don't starve details or search during rapid Shorts paging.
            let due = consecutiveStreams >= 2 ? waiting.firstIndex { $0.read.priority == .browse } : nil
            var index = due ?? waiting.indices.min {
                waiting[$0].read.priority.rawValue < waiting[$1].read.priority.rawValue
            } ?? 0
            if !canAdmit(waiting[index].read) {
                // An exclusive browse needs all reads to finish. Let an
                // eligible tap through while they drain.
                if let tapped = waiting.firstIndex(where: {
                    $0.read.priority == .playback && canAdmit($0.read)
                }) {
                    index = tapped
                } else {
                    // Don't let a blocked prediction or caption read leave a
                    // worker idle. An exclusive reader still drains the queue.
                    let blocked = waiting[index].read
                    guard blocked.priority != .playback,
                          blocked.work.isStream || blocked.work == .topic || blocked.work == .captions || blocked.work == .offlineComments,
                          let other = waiting.indices.filter({ canAdmit(waiting[$0].read) }).min(by: {
                              waiting[$0].read.priority.rawValue < waiting[$1].read.priority.rawValue
                          }) else { return }
                    index = other
                }
            }
            let next = waiting[index].read
            let granted = waiting.remove(at: index)
            running.append(next)
            if next.priority != .distant {
                consecutiveStreams = next.priority == .browse ? 0 : min(2, consecutiveStreams + 1)
            }
            granted.turn.resume()
        }
        if running.isEmpty { consecutiveStreams = 0 }
    }

    private func cancel(_ id: UUID) {
        if let index = waiting.firstIndex(where: { $0.read.id == id }) {
            waiting.remove(at: index).turn.resume(throwing: CancellationError())
            advance()
        } else if let index = running.firstIndex(where: { $0.id == id }) {
            // A cancelled socket can take time to return. It still counts
            // toward the worker limit and blocks same-ID/exclusive work,
            // but the new selection owns the foreground turn.
            running[index].cancelling = true
            advance()
        }
    }
}

enum WatchStreamRefusal: Error, Sendable {
    case limited, verification, restricted, externalOnly

    var pausesPredictions: Bool { self == .limited || self == .verification }
}

/// Retain only a classification. Messages and payloads can contain signed URLs.
enum WatchStreamFailure: Error, Equatable {
    case network
    case incompleteAvailability
    case refused(WatchStreamRefusal)

    static func read(_ payload: Data) -> Self? {
        struct Failure: Decodable {
            struct Reason: Decodable { let code: String; let retryable: Bool }
            let ok: Bool
            let action: String
            let error: Reason
        }
        guard let failure = try? JSONDecoder().decode(Failure.self, from: payload),
              !failure.ok, failure.action == "watch_stream" else { return nil }
        if failure.error.retryable {
            switch failure.error.code {
            case "network_failure": return .network
            case "incomplete_availability": return .incompleteAvailability
            default: return nil
            }
        }
        switch failure.error.code {
        case "service_challenge": return .refused(.limited)
        case "verification_required": return .refused(.verification)
        case "embedding_disabled": return .refused(.externalOnly)
        case "stream_refused", "private_media", "login_required", "membership_required", "age_restriction",
             "regional_restriction", "removed_media": return .refused(.restricted)
        default: return nil
        }
    }
}

typealias WatchCountUpdate = @MainActor @Sendable (Int64?, Int64?) -> Void

extension RuntimeEnvironment {
    private func watchRequest<T: Decodable & Sendable>(_ type: T.Type, action: String, arguments: [String: Any],
                                            maximum: Int, priority: WatchRequestQueue.Priority = .browse,
                                            counts: WatchCountUpdate? = nil, homeTopic: Bool = false,
                                            permitted: WatchRequestQueue.Permission? = nil) async throws -> T {
        try Task.checkCancellation()
        var request = arguments
        request["action"] = action
        let data = try JSONSerialization.data(withJSONObject: request)
        let video = ["watch_stream", "watch_details", "watch_caption"].contains(action) ? arguments["id"] as? String : nil
        // Only public, read-only requests can share network waits. Search,
        // account operations and media downloads retain exclusive access.
        let kind: WatchRequestQueue.Work
        if action == "watch_stream" {
            kind = arguments["fullCatalog"] == nil ? .stream : .expandedStream
        } else if homeTopic && action == "watch_search" {
            kind = .topic
        } else if action == "watch_caption" {
            kind = .captions
        } else if action == "watch_details", arguments["topCount"] != nil, arguments["replyCount"] != nil {
            kind = .offlineComments
        } else if action == "watch_details", arguments["firstPage"] as? Bool == true ||
                    arguments["replyTo"] != nil || arguments["afterTop"] != nil {
            kind = .comments
        } else { kind = .exclusive }
        #if DEBUG && targetEnvironment(simulator)
        @Sendable func mark(_ stage: String) {
            guard let video else { return }
            let now = ContinuousClock.now
            Task { @MainActor in WatchRequestQueue.probe?(video, stage, now) }
        }
        mark(kind == .comments ? "threads queued" : "queued")
        #endif
        let response = try await watchRequests.perform(priority, video: video, work: kind, permitted: permitted) { [recorder] in
            #if DEBUG && targetEnvironment(simulator)
            mark(kind == .comments ? "threads admitted" : "admitted")
            #endif
            let engine = try await self.startedPython()
            #if DEBUG && targetEnvironment(simulator)
            mark(kind == .comments ? "threads started" : "started")
            #endif
            let requestID = PythonRequestIDAllocator.next()
            if let counts, let video, action == "watch_stream" {
                recorder.observeWatchCounts(requestID) { id, likes, comments in
                    guard id == video else { return }
                    Task { @MainActor in counts(likes, comments) }
                }
            }
            defer { if counts != nil { recorder.observeWatchCounts(requestID, receive: nil) } }
            return try await engine.execute(requestID: requestID,
                                            requestJSON: String(decoding: data, as: UTF8.self), publicWatch: kind != .exclusive)
        }
        try Task.checkCancellation()
        let payload = Data(response.utf8)
        guard payload.count <= maximum else { throw YouTubeError.invalidResponse }
        guard let result = try? JSONDecoder().decode(BridgeEnvelope<T>.self, from: payload),
              result.ok, result.action == action else {
            if action == "watch_stream", let failure = WatchStreamFailure.read(payload) {
                if case .refused(let reason) = failure { throw reason }
                throw failure
            }
            throw YouTubeError.unavailable
        }
        return result.data
    }

    func searchYouTube(_ query: String, page: Int, shorts: Bool = false, homeTopic: Bool = false) async throws -> [WatchVideo] {
        let videos = try await watchRequest([WatchVideo].self, action: "watch_search",
            arguments: ["query": query, "page": page, "shorts": shorts], maximum: 128 * 1024, homeTopic: homeTopic)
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

    func watchDetails(for id: String, sort: WatchCommentOrder = .top, expanded: Bool = false,
                      prefetch: Bool = false, firstPage: Bool = false) async throws -> WatchDetails {
        guard YouTubeIdentity.isVideo(id), !prefetch || (sort == .top && !expanded) else { throw YouTubeError.invalidResponse }
        var arguments: [String: Any] = ["id": id, "sort": sort.rawValue, "expanded": expanded]
        if prefetch { arguments["prefetch"] = true }
        if firstPage || prefetch {
            guard !expanded else { throw YouTubeError.invalidResponse }
            arguments["firstPage"] = true
        }
        // User-opened discussions can run immediately. Reading ahead follows
        // opening the nearby videos, even when a thumbnail is already visible.
        let priority: WatchRequestQueue.Priority = prefetch
            ? (firstPage ? .homeDiscussion : .distant) : (firstPage ? .discussion : .browse)
        let page = try await watchRequest(WatchDetails.self, action: "watch_details",
                                          arguments: arguments, maximum: 2 * 1024 * 1024,
                                          priority: priority)
        guard page.valid(for: id, expanded: expanded) else { throw YouTubeError.invalidResponse }
        return page
    }

    func watchMoreTop(for id: String, after: String) async throws -> WatchTopPage {
        guard YouTubeIdentity.isVideo(id), after.wholeMatch(of: /[a-zA-Z0-9_.\-]{1,200}/) != nil else {
            throw YouTubeError.invalidResponse
        }
        let page = try await watchRequest(WatchTopPage.self, action: "watch_details",
                                          arguments: ["id": id, "afterTop": after], maximum: 512 * 1024, priority: .moreTop)
        guard page.id == id, page.afterTop == after else { throw YouTubeError.invalidResponse }
        return page
    }

    func watchReplies(for id: String, parent: String) async throws -> [WatchComment] {
        guard YouTubeIdentity.isVideo(id), parent.wholeMatch(of: /[a-zA-Z0-9_.\-]{1,200}/) != nil else {
            throw YouTubeError.invalidResponse
        }
        let page = try await watchRequest(WatchReplyPage.self, action: "watch_details",
                                          arguments: ["id": id, "replyTo": parent], maximum: 512 * 1024, priority: .discussion)
        guard page.valid(for: id, parent: parent) else { throw YouTubeError.invalidResponse }
        return page.comments
    }

    func watchOfflineDetails(for id: String, top: Int, replies: Int) async throws -> WatchDetails {
        guard YouTubeIdentity.isVideo(id), WatchOfflineOptions.supports(top: top, replies: replies)
        else { throw YouTubeError.invalidResponse }
        let page = try await watchRequest(WatchDetails.self, action: "watch_details",
            arguments: ["id": id, "sort": "top", "topCount": top, "replyCount": replies], maximum: 5 * 1024 * 1024)
        guard page.valid(for: id, expanded: false, commentLimit: top * (replies + 1)) else { throw YouTubeError.invalidResponse }
        return page
    }

    private func watchMediaArguments(_ id: String, catalog: WatchStreamCatalog) throws -> [String: Any] {
        guard YouTubeIdentity.isVideo(id) else { throw YouTubeError.invalidResponse }
        // The stream reader also uses this preference to choose the audio track.
        let preferred = Locale.current.language.languageCode?.identifier.lowercased() ?? "en"
        let language = preferred.wholeMatch(of: /[a-z]{2,3}/) == nil ? "en" : preferred
        var arguments: [String: Any] = ["id": id, "language": language]
        if catalog == .full { arguments["fullCatalog"] = true }
        return arguments
    }

    func watchCaptionURL(_ hint: WatchCaptionHint) async throws -> URL? {
        let arguments = try watchMediaArguments(hint.id, catalog: hint.catalog)
        let link = try await watchRequest(WatchCaptionLink.self, action: "watch_caption",
                                          arguments: arguments, maximum: 32 * 1024, priority: .captions)
        guard link.valid(for: hint.id) else { throw YouTubeError.invalidResponse }
        return link.url
    }

    func watchPlayback(for id: String, catalog: WatchStreamCatalog = .quick,
                       priority: WatchRequestQueue.Priority = .playback,
                       counts: WatchCountUpdate? = nil,
                       permitted: WatchRequestQueue.Permission? = nil) async throws -> WatchPlaybackStart {
        let arguments = try watchMediaArguments(id, catalog: catalog)
        let value = try await watchRequest(WatchPlaybackStart.self, action: "watch_stream",
                                           arguments: arguments, maximum: 352 * 1024, priority: priority,
                                           counts: counts, permitted: permitted)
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

    private struct PopularUpload: Decodable, Sendable {
        struct Snippet: Decodable {
            let title: String?
            let channelId: String
            let channelTitle: String?
            let publishedAt: String?
            let categoryId: String?
        }
        struct Counts: Decodable {
            let viewCount: String?
            let likeCount: String?
            let commentCount: String?
        }
        let id: String
        struct Audience: Decodable { let madeForKids: Bool? }
        struct Details: Decodable { let duration: String? }
        let snippet: Snippet
        let statistics: Counts?
        let status: Audience?
        let contentDetails: Details?

        /// YouTube supplies ISO 8601 durations in the existing statistics batch.
        /// Leave live, zero and unrecognized lengths unknown.
        private var seconds: Double? {
            guard let text = contentDetails?.duration, text.utf8.count <= 32,
                  let time = text.wholeMatch(of: /P(?:([0-9]{1,5})D)?T(?:([0-9]{1,6})H)?(?:([0-9]{1,2})M)?(?:([0-9]{1,2})S)?/),
                  time.2 != nil || time.3 != nil || time.4 != nil else { return nil }
            let days = Double(time.1 ?? "0") ?? 0
            let hours = Double(time.2 ?? "0") ?? 0
            let minutes = Double(time.3 ?? "0") ?? 0
            let length = days * 86_400 + hours * 3600 + minutes * 60 + (Double(time.4 ?? "0") ?? 0)
            return length > 0 ? length : nil
        }

        func addingCounts(to source: WatchVideo) -> WatchVideo {
            guard id == source.id, YouTubeIdentity.isChannel(snippet.channelId),
                  source.channelID == nil || snippet.channelId == source.channelID else { return source }
            var result = source
            result.channelID = snippet.channelId
            if result.duration == nil { result.duration = seconds }
            result.madeForKids = status?.madeForKids ?? source.madeForKids
            if result.creator == nil, let name = WatchVideo.safeText(snippet.channelTitle), name.utf8.count <= 512 {
                result.creator = name
            }
            if let date = snippet.publishedAt, let published = try? Date(date, strategy: .iso8601) {
                result.publishedAt = published.ISO8601Format()
                result.accountMetadata = true
            }
            if let count = statistics?.viewCount.flatMap(Int64.init), count >= 0 { result.views = count }
            if let likes = statistics?.likeCount.flatMap(Int64.init), likes >= 0 { result.rankingLikes = likes }
            if let comments = statistics?.commentCount.flatMap(Int64.init), comments >= 0 { result.listingComments = comments }
            switch snippet.categoryId {
            case "10": result.genre = .music
            case "20": result.topic = WatchTopic.gaming.rawValue
            case "17": result.topic = WatchTopic.sports.rawValue
            case "1": result.topic = WatchTopic.film.rawValue
            default: break
            }
            return result
        }
    }

    /// One batch per page of subscription uploads or public Shorts candidates.
    /// Never use local history as input. Hidden counts stay unknown.
    func uploadStats(token: String, videos: [WatchVideo]) async throws -> [WatchVideo] {
        guard !videos.isEmpty, videos.count <= 50, videos.allSatisfy({ $0.valid && ($0.identifiedShort || $0.channelID != nil) }) else {
            throw YouTubeError.invalidResponse
        }
        let page = try await list(WatchPage<PopularUpload>.self, "videos", [
            "id": videos.map(\.id).joined(separator: ","), "part": "snippet,statistics,status,contentDetails",
            "fields": "items(id,status/madeForKids,contentDetails/duration,snippet(channelId,channelTitle,publishedAt,categoryId),statistics(viewCount,likeCount,commentCount))"
        ], token: token, timeout: 4)
        let byID = Dictionary(page.items.prefix(50).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return videos.map { byID[$0.id]?.addingCounts(to: $0) ?? $0 }
    }

    /// Chart and video statistics responses include owners, but no channel art.
    /// Only use the current batch of public candidates here, never local history.
    func withChannelPictures(_ videos: [WatchVideo], token: String) async -> [WatchVideo] {
        var requested = Set<String>()
        let ids = videos.compactMap { video -> String? in
            guard video.avatarID == nil, video.channelPicture == nil, let id = video.channelID,
                  YouTubeIdentity.isChannel(id), requested.insert(id).inserted else { return nil }
            return id
        }
        guard !ids.isEmpty, ids.count <= 50, !Task.isCancelled,
              let page = try? await list(WatchPage<WatchChannelRow>.self, "channels", [
                "id": ids.joined(separator: ","), "part": "snippet",
                "fields": "items(id,snippet(title,thumbnails/default/url))"
              ], token: token, timeout: 2), !Task.isCancelled else { return videos }
        let owners = Dictionary(page.items.prefix(50).filter { requested.contains($0.id) }.map { ($0.id, $0) },
                                uniquingKeysWith: { first, _ in first })
        return videos.map { item in
            guard let channelID = item.channelID, let channel = owners[channelID] else { return item }
            var updated = item
            if updated.creator == nil, let title = WatchVideo.safeText(channel.snippet?.title), title.utf8.count <= 512 {
                updated.creator = title
            }
            if updated.avatarID == nil, updated.channelPicture == nil, let picture = channel.picture {
                updated.channelPicture = picture
                updated.avatarID = WatchPicture.identifier(picture.absoluteString)
            }
            return updated
        }
    }

    /// This public chart is only a candidate source. The client filters it by
    /// interest locally. No viewing records or scores go into the request.
    func popularUploads(token: String) async throws -> [WatchVideo] {
        var query = [
            "chart": "mostPopular", "maxResults": "25", "part": "snippet,statistics,status,contentDetails",
            "fields": "items(id,status/madeForKids,contentDetails/duration,snippet(title,channelId,channelTitle,publishedAt,categoryId),statistics(viewCount,likeCount,commentCount))"
        ]
        if let region = Locale.current.region?.identifier, region.wholeMatch(of: /[A-Z]{2}/) != nil {
            query["regionCode"] = region
        }
        let page = try await list(WatchPage<PopularUpload>.self, "videos", query, token: token, timeout: 4)
        let rows: [WatchVideo] = page.items.prefix(25).compactMap { item in
            let info = item.snippet
            guard let title = WatchVideo.safeText(info.title), let date = info.publishedAt,
                  let published = try? Date(date, strategy: .iso8601),
                  (0...1_209_600).contains(Date.now.timeIntervalSince(published)) else { return nil }
            let movie = WatchVideo(id: item.id, title: title, creator: WatchVideo.safeText(info.channelTitle),
                                   publishedAt: date, channelID: info.channelId, accountMetadata: true)
            return item.addingCounts(to: movie)
        }
        return WatchVideo.unique(rows, showShorts: false)
    }

    /// Read the most recently active channels in bounded pages. Use YouTube's returned
    /// uploads playlists, never a guessed playlist ID or a download account.
    func subscriptions(token: String, page: String?, ranking: Bool = false) async throws -> SubscriptionPage {
        var query = ["mine": "true", "part": "snippet", "maxResults": "8", "order": "unread",
                     "fields": "nextPageToken,items/snippet/resourceId/channelId"]
        if let page { query["pageToken"] = page }
        let subscriptions = try await list(SubscriptionList.self, "subscriptions", query, token: token)
        let ids = subscriptions.items.prefix(8).map(\.snippet.resourceId.channelId).filter(YouTubeIdentity.isChannel)
        guard !ids.isEmpty else { return .init(videos: [], next: subscriptions.nextPageToken) }
        let uploads = try await recentUploads(token: token, ids: ids)
        let videos = ids.flatMap { uploads[$0] ?? [] }.sorted { ($0.publishedAt ?? "") > ($1.publishedAt ?? "") }
        var rows = WatchVideo.unique(videos, showShorts: true)
        if ranking, !rows.isEmpty, !Task.isCancelled, let enriched = try? await uploadStats(token: token, videos: rows) {
            rows = enriched
        }
        try Task.checkCancellation()
        return SubscriptionPage(videos: rows, next: subscriptions.nextPageToken)
    }

    /// An empty page is a successful check. Omit unavailable playlists so
    /// that a later recovery cannot turn old videos into new alerts.
    func recentUploads(token: String, ids: [String]) async throws -> [String: [WatchVideo]] {
        guard (1...8).contains(ids.count), ids.allSatisfy(YouTubeIdentity.isChannel) else {
            throw YouTubeError.invalidResponse
        }
        let channels = try await list(WatchPage<WatchChannelRow>.self, "channels", [
            "id": ids.joined(separator: ","), "part": "contentDetails,snippet",
            "fields": "items(id,contentDetails/relatedPlaylists/uploads,snippet/thumbnails/default/url)"
        ], token: token)
        return try await withThrowingTaskGroup(of: (String, [WatchVideo]?).self) { group in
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
                        return (channel.id, nil)
                    }
                    let rows: [WatchVideo] = entries.items.prefix(5).compactMap { item in
                        guard item.snippet.videoOwnerChannelId == channel.id,
                              let date = item.contentDetails.videoPublishedAt else { return nil }
                        return WatchVideo(id: item.contentDetails.videoId, title: item.snippet.title,
                                          creator: item.snippet.videoOwnerChannelTitle, publishedAt: date,
                                          channelID: channel.id, avatarID: avatar, channelPicture: picture, accountMetadata: true)
                    }
                    let valid = WatchVideo.unique(rows, showShorts: true)
                    return (channel.id, valid.isEmpty && !entries.items.isEmpty ? nil : valid)
                }
            }
            var pages = [String: [WatchVideo]]()
            for try await (id, rows) in group { pages[id] = rows }
            return pages
        }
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

    static func timerLabel(elapsed: Double, duration: Double, remaining: Bool) -> String {
        guard remaining, duration.isFinite, duration > 0, elapsed.isFinite else { return timeLabel(elapsed) }
        // Subtract displayed whole seconds so tapping keeps the two readings consistent.
        let left = duration.rounded(.down) - max(0, elapsed).rounded(.down)
        return left > 0 ? "-" + timeLabel(left) : "0:00"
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
