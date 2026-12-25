import SwiftUI

/// Optional Watch artwork is a template tinted by the current theme. Builds
/// without that artwork use the corresponding system symbol.
enum WatchGlyph: String, View {
    case like, liked, dislike, disliked, comment, save, saved, share, more, search
    case heart, heartFilled, shortComment, shortSave, shortSaved, shortShare, queue
    case muted, sound, captions, captioned

    private var symbol: String {
        switch self {
        case .like: "hand.thumbsup"
        case .liked: "hand.thumbsup.fill"
        case .dislike: "hand.thumbsdown"
        case .disliked: "hand.thumbsdown.fill"
        case .comment, .shortComment: "text.bubble"
        case .save, .shortSave: "bookmark"
        case .saved, .shortSaved: "bookmark.fill"
        case .share, .shortShare: "arrowshape.turn.up.right"
        case .more: "ellipsis"
        case .search: "magnifyingglass"
        case .heart: "heart"
        case .heartFilled: "heart.fill"
        case .queue: "play.square.stack"
        case .muted: "speaker.slash"
        case .sound: "speaker.wave.2"
        case .captions: "captions.bubble"
        case .captioned: "captions.bubble.fill"
        }
    }

    private var side: CGFloat {
        switch self {
        case .shortComment, .shortSave, .shortSaved, .shortShare, .heart, .heartFilled: 30
        case .more: 22
        case .comment: 20
        case .share: 26
        case .muted, .sound, .captions, .captioned: 20
        default: 25
        }
    }

    var body: some View { sized(nil) }

    @ViewBuilder func sized(_ size: CGFloat?) -> some View {
        let side = size ?? self.side
        let name = "Watch" + rawValue.prefix(1).uppercased() + rawValue.dropFirst()
        if let image = UIImage(named: name) {
            Image(uiImage: image).renderingMode(.template).resizable().interpolation(.high).scaledToFit()
                .rotationEffect(.degrees(self == .more ? 90 : 0))
                .frame(width: side, height: side).accessibilityHidden(true)
        } else {
            Image(systemName: symbol).font(.system(size: side * 0.8, weight: .medium))
                .frame(width: side, height: side).accessibilityHidden(true)
        }
    }
}

/// Shared by the feed, long-form page and vertical viewer. Remote actions are
/// explicit and separate from local viewing preferences and the play queue.
@MainActor
final class WatchActions: ObservableObject {
    enum Panel: Identifiable {
        case playlists(WatchVideo?), queue, connect, discussion(WatchVideo), description(WatchVideo)
        var id: String {
            switch self {
            case .playlists(let v): "lists" + (v?.id ?? "")
            case .queue: "queue"
            case .connect: "connect"
            case .discussion(let v): "comments" + v.id
            case .description(let v): "description" + v.id
            }
        }
    }

    @Published var sheet: Panel?
    @Published var notice: String?
    @Published var failure: String?
    @Published var unsubscribeTarget: WatchVideo?
    @Published private(set) var ratings = [String: WatchRating]()
    @Published private(set) var subscriptions = [String: String]()
    @Published private(set) var writing = false

    func clearAccount() { ratings = [:]; subscriptions = [:] }

    func loadStatus(for video: WatchVideo, account: YouTubeAuthorization) async {
        guard let owner = account.channel?.id, !writing else { return }
        if let value = try? await account.rating(video: video.id, owner: owner), !Task.isCancelled,
           account.channel?.id == owner && !writing {
            ratings[video.id] = value
        }
        if let target = video.channelID, account.channel?.id == owner {
            await loadSubscription(target, account: account)
        }
    }

    func loadSubscription(_ target: String, account: YouTubeAuthorization) async {
        guard let owner = account.channel?.id, !writing, owner != target, !Task.isCancelled else { return }
        do {
            let value = try await account.subscription(target: target, owner: owner)
            if !Task.isCancelled, account.channel?.id == owner, !writing { subscriptions[target] = value }
        } catch { /* No subscription state is asserted on a failed read. */ }
    }

    func rate(_ intent: WatchRating, video: WatchVideo, account: YouTubeAuthorization) {
        guard !writing else { return }
        guard let owner = account.channel?.id, account.allowsActions else { sheet = .connect; return }
        let next: WatchRating = ratings[video.id] == intent ? .none : intent
        writing = true
        Task {
            defer { writing = false }
            do {
                try await account.rate(next, video: video.id, owner: owner)
                ratings[video.id] = next
                notice = next == .none ? "YouTube rating removed" : next == .like ? "Liked on YouTube" : "Disliked on YouTube"
            } catch { report(error) }
        }
    }

    func subscribe(_ video: WatchVideo, account: YouTubeAuthorization, remove: Bool = false) {
        guard !writing, let target = video.channelID else { return }
        guard let owner = account.channel?.id, account.allowsActions else { sheet = .connect; return }
        let existing = subscriptions[target]
        if !remove && existing != nil { unsubscribeTarget = video; return }
        writing = true
        Task {
            defer { writing = false }
            do {
                if remove {
                    guard let existing else { return }
                    try await account.unsubscribe(existing, target: target, owner: owner)
                    subscriptions[target] = nil
                    notice = "Unsubscribed on YouTube"
                } else if let found = try await account.subscription(target: target, owner: owner) {
                    subscriptions[target] = found
                    notice = "Already subscribed"
                } else {
                    subscriptions[target] = try await account.subscribe(to: target, owner: owner)
                    notice = "Subscribed on YouTube"
                }
            } catch { report(error) }
        }
    }

