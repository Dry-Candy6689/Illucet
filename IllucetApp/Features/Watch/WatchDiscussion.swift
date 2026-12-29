import SwiftUI

/// The age check controls refresh, not eviction. Even a stale discussion
/// can paint immediately while its replacement loads. A page and its author
/// pictures share a lifetime, independent of subscription and Home artwork.
@MainActor
final class WatchDiscussionCache {
    struct Entry {
        let page: WatchDetails
        let pictures: WatchArtworkLoader.Shelf
        let refreshAfter: ContinuousClock.Instant
        let textBytes: Int
        @MainActor var bytes: Int { textBytes + pictures.estimatedBytes }
    }

    private struct Pending {
        let id: String
        let ticket: UUID
        let task: Task<WatchDetails, Error>
    }

    private var recent = [Entry]()
    private var upcoming: Pending?
    // Once a tap claims a prediction, paging can start preparing another
    // clip. A rapid return to the first clip shares its original request.
    private var claimed = [String: Pending]()
    private var epoch = 0
    private let available: () -> Int

    init(available: @escaping () -> Int = { WatchMemory.available }) {
        self.available = available
    }

    /// A first paint may read the byline and counts without changing
    /// recency or keeping the full thread and images alive in a feed cell.
    func listing(for id: String, now: ContinuousClock.Instant) -> (video: WatchVideo, likes: Int64?, comments: Int64?)? {
        guard let entry = recent.last(where: { $0.page.video.id == id && $0.refreshAfter > now }) else { return nil }
        return (entry.page.video, entry.page.likes, entry.page.commentCount)
    }

    func cached(_ id: String, allowStale: Bool = false, now: ContinuousClock.Instant = .now) -> Entry? {
        guard let index = recent.firstIndex(where: { $0.page.video.id == id }),
              allowStale || recent[index].refreshAfter > now else { return nil }
        let entry = recent.remove(at: index)
        recent.append(entry)
        return entry
    }

    @discardableResult
    func store(_ page: WatchDetails, pictures: WatchArtworkLoader.Shelf? = nil,
               handoff: Bool = false, includingReadAhead: Bool = false,
               refreshAfter: ContinuousClock.Instant? = nil) -> Entry? {
        let id = page.video.id
        guard page.commentsAvailable || handoff,
              page.valid(for: id, expanded: false, commentLimit: includingReadAhead ? 36 : nil) else { return nil }
        if !page.commentsAvailable, let prior = cached(id, allowStale: true), prior.page.commentsAvailable {
            return prior
        }
        let photos = pictures ?? cached(id, allowStale: true)?.pictures ?? .comments()
        recent.removeAll { $0.page.video.id == id }
        let text = page.comments.reduce(4096 + (page.description?.utf8.count ?? 0) + page.chapters.count * 256) {
            $0 + 512 + $1.text.utf8.count + $1.author.utf8.count + ($1.avatarID?.utf8.count ?? 0)
        }
        // A recent prediction that got no public threads should not immediately
        // initiate a fresh page extraction on tap. An explicit retry invalidates it.
        let interval = page.commentsAvailable ? 120 : 12
        let entry = Entry(page: page, pictures: photos,
                          refreshAfter: refreshAfter ?? .now.advanced(by: .seconds(interval)), textBytes: text)
        recent.append(entry)
        trim()
        return entry
    }

    func preparePictures(_ ids: AsyncStream<String>) async {
        let started = epoch
        for await id in ids {
            guard !Task.isCancelled, epoch == started else { return }
            guard let entry = cached(id), entry.page.commentsAvailable else { continue }
            await WatchArtwork.loader.prepareComments(entry.page, pictures: entry.pictures, count: 3)
            trim()
        }
    }

    func trim() {
        let budget = WatchMemory.discussionBudget(bytes: available())
        var cost = recent.reduce(0) { $0 + $1.bytes }
        while cost > budget, let oldest = recent.first {
            cost -= oldest.bytes
            recent.removeFirst()
            oldest.pictures.clear()
        }
        if budget == 0 { prioritize(nil) }
    }

    func invalidate(_ id: String) {
        recent.removeAll { $0.page.video.id == id }
        if upcoming?.id == id { prioritize(nil) }
        claimed.removeValue(forKey: id)?.task.cancel()
    }

    func hasPending(_ id: String) -> Bool { upcoming?.id == id || claimed[id] != nil }

    func prioritize(_ id: String?) {
        if let upcoming, upcoming.id != id {
            upcoming.task.cancel()
            self.upcoming = nil
        }
    }

