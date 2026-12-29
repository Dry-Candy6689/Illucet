import Foundation

enum WatchCreatorTab: String, CaseIterable, Decodable, Sendable {
    case home, videos, shorts, playlists, posts, about, playlist
    var label: String { rawValue.capitalized }
    var sorts: [WatchCreatorSort] {
        switch self {
        case .videos, .shorts: [.latest, .popular, .oldest]
        case .playlists: [.latest, .updated]
        default: []
        }
    }
}

enum WatchCreatorSort: String, Decodable, Sendable {
    case latest, popular, oldest, updated
    var label: String { self == .updated ? "Recently updated" : rawValue.capitalized }
}

/// Public channel metadata lives only on the current page. The app rebuilds
/// artwork and share URLs from identifiers, never from extractor commands.
struct WatchCreatorPage: Decodable, Sendable {
    struct Profile: Decodable, Sendable {
        var name: String?
        var handle: String?
        var verified = false
        var followers: Int64?
        var videoCount: Int64?
        var description: String?
        var linkLabel: String?
        var avatarID: String?
        var bannerID: String?
        var tabs: [WatchCreatorTab]
    }
    struct Playlist: Decodable, Identifiable, Sendable, Equatable {
        let id: String
        let title: String
        var cover: String?
        var count: Int64?
        var url: URL? { URL(string: "https://www.youtube.com/playlist?list=\(id)") }
    }
    /// Position in the creator's Home tab, measured in displayed videos.
    struct ChannelShelf: Decodable, Identifiable, Sendable {
        let title: String?
        var after: Int
        let channels: [WatchSearchPage.Channel]
        var id: String { channels.first?.id ?? "" }
    }

    struct Post: Decodable, Identifiable, Sendable {
        let id: String
        let text: String
        var age: String?
        var likes: Int64?
        var comments: Int64?
        var choices: [String] = []
        var votes: String?
        var images: [String] = []
        var video: String?
        var url: URL? { URL(string: "https://www.youtube.com/post/\(id)") }
    }
    struct About: Decodable, Sendable {
        struct Site: Decodable, Sendable {
            let name: String
            let address: URL
            var valid: Bool {
                !name.isEmpty && name.utf8.count <= 180 && address.absoluteString.utf8.count <= 512 &&
                address.scheme == "https" && address.host?.wholeMatch(of: /(?:[a-z0-9\-]{1,63}\.)+[a-z]{2,32}/) != nil &&
                address.user == nil && address.password == nil &&
                address.port == nil && address.query == nil && address.fragment == nil
            }
        }
        var description: String?
        var country: String?
        var joined: String?
        var views: Int64?
        var links: [Site] = []
    }

    let channel: String
    let tab: WatchCreatorTab
    var sort: WatchCreatorSort
    var playlist: String?
    var profile: Profile?
    var items: [WatchVideo] = []
    var shelves: [String: String] = [:]
    var featuredChannels: [ChannelShelf]?
    var playlists: [Playlist]?
    var posts: [Post]?
    var about: About?
    var more = false

    static func art(_ id: String?, width: Int) -> URL? {
        guard let id, WatchPicture.url(id) != nil, (64...2048).contains(width) else { return nil }
        return URL(string: "https://yt3.googleusercontent.com/\(id)=w\(width)")
    }

    static func validList(_ id: String) -> Bool {
        id.wholeMatch(of: /PL[a-zA-Z0-9_\-]{8,94}/) != nil
    }

    func valid(for owner: String, section: WatchCreatorTab, order: WatchCreatorSort, list: String?) -> Bool {
        guard YouTubeIdentity.isChannel(owner), owner == channel, tab == section, order == sort,
              order == .latest || section.sorts.contains(order),
              playlist == list, (tab == .playlist) == (list != nil), list.map(Self.validList) ?? true,
              items.count <= 36, items.allSatisfy(\.valid), Set(items.map(\.id)).count == items.count,
              (tab == .home || shelves.isEmpty), Set(shelves.keys).isSubset(of: items.map(\.id)),
              shelves.values.allSatisfy({ $0.utf8.count <= 140 }),
              !more || [.videos, .shorts, .playlist].contains(tab) else { return false }
        if section == .videos || section == .shorts {
            guard items.allSatisfy({ $0.channelID == owner && $0.isShort == (section == .shorts) }) else { return false }
        }
        if let featuredChannels {
            guard tab == .home, featuredChannels.count <= 12 else { return false }
            var seen = Set([owner])
            var previous = 0
            for shelf in featuredChannels {
                guard (previous...items.count).contains(shelf.after), (shelf.title?.utf8.count ?? 0) <= 400,
                      !shelf.channels.isEmpty, shelf.channels.count <= 48,
                      shelf.channels.allSatisfy({ $0.valid && seen.insert($0.id).inserted }),
                      seen.count - 1 <= 48 else { return false }
                previous = shelf.after
            }
        }
        if let profile {
            guard profile.tabs.count <= 5, Set(profile.tabs).count == profile.tabs.count,
                  !profile.tabs.contains(.about), !profile.tabs.contains(.playlist),
                  (profile.name?.utf8.count ?? 0) <= 512, (profile.description?.utf8.count ?? 0) <= 6000,
                  profile.handle.map({ $0.hasPrefix("@") && !$0.contains("/") && $0.utf8.count <= 300 }) ?? true,
                  (profile.linkLabel?.utf8.count ?? 0) <= 249,
                  (profile.followers ?? 0) >= 0, (profile.videoCount ?? 0) >= 0,
                  [profile.avatarID, profile.bannerID].compactMap({ $0 }).allSatisfy({ WatchPicture.url($0) != nil })
            else { return false }
        }
        if let playlists {
            guard tab == .playlists, playlists.count <= 30, Set(playlists.map(\.id)).count == playlists.count,
                  playlists.allSatisfy({ Self.validList($0.id) && !$0.title.isEmpty && $0.title.utf8.count <= 512 &&
                      ($0.cover.map(YouTubeIdentity.isVideo) ?? true) && ($0.count ?? 0) >= 0 }) else { return false }
        }
        if let posts {
            guard tab == .posts, posts.count <= 12, Set(posts.map(\.id)).count == posts.count else { return false }
            for post in posts {
                guard post.id.wholeMatch(of: /Ug[A-Za-z0-9_\-]{10,98}/) != nil,
                      post.text.utf8.count <= 4000, post.choices.count <= 10, post.images.count <= 8,
                      (post.comments ?? 0) >= 0, (post.likes ?? 0) >= 0,
                      (post.age?.utf8.count ?? 0) <= 90, (post.votes?.utf8.count ?? 0) <= 80,
                      post.choices.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 300 }),
                      post.images.allSatisfy({ WatchPicture.url($0) != nil }),
                      post.video.map(YouTubeIdentity.isVideo) ?? true else { return false }
            }
        }
        if let about {
            guard tab == .about, about.links.count <= 24, about.links.allSatisfy(\.valid),
                  (about.views ?? 0) >= 0, (about.country?.utf8.count ?? 0) <= 128,
                  (about.joined?.utf8.count ?? 0) <= 128, (about.description?.utf8.count ?? 0) <= 8000
            else { return false }
        }
        return true
    }
}