    func download(_ video: WatchVideo, model: IllucetAppModel) {
        let library = model.watchLibrary
        guard library.beginDownload(video.id) else { return }
        notice = "Preparing download…"
        Task {
            defer { library.endDownload(video.id) }
            do {
                try await model.downloadFromWatch(video)
                notice = "Added to Download → Queue"
            } catch is CancellationError { notice = nil }
            catch {
                notice = nil
                failure = model.fixtureMode ? "Choose download options for this sample." :
                    "Couldn’t start this video with the current download defaults. Check the format, account and destination in Download."
            }
        }
    }

    func hideChannel(_ video: WatchVideo, model: IllucetAppModel) {
        if let channel = video.channelID {
            model.watchLibrary.block(channel: channel)
            notice = "Channel hidden from For you"
            return
        }
        guard !model.fixtureMode else { failure = "Channel unavailable."; return }
        notice = "Checking channel…"
        Task {
            guard let details = try? await model.runtime.watchDetails(for: video.id),
                  let channel = details.video.channelID else { failure = "Couldn’t identify this channel."; return }
            model.watchLibrary.block(channel: channel)
            model.watchLibrary.hide(video)
            notice = "Channel hidden from For you"
        }
    }

    func report(_ error: Error) {
        failure = (error as? YouTubeError)?.localizedDescription ?? "Couldn’t confirm the change. Check YouTube before trying again."
    }
}

struct WatchMenuItems: View {
    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var actions: WatchActions
    let video: WatchVideo
    var feedbackFirst = false
    // A Short presents these actions in a sheet. Dismiss it before showing
    // another sheet, such as the playlist picker or account connection.
    var perform: (@escaping () -> Void) -> Void = { $0() }

    var body: some View {
        if feedbackFirst { feedback }
        Button("Download", systemImage: "arrow.down.circle") {
            perform { actions.download(video, model: model) }
        }
        .disabled(library.downloading.contains(video.id))
        if let url = video.url {
            ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
        }
        Divider()
        if library.queue.first?.id == video.id {
            Button("Up next", systemImage: "checkmark") { }.disabled(true)
        } else {
            Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                perform {
                    library.enqueue(video, next: true)
                    actions.notice = "Playing next in Illucet"
                }
            }
        }
        if library.queue.contains(where: { $0.id == video.id }) {
            Button("Remove from queue", systemImage: "text.badge.minus") { perform { library.dequeue(video) } }
        } else {
            Button("Add to queue", systemImage: "text.badge.plus") {
                perform {
                    library.enqueue(video)
                    actions.notice = "Added to play queue"
                }
            }
        }
        Button("Add to playlist", systemImage: "rectangle.stack.badge.plus") {
            perform { actions.sheet = .playlists(video) }
        }
        if video.identifiedShort {
            Button(actions.ratings[video.id] == .dislike ? "Remove dislike" : "Dislike on YouTube", systemImage: "hand.thumbsdown") {
                perform { actions.rate(.dislike, video: video, account: model.watchAccount) }
            }.disabled(actions.writing)
        }
        Button(library.isSaved(video.id) ? "Remove from Saved" : "Save in Illucet",
               systemImage: library.isSaved(video.id) ? "bookmark.slash" : "bookmark") {
            perform { library.toggleSaved(video) }
        }
        Divider()
        if library.record(video.id) != nil {
            Button("Remove from Recent", systemImage: "clock.badge.xmark") { perform { library.remove(video.id) } }
        }
        if !feedbackFirst { feedback }
        if let url = video.url { Link("Open in YouTube", destination: url) }
    }

    private var feedback: some View {
        Group {
            Button("Not interested", systemImage: "eye.slash") {
                perform {
                    library.hide(video)
                    actions.notice = "Video hidden from For you"
                }
            }
            Button("Don’t recommend channel", systemImage: "minus.circle") {
                perform { actions.hideChannel(video, model: model) }
            }
        }
    }
}

struct WatchMoreButton: View {
    let video: WatchVideo
    var iconSize: CGFloat?
    var body: some View {
        Menu { WatchMenuItems(video: video) } label: {
            WatchGlyph.more.sized(iconSize).frame(width: 44, height: 44).contentShape(Rectangle())
        }.accessibilityLabel("More actions for \(video.title)").accessibilityIdentifier("watch.more.\(video.id)")
    }
}

struct WatchRatingButton: View {
    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var actions: WatchActions
    let video: WatchVideo
    var rating = WatchRating.like
    var heart = false
    var count: Int64?
    var iconSize: CGFloat?
    private var active: Bool { actions.ratings[video.id] == rating }
    private var glyph: WatchGlyph {
        if heart { return active ? .heartFilled : .heart }
        if rating == .like { return active ? .liked : .like }
        return active ? .disliked : .dislike
    }