    func clear() {
        epoch &+= 1
        prioritize(nil)
        for pending in claimed.values { pending.task.cancel() }
        claimed.removeAll()
        for item in recent { item.pictures.clear() }
        recent.removeAll()
    }

    // Only one speculative discussion. A foreground swipe can claim it
    // even while its original preparation task is being cancelled.
    func prepare(_ id: String, fetch: @escaping @MainActor () async throws -> WatchDetails) async -> Entry? {
        guard !Task.isCancelled, YouTubeIdentity.isVideo(id), WatchMemory.canPrepare(bytes: available()),
              claimed[id] == nil, !recent.contains(where: { $0.page.video.id == id && $0.refreshAfter > .now }) else { return nil }
        // Appending a Home page replaces the planning task. Transfer the
        // same read to its successor before moving on to another video.
        prioritize(id)
        let ticket = UUID()
        let task = upcoming?.task ?? Task(priority: .utility) { try await fetch() }
        upcoming = Pending(id: id, ticket: ticket, task: task)
        defer { if upcoming?.ticket == ticket { upcoming = nil } }
        let result = await withTaskCancellationHandler {
            try? await task.value
        } onCancel: {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                if self?.upcoming?.ticket == ticket { self?.prioritize(nil) }
            }
        }
        guard upcoming?.ticket == ticket, let result, result.video.id == id else { return nil }
        return store(result, handoff: true)
    }

    func load(_ id: String, fetch: @MainActor () async throws -> WatchDetails) async throws -> Entry {
        if let entry = cached(id) { return entry }
        let started = epoch
        if let upcoming, upcoming.id == id {
            claimed[id] = upcoming
            self.upcoming = nil
        }
        if let pending = claimed[id] {
            let result = try? await pending.task.value
            guard started == epoch else { throw CancellationError() }
            if claimed[id]?.ticket == pending.ticket {
                claimed[id] = nil
                if let result, result.video.id == id, let entry = store(result, handoff: true) {
                    try Task.checkCancellation()
                    return entry
                }
            }
            try Task.checkCancellation()
            if let entry = cached(id) { return entry }
            guard !pending.task.isCancelled else { throw CancellationError() }
        }
        try Task.checkCancellation()
        let page = try await fetch()
        try Task.checkCancellation()
        guard page.valid(for: id, expanded: false) else { throw YouTubeError.invalidResponse }
        if started == epoch, let entry = store(page) { return entry }
        // Unavailable comments or a memory warning must not discard
        // useful metadata for the open video.
        return Entry(page: page, pictures: .comments(), refreshAfter: .now, textBytes: 0)
    }
}

@MainActor
final class WatchVideoPage: ObservableObject {
    @Published private(set) var value: WatchDetails?
    @Published private(set) var loading = false
    @Published private(set) var failed = false
    @Published private(set) var blocked: WatchPlaybackBuffer.Refusal?
    @Published private(set) var expanded = false
    @Published private(set) var order = WatchCommentOrder.top
    private var request = UUID()
    private var attemptedReadAhead: UUID?
    private var openingID: String?
    @Published private(set) var playerListing: WatchVideo?
    // A late count can spare a speculative request on a constrained
    // connection, but it cannot finish a request that already owns the panel.
    private enum InitialThreads { case pending, deferrable, fetching }
    private var initialThreads = InitialThreads.pending
    @Published private(set) var loadedReplies: [String: [WatchComment]] = [:]
    private weak var cache: WatchDiscussionCache?
    private(set) var pictures = WatchArtworkLoader.Shelf.comments()

    func didPost(to id: String) {
        cache?.invalidate(id)
        if playingID == id { canReuseThread = false }
    }

    private var canReuseThread = true

    // Backgrounding releases predictions. When leaving this movie for
    // a recommendation, its still-visible public details can fill that gap.
    func keepForReturn(to id: String) {
        guard canReuseThread, !expanded, order == .top, !failed, blocked == nil,
              let value, value.video.id == id, cache?.cached(id) == nil else { return }
        cache?.store(value, pictures: pictures, handoff: true, includingReadAhead: true)
    }
    private weak var player: YouTubePlayback?
    @Published private var playingID: String?

    func attach(_ player: YouTubePlayback, for id: String, discussions: WatchDiscussionCache? = nil) {
        self.cache = discussions
        self.player = player
        playingID = id
    }

    func playback(for id: String) -> YouTubePlayback? {
        playingID == id ? player : nil
    }

