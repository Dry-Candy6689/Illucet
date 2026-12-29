import SwiftUI

/// Shared poster, elapsed strip and duration for the profile shelf and History.
struct WatchHistoryPoster: View {
    @EnvironmentObject private var library: WatchLibrary
    let video: WatchVideo
    let fixture: Bool
    let seconds: Double?

    init(record: WatchRecord, fixture: Bool) {
        self.init(video: record.video, fixture: fixture, seconds: record.seconds)
    }

    init(video: WatchVideo, fixture: Bool, seconds: Double? = nil) {
        self.video = video
        self.fixture = fixture
        self.seconds = seconds
    }

    var body: some View {
        Color.black.aspectRatio(16 / 9, contentMode: .fit)
            .overlay { WatchArtwork(video: video, fixture: fixture) }
            .overlay(alignment: .bottomTrailing) {
                if video.identifiedShort {
                    WatchShortsIcon(size: 16).padding(5)
                        .background(.black.opacity(0.8), in: Capsule()).padding(6)
                } else if let duration = video.duration, duration > 0 {
                    Text(WatchTimeline.timeLabel(duration)).font(.caption.bold()).monospacedDigit()
                        .padding(.vertical, 3).padding(.horizontal, 7)
                        .background(.black.opacity(0.8), in: Capsule()).padding(6)
                }
            }
            .overlay(alignment: .bottomLeading) {
                WatchSavedProgress(seconds: seconds, duration: video.duration,
                                   color: library.playback.seek.color.watchColor)
            }
            .clipShape(RoundedRectangle(cornerRadius: 11))
            .foregroundStyle(.white)
            .accessibilityHidden(true)
    }
}

struct WatchHistoryView: View {
    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var library: WatchLibrary
    @Environment(\.colorScheme) private var scheme
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("watch.remember") private var remember = true
    @State private var confirmClear = false
    @State private var query = ""
    @State private var rows = [WatchRecord]()
    @State private var limit = WatchHistoryStore.pageSize
    @State private var hasMore = false
    @FocusState private var focused: Bool
    @State var filter: WatchHistoryFilter = .all
    let play: (WatchSelection) -> Void
    var search: () -> Void

    private var fixture: Bool { model.fixtureMode && !WatchBrowser.liveFeed }
    private var base: Color { scheme == .dark ? Color(white: 0.055) : .white }
    private func load(reset: Bool = false) {
        if reset { limit = WatchHistoryStore.pageSize }
        let matches = library.matchingHistory(query, filter: filter, limit: limit + 1)
        hasMore = matches.count > limit
        rows = Array(matches.prefix(limit))
    }