    var body: some View {
        Button {
            actions.rate(rating, video: video, account: model.watchAccount)
        } label: {
            VStack(spacing: 3) {
                glyph.sized(iconSize).foregroundStyle(active ? Color.accentColor : .primary)
                if let count { Text(WatchFormat.compact(count)).font(.caption.weight(.medium)) }
            }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .disabled(actions.writing)
        .accessibilityLabel(rating == .like ? "Like on YouTube" : "Dislike on YouTube")
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("watch.\(rating.rawValue).\(video.id)")
    }
}

struct WatchSaveButton: View {
    @EnvironmentObject private var library: WatchLibrary
    let video: WatchVideo
    var iconSize: CGFloat?
    var labeled = false
    var body: some View {
        let saved = library.isSaved(video.id)
        let glyph: WatchGlyph = video.identifiedShort ? (saved ? .shortSaved : .shortSave) : (saved ? .saved : .save)
        Button { library.toggleSaved(video) } label: {
            HStack(spacing: 7) {
                glyph.sized(iconSize)
                if labeled { Text(saved ? "Saved" : "Save") }
            }
            .padding(.horizontal, labeled ? 15 : 0)
            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(saved ? "Remove from Saved" : "Save in Illucet")
        .accessibilityAddTraits(saved ? .isSelected : [])
        .accessibilityIdentifier("watch.save.\(video.id)")
    }
}

struct WatchSubscribeButton: View {
    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var actions: WatchActions
    let video: WatchVideo
    var wide = false
    var body: some View {
        if let channel = video.channelID, channel != model.watchAccount.channel?.id {
            let active = actions.subscriptions[channel] != nil
            Button {
                actions.subscribe(video, account: model.watchAccount)
            } label: {
                Text(active ? "Subscribed" : "Subscribe")
                    .frame(maxWidth: wide ? .infinity : nil, minHeight: wide ? 27 : nil)
            }
            .font((wide ? Font.body : Font.subheadline).weight(.semibold))
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .tint(active ? .gray : .primary)
            .foregroundStyle(active ? Color.white : Color(uiColor: .systemBackground))
            .disabled(actions.writing)
            .accessibilityIdentifier("watch.subscribe")
        }
    }
}

struct WatchActionPresenter: ViewModifier {
    @EnvironmentObject private var model: IllucetAppModel
    @ObservedObject var actions: WatchActions
    let details: WatchVideoPage
    let play: (WatchSelection) -> Void
    @State private var pending: WatchSelection?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let notice = actions.notice {
                    Text(notice).font(.subheadline.bold())
                        .padding(.horizontal, 18).padding(.vertical, 12)
                        .background(.regularMaterial, in: Capsule()).padding(.top, 6)
                        .allowsHitTesting(false).accessibilityIdentifier("watch.notice")
                }
            }
            .task(id: actions.notice) {
                guard let message = actions.notice else { return }
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                if message == actions.notice { actions.notice = nil }
            }
            .sheet(item: $actions.sheet, onDismiss: {
                if let pending { self.pending = nil; play(pending) }
            }) { panel in
                switch panel {
                case .playlists(let video): lists(queue: false, adding: video)
                case .queue: lists(queue: true, adding: nil)
                case .connect: YouTubeConnectionView(account: model.watchAccount, requestingActions: true)
                case .discussion(let video):
                    WatchDiscussionView(page: details, video: video)
                        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
                case .description(let video) where video.identifiedShort:
                    WatchShortDescription(page: details, video: video)
                case .description(let video):
                    NavigationStack {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                Text(video.title).font(.title3.bold())
                                Text(video.byline).font(.subheadline.bold())
                                Text(verbatim: details.value?.description ?? "No description available.")
                                    .font(.body).textSelection(.enabled)
                                if let url = video.url { Link("Open on YouTube", destination: url) }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding()
                        }
                        .navigationTitle("Description").navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) { Button("Done") { actions.sheet = nil } }
                        }
                    }.presentationDetents([.medium, .large])
                }
            }
            .confirmationDialog("Unsubscribe on YouTube?", isPresented: Binding(
                get: { actions.unsubscribeTarget != nil }, set: { if !$0 { actions.unsubscribeTarget = nil } }
            ), titleVisibility: .visible, presenting: actions.unsubscribeTarget) { video in
                Button("Unsubscribe from \(video.byline)", role: .destructive) {
                    actions.subscribe(video, account: model.watchAccount, remove: true)
                }
            }
            .alert("Flow", isPresented: Binding(
                get: { actions.failure != nil }, set: { if !$0 { actions.failure = nil } }
            )) {
                Button("OK", role: .cancel) { }
            } message: { Text(actions.failure ?? "") }
            .environmentObject(actions)
    }

    private func lists(queue: Bool, adding: WatchVideo?) -> some View {
        WatchListsView(account: model.watchAccount, queue: queue, adding: adding) { video, collection in
            pending = WatchSelection(video: video, collection: collection, isQueue: queue, isPlaylist: !queue)
            actions.sheet = nil
        }
    }
}