    var waitingForInitialDiscussion: Bool { openingID != nil && loading }

    func begin(_ video: WatchVideo) {
        request = UUID()
        canReuseThread = true
        openingID = video.id
        blocked = nil
        playerListing = video.identifiedShort ? video : nil
        initialThreads = .pending
        loadedReplies = [:]
        let previous = cache?.cached(video.id, allowStale: true)
        pictures = previous?.pictures ?? .comments()
        // The player owns its current page across cache pressure, PiP and
        // transitions between the embedded and native player.
        if value?.video.id != video.id || video.identifiedShort { value = previous?.page }
        supplyShortCounts(video)
        loading = previous.map { $0.refreshAfter <= .now } ?? true
        failed = false
        expanded = false
        order = .top
    }

    /// The signed-in shelf can finish loading after its first clip was tapped.
    /// Only fill gaps on the same clip, preserving totals from the public page.
    func supplyShortCounts(_ listing: WatchVideo) {
        guard listing.identifiedShort, listing.id == (value?.video.id ?? openingID) else { return }
        // Keep late shelf information separate from the public discussion.
        if let previous = playerListing {
            let credit = previous.fillingOwner(from: listing)
            if credit != previous { playerListing = credit }
        }
        guard listing.rankingLikes != nil || listing.listingComments != nil else { return }
        var updated = value ?? WatchDetails(video: listing, commentsAvailable: false)
        updated.likes = updated.likes ?? listing.rankingLikes
        updated.commentCount = updated.commentCount ?? listing.listingComments
        if updated != value { value = updated }
        if initialThreads == .deferrable, openingID == listing.id, updated.likes != nil, updated.commentCount != nil {
            loading = false
        }
    }

    func supplyPublicCounts(for id: String, likes: Int64?, comments: Int64?) {
        guard playingID == id, openingID == id || value?.video.id == id,
              var listing = playerListing, listing.id == id else { return }
        listing.rankingLikes = likes
        listing.listingComments = comments
        supplyShortCounts(listing)
    }

    /// A comments-only refresh can omit counts or the description. Keep
    /// received metadata for this movie, never carry it to a different ID.
    private func accept(_ update: WatchDetails) {
        var details = update
        if let current = value, current.video.id == update.video.id {
            // A counter placeholder may carry private listing fields. History
            // must still get the independent public video from the extractor.
            if current.video.accountMetadata != true { details.video = update.enriched(current.video) }
            details.likes = update.likes ?? current.likes
            details.commentCount = update.commentCount ?? current.commentCount
            if update.description?.isEmpty != false { details.description = current.description }
            if update.chapters.isEmpty { details.chapters = current.chapters }
        }
        value = details
    }

    func stopInitialRequest(for id: String, refusal: WatchPlaybackBuffer.Refusal? = nil) {
        guard openingID == id else { return }
        blocked = refusal
        loading = false
        failed = value?.commentsAvailable != true
    }

    func endedPause(_ refusal: WatchPlaybackBuffer.Refusal) {
        if blocked == refusal { blocked = nil }
    }

    /// Publish the video metadata before any requests for comment threads.
    func received(_ summary: WatchDetails?, for id: String, deferThreads: Bool = false) {
        guard openingID == id else {
            // An early sort or tap can race the stream. A late summary should
            // fill the rail, never reset an already displayed discussion.
            if openingID == nil, playingID == id, let summary, summary.valid(for: id, expanded: false) {
                if value == nil { value = summary }
                if value?.video.id == id {
                    if value?.likes == nil { value?.likes = summary.likes }
                    if value?.commentCount == nil { value?.commentCount = summary.commentCount }
                }
            }
            return
        }
        if initialThreads != .fetching { initialThreads = deferThreads ? .deferrable : .pending }
        guard let summary, summary.valid(for: id, expanded: false) else {
            if initialThreads == .deferrable, value?.likes != nil, value?.commentCount != nil { loading = false }
            return
        }
        if value?.commentsAvailable == true {
            // Prepared threads can have arrived without a public count.
            if value?.likes == nil { value?.likes = summary.likes }
            if value?.commentCount == nil { value?.commentCount = summary.commentCount }
            return
        }
        accept(summary)
        // On constrained connections, a closed Short can stop at the counters.
        if initialThreads != .fetching {
            loading = !summary.commentsAvailable && !(deferThreads && value?.likes != nil && value?.commentCount != nil)
        }
    }

