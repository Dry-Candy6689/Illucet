import Foundation

struct WatchSearchFilters: Equatable, Sendable {
    enum Group: String, CaseIterable {
        case type, duration, date, priority, features
        var title: String {
            switch self {
            case .type: "Type"
            case .duration: "Duration"
            case .date: "Upload date"
            case .priority: "Prioritize"
            case .features: "Features"
            }
        }
        var choices: [(id: String, name: String)] {
            switch self {
            case .type: [("", "All"), ("videos", "Videos"), ("shorts", "Shorts"), ("channels", "Channels"),
                         ("playlists", "Playlists"), ("movies", "Movies")]
            case .duration: [("", "Any"), ("short", "Under 3 minutes"), ("medium", "3–20 minutes"), ("long", "Over 20 minutes")]
            case .date: [("", "Anytime"), ("today", "Today"), ("week", "This week"), ("month", "This month"), ("year", "This year")]
            case .priority: [("", "Relevance"), ("popularity", "Popularity")]
            case .features: [("live", "Live"), ("4k", "4K"), ("hd", "HD"), ("cc", "Subtitles/CC"),
                             ("creative", "Creative Commons"), ("360", "360°"), ("vr180", "VR180"),
                             ("3d", "3D"), ("hdr", "HDR"), ("location", "Location"), ("purchased", "Purchased")]
            }
        }
    }

    private var values = [Group: String]()
    private var features = Set<String>()
    var kind: String? { values[.type] }
    var active: Bool { !values.isEmpty || !features.isEmpty }
    var arguments: [String: Any] {
        var result: [String: Any] = ["features": features.sorted()]
        for (group, id) in values { result[group.rawValue] = id }
        return result
    }

    func selected(_ group: Group, _ id: String) -> Bool {
        group == .features ? features.contains(id) : (values[group] ?? "") == id
    }

    mutating func choose(_ group: Group, _ id: String) {
        guard group.choices.contains(where: { $0.id == id }) else { return }
        if group == .features {
            if !features.insert(id).inserted { features.remove(id) }
        } else {
            values[group] = id.isEmpty ? nil : id
        }
    }
}

struct WatchSearchPage: Decodable, Sendable {
    struct Channel: Decodable, Identifiable, Hashable, Sendable {
        let id: String
        var name: String
        var handle: String?
        var followers: Int64?
        var videoCount: Int64?
        var avatarID: String?

        var valid: Bool {
            YouTubeIdentity.isChannel(id) && !name.isEmpty && name.utf8.count <= 512 &&
                (followers ?? 0) >= 0 && (videoCount ?? 0) >= 0 &&
                (handle.map { $0.hasPrefix("@") && $0.utf8.count <= 360 && !$0.contains("/") } ?? true) &&
                (avatarID == nil || WatchPicture.url(avatarID) != nil)
        }

        var destination: WatchVideo {
            WatchVideo(id: id, title: name, creator: name, handle: handle, channelID: id, avatarID: avatarID)
        }

        func matches(_ term: String, exactly: Bool = false) -> Bool {
            let query = WatchSearchTerm.normalized(term)
            guard !query.isEmpty else { return false }
            return [handle, name].compactMap { $0 }.map(WatchSearchTerm.normalized).contains { value in
                if value == query { return true }
                guard !exactly, query.count >= 3, value.count >= 3 else { return false }
                return value.hasPrefix(query) || query.hasPrefix(value)
            }
        }

        static func matching(_ term: String, channels: [Self], videos: [WatchVideo], limit: Int = 3) -> [Self] {
            guard WatchSearchTerm.allowed(term), WatchSearchTerm.normalized(term).count >= 3 else { return [] }
            var used = Set<String>()
            var result = [Self]()
            func add(_ row: Self) {
                guard row.valid, !used.contains(row.id), row.matches(term) else { return }
                used.insert(row.id)
                result.append(row)
            }
            for row in channels { add(row) }
            for item in videos {
                guard let id = item.channelID, !used.contains(id),
                      let name = WatchVideo.safeText(item.creator) ?? WatchVideo.safeText(item.handle) else { continue }
                add(Self(id: id, name: name, handle: item.handle, avatarID: item.avatarID))
            }
            // Preserve YouTube's order for equal matches. Prefer a full handle
            // over a short channel name that happens to start the same way.
            let key = WatchSearchTerm.normalized(term)
            func rank(_ row: Self) -> Int {
                let handle = WatchSearchTerm.normalized(row.handle ?? "")
                let name = WatchSearchTerm.normalized(row.name)
                if handle == key { return 0 }
                if name == key { return 1 }
                return handle.hasPrefix(key) || name.hasPrefix(key) ? 2 : 3
            }
            return Array(result.sorted { rank($0) < rank($1) }.prefix(limit))
        }
    }

    var videos = [WatchVideo]()
    var channels = [Channel]()
    var playlists = [WatchCreatorPage.Playlist]()
    var valid: Bool {
        videos.count <= 40 && videos.allSatisfy(\.valid) && channels.count <= 20 &&
            channels.allSatisfy(\.valid) && playlists.count <= 20 && playlists.allSatisfy {
                WatchCreatorPage.validList($0.id) && !$0.title.isEmpty && $0.title.utf8.count <= 512 &&
                    ($0.count ?? 0) >= 0 && ($0.cover.map(YouTubeIdentity.isVideo) ?? true)
            }
    }
    var count: Int { videos.count + channels.count + playlists.count }
}

enum WatchSearchTerm {
    static func normalized(_ term: String) -> String {
        term.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { $0.isLetter || $0.isNumber }
    }

    static func relevant(_ prediction: String, to query: String) -> Bool {
        let needle = normalized(query)
        guard needle.count >= 3 else { return true }
        let candidate = normalized(prediction)
        return candidate.contains(needle) || (candidate.count >= 4 && needle.hasPrefix(candidate))
    }

    // Never turn a pasted URL, callback or transport header into keystroke suggestions or history.
    static func allowed(_ text: String) -> Bool {
        guard !text.isEmpty, text.utf8.count <= 300, text.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        let lower = text.lowercased()
        return !["://", "www.", "http:", "https:", "youtu.be", "youtube.", "authorization:", "bearer ",
                 "cookie:", "token=", "signature=", "googlevideo.", "?v=", "access_token", "refresh_token"].contains(where: lower.contains)
    }

    static func choices(history: [String], predictions: [String], query: String) -> [String] {
        var seen = Set<String>()
        let matching = history.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }
        let filtered = predictions.filter { relevant($0, to: query) }
        return Array((matching.prefix(query.isEmpty ? 20 : 4) + filtered).filter {
            allowed($0) && seen.insert($0.lowercased()).inserted
        }.prefix(query.isEmpty ? 20 : 12))
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 4
        return URLSession(configuration: config)
    }()

    static func predict(_ query: String) async throws -> [String] {
        guard allowed(query), !query.contains("/"), !query.contains("=") else { return [] }
        var url = URLComponents(string: "https://suggestqueries.google.com/complete/search")
        url?.queryItems = [.init(name: "client", value: "firefox"), .init(name: "ds", value: "yt"), .init(name: "q", value: query)]
        guard let address = url?.url else { return [] }
        let (data, response) = try await session.data(from: address)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 65536,
              let root = try? JSONSerialization.jsonObject(with: data) as? [Any], root.count >= 2,
              let values = root[1] as? [String] else { return [] }
        return Array(values.filter(allowed).prefix(12))
    }
}
