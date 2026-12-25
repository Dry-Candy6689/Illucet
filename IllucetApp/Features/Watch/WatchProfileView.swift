import SwiftUI

struct WatchProfilePicture: View {
    @Environment(\.illucetPalette) private var theme
    let channel: YouTubeChannel?
    let profile: WatchChannelProfile?
    var size: CGFloat = 24

    var body: some View {
        if let channel {
            WatchAvatar(name: channel.title, source: profile?.channel.id == channel.id ? profile?.picture : nil, size: size)
        } else {
            Circle()
                .fill(LinearGradient(colors: [theme.foregroundAccent.opacity(0.86), .indigo.opacity(0.70)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    Image(systemName: "person.fill").font(.system(size: size * 0.53)).foregroundStyle(.white)
                }
                .frame(width: size, height: size).accessibilityHidden(true)
        }
    }
}

struct WatchProfileView: View {
    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var actions: WatchActions
    @Environment(\.colorScheme) private var scheme
    @Environment(\.illucetPalette) private var theme
    @AppStorage("watch.remember") private var remember = true
    @ObservedObject var account: YouTubeAuthorization
    let profile: WatchChannelProfile?
    let connect: () -> Void
    let settings: () -> Void
    let search: () -> Void
    let browse: (WatchSection) -> Void
    let offline: () -> Void
    let play: (WatchSelection) -> Void

    @State private var alphabetical = false
    @State private var youtubeLists = [YouTubePlaylist]()
    @State private var likedCover: WatchVideo?
    @State private var accountError: String?
    private var current: WatchChannelProfile? { profile?.channel.id == account.channel?.id ? profile : nil }
    private var fixture: Bool { model.fixtureMode && !WatchBrowser.liveFeed }
    private var lists: [WatchPlaylist] {
        if !alphabetical { return library.playlists }
        return library.playlists.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    private var remoteLists: [YouTubePlaylist] {
        guard let owner = account.channel?.id else { return [] }
        return youtubeLists.filter { $0.valid(for: owner) && $0.id != current?.likes?.id }.sorted {
            if alphabetical { return $0.snippet.title.localizedStandardCompare($1.snippet.title) == .orderedAscending }
            return ($0.snippet.publishedAt ?? "") > ($1.snippet.publishedAt ?? "")
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header.padding(.horizontal, 16).padding(.vertical, 5).frame(maxWidth: 720)
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        VStack(spacing: 16) {
                            identity
                            shortcuts
                        }.padding(.horizontal, 16)
                        Divider()
                        history
                        collection.padding(.horizontal, 16)
                    }
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 10).padding(.bottom, 16)
                }
                .scrollIndicators(.hidden)
            }
            .background {
                ZStack(alignment: .topLeading) {
                    (scheme == .dark ? Color(white: 0.055) : .white)
                    RadialGradient(colors: [theme.accent.opacity(scheme == .dark ? 0.27 : 0.16), .clear],
                                   center: .topLeading, startRadius: 0, endRadius: 395)
                }.ignoresSafeArea()
            }
            .toolbar(.hidden, for: .navigationBar)
            .task(id: account.channel?.id) {
                youtubeLists = []
                accountError = nil
                guard let owner = account.channel?.id else { return }
                do {
                    let page = try await account.playlists(owner: owner, pageToken: nil)
                    var seen = Set<String>()
                    youtubeLists = page.items.filter { seen.insert($0.id).inserted }
                } catch {
                    if !Task.isCancelled { accountError = (error as? YouTubeError ?? .unavailable).localizedDescription }
                }
            }
            .task(id: current?.channel.id) {
                likedCover = nil
                guard let current, let likes = current.likes else { return }
                let page = try? await account.playlistItems(likes, owner: current.channel.id, pageToken: nil, coverOnly: true)
                if !Task.isCancelled, account.channel?.id == current.channel.id { likedCover = page?.items.first }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 2) {
            Button(action: connect) {
                HStack(spacing: 9) {
                    Text("Accounts").font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.8)
                    Image(systemName: "chevron.down").font(.footnote.bold())
                }
                .padding(.horizontal, 17).frame(minHeight: 41).background(.primary.opacity(0.09), in: Capsule())
            }
            .accessibilityIdentifier("watch.accounts")
            Spacer(minLength: 2)
            Button { actions.sheet = .queue } label: { WatchGlyph.queue.frame(width: 44, height: 44) }
                .accessibilityLabel("Play queue").accessibilityIdentifier("watch.profileQueue")
            Button(action: search) { WatchGlyph.search.frame(width: 44, height: 44) }
                .accessibilityLabel("Search").accessibilityIdentifier("watch.profileSearch")
            Button(action: settings) {
                Image(systemName: "gearshape").font(.system(size: 22, weight: .medium)).frame(width: 44, height: 44)
            }.accessibilityLabel("Flow settings").accessibilityIdentifier("watch.settings")
        }
        .buttonStyle(.plain).padding(.trailing, -8)
    }

    private var identity: some View {
        HStack(spacing: 17) {
            WatchProfilePicture(channel: account.channel, profile: current, size: 74)
            VStack(alignment: .leading, spacing: 5) {
                Text(current?.channel.title ?? account.channel?.title ?? "Guest")
                    .font(.title.bold()).lineLimit(2).minimumScaleFactor(0.72)
                Text(current?.handle ?? (account.channel == nil ? "Watching on this device" : "Connected to Flow"))
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    private var shortcuts: some View {
        HStack(spacing: 10) {
            if let channel = account.channel, let url = URL(string: "https://www.youtube.com/channel/" + channel.id) {
                Link(destination: url) { pill("View channel", primary: true) }
                Button { browse(.subscriptions) } label: { pill("Subscriptions") }
            } else {
                Button(action: connect) { pill("Sign in", primary: true) }.accessibilityIdentifier("watch.signIn")
                Button { actions.sheet = .playlists(nil) } label: { pill("My playlists") }
                    .accessibilityIdentifier("watch.profilePlaylists")
            }
        }.buttonStyle(.plain)
    }

    private func pill(_ text: String, primary: Bool = false) -> some View {
        Text(text).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(primary ? theme.actionFill : Color.primary.opacity(0.1), in: Capsule())
            .foregroundStyle(primary ? theme.actionText : .primary)
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 13) {
            NavigationLink {
                WatchHistoryView(play: play, search: search)
            } label: {
                HStack(spacing: 9) {
                    Text("History").font(.title2.bold())
                    Image(systemName: "chevron.right").font(.body.bold()).foregroundStyle(.secondary)
                }.frame(minHeight: 36)
            }.buttonStyle(.plain).padding(.horizontal, 16).accessibilityIdentifier("watch.history")
            if library.history.isEmpty {
                Button {
                    if remember { browse(.discover) } else { settings() }
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "clock.arrow.circlepath").font(.title2).foregroundStyle(theme.foregroundAccent)
                        Text(remember ? "Videos you watch will appear here." : "Watch history is off. Open settings to turn it on.")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                        Spacer()
                    }.padding(16).background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 14))
                }.padding(.horizontal, 16).buttonStyle(.plain)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(library.history.prefix(16)) { record in
                            historyCard(record)
                        }
                    }.scrollTargetLayout()
                }
                .contentMargins(.horizontal, 16, for: .scrollContent)
                .contentMargins(.vertical, 0, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .scrollIndicators(.hidden)
                .accessibilityIdentifier("watch.historyShelf")
            }
        }
    }

    private func historyCard(_ record: WatchRecord) -> some View {
        let video = record.video
        return VStack(alignment: .leading, spacing: 7) {
            Button { playHistory(video) } label: {
                WatchHistoryPoster(record: record, fixture: fixture).frame(width: 158)
            }
            .accessibilityLabel(video.title).accessibilityIdentifier("watch.resume.\(video.id)")
            HStack(alignment: .top, spacing: 1) {
                Button { playHistory(video) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(video.title).font(.subheadline.weight(.medium)).lineLimit(2)
                        Text(video.creator ?? video.byline).foregroundStyle(.secondary).font(.caption).lineLimit(1)
                    }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                }
                WatchMoreButton(video: video).padding(.top, -10).padding(.trailing, -9)
            }
        }.buttonStyle(.plain).frame(width: 158)
    }

    private func playHistory(_ video: WatchVideo) {
        play(.init(video: video, collection: library.history.map(\.video)))
    }

    private var collection: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Library").font(.title2.bold())
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    if library.playlists.count + remoteLists.count > 1 {
                        Menu {
                            Picker("Sort playlists", selection: $alphabetical) {
                                Text("Recents").tag(false)
                                Text("A to Z").tag(true)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(alphabetical ? "A to Z" : "Recents")
                                Image(systemName: "chevron.down").font(.caption.bold())
                            }
                        }
                    }
                    Button("Playlists") { actions.sheet = .playlists(nil) }
                    NavigationLink("Music") { WatchHistoryView(filter: .music, play: play, search: search) }
                    if library.playlists.count + remoteLists.count <= 1 {
                        Button("Queue") { actions.sheet = .queue }
                    }
                }
                .font(.subheadline.bold()).buttonStyle(.bordered).tint(.primary).buttonBorderShape(.roundedRectangle(radius: 10))
            }.scrollIndicators(.hidden).contentMargins(.vertical, 0, for: .scrollContent)
            if let channel = account.channel, let likes = current?.likes {
                NavigationLink {
                    YouTubeListDetail(list: likes, owner: channel, account: account, play: playList)
                } label: {
                    album("Liked videos", subtitle: "Private", icon: "hand.thumbsup", cover: likedCover)
                }
            }
            if let channel = account.channel {
                ForEach(remoteLists.prefix(12)) { item in
                    NavigationLink {
                        YouTubeListDetail(list: item, owner: channel, account: account, play: playList)
                    } label: {
                        album(item.snippet.title, subtitle: item.subtitle, icon: "music.note.list", cover: nil, picture: item.picture)
                    }
                }
                if remoteLists.count > 12 {
                    Button("All playlists") { actions.sheet = .playlists(nil) }.font(.subheadline.bold())
                }
                if let accountError { Text(accountError).font(.footnote).foregroundStyle(.secondary) }
            }
            Button(action: offline) {
                album("Downloads", subtitle: "Available offline", icon: "arrow.down.circle", cover: nil)
            }.accessibilityIdentifier("watch.libraryDownloads")
            NavigationLink {
                List {
                    if library.saved.isEmpty {
                        ContentUnavailableView("No saved videos", systemImage: "bookmark",
                            description: Text("Bookmark a video to find it here."))
                    }
                    ForEach(library.saved) { item in
                        HStack {
                            WatchListRow(video: item) { play(.init(video: item, collection: library.saved)) }
                            Spacer()
                            WatchMoreButton(video: item, iconSize: 18)
                        }.swipeActions {
                            Button("Remove", role: .destructive) { library.toggleSaved(item) }
                        }
                    }
                }
                .navigationTitle("Saved videos")
                .toolbar(.visible, for: .navigationBar)
            } label: {
                album("Saved videos", subtitle: count(library.saved), icon: "bookmark", cover: library.saved.first)
            }.accessibilityIdentifier("watch.savedVideos")
            if !library.queue.isEmpty {
                Button { actions.sheet = .queue } label: {
                    album("Play queue", subtitle: count(library.queue), icon: "text.line.first.and.arrowtriangle.forward",
                          cover: library.queue.first)
                }
            }
            ForEach(lists) { list in
                NavigationLink {
                    WatchLocalList(id: list.id, play: playList)
                } label: {
                    album(list.name, subtitle: count(list.videos), icon: "rectangle.stack", cover: list.videos.first)
                }
            }
        }.buttonStyle(.plain)
    }

    private func playList(_ video: WatchVideo, _ collection: [WatchVideo]) {
        play(.init(video: video, collection: collection, isPlaylist: true))
    }

    private func count(_ videos: [WatchVideo]) -> String {
        (videos.count == 1 ? "1 video" : "\(videos.count) videos") + " · On device"
    }

    private func album(_ name: String, subtitle: String, icon: String, cover: WatchVideo?, picture: URL? = nil) -> some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 12)
                .fill(LinearGradient(colors: [theme.accent.opacity(0.65), .indigo.opacity(0.45), .black.opacity(0.5)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 151, height: 85)
                .background {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(.secondary.opacity(0.55)).padding(.horizontal, 8).offset(y: -6)
                }
                .overlay {
                    if let cover {
                        WatchArtwork(video: cover, fixture: fixture)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    } else if let picture {
                        AsyncImage(url: picture) { image in
                            image.resizable().scaledToFill().frame(width: 151, height: 85)
                        } placeholder: { Color.clear }
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }
                .overlay(alignment: cover == nil && picture == nil ? .center : .bottomTrailing) {
                    Image(systemName: icon).foregroundStyle(.white).font(cover == nil && picture == nil ? .title : .footnote)
                        .padding(6).background(.black.opacity(cover == nil && picture == nil ? 0 : 0.65), in: Capsule()).padding(5)
                }
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.headline).lineLimit(2)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }.multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.secondary)
        }.padding(.top, 6).contentShape(Rectangle())
    }
}
