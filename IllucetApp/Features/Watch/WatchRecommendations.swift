import SwiftUI

/// Related videos are public search results ranked on this device. The creator
/// filter is only shown when there is a verified channel ID to match.
struct WatchRecommendations: View {
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var model: IllucetAppModel
    @State private var filter = Filter.all
    @Binding var related: [WatchVideo]
    @State private var channel = [WatchVideo]()
    @State private var loading = false
    let video: WatchVideo
    let suggestions: [WatchVideo]
    var sidebar = false
    let resolved: Bool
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
        let inventory = library.recommendations(suggestions + related + channel, excluding: video.id)
        let byCreator = inventory.filter { video.channelID != nil && $0.channelID == video.channelID }
        let relatedIDs = Set(related.map(\.id))
        let rows = switch filter {
        case .all: inventory
        case .creator: byCreator
        case .related: inventory.filter { relatedIDs.contains($0.id) }
        }
        Group {
            if !sidebar && !inventory.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(Filter.allCases, id: \.self) { item in
                            if item == .all || (item == .creator && video.channelID != nil && (!byCreator.isEmpty || guestSearch)) ||
                                (item == .related && inventory.contains(where: { relatedIDs.contains($0.id) })) {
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
            ForEach(rows.prefix(16)) { item in
                card(item, rows: rows)
            }
            if loading && rows.isEmpty {
                ProgressView().frame(maxWidth: .infinity, minHeight: 44)
            } else if rows.isEmpty && filter != .all {
                Button("Show all videos") { filter = .all }
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
        .task(id: resolved ? video.title : nil) {
            guard resolved, guestSearch, related.isEmpty, video.title != "YouTube video" else { return }
            // No authenticated requests or automatic playback in this list.
            loading = true
            let query = String(video.title.prefix(110))
            let results = try? await model.runtime.searchYouTube(query, page: 0)
            guard !Task.isCancelled else { return }
            related = results ?? []
            loading = false
        }
        .task(id: filter) {
            guard filter == .creator, let owner = video.channelID, guestSearch, channel.isEmpty else { return }
            loading = true
            let results = try? await model.runtime.searchYouTube(String(video.byline.prefix(100)), page: 0)
            guard !Task.isCancelled else { loading = false; return }
            channel = (results ?? []).filter { $0.channelID == owner }
            loading = false
        }
    }

    private func card(_ item: WatchVideo, rows: [WatchVideo]) -> some View {
        let record = library.record(item.id)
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
