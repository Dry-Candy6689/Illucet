import SwiftUI

struct WatchSearchOptions: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var filters: WatchSearchFilters
    let showShorts: Bool

    var body: some View {
        NavigationStack {
            List {
                ForEach(WatchSearchFilters.Group.allCases, id: \.self) { group in
                    Section {
                        ForEach(group.choices, id: \.id) { option in
                            if showShorts || option.id != "shorts" {
                                let checked = filters.selected(group, option.id)
                                Button {
                                    filters.choose(group, option.id)
                                } label: {
                                    HStack {
                                        Text(option.name)
                                        Spacer()
                                        if checked { Image(systemName: "checkmark").fontWeight(.semibold) }
                                    }.contentShape(Rectangle())
                                }
                                .foregroundStyle(.primary)
                                .accessibilityAddTraits(checked ? [.isSelected] : [])
                                .accessibilityIdentifier("watch.filter.\(group.rawValue).\(option.id)")
                            }
                        }
                    } header: {
                        Text(group.title).font(.headline).foregroundStyle(.primary).textCase(nil)
                    } footer: {
                        if group == .features {
                            Text("Search uses public YouTube results. Personal purchases may be unavailable.")
                        }
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle("Search filters").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back", systemImage: "chevron.left") { dismiss() }
                        .accessibilityIdentifier("watch.applyFilters")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Reset") { filters = .init() }.disabled(!filters.active)
                }
            }
        }
    }
}

struct WatchSuggestions: View {
    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var library: WatchLibrary
    @AppStorage("watch.searchPredictions") private var predictions = true
    @AppStorage("watch.searchHistory") private var history = true
    @State private var suggestions = [String]()
    @State private var completed = ""
    @State private var remoteChannels = [WatchSearchPage.Channel]()
    @State private var channelTerm = ""
    let query: String
    let known: [WatchSearchPage.Channel]
    let openChannel: (WatchVideo) -> Void
    let fixture: Bool
    let choose: (String) -> Void
    let fill: (String) -> Void
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let recent = history ? library.recentSearches : []
        let rows = WatchSearchTerm.choices(history: recent, predictions: predictions && completed == term ? suggestions : [], query: term)
        let matches = !predictions ? [] : known.isEmpty && channelTerm == term ? remoteChannels : known
        VStack(spacing: 0) {
            ForEach(matches.prefix(3)) { channel in
                Button { openChannel(channel.destination) } label: {
                    HStack(spacing: 12) {
                        WatchAvatar(avatarID: channel.avatarID, channelID: channel.id, size: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(channel.name).font(.body.weight(.medium)).lineLimit(1)
                            Text(channel.handle ?? "Channel").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary).padding(.trailing, 14)
                    }.frame(minHeight: 54).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("View channel, \(channel.name)")
                .accessibilityIdentifier("watch.suggestedChannel.\(channel.id)")
            }
            ForEach(rows, id: \.self) { value in
                let previous = recent.contains(value)
                HStack(spacing: 0) {
                    Button { choose(value) } label: {
                        HStack(spacing: 15) {
                            Image(systemName: previous ? "clock.arrow.circlepath" : "magnifyingglass").frame(width: 24)
                            Text(value).lineLimit(1)
                            Spacer()
                        }.frame(minHeight: 48).contentShape(Rectangle())
                    }
                    .accessibilityLabel(previous ? "Recent search, \(value)" : value)
                    .accessibilityIdentifier(previous ? "watch.recentSearch" : "watch.suggestion")
                    if previous {
                        Button { library.forgetSearch(value) } label: {
                            Image(systemName: "xmark").font(.footnote).foregroundStyle(.secondary).frame(width: 44, height: 44)
                        }.accessibilityLabel("Remove \(value) from history")
                    }
                    Button { fill(value) } label: {
                        Image(systemName: "arrow.up.left").frame(width: 44, height: 44)
                    }.accessibilityLabel("Edit \(value)")
                }.buttonStyle(.plain)
            }
            if term.isEmpty && !recent.isEmpty {
                Button("Clear search history", role: .destructive) { library.forgetSearch() }
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .topLeading)
        .padding(.leading, 18).padding(.trailing, 8)
        .task(id: term) {
            let key = term
            guard predictions, WatchSearchTerm.allowed(key) else { return }
            do {
                try await Task.sleep(for: .milliseconds(210))
                let values = fixture ? [key + " videos", key + " shorts"] : try await WatchSearchTerm.predict(key)
                try Task.checkCancellation()
                suggestions = values
                completed = key
            } catch { /* Local matches remain usable when prediction is unavailable. */ }
            // Avoid a second request for every keystroke. A loosely typed
            // handle can return unrelated text suggestions and no channel.
            guard !fixture, !Task.isCancelled, known.isEmpty, !key.contains("/"), !key.contains("="),
                  WatchSearchTerm.normalized(key).count >= 5,
                  key.split(whereSeparator: { $0.isWhitespace }).count <= 3,
                  key.hasPrefix("@") || completed != key || !suggestions.contains(where: { WatchSearchTerm.relevant($0, to: key) }) else { return }
            do {
                try await Task.sleep(for: .milliseconds(340))
                var filters = WatchSearchFilters()
                filters.choose(.type, "channels")
                let page = try await model.runtime.watchResults(key, filters: filters, page: 0)
                try Task.checkCancellation()
                remoteChannels = WatchSearchPage.Channel.matching(key, channels: page.channels, videos: [])
                channelTerm = key
            } catch { /* Keep the local matches. */ }
        }
    }
}

struct WatchSearchResults: View {
    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var actions: WatchActions
    @EnvironmentObject private var navigation: WatchPresentation
    @ObservedObject var browser: WatchBrowser
    let rows: [WatchVideo]
    let request: WatchBrowseRequest
    let width: CGFloat
    let open: (WatchSelection) -> Void
    @State private var playlist: WatchCreatorPage.Playlist?