    var body: some View {
        let days = WatchHistoryDay.group(rows, filter: .all, query: "", calendar: calendar)
        let records = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 19) {
                searchBar
                filters
                if days.isEmpty {
                    if !query.isEmpty {
                        ContentUnavailableView.search(text: query)
                    } else {
                        ContentUnavailableView(remember ? "No videos here yet" : "Watch history is off",
                            systemImage: "clock.arrow.circlepath",
                            description: Text(remember ? "Watched videos stay on this device until you remove them."
                                              : "Turn it back on from the menu above."))
                    }
                }
                ForEach(days) { day in
                    Text(dayLabel(day.id)).font(.title3.bold()).padding(.horizontal, 16)
                    ForEach(day.blocks) { block in
                        switch block {
                        case .video(let video):
                            if let record = records[video.id] { videoRow(record) }
                        case .shorts(let clips):
                            horizontalClips(clips)
                        }
                    }
                }
                if hasMore {
                    ProgressView().frame(maxWidth: .infinity)
                        .task(id: limit) { limit += WatchHistoryStore.pageSize; load() }
                }
            }
            .padding(.bottom, 20)
            .frame(maxWidth: 720).frame(maxWidth: .infinity)
        }
        .background(base.ignoresSafeArea())
        .onAppear { load() }
        .onChange(of: query) { _, _ in load(reset: true) }
        .onChange(of: filter) { _, _ in load(reset: true) }
        .onChange(of: library.profile) { _, _ in query = ""; load(reset: true) }
        .onChange(of: library.history) { _, _ in load() }
        .onChange(of: library.watchedIDs.count) { _, _ in load() }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(action: search) { WatchGlyph.search }.accessibilityLabel("Search videos")
                    .accessibilityIdentifier("watch.historySearchAll")
                Menu {
                    Toggle("Remember watched videos", isOn: $remember)
                    Button("Clear watch history", systemImage: "trash", role: .destructive) {
                        confirmClear = true
                    }.disabled(library.history.isEmpty)
                } label: { Image(systemName: "ellipsis") }.accessibilityLabel("History options")
            }
        }
        .confirmationDialog("Clear history for this profile on this device?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear history", role: .destructive) { library.clearHistory() }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 14) {
            Image(systemName: "magnifyingglass").font(.title3).foregroundStyle(.secondary)
            TextField("Search watch history", text: $query)
                .focused($focused)
                .accessibilityIdentifier("watch.historyQuery")
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.search).onSubmit { focused = false }
            if !query.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }.frame(minHeight: 50).padding(.horizontal, 17).background(.primary.opacity(0.09))
    }

    private var filters: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(WatchHistoryFilter.allCases, id: \.self) { item in
                    Button {
                        filter = item
                        focused = false
                    } label: {
                        Text(item.rawValue).font(.subheadline.bold()).lineLimit(1)
                            .padding(.horizontal, 13).frame(minHeight: 35)
                            .foregroundStyle(filter == item ? base : .primary)
                            .background(filter == item ? Color.primary : .primary.opacity(0.1),
                                        in: RoundedRectangle(cornerRadius: 10))
                    }.buttonStyle(.plain)
                    .accessibilityAddTraits(filter == item ? .isSelected : [])
                    .accessibilityIdentifier("watch.historyFilter." + item.rawValue)
                }
            }
        }
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .contentMargins(.vertical, 0, for: .scrollContent)
        .scrollIndicators(.hidden)
    }

    private func videoRow(_ record: WatchRecord) -> some View {
        let video = record.video
        let record = library.playbackRecord(video.id) ?? record
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 9))
                                                  : AnyLayout(HStackLayout(alignment: .top, spacing: 13))
        return HStack(alignment: .top, spacing: 0) {
            Button { open(video) } label: {
                layout {
                    WatchHistoryPoster(record: record, fixture: fixture)
                        .frame(maxWidth: typeSize.isAccessibilitySize ? 230 : 158)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(video.title).font(.body).lineLimit(typeSize.isAccessibilitySize ? 5 : 3)
                        Text([video.creator ?? video.byline, video.views.map(WatchFormat.compact)]
                            .compactMap { $0 }.joined(separator: " · "))
                            .foregroundStyle(.secondary).font(.subheadline).lineLimit(1)
                        if record.resumeAt > 0, let duration = video.duration {
                            Text("\(WatchTimeline.timeLabel(record.resumeAt)) / \(WatchTimeline.timeLabel(duration))")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.multilineTextAlignment(.leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityIdentifier("watch.history." + video.id)
            .contextMenu { WatchMenuItems(video: video) }
            WatchMoreButton(video: video).padding(.top, -10)
        }.padding(.leading, 16)
    }

    private func horizontalClips(_ clips: [WatchVideo]) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 12) {
                ForEach(clips) { clip in
                    WatchShortTile(video: clip, fixture: fixture, history: true, open: open)
                        .containerRelativeFrame(.horizontal, count: 3, spacing: 12)
                }
            }.scrollTargetLayout()
        }
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .contentMargins(.vertical, 0, for: .scrollContent)
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned)
    }

    private func dayLabel(_ date: Date) -> String {
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        let days = calendar.dateComponents([.day], from: date, to: calendar.startOfDay(for: .now)).day ?? 7
        if days < 7 { return date.formatted(.dateTime.weekday(.wide)) }
        if calendar.isDate(date, equalTo: .now, toGranularity: .year) { return date.formatted(.dateTime.month(.wide).day()) }
        return date.formatted(.dateTime.year().month(.wide).day())
    }

    private func open(_ video: WatchVideo) {
        focused = false
        play(.init(video: video, collection: rows.map(\.video)))
    }
}
