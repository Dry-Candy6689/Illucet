import SwiftUI

/// Hold each movie's ordered pages across scrolling and full-screen
/// transitions. The public search adapter supports pages zero through four.
struct WatchSuggestionPages {
    private(set) var all = [WatchVideo]()
    private(set) var related = [WatchVideo]()
    private(set) var next = 0
    private(set) var hasMore = true
    private(set) var owner: String?
    private(set) var usedWatchNext = false
    var searchPage: Int { max(0, next - (usedWatchNext ? 1 : 0)) }

    /// Show an existing public sidebar immediately when it gives us a useful
    /// first screen. Continue with the first page of search at the next scroll.
    mutating func seed(current: WatchVideo, related: [WatchVideo], home: [WatchVideo], following: [WatchVideo],
                       profile: String, feed: WatchFeed) -> Bool {
        guard next == 0, related.count >= 4 else { return false }
        var trial = self
        trial.append(current: current, related: related, discovery: [], home: home, following: following,
                     profile: profile, feed: feed)
        guard trial.all.count >= 6, trial.related.count >= 4 else { return false }
        trial.usedWatchNext = true
        self = trial
        return true
    }

    mutating func append(current: WatchVideo, related hits: [WatchVideo], discovery: [WatchVideo],
                         home: [WatchVideo], following: [WatchVideo], profile: String, feed: WatchFeed) {
        guard hasMore, owner == nil || owner == profile else { return }
        owner = profile
        let associated = WatchVideo.withKnownOwners(hits, from: home + following + [current])
        let page = feed.movieSuggestions(for: current, related: associated, home: home,
                                         discovery: discovery, following: following, after: all)
        let before = related.count
        related = WatchVideo.unique(related + associated, showShorts: false)
        all += page
        next += 1
        hasMore = next < 5 && (!page.isEmpty || related.count > before)
    }
}

struct WatchVisibleSuggestions: PreferenceKey {
    static let defaultValue: [WatchVideo] = []
    static func reduce(value: inout [WatchVideo], nextValue: () -> [WatchVideo]) {
        let rows = nextValue()
        if !rows.isEmpty { value = rows }
    }
}

/// Related uses public watch-next cards and search results. The creator
/// filter is only shown when there is a verified channel ID to match.
struct WatchRecommendations: View {
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var model: IllucetAppModel
    @State private var filter = Filter.all
    @State private var visibleCount = 12
    @State private var onScreenIDs = Set<String>()
    let related: [WatchVideo]
    @State private var channel = [WatchVideo]()
    @State private var loading = false
    let video: WatchVideo
    let suggestions: [WatchVideo]
    var sidebar = false
    let rotation: WatchSuggestionMemory
    let asOf: Date
    let visible: Bool
    let more: Bool
    let loadingPage: Bool
    let loadPage: () -> Void
    let choose: (WatchSelection) -> Void

    private enum Filter: String, CaseIterable { case all, creator, related }
    private var guestSearch: Bool {
        !model.fixtureMode || (WatchBrowser.liveFeed && video.id == "YE7VzlLtp-4")
    }
    private func label(_ item: Filter) -> String {
        switch item {
        case .all: "All"
        case .creator: "From \(video.creator ?? video.byline)"
        case .related: "Related"
        }
    }

