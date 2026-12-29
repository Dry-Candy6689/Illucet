import AVFoundation
import SwiftUI

/// Keep the same movie and its audio session while browsing a channel.
@MainActor
final class WatchPresentation: ObservableObject {
    @Published private(set) var channel: WatchVideo?
    @Published private(set) var post: String?
    @Published var linkedChannels: [WatchSearchPage.Channel] = []
    @Published var channelInFront = false
    @Published var hidesBar = false
    @Published var canMinimize = false
    let playback: WatchPlaybackBuffer

    init(playback: WatchPlaybackBuffer = WatchPlaybackBuffer()) {
        self.playback = playback
    }
    private var preview: (id: String, source: WatchStream, until: ContinuousClock.Instant)?
    private weak var activeShort: YouTubePlayback?

    func activateShort(_ player: YouTubePlayback) {
        guard activeShort !== player else { return }
        activeShort?.retireShort()
        activeShort = player
    }

    func silenceShort() {
        playback.cancelLanding()
        activeShort?.retireShort()
        activeShort = nil
    }

    private weak var previewOwner: YouTubePlayback?
    private var handedOffPlayer: AVPlayer?
    private var handedOffCaptions: Bool?

    /// A tap on a playing preview can immediately open that exact rendition.
    /// One in-memory handoff only. Selections and history never carry URLs.
    func stagePreview(_ source: WatchStream, for id: String, owner: YouTubePlayback? = nil, now: ContinuousClock.Instant = .now) {
        clearPreview()
        guard source.valid(for: id) else { return }
        previewOwner = owner
        preview = (id, source, now.advanced(by: .seconds(45)))
    }

    /// Claim synchronously at tap time, before SwiftUI cancels the preview task.
    @discardableResult
    func claimPreview(for id: String) -> Bool {
        guard let preview, preview.id == id else { clearPreview(); return false }
        let elapsed = previewOwner?.previewSeconds ?? 0
        handedOffCaptions = previewOwner?.manualCaptions
        handedOffPlayer = previewOwner?.detachPreview(matching: preview.source)
        previewOwner = nil
        // An active preview can outlive its original 45-second handoff window.
        if handedOffPlayer != nil {
            self.preview = (id, preview.source, .now.advanced(by: .seconds(45)))
        } else if preview.until <= .now { clearPreview() }
        return elapsed >= 10
    }

    func takePreview(for id: String, now: ContinuousClock.Instant = .now) -> (source: WatchStream, player: AVPlayer?, manualCaptions: Bool?)? {
        defer { clearPreview() }
        guard let preview, preview.id == id, preview.until > now else { return nil }
        return (preview.source, handedOffPlayer, handedOffCaptions)
    }

    func clearPreview() {
        preview = nil
        previewOwner = nil
        handedOffPlayer = nil
        handedOffCaptions = nil
    }

    func showChannel(_ video: WatchVideo, post: String? = nil) {
        linkedChannels.removeAll()
        self.post = post
        channel = video
        channelInFront = true
    }

    func followChannel(_ target: WatchSearchPage.Channel) {
        guard channelInFront, target.valid else { return }
        if channel?.channelID == target.id {
            linkedChannels.removeAll()
        } else if let index = linkedChannels.firstIndex(where: { $0.id == target.id }) {
            linkedChannels.removeSubrange((index + 1)...)
        } else {
            linkedChannels.append(target)
        }
    }

    func backFromChannel() {
        if linkedChannels.isEmpty { leaveChannel() }
        else { linkedChannels.removeLast() }
    }

    func returnToChannel() { channelInFront = channel != nil }
    func leaveChannel() { linkedChannels.removeAll(); channel = nil; post = nil; channelInFront = false }
    func clear() { leaveChannel(); clearPreview(); playback.clear(); canMinimize = false; hidesBar = false }
}

struct WatchChannelButton: View {
    @EnvironmentObject private var navigation: WatchPresentation
    let video: WatchVideo
    var size: CGFloat = 36

