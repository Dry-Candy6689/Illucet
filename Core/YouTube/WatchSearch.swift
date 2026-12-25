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
    struct Channel: Decodable, Identifiable, Sendable {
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

        func matches(_ term: String, exactly: Bool = false) -> Bool {
            func normalized(_ string: String) -> String {
                string.lowercased().filter { $0.isLetter || $0.isNumber }
            }
            let query = normalized(term)
            return [handle, name].compactMap { $0 }.map(normalized).contains {
                !$0.isEmpty && (query == $0 || (!exactly && $0.count >= 3 && query.contains($0)))
            }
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
        return Array((matching.prefix(query.isEmpty ? 20 : 4) + predictions).filter {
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