    var body: some View {
        let canBrowseCreator = video.channelID != nil && (guestSearch || suggestions.contains { $0.channelID == video.channelID }
            || related.contains { $0.channelID == video.channelID })
        let rows = switch filter {
        case .all: suggestions
        case .creator: library.recommendations(suggestions + related + channel, excluding: video.id,
                                             rotation: rotation, now: asOf).filter { $0.channelID == video.channelID }
        case .related: library.recommendations(related, excluding: video.id, rotation: rotation, now: asOf)
        }
        let displayed = rows.prefix(visibleCount)
        let nearby = visible ? displayed.firstIndex(where: { onScreenIDs.contains($0.id) }) : nil
        let local = rows.count > displayed.count
        let canExtend = local || (more && filter != .creator)
        let threshold = displayed.suffix(4).first?.id
        let extend = {
            if local { visibleCount = displayed.count + 12 }
            else if !loadingPage { loadPage() }
        }
        Group {
            if !suggestions.isEmpty || !related.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(Filter.allCases, id: \.self) { item in
                            if item == .all || (item == .creator && canBrowseCreator) ||
                                (item == .related && !related.isEmpty) {
                                Button { filter = item } label: {
                                    Text(label(item)).lineLimit(1).font(.subheadline.weight(.semibold))
                                        .padding(.horizontal, 14).padding(.vertical, 8)
                                        .foregroundStyle(filter == item ? Color(uiColor: .systemBackground) : .primary)
                                        .background(filter == item ? Color.primary : Color.primary.opacity(0.12),
                                                    in: RoundedRectangle(cornerRadius: 10))
                                }
                                .buttonStyle(.plain).accessibilityAddTraits(filter == item ? .isSelected : [])
                                .accessibilityIdentifier("watch.recommendations.\(item.rawValue)")
                            }
                        }
                    }.padding(.horizontal, 12).frame(minHeight: 44)
                }.scrollIndicators(.hidden)
            }
            ForEach(displayed) { item in
                card(item, rows: rows)
                    .preference(key: WatchVisibleSuggestions.self, value: nearby.flatMap { index in
                        item.id == rows[index].id ? Array(rows[index...].prefix(8)) : nil
                    } ?? [])
                    .modifier(RecommendationImpression(videoID: item.id, enabled: visible && filter == .all))
                    .onScrollVisibilityChange(threshold: 0.1) { onScreen in
                        if onScreen { onScreenIDs.insert(item.id) } else { onScreenIDs.remove(item.id) }
                        guard onScreen, visible, canExtend, item.id == threshold else { return }
                        extend()
                    }
            }
            if canExtend {
                if !local && loadingPage { ProgressView().frame(maxWidth: .infinity, minHeight: 44) }
                else {
                    Button("More videos", action: extend).frame(maxWidth: .infinity, minHeight: 44)
                        .accessibilityIdentifier("watch.moreRecommendations")
                }
            }
            if loading && rows.isEmpty {
                ProgressView().frame(maxWidth: .infinity, minHeight: 44)
            } else if rows.isEmpty && filter != .all {
                Button("Show all videos") { filter = .all }
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
        .task(id: filter) {
            visibleCount = 12
            guard filter == .creator, let owner = video.channelID, guestSearch, channel.isEmpty else { return }
            loading = true
            let results = try? await model.runtime.searchYouTube(String(video.byline.prefix(100)), page: 0)
            guard !Task.isCancelled else { loading = false; return }
            channel = (results ?? []).filter { $0.channelID == owner }
            loading = false
        }
    }

    private func card(_ item: WatchVideo, rows: [WatchVideo]) -> some View {
        let record = library.playbackRecord(item.id)
        return VStack(spacing: 0) {
            Button { choose(.init(video: item, collection: rows)) } label: {
                Color.black.aspectRatio(16 / 9, contentMode: .fit)
                    .overlay { WatchArtwork(video: item, fixture: model.fixtureMode && !WatchBrowser.liveFeed) }
                    .overlay(alignment: .bottomTrailing) {
                        if let duration = item.duration, duration > 0 {
                            Text(WatchTimeline.timeLabel(duration)).font(.footnote.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.white).padding(.horizontal, 7).padding(.vertical, 3)
                                .background(.black.opacity(0.7), in: Capsule()).padding(8)
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        WatchSavedProgress(seconds: record?.seconds, duration: record?.video.duration ?? item.duration,
                                           color: library.playback.seek.color.watchColor)
                    }
            }.clipShape(RoundedRectangle(cornerRadius: sidebar ? 12 : 0))
                .accessibilityLabel(item.title).accessibilityValue(record?.positionLabel ?? "")
                .accessibilityIdentifier("watch.related.\(item.id)")
            HStack(alignment: .top, spacing: 8) {
                WatchChannelButton(video: item, size: 38)
                Button { choose(.init(video: item, collection: rows)) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                            Text(item.title).lineLimit(2).font(.body.weight(.semibold))
                            Text([item.creator ?? item.byline, item.views.map { "\(WatchFormat.compact($0)) views" },
                                  WatchFormat.age(item.publishedAt)].compactMap { $0 }.joined(separator: "  ·  "))
                                .lineLimit(1).font(.footnote).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.multilineTextAlignment(.leading)
                WatchMoreButton(video: item, iconSize: 20).padding(.top, -10)
            }.padding(.leading, sidebar ? 0 : 13).padding(.trailing, sidebar ? 0 : 4).padding(.top, 11).padding(.bottom, 9)
        }.buttonStyle(.plain).contextMenu { WatchMenuItems(video: item) }
    }
}

private struct RecommendationImpression: ViewModifier {
    @EnvironmentObject private var library: WatchLibrary
    @State private var onScreen = false
    let videoID: String
    let enabled: Bool

    func body(content: Content) -> some View {
        content
            .onScrollVisibilityChange(threshold: 0.55) { onScreen = $0 }
            .task(id: onScreen && enabled ? videoID : nil) {
                guard enabled, onScreen else { return }
                let profile = library.profile
                do { try await Task.sleep(for: .milliseconds(1_200)) } catch { return }
                guard !Task.isCancelled else { return }
                library.sawSuggestions([videoID], profile: profile)
            }
    }
}