    var body: some View {
        Button { navigation.showChannel(video) } label: {
            WatchAvatar(avatarID: video.avatarID, source: video.channelPicture, channelID: video.channelID, size: size)
                .frame(width: max(size, 44), height: max(size, 44)).contentShape(Rectangle())
        }
        .accessibilityLabel("View channel, \(video.byline)")
        .accessibilityIdentifier("watch.channel.\(video.id)")
        .buttonStyle(.plain)
    }
}

struct WatchChannelView: View {
    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var navigation: WatchPresentation
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var actions: WatchActions
    @Environment(\.colorScheme) private var scheme
    @AppStorage("watch.showShorts") private var showShorts = true
    @State var video: WatchVideo
    let play: (WatchSelection) -> Void
    let close: () -> Void
    var openPost: String?
    @State private var section: WatchCreatorTab = .home
    @State private var order: WatchCreatorSort = .latest
    @State private var contents: WatchCreatorPage?
    @State private var profile: WatchCreatorPage.Profile?
    @State private var list: WatchCreatorPage.Playlist?
    @State private var page = 0
    @State private var loadedRequest: String?
    @State private var loading = false
    @State private var failed = false
    @State private var attempt = 0
    @State private var searching = false
    @State private var search = ""
    @State private var query = ""
    @FocusState private var focus: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var backDrag: CGFloat = 0

    private var actualPage: Bool {
        if !model.fixtureMode { return true }
        #if DEBUG
        if WatchBrowser.liveFeed, video.id == "YE7VzlLtp-4",
           ProcessInfo.processInfo.environment["ILLUCET_CHANNEL_LIVE"] == "1" { return true }
        if ProcessInfo.processInfo.environment["ILLUCET_CHANNEL_PAGES_LIVE"] == "1",
           let owner = video.channelID,
           ["UCHnyfMqiRRG1u-2MsSQLbXA", "UCBJycsmduvYEL83R_U4JriQ", "UCG7J20LhUeLl6y_Emi7OJrA"].contains(owner) { return true }
        #endif
        return false
    }

    private var channelURL: URL? {
        guard let id = video.channelID, YouTubeIdentity.isChannel(id) else { return nil }
        return URL(string: "https://www.youtube.com/channel/\(id)")
    }