    func load(_ video: WatchVideo, model: IllucetAppModel, order: WatchCommentOrder = .top,
              expanded: Bool = false, discussions: WatchDiscussionCache? = nil, refresh: Bool = false) async {
        guard blocked == nil || playingID != video.id else { return }
        if let discussions { cache = discussions }
        if refresh && order == .top && !expanded { cache?.invalidate(video.id) }
        if expanded || order != .top || refresh { openingID = nil }
        if openingID == video.id { initialThreads = .fetching }
        if refresh || value?.video.id != video.id { loadedReplies = [:] }
        let stamp = UUID()
        request = stamp
        if value?.video.id != video.id {
            value = nil
            pictures = cache?.cached(video.id, allowStale: true)?.pictures ?? .comments()
        }
        loading = true
        failed = false
        defer {
            if request == stamp {
                loading = false
                openingID = nil
            }
        }
        do {
            func fetch() async throws -> WatchDetails {
                if WatchBrowser.useFixture(for: video, model: model) {
                    #if DEBUG
                    return Self.sample(video)
                    #else
                    throw YouTubeError.invalidResponse
                    #endif
                }
                return try await model.runtime.watchDetails(for: video.id, sort: order, expanded: expanded,
                                                            firstPage: !expanded)
            }
            let details: WatchDetails
            if let cache, order == .top, !expanded {
                if cache.hasPending(video.id) {
                    await model.runtime.watchRequests.promoteDiscussion(video.id)
                    guard request == stamp, !Task.isCancelled else { return }
                }
                let entry = try await cache.load(video.id, fetch: fetch)
                guard request == stamp, !Task.isCancelled else { return }
                details = entry.page
                pictures = entry.pictures
            } else {
                details = try await fetch()
            }
            guard request == stamp, !Task.isCancelled else { return }
            accept(details)
            self.order = order
            self.expanded = expanded
        } catch {
            if request == stamp && !Task.isCancelled { failed = true }
        }
    }

    var nextTop: String? {
        guard !loading, !failed, !expanded, blocked == nil, order == .top, canReuseThread,
              let value, value.video.id == playingID, value.hasMoreTop == true,
              value.commentsAvailable, let last = value.comments.last, last.parent == nil else { return nil }
        return last.id
    }

    /// Keep the first screen visible. A cancelled, stale or unavailable
    /// continuation must never clear it or interrupt a sort or a reply.
    func readAhead(_ id: String, after: String,
                   fetch: @MainActor () async throws -> WatchTopPage) async {
        let stamp = request
        guard !Task.isCancelled, attemptedReadAhead != stamp, playingID == id, nextTop == after else { return }
        attemptedReadAhead = stamp
        // A transient stall can cancel this task. A real error shouldn't
        // trigger another automatic read every time playback buffers.
        defer { if Task.isCancelled, attemptedReadAhead == stamp { attemptedReadAhead = nil } }
        guard let batch = try? await fetch(), !Task.isCancelled, request == stamp, playingID == id,
              nextTop == after, let current = value, let page = batch.appending(to: current) else { return }
        // Only extend an existing public page. Never cache the player's private listing.
        if let cached = cache?.cached(id), let full = batch.appending(to: cached.page) {
            cache?.store(full, pictures: cached.pictures, includingReadAhead: true, refreshAfter: cached.refreshAfter)
        }
        value = page
    }

    func loadReplies(to parent: String, video: WatchVideo, model: IllucetAppModel) async throws {
        guard loadedReplies[parent] == nil, value?.video.id == video.id,
              value?.threads.contains(where: { $0.id == parent && $0.hasReplies == true }) == true else { return }
        let stamp = request
        let rows = try await model.runtime.watchReplies(for: video.id, parent: parent)
        guard request == stamp, value?.video.id == video.id, !Task.isCancelled else { return }
        loadedReplies[parent] = rows
    }