    private var fixture: Bool { model.fixtureMode && !WatchBrowser.liveSearch && !WatchBrowser.liveSample }
    private var wide: Bool { width >= 660 }
    private var imageWidth: CGFloat { min(432, max(116, width * (wide ? 0.335 : 0.41))) }
    private var creator: WatchSearchPage.Channel? {
        guard request.filters.kind == nil else { return nil }
        return browser.searchPage.channels.first { $0.matches(request.search) } ?? browser.searchPage.channels.first
    }

    var body: some View {
        let clips = rows.filter(\.identifiedShort)
        let latestIDs = Set(browser.latest.map(\.id))
        let films = rows.filter { !$0.identifiedShort && !latestIDs.contains($0.id) }
        let shelfIndex = browser.latest.isEmpty ? min(2, films.count) : 0
        LazyVStack(alignment: .leading, spacing: 16) {
            if let creator {
                channel(creator, featured: true)
            }
            if request.filters.kind == "channels" {
                ForEach(browser.searchPage.channels) { channel($0, featured: false) }
            }
            ForEach(films.prefix(shelfIndex)) { movie($0) }
            if !clips.isEmpty {
                if films.isEmpty && browser.latest.isEmpty {
                    let columns = max(2, min(6, Int(width / 178)))
                    let tile = max(100, (width - 24 - CGFloat(columns - 1) * 6) / CGFloat(columns))
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 8) {
                        ForEach(clips) { clip in
                            WatchShortTile(video: clip, fixture: fixture, tablet: true) { play($0) }
                                .frame(height: tile * 5 / 3)
                        }
                    }.padding(.horizontal, 12)
                } else {
                    let available = max(140, width - 32)
                    let desired = min(CGFloat(clips.count), max(2.2, floor(width / 192) + 0.1))
                    let tile = min(252, (available + 12) / desired - 12)
                    WatchShortGrid(tabletTileWidth: tile, entries: clips, fixture: fixture, open: play)
                }
            }
            ForEach(films.dropFirst(shelfIndex)) { movie($0) }
            ForEach(browser.searchPage.playlists) { list in
                Button { playlist = list } label: {
                    HStack(spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9).fill(.secondary.opacity(0.15))
                            if let cover = list.cover {
                                WatchArtwork(video: .init(id: cover, title: list.title), fixture: fixture)
                            }
                            Image(systemName: "list.bullet.rectangle").font(.title2).padding(10)
                                .background(.black.opacity(0.65), in: Circle()).foregroundStyle(.white)
                        }.frame(width: imageWidth, height: imageWidth * 9 / 16).clipShape(.rect(cornerRadius: 9))
                        VStack(alignment: .leading, spacing: 8) {
                            Text(list.title).font(.headline).lineLimit(3)
                            Text(list.count.map { "Playlist · \($0) videos" } ?? "Playlist").font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).padding(.horizontal, 16)
            }
        }
        .sheet(item: $playlist) { list in
            WatchSearchPlaylist(list: list) { selection in playlist = nil; open(selection) }
        }
    }

    private func play(_ video: WatchVideo) {
        open(.init(video: video, collection: rows))
    }