    private var hasHeader: Bool { !searching && section != .about && section != .playlist }
    private var title: String { profile?.name ?? video.creator ?? video.byline }
    private var tabs: [WatchCreatorTab] {
        let available = profile?.tabs ?? []
        let all: [WatchCreatorTab] = available.isEmpty ? [.home, .videos, .shorts] : available
        return all.filter { $0 != .shorts || showShorts }
    }
    private var taskID: String { "\(section.rawValue)-\(order.rawValue)-\(page)-\(attempt)-\(query)-\(list?.id ?? "")" }
    private var uploads: [WatchVideo] { contents?.items ?? [] }
    private var featuredIDs: [String] { contents?.featuredChannels?.flatMap { $0.channels.map(\.id) } ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        Color.clear.frame(height: 0).id("top")
                        if hasHeader {
                            channelHeader
                            tabStrip
                            if !section.sorts.isEmpty { filters }
                        }
                        if section == .playlist, let list {
                            Text(list.title).font(.title.bold()).padding(.horizontal, 16).padding(.vertical, 10)
                        }
                        if let contents { rows(contents) }
                        footer
                    }
                    .frame(maxWidth: 760).frame(maxWidth: .infinity)
                    .padding(.bottom, 108)
                }
                .scrollDismissesKeyboard(.interactively)
                .accessibilityIdentifier("watch.channelPage")
                .onAppear { if openPost != nil { section = .posts } }
                .onChange(of: contents?.posts?.map(\.id)) { _, ids in
                    if let openPost, ids?.contains(openPost) == true { proxy.scrollTo(openPost, anchor: .top) }
                }
                .onChange(of: section) { _, _ in proxy.scrollTo("top", anchor: .top) }
                .onChange(of: searching) { _, _ in proxy.scrollTo("top", anchor: .top) }
            }
        }
        .background((scheme == .dark ? Color(white: 0.058) : Color.white).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden()
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape, back)
        .contentShape(Rectangle())
        .gesture(WatchPageBackSwipe(translation: $backDrag, reduceMotion: reduceMotion, allowLeft: false, close: back))
        .offset(x: reduceMotion ? 0 : backDrag)
        .onChange(of: showShorts) { _, shown in if !shown && section == .shorts { show(.videos) } }
        .task(id: taskID) { await load() }
        .task(id: (video.channelID ?? "") + (model.watchAccount.channel?.id ?? "")) {
            if let owner = video.channelID { await actions.loadSubscription(owner, model: model) }
        }
        .task(id: [model.watchAccount.channel?.id ?? ""] + featuredIDs) {
            let state = library.engagement
            guard !featuredIDs.isEmpty, state.directory == nil || state.directory?.next != nil || state.directoryNeedsRefresh
            else { return }
            await actions.loadSubscriptions(featuredIDs.filter { state.subscriptions[$0] == nil }, model: model)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 2) {
            Button(action: back) {
                Image(systemName: "chevron.backward").font(.title3.weight(.semibold)).frame(width: 44, height: 44)
            }.accessibilityIdentifier("watch.channelClose").accessibilityLabel("Back")
            if searching {
                TextField("Search this channel", text: $search).focused($focus).submitLabel(.search)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onSubmit { submit() }.accessibilityIdentifier("watch.channelSearchField")
                    .padding(.horizontal, 14).frame(height: 38)
                    .background(.primary.opacity(0.09), in: Capsule())
            } else {
                if !hasHeader { Text(title).font(.title3.bold()).lineLimit(1) }
                Spacer(minLength: 0)
            }
            Button {
                if searching { submit() } else { searching = true; focus = true }
            } label: {
                WatchGlyph.search.sized(25).frame(width: 44, height: 44)
            }.accessibilityLabel("Search channel").accessibilityIdentifier("watch.channelSearch")
            Menu {
                if let channelURL {
                    ShareLink(item: channelURL) { Label("Share channel", systemImage: "square.and.arrow.up") }
                    Link(destination: channelURL) { Label("Open on YouTube", systemImage: "arrow.up.right") }
                }
                Button("About this channel", systemImage: "info.circle") { show(.about) }
                if video.channelID != nil {
                    Button("Don’t recommend channel", systemImage: "minus.circle") {
                        actions.hideChannel(video, model: model)
                    }
                }
                Button("Refresh", systemImage: "arrow.clockwise") { reset() }
            } label: {
                Image(systemName: "ellipsis").rotationEffect(.degrees(90)).font(.title3.weight(.bold))
                    .frame(width: 44, height: 44)
            }.accessibilityLabel("Channel options")
        }
        .frame(height: 52).padding(.horizontal, 2).buttonStyle(.plain)
    }

    private var channelHeader: some View {
        VStack(alignment: .leading, spacing: 13) {
            if let url = WatchCreatorPage.art(profile?.bannerID, width: 1600) {
                Color.primary.opacity(0.06).aspectRatio(3.62, contentMode: .fit)
                    .overlay {
                        GeometryReader { geometry in
                            AsyncImage(url: url) { phase in
                                if let image = phase.image {
                                    image.resizable().scaledToFill().frame(width: geometry.size.width, height: geometry.size.height)
                                }
                            }
                        }
                    }.clipShape(.rect(cornerRadius: 10)).accessibilityHidden(true)
            }
            HStack(spacing: 13) {
                WatchAvatar(avatarID: video.avatarID,
                            source: WatchCreatorPage.art(video.avatarID, width: 224) ?? video.channelPicture, channelID: video.channelID, size: 73)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 7) {
                        Text(title).font(.title.bold()).lineLimit(2).minimumScaleFactor(0.83)
                            .accessibilityIdentifier("watch.channelName")
                        if profile?.verified == true {
                            Image(systemName: "checkmark.circle.fill").accessibilityLabel("Verified")
                        }
                    }
                    HStack(spacing: 8) {
                        if let handle = video.handle { Text(handle).foregroundStyle(.primary) }
                        if let followers = profile?.followers {
                            Label(WatchFormat.compact(followers), systemImage: "person.2")
                                .accessibilityLabel("\(followers) subscribers")
                        }
                        if let count = profile?.videoCount {
                            Label(WatchFormat.compact(count), systemImage: "play.rectangle")
                                .accessibilityLabel("\(count) videos")
                        }
                    }.font(.footnote).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(.secondary)
                }
            }
            if let description = profile?.description, !description.isEmpty {
                Button { show(.about) } label: {
                    HStack(alignment: .bottom, spacing: 2) {
                        Text(verbatim: description).foregroundStyle(.secondary).lineLimit(2)
                            .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                        Text("more").fontWeight(.semibold)
                    }.font(.subheadline).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("watch.channelMore")
            }
            if let label = profile?.linkLabel {
                Button { show(.about) } label: {
                    Label(label, systemImage: "link").font(.subheadline.weight(.semibold)).lineLimit(1)
                }.buttonStyle(.plain).accessibilityIdentifier("watch.channelLinks")
            }
            WatchSubscribeButton(video: video, wide: true)
        }
        .padding(.horizontal, 16).padding(.bottom, 9)
    }

    private var tabStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 25) {
                    ForEach(tabs, id: \.self) { item in
                        Button { show(item) } label: {
                            Text(item.label).font(.body.weight(.medium)).lineLimit(1)
                                .foregroundStyle(section == item ? .primary : .secondary).frame(height: 46)
                                .overlay(alignment: .bottom) {
                                    if item == section { Capsule().frame(height: 2.5) }
                                }
                        }
                        .buttonStyle(.plain).id(item)
                        .accessibilityAddTraits(item == section ? .isSelected : [])
                        .accessibilityIdentifier("watch.channelTab.\(item.rawValue)")
                    }
                }.padding(.horizontal, 15)
            }.scrollIndicators(.hidden)
            .overlay(alignment: .bottom) { Divider() }
            .onChange(of: section) { _, new in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(new, anchor: .center) }
            }
        }
    }

    private var filters: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(section.sorts, id: \.self) { value in
                    Button { order = value; reset() } label: {
                        Text(value.label).font(.subheadline.weight(.semibold)).lineLimit(1)
                            .padding(.horizontal, 13).frame(minHeight: 33)
                            .foregroundStyle(order == value ? Color(uiColor: .systemBackground) : Color.primary)
                            .background(order == value ? Color.primary : .primary.opacity(0.10), in: .rect(cornerRadius: 9))
                    }.buttonStyle(.plain).accessibilityAddTraits(order == value ? .isSelected : [])
                        .accessibilityIdentifier("watch.channelSort.\(value.rawValue)")
                }
            }.padding(.horizontal, 16).frame(minHeight: 52)
        }.scrollIndicators(.hidden)
    }

    @ViewBuilder private func rows(_ page: WatchCreatorPage) -> some View {
        switch section {
        case .home:
            featuredChannels(page, after: 0)
            ForEach(Array(uploads.enumerated()), id: \.element.id) { index, item in
                if index > 0, let name = page.shelves[item.id],
                   index == 1 || page.shelves[uploads[index - 1].id] != name {
                    Divider().padding(.vertical, 12)
                    Text(name).font(.title3.bold()).padding(.horizontal, 15).padding(.bottom, 12)
                }
                if index == 0 { featured(item) } else { videoRow(item) }
                featuredChannels(page, after: index + 1)
            }
        case .videos, .playlist:
            ForEach(uploads) { videoRow($0) }
        case .shorts:
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 1), count: 3), spacing: 1) {
                ForEach(uploads) { item in
                    Button { select(item) } label: {
                        Color.black.aspectRatio(0.6, contentMode: .fit)
                            .overlay { WatchArtwork(video: item, fixture: !actualPage) }
                            .overlay(alignment: .bottomLeading) {
                                if let views = item.views {
                                    Text("\(WatchFormat.compact(views)) views").font(.footnote.weight(.medium))
                                        .lineLimit(1).minimumScaleFactor(0.77).foregroundStyle(.white)
                                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                                        .background(LinearGradient(colors: [.clear, .black.opacity(0.76)],
                                                                   startPoint: .top, endPoint: .bottom))
                                }
                            }
                    }.buttonStyle(.plain).accessibilityLabel(item.title)
                        .accessibilityIdentifier("watch.channelShort.\(item.id)")
                        .overlay(alignment: .topTrailing) {
                            WatchMoreButton(video: item, iconSize: 18)
                                .foregroundStyle(.white).shadow(color: .black, radius: 3)
                        }
                }
            }
        case .playlists:
            ForEach(page.playlists ?? []) { playlistRow($0) }
        case .posts:
            ForEach(page.posts ?? []) { post in
                WatchChannelPost(post: post, author: video) { item in
                    play(.init(video: item, collection: []))
                }
                Divider()
            }
        case .about:
            WatchChannelAbout(title: title, profile: profile, about: page.about, url: channelURL)
        }
    }

    private func featured(_ item: WatchVideo) -> some View {
        VStack(spacing: 10) {
            Button { select(item) } label: {
                WatchHistoryPoster(video: item, fixture: !actualPage, seconds: library.playbackRecord(item.id)?.seconds)
                    .contentShape(Rectangle())
            }.accessibilityLabel(item.title).accessibilityIdentifier("watch.featured.\(item.id)")
            HStack(alignment: .top, spacing: 11) {
                WatchAvatar(avatarID: video.avatarID, source: video.channelPicture, channelID: video.channelID, size: 37)
                Button { select(item) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.title).font(.body.weight(.semibold)).lineLimit(2)
                        stats(item, creator: true)
                    }.frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
                }
                WatchMoreButton(video: item, iconSize: 21).padding(.top, -10)
            }.padding(.leading, 14).padding(.trailing, 4).padding(.bottom, 8)
        }.buttonStyle(.plain)
    }

    private func videoRow(_ item: WatchVideo) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Button { select(item) } label: {
                HStack(alignment: .top, spacing: 12) {
                    WatchHistoryPoster(video: item, fixture: !actualPage, seconds: library.playbackRecord(item.id)?.seconds)
                        .containerRelativeFrame(.horizontal) { width, _ in min(242, width * 0.425) }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.title).font(.body.weight(.medium)).lineLimit(3)
                        stats(item, creator: section == .playlist)
                    }.multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("watch.channelVideo.\(item.id)")
            WatchMoreButton(video: item, iconSize: 20).padding(.top, -10)
        }.padding(.leading, 16).padding(.bottom, 10)
    }

    private func stats(_ item: WatchVideo, creator: Bool = false) -> some View {
        HStack(spacing: 8) {
            if creator { Text(item.creator ?? title) }
            if let views = item.views {
                HStack(spacing: 2) {
                    Image(systemName: "play").font(.caption2).accessibilityHidden(true)
                    Text(WatchFormat.compact(views))
                }.accessibilityElement(children: .ignore).accessibilityLabel("\(views) views")
            }
            if let age = WatchFormat.age(item.publishedAt) { Text(age) }
        }.font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
    }

    private func playlistRow(_ entry: WatchCreatorPage.Playlist) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Button {
                list = entry
                show(.playlist)
            } label: {
                HStack(alignment: .top, spacing: 13) {
                    Color.secondary.opacity(0.15).aspectRatio(16 / 9, contentMode: .fit)
                        .overlay {
                            if let cover = entry.cover {
                                WatchArtwork(video: .init(id: cover, title: entry.title), fixture: !actualPage)
                            } else { Image(systemName: "play.rectangle.on.rectangle") }
                        }
                        .overlay(alignment: .bottomTrailing) {
                            HStack(spacing: 4) {
                                Image(systemName: "text.line.first.and.arrowtriangle.forward")
                                if let count = entry.count { Text(count.formatted()) }
                            }.font(.caption.bold()).foregroundStyle(.white)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(.black.opacity(0.65), in: Capsule()).padding(6)
                        }
                        .clipShape(.rect(cornerRadius: 11))
                        .background {
                            RoundedRectangle(cornerRadius: 11).fill(.primary.opacity(0.32)).padding(.horizontal, 8).offset(y: -5)
                        }
                        .containerRelativeFrame(.horizontal) { width, _ in min(230, width * 0.395) }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.title).lineLimit(2)
                        Text("\(title) · Playlist").font(.subheadline).lineLimit(2).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }.multilineTextAlignment(.leading).contentShape(Rectangle())
            }.accessibilityIdentifier("watch.channelPlaylist.\(entry.id)")
            if let url = entry.url {
                Menu {
                    ShareLink(item: url) { Label("Share playlist", systemImage: "square.and.arrow.up") }
                    Link("Open playlist on YouTube", destination: url)
                } label: { WatchGlyph.more.sized(20).frame(width: 44, height: 44) }
                .accessibilityLabel("Playlist options").padding(.top, -10)
            }
        }.buttonStyle(.plain).padding(.leading, 16).padding(.top, 8).padding(.bottom, 14)
    }

    @ViewBuilder private func featuredChannels(_ page: WatchCreatorPage, after index: Int) -> some View {
        ForEach((page.featuredChannels ?? []).filter { $0.after == index }) { shelf in
            Divider().padding(.vertical, 14)
            Text(shelf.title ?? "Featured channels")
                .font(.title3.bold()).padding(.horizontal, 16).padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)
            ForEach(shelf.channels) { channel in
                featuredChannel(channel)
            }
        }
    }

    private func featuredChannel(_ channel: WatchSearchPage.Channel) -> some View {
        HStack(spacing: 10) {
            Button { navigation.followChannel(channel) } label: {
                HStack(spacing: 12) {
                    WatchAvatar(avatarID: channel.avatarID, channelID: channel.id, size: 60)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(channel.name).font(.body.weight(.medium)).lineLimit(2)
                        if let handle = channel.handle {
                            Text(handle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                        if let count = channel.followers {
                            let value = count.formatted(.number.notation(.compactName).precision(.fractionLength(0...2)))
                            Text(count == 1 ? "1 subscriber" : "\(value) subscribers")
                                .font(.subheadline).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.82)
                        }
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain).multilineTextAlignment(.leading)
            .accessibilityIdentifier("watch.featuredChannel.\(channel.id)")
            WatchSubscribeButton(video: channel.destination, identifier: "watch.featuredSubscribe.\(channel.id)")
                .fixedSize()
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    @ViewBuilder private var footer: some View {
        if loading {
            ProgressView().frame(maxWidth: .infinity, minHeight: 70)
        } else if failed {
            Button("Couldn’t load this page. Try again") { attempt += 1 }
                .frame(maxWidth: .infinity, minHeight: 60).accessibilityIdentifier("watch.retryChannel")
            if let channelURL { Link("Open channel on YouTube", destination: channelURL).frame(maxWidth: .infinity) }
        } else if let data = contents {
            if data.more {
                Button("Show more") { page += 1 }.frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityIdentifier("watch.channelNext")
            } else if uploads.isEmpty && section != .about && (data.posts ?? []).isEmpty &&
                        (data.playlists ?? []).isEmpty && (data.featuredChannels ?? []).isEmpty {
                Text(searching ? "No matching videos" : "Nothing public here yet")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 80)
            }
        }
    }

    private func back() {
        if searching {
            searching = false
            focus = false
            search = ""
            query = ""
            show(.home)
        } else if section == .about { show(.home) }
        else if section == .playlist { show(.playlists) }
        else { close() }
    }

    private func submit() {
        focus = false
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        query = String(text.prefix(60))
        show(.videos)
    }

    private func show(_ target: WatchCreatorTab) {
        if target != .playlist { list = nil }
        if target != .videos { query = ""; searching = false; search = "" }
        section = target
        order = .latest
        reset()
    }

    private func reset() {
        contents = nil
        page = 0
        attempt += 1
    }

    private func select(_ item: WatchVideo) {
        play(.init(video: item, collection: uploads, isPlaylist: section == .playlist))
    }

    private func load() async {
        let request = taskID
        // Returning from a linked creator should not refresh and move the original shelf.
        if loadedRequest == request, contents != nil { return }
        failed = false
        loading = true
        defer { if request == taskID && !Task.isCancelled { loading = false } }
        if !actualPage {
            #if DEBUG
            profile = .init(name: video.creator, handle: video.handle, description: "Offline channel preview.",
                            tabs: [.home, .videos, .shorts])
            let item = video.identifiedShort == (section == .shorts) || section == .home
            let items = item && video.valid ? [video] : []
            var data = WatchCreatorPage(channel: video.channelID ?? "", tab: section, sort: order, items: items)
            if section == .home, video.id == "YE7VzlLtp-4", ProcessInfo.processInfo.arguments.contains("--ui-featured-channels") {
                data.featuredChannels = [.init(title: "From the studio", after: items.count, channels: [
                    .init(id: "UC" + String(repeating: "A", count: 22), name: "Studio Films",
                          handle: "@StudioFilms", followers: 1_310_000),
                    .init(id: "UC" + String(repeating: "B", count: 22), name: "Behind the scenes")
                ])]
            }
            contents = data
            loadedRequest = request
            #endif
            return
        }
        do {
            if video.channelID == nil {
                let details = try await model.runtime.watchDetails(for: video.id)
                try Task.checkCancellation()
                video = details.enriched(video)
            }
            guard let owner = video.channelID else { throw YouTubeError.unavailable }
            var data: WatchCreatorPage
            if !query.isEmpty {
                let terms = "\(String(video.byline.prefix(42))) \(query)"
                let rows = try await model.runtime.searchYouTube(terms, page: page)
                data = .init(channel: owner, tab: .videos, sort: .latest, items: rows.filter { $0.channelID == owner },
                             more: page < 4 && rows.count >= 18)
            } else {
                do {
                    data = try await model.runtime.watchChannel(owner, tab: section, order: order, page: page, list: list?.id)
                    if section == .home && data.items.isEmpty && (data.featuredChannels ?? []).isEmpty {
                        throw YouTubeError.unavailable
                    }
                } catch where section == .home && !Task.isCancelled {
                    data = try await model.runtime.watchChannel(owner, tab: .videos)
                }
            }
            guard request == taskID, !Task.isCancelled else { return }
            if let details = data.profile {
                profile = details
                video.creator = details.name ?? video.creator
                video.handle = details.handle ?? video.handle
                video.avatarID = details.avatarID ?? video.avatarID
            }
            let fresh = data.items.map { item in
                var result = item
                if result.channelID == owner {
                    result.avatarID = video.avatarID
                    result.channelPicture = video.channelPicture
                }
                return result
            }
            data.items = WatchVideo.unique((page == 0 ? [] : uploads) + fresh, showShorts: showShorts)
            if let groups = data.featuredChannels, data.items.count != fresh.count {
                let visible = Set(data.items.map(\.id))
                data.featuredChannels = groups.map { group in
                    var adjusted = group
                    adjusted.after = fresh.prefix(group.after).filter { visible.contains($0.id) }.count
                    return adjusted
                }
            }
            if section == .home || (page > 0 && data.items.count == uploads.count) { data.more = false }
            contents = data
            loadedRequest = request
        } catch {
            if request == taskID && !Task.isCancelled { failed = true }
        }
    }
}