    #if DEBUG
    private static func sample(_ video: WatchVideo) -> WatchDetails {
        var video = video
        if ProcessInfo.processInfo.arguments.contains("--ui-flow-two-titles"), video.id == "YE7VzlLtp-4" {
            video.title = "Big Buck Bunny — Short Film"
        }
        let chapters = [ExtractedChapter(title: "Opening", startTimeSeconds: 0, endTimeSeconds: 45),
                        .init(title: "In the meadow", startTimeSeconds: 45, endTimeSeconds: 175),
                        .init(title: "Finale", startTimeSeconds: 175, endTimeSeconds: nil)]
        let comments = [
            WatchComment(id: "first", author: "@filmclub", text: "The timing in the opening scene is so good.", likes: 18),
            WatchComment(id: "reply", parent: "first", author: "@studio", text: "Thanks for watching!", likes: 2, creator: true),
            WatchComment(id: "second", author: "@storyboard", text: "Love the way the light changes here.", likes: 6)
        ]
        let extended = ProcessInfo.processInfo.arguments.contains("--ui-long-description")
        let description = video.isShort ? """
        Sketchbook in motion
        Materials
        Paper and ink
        Pencil
        Soft eraser
        Colored chalk
        A little patience
        """ : (video.id == "sampleFilm1" ? "" : extended ?
               (1...45).map { "Behind the scenes, chapter \($0)" }.joined(separator: "\n") : "An offline preview.")
        return .init(video: video, likes: 82, commentCount: 3, description: description,
                     chapters: video.isShort ? [] : chapters, comments: comments)
    }
    #endif
}

struct WatchCommentPreview: View {
    @ObservedObject var page: WatchVideoPage
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("Comments").font(.subheadline.bold())
                    if let count = page.value?.commentCount {
                        Text(WatchFormat.compact(count)).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down").font(.caption)
                }
                if let first = page.value?.threads.first {
                    HStack(alignment: .top, spacing: 10) {
                        WatchAvatar(avatarID: first.avatarID, discussion: page.pictures, size: 28)
                        Text(first.text).font(.subheadline).multilineTextAlignment(.leading)
                            .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if page.loading {
                    ProgressView().controlSize(.small)
                } else {
                    Text(page.failed ? "Tap to retry" : "No public comments available")
                        .foregroundStyle(.secondary).font(.footnote)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14).background(Color.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 15))
        }.buttonStyle(.plain).accessibilityIdentifier("watch.commentPreview")
    }
}