    private func channel(_ info: WatchSearchPage.Channel, featured: Bool) -> some View {
        // This target carries a channel identity only. It is never playable.
        let target = info.destination
        let stats = [info.followers.map { "\(WatchFormat.compact($0)) subscribers" },
                     info.videoCount.map { "\(WatchFormat.compact($0)) videos" }].compactMap { $0 }.joined(separator: " · ")
        let expanded = featured && info.matches(request.search, exactly: true)
        return VStack(alignment: .leading, spacing: 15) {
            Button { navigation.showChannel(target) } label: {
                HStack(spacing: 16) {
                    WatchAvatar(avatarID: info.avatarID, channelID: info.id, size: wide ? 76 : 60)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(info.name).font(wide ? .title2.bold() : .headline).lineLimit(2)
                        if let handle = info.handle { Text(handle).font(.subheadline).foregroundStyle(.secondary) }
                        if !stats.isEmpty { Text(stats).font(.footnote).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    if !featured { Image(systemName: "chevron.right").foregroundStyle(.secondary) }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).multilineTextAlignment(.leading)
                .accessibilityIdentifier("watch.resultChannel.\(info.id)")
            if featured {
                HStack(spacing: 12) {
                    WatchSubscribeButton(video: target, wide: expanded)
                    Button { navigation.showChannel(target) } label: {
                        Text("View Channel").font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 18).frame(maxWidth: expanded ? .infinity : nil, minHeight: 42)
                            .overlay(Capsule().stroke(.secondary))
                    }.buttonStyle(.plain).accessibilityIdentifier("watch.viewResultChannel")
                }.task(id: info.id) { await actions.loadSubscription(info.id, model: model) }
                if !browser.latest.isEmpty {
                    Text("Latest videos").font(.title3.bold()).padding(.top, 10)
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(browser.latest) { video in
                                VStack(alignment: .leading, spacing: 8) {
                                    poster(video, width: min(420, width * (wide ? 0.33 : 0.73)))
                                    HStack(alignment: .top, spacing: 0) {
                                        label(video)
                                        WatchMoreButton(video: video, iconSize: 18).padding(.top, -8)
                                    }
                                }.frame(width: min(420, width * (wide ? 0.33 : 0.73)))
                            }
                        }.scrollTargetLayout()
                    }.scrollIndicators(.hidden).scrollTargetBehavior(.viewAligned)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, featured ? 19 : 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(featured ? Color(red: 0.19, green: 0.38, blue: 0.49).opacity(expanded ? 0.36 : 0.26) : Color.clear)
    }

    private func label(_ video: WatchVideo) -> some View {
        let stats = [video.creator ?? video.handle, video.viewLabel.map { "\($0) views" },
                     video.ageLabel].compactMap { $0 }.joined(separator: "  ·  ")
        return Button { play(video) } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(video.title).font(wide ? .headline : .subheadline.weight(.semibold)).lineLimit(3)
                Text(stats).font(.footnote).lineLimit(2).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).multilineTextAlignment(.leading)
            .accessibilityIdentifier("watch.video.\(video.id)")
    }

    private func poster(_ video: WatchVideo, width: CGFloat) -> some View {
        let record = library.playbackRecord(video.id)
        return Button { play(video) } label: {
            WatchArtwork(video: video, fixture: fixture)
                .frame(width: width, height: width * 9 / 16)
                .overlay(alignment: .bottomTrailing) {
                    if let duration = video.duration, duration > 0 {
                        Text(WatchTimeline.timeLabel(duration)).font(.caption.weight(.semibold)).monospacedDigit()
                            .padding(.horizontal, 7).padding(.vertical, 4).foregroundStyle(.white)
                            .background(.black.opacity(0.78), in: .capsule).padding(7)
                    }
                }
                .overlay(alignment: .bottom) {
                    WatchSavedProgress(seconds: record?.seconds, duration: record?.video.duration ?? video.duration,
                                       color: library.playback.seek.color.watchColor)
                }.clipShape(.rect(cornerRadius: 9)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("Play \(video.title)").accessibilityValue(record?.positionLabel ?? "")
            .accessibilityIdentifier("watch.poster.\(video.id)")
    }

    private func movie(_ video: WatchVideo) -> some View {
        VStack(spacing: 16) {
            HStack(alignment: .top, spacing: wide ? 16 : 8) {
                poster(video, width: imageWidth)
                VStack(alignment: .leading, spacing: 12) {
                    label(video)
                    if wide { WatchChannelButton(video: video, size: 38) }
                }.padding(.top, wide ? 8 : 0)
                WatchMoreButton(video: video, iconSize: 18).padding(.top, -8)
            }.padding(.leading, wide ? 16 : 10).padding(.trailing, 6)
            Divider()
        }
    }
}

private struct WatchSearchPlaylist: View {
    @EnvironmentObject private var model: IllucetAppModel
    @Environment(\.dismiss) private var dismiss
    let list: WatchCreatorPage.Playlist
    let open: (WatchSelection) -> Void
    @State private var videos = [WatchVideo]()
    @State private var page = 0
    @State private var more = true
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            List {
                ForEach(videos) { item in
                    Button { open(.init(video: item, collection: videos, isPlaylist: true)) } label: {
                        HStack {
                            WatchArtwork(video: item, fixture: model.fixtureMode).frame(width: 124, height: 70).clipShape(.rect(cornerRadius: 7))
                            Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(3)
                        }
                    }.buttonStyle(.plain)
                }
                if failed {
                    Button("Try again") { failed = false; attempt += 1 }
                } else if more {
                    ProgressView().task(id: [page, attempt]) {
                        do {
                            let batch = try await model.runtime.watchSearchPlaylist(list.id, page: page)
                            try Task.checkCancellation()
                            let items = WatchVideo.unique(videos + batch, showShorts: true)
                            more = page < 4 && !batch.isEmpty && items.count > videos.count
                            videos = items
                            page += 1
                        } catch { if !Task.isCancelled { failed = true } }
                    }
                } else if videos.isEmpty { Text("No public videos available") }
            }.navigationTitle(list.title).navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { dismiss() } }
        }
    }
}