struct WatchDiscussionView: View {
    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var navigation: WatchPresentation
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var page: WatchVideoPage
    let video: WatchVideo
    var onClose: (() -> Void)?
    @State private var revealed = Set<String>()
    @State private var unavailableReplies = Set<String>()
    @State private var order = WatchCommentOrder.top
    @State private var expanded = false
    @State private var retry = 0
    @State private var atTop = true
    @State private var beganAtTop: Bool?

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    if page.loading && (page.value?.video.id != video.id || page.order != order || page.value?.threads.isEmpty != false) {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                    if let restriction = page.blocked, page.failed {
                        Text(restriction.reason == .verification ? "YouTube requested verification." :
                                 restriction.reason == .limited ? "YouTube is limiting requests. Try again shortly." :
                                 "Comments aren’t available for this video.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else if page.failed {
                        Button("Comments unavailable. Try again") { retry += 1 }.font(.subheadline)
                    }
                    if let details = page.value, details.video.id == video.id, page.order == order {
                        if details.threads.isEmpty && !page.loading && !page.failed {
                            ContentUnavailableView {
                                Label("No public comments available", systemImage: "bubble.left")
                            } description: {
                                Text("Comments may be turned off or unavailable here.")
                            } actions: {
                                if page.blocked == nil && (!details.commentsAvailable || (details.commentCount ?? 0) > 0) {
                                    Button("Try again") { retry += 1 }
                                }
                            }
                        } else {
                            ForEach(details.threads) { item in
                                thread(item, replies: details.replies(to: item.id))
                                    #if DEBUG
                                    .onAppear {
                                        if WatchBrowser.liveShelf { WatchSwipeTrial.shelfMark("row") }
                                    }
                                    #endif
                            }
                            if page.loading && !details.threads.isEmpty { ProgressView().frame(maxWidth: .infinity) }
                            if page.blocked == nil, !page.failed, !page.expanded, !page.loading, !details.threads.isEmpty,
                               details.comments.count >= 16 || (details.commentCount ?? 0) > details.comments.count {
                                Button("Load more comments") { expanded = true }
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .accessibilityIdentifier("watch.moreComments")
                            }
                            if !details.threads.isEmpty {
                                let count = details.comments.count + details.threads.reduce(0) {
                                    $0 + (details.replies(to: $1.id).isEmpty ? page.loadedReplies[$1.id]?.count ?? 0 : 0)
                                }
                                Text(count == 1 ? "Showing 1 public comment." : "Showing \(count) public comments and replies.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }.padding(.horizontal, 15).padding(.vertical, 12)
            }
            .id(order)
            .accessibilityIdentifier("watch.commentsList")
            .onScrollGeometryChange(for: Bool.self) { scroll in
                scroll.contentOffset.y <= -scroll.contentInsets.top + 1
            } action: { _, value in atTop = value }
            .simultaneousGesture(DragGesture(minimumDistance: 8)
                .onChanged { _ in if beganAtTop == nil { beganAtTop = atTop } }
                .onEnded { gesture in
                    defer { beganAtTop = nil }
                    let delta = gesture.translation
                    if beganAtTop == true, delta.height > 58, delta.height > abs(delta.width) * 1.4 { close() }
                }, isEnabled: onClose != nil)
            Divider()
            WatchCommentButton(account: model.watchAccount, incognito: model.watchLibrary.incognito, video: video, page: page)
                .padding(.horizontal, 13).padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(uiColor: .systemBackground))
        .onChange(of: order) { expanded = false; revealed = []; unavailableReplies = [] }
        .task(id: "\(order.rawValue)-\(expanded)-\(retry)") {
            guard page.blocked == nil else { return }
            guard page.value?.video.id != video.id || page.value?.commentsAvailable != true ||
                order != page.order || expanded != page.expanded || page.failed || retry > 0 else { return }
            // The player owns this lookup even when the panel opens and closes mid-request.
            if page.waitingForInitialDiscussion && retry == 0 && order == .top && !expanded { return }
            await page.load(video, model: model, order: order, expanded: expanded,
                            discussions: navigation.playback.discussions, refresh: page.failed || retry > 0)
        }
    }

    private var header: some View {
        VStack(spacing: 0) {
            if onClose != nil {
                Capsule().fill(.secondary.opacity(0.6)).frame(width: 40, height: 4)
                    .padding(.top, 9).padding(.bottom, 6).accessibilityHidden(true)
            }
            HStack(spacing: 6) {
                Text("Comments").font(.title2.bold()).accessibilityIdentifier("watch.commentsTitle")
                if let count = page.value?.commentCount {
                    Text(WatchFormat.compact(count)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Button(action: close) {
                    Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("Close comments").accessibilityIdentifier("watch.closeComments")
            }.buttonStyle(.plain).font(.title3).padding(.leading, 16).padding(.trailing, 5)
            HStack(spacing: 9) {
                ForEach(WatchCommentOrder.allCases, id: \.self) { choice in
                    let selected = choice == order
                    Button { order = choice } label: {
                        Text(choice.label).font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 15).frame(minHeight: 34)
                            .foregroundStyle(selected ? Color(uiColor: .systemBackground) : .primary)
                            .background(selected ? Color.primary : Color.primary.opacity(0.12),
                                        in: RoundedRectangle(cornerRadius: 10))
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                    .disabled(page.blocked != nil)
                    .accessibilityIdentifier("watch.sortComments.\(choice.rawValue)")
                }
                Spacer()
            }.padding(.horizontal, 16).padding(.bottom, 5)
        }
        .padding(.top, onClose == nil ? 14 : 0)
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 16).onEnded { drag in
            if drag.translation.height > 38 && drag.translation.height > abs(drag.translation.width) { close() }
        })
    }

    private func thread(_ item: WatchComment, replies included: [WatchComment]) -> some View {
        let visible = revealed.contains(item.id)
        let replies = included.isEmpty ? page.loadedReplies[item.id] ?? [] : included
        let empty = replies.isEmpty && page.loadedReplies[item.id] != nil
        let canExpand = !empty && (!replies.isEmpty || (item.hasReplies == true && page.blocked == nil))
        return VStack(alignment: .leading, spacing: 0) {
            WatchCommentRow(comment: item, player: page.playback(for: video.id), pictures: page.pictures)
                .background(alignment: .topLeading) {
                    if canExpand {
                        Rectangle().fill(.secondary.opacity(0.35)).frame(width: 1).padding(.top, 37).padding(.leading, 16)
                    }
                }
            if empty && visible {
                Text("No replies available").font(.footnote).foregroundStyle(.secondary)
                    .padding(.leading, 45).frame(minHeight: 36).accessibilityIdentifier("watch.noReplies")
            }
            if canExpand {
                if visible {
                    if replies.isEmpty {
                        if unavailableReplies.contains(item.id) {
                            Button("Refresh comments") {
                                unavailableReplies.remove(item.id)
                                revealed.remove(item.id)
                                retry += 1
                            }.padding(.leading, 45).frame(minHeight: 44)
                        } else {
                            ProgressView().padding(.leading, 45).task(id: page.expanded) {
                                do { try await page.loadReplies(to: item.id, video: video, model: model) }
                                catch { if !Task.isCancelled { unavailableReplies.insert(item.id) } }
                            }
                        }
                    }
                    ForEach(replies) { reply in
                        WatchCommentRow(comment: reply, player: page.playback(for: video.id), pictures: page.pictures)
                            .padding(.leading, 45).padding(.top, 16)
                            .background { ReplyConnector(continues: true, anchor: 29) }
                    }
                }
                Button {
                    if !revealed.insert(item.id).inserted { revealed.remove(item.id) }
                } label: {
                    HStack(spacing: 5) {
                        Text(visible ? "Hide replies" : (replies.isEmpty ? "View replies" :
                            (replies.count == 1 ? "1 reply" : "\(replies.count) replies")))
                        Image(systemName: visible ? "chevron.up" : "chevron.down").font(.caption.bold())
                    }.font(.subheadline.weight(.semibold)).frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("watch.showReplies")
                    .padding(.leading, 45).background { ReplyConnector(continues: false, anchor: 22) }
            }
        }
    }
}

private struct ReplyConnector: View {
    let continues: Bool
    let anchor: CGFloat
    var body: some View {
        GeometryReader { geometry in
            Path { path in
                path.move(to: CGPoint(x: 16.5, y: 0))
                path.addLine(to: CGPoint(x: 16.5, y: anchor - 15))
                path.addQuadCurve(to: CGPoint(x: 37, y: anchor), control: CGPoint(x: 16.5, y: anchor))
                if continues {
                    path.move(to: CGPoint(x: 16.5, y: anchor - 15))
                    path.addLine(to: CGPoint(x: 16.5, y: geometry.size.height))
                }
            }.stroke(.secondary.opacity(0.35), lineWidth: 1)
        }.accessibilityHidden(true)
    }
}

enum WatchCommentTime {
    /// Keep the draft plain text. YouTube recognizes m:ss and h:mm:ss directly.
    static func inserting(_ seconds: Double, in text: String,
                          replacing selection: Range<String.Index>?) -> String {
        // A keyboard or input method can still be finishing an edit. Use
        // only selection boundaries that exist in the current draft.
        func valid(_ index: String.Index) -> Bool { index == text.endIndex || text.indices.contains(index) }
        let range: Range<String.Index>
        if let selection, valid(selection.lowerBound), valid(selection.upperBound) { range = selection }
        else { range = text.endIndex..<text.endIndex }
        let head = text[..<range.lowerBound]
        let tail = text[range.upperBound...]
        let leading = head.last?.isWhitespace == false ? " " : ""
        let trailing = tail.first?.isWhitespace == false ? " " : ""
        let start = String(head) + leading + WatchTimeline.timeLabel(seconds) + trailing
        return start + tail
    }

    static func linked(_ text: String, duration: Double) -> AttributedString {
        var result = AttributedString(text)
        guard duration.isFinite, duration > 0, text.contains(":") else { return result }
        for match in text.matches(of: /\b[0-9]{1,3}:[0-5][0-9](?::[0-5][0-9])?\b/) {
            guard text[..<match.range.lowerBound].last != ":", text[match.range.upperBound...].first != ":" else { continue }
            let seconds = match.output.split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) }
            guard Double(seconds) < duration, let range = Range(match.range, in: result) else { continue }
            result[range].link = URL(string: "illucet-time://seek/\(seconds)")
        }
        return result
    }
}

private struct WatchCommentRow: View {
    let comment: WatchComment
    let player: YouTubePlayback?
    let pictures: WatchArtworkLoader.Shelf
    @State private var expanded = false
    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            WatchAvatar(avatarID: comment.avatarID,
                        discussion: pictures, size: comment.parent == nil ? 34 : 26)
            VStack(alignment: .leading, spacing: 6) {
                if comment.pinned { Label("Pinned", systemImage: "pin.fill").font(.caption2.bold()) }
                HStack(spacing: 5) {
                    Text(comment.author).lineLimit(1).fontWeight(.medium)
                    if comment.creator { Text("Creator").fontWeight(.bold) }
                    if let age = WatchFormat.age(comment.publishedAt) { Text("· \(age)") }
                }.font(.caption).foregroundStyle(.secondary)
                Text(WatchCommentTime.linked(comment.text, duration: player?.duration ?? 0))
                    .font(.body).lineLimit(expanded ? nil : 5).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .environment(\.openURL, OpenURLAction { url in
                        guard url.scheme == "illucet-time", url.host == "seek", let player, player.ready,
                              let second = Int(url.lastPathComponent), second >= 0, Double(second) < player.duration else {
                            return .discarded
                        }
                        player.seek(Double(second))
                        return .handled
                    })
                if comment.text.count > 170 || comment.text.filter(\.isNewline).count > 3 {
                    Button(expanded ? "Show less" : "Read more") { expanded.toggle() }.font(.subheadline.bold())
                }
                if let likes = comment.likes, likes > 0 {
                    HStack(spacing: 5) {
                        WatchGlyph.like.sized(17)
                        Text(WatchFormat.compact(likes))
                    }.font(.footnote).foregroundStyle(.secondary).padding(.top, 4)
                        .accessibilityElement(children: .ignore).accessibilityLabel("\(likes) likes")
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(comment.parent == nil ? "watch.comment" : "watch.reply")
    }
}


private struct WatchCommentButton: View {
    @ObservedObject var account: YouTubeAuthorization
    let incognito: Bool
    let video: WatchVideo
    let page: WatchVideoPage
    @State private var connect = false
    @State private var writer: YouTubeChannel?
    @State private var posted = false

    var body: some View {
        Button {
            #if DEBUG
            if account.channel == nil, ProcessInfo.processInfo.arguments.contains("--ui-flow-comment-draft") {
                writer = YouTubeChannel(id: "fixture", title: "Offline preview")
                return
            }
            #endif
            if let channel = account.channel, account.allowsActions { writer = channel }
            else { connect = true }
        } label: {
            HStack {
                Text(posted ? "Comment submitted" : incognito ? "Leave Incognito to comment" :
                     account.channel == nil ? "Sign in to comment" :
                     account.allowsActions ? "Add a comment…" : "Allow YouTube actions to comment")
                Spacer()
                Image(systemName: posted ? "checkmark" : account.allowsActions ? "square.and.pencil" : "person.crop.circle")
            }
            .font(.subheadline).padding(.horizontal, 17).frame(minHeight: 44)
            .background(.primary.opacity(0.085), in: Capsule())
        }
        .disabled(posted)
        .accessibilityIdentifier("watch.addComment")
        .sheet(isPresented: $connect) { YouTubeConnectionView(account: account, requestingActions: true) }
        .sheet(item: $writer) { owner in
            WatchCommentComposer(account: account, video: video, page: page, owner: owner, posted: $posted)
        }
    }
}

private struct WatchCommentComposer: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var account: YouTubeAuthorization
    let video: WatchVideo
    @ObservedObject var page: WatchVideoPage
    let owner: YouTubeChannel
    @Binding var posted: Bool
    @State private var selection: TextSelection?
    @State private var text = ""
    @State private var sending = false
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(video.title).font(.headline)
                    TextField("Write a public comment…", text: $text, selection: $selection, axis: .vertical)
                        .lineLimit(4...10).disabled(sending || failed)
                        .accessibilityIdentifier("watch.commentDraft")
                    if let player = page.playback(for: video.id) {
                        WatchTimestampButton(player: player) { time in
                            guard page.playback(for: video.id) === player else { return }
                            let range: Range<String.Index>?
                            if case .selection(let selected) = selection?.indices { range = selected }
                            else { range = nil }
                            // Do not pass an index in the new text to a field still
                            // displaying the old value. Let it set its own caret.
                            selection = nil
                            text = WatchCommentTime.inserting(time, in: text, replacing: range)
                        }
                        .disabled(sending || failed)
                    }
                } footer: { Text("Public on YouTube as \(owner.title)") }
                if failed {
                    Text("Couldn’t confirm this comment. Check YouTube before posting again.")
                }
            }
            .navigationTitle("New comment").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(sending) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Post") {
                        guard !sending, !failed else { return }
                        sending = true
                        Task {
                            do {
                                try await account.postComment(text, video: video.id, owner: owner.id)
                                page.didPost(to: video.id)
                                posted = true
                                dismiss()
                            } catch { sending = false; failed = true }
                        }
                    }
                    .disabled(sending || failed || account.channel?.id != owner.id || !account.allowsActions ||
                              !(1...10_000).contains(text.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count))
                }
            }
            .interactiveDismissDisabled(sending)
        }
    }
}

private struct WatchTimestampButton: View {
    @ObservedObject var player: YouTubePlayback
    let insert: (Double) -> Void

    var body: some View {
        if player.ready, player.duration > 0 {
            Button {
                insert(player.position)
            } label: {
                Label("Insert \(WatchTimeline.timeLabel(player.position))", systemImage: "clock")
                    .monospacedDigit()
            }
            .accessibilityIdentifier("watch.commentTimestamp")
        }
    }
}
