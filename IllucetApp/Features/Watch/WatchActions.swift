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
        case playlists(WatchVideo?), queue, connect, discussion(WatchVideo)
        var id: String {
            switch self {
            case .playlists(let v): "lists" + (v?.id ?? "")
            case .queue: "queue"
            case .connect: "connect"
            case .discussion(let v): "comments" + v.id
            }
        }
    }

    @Published var sheet: Panel?
    @Published var notice: String?
    @Published var failure: String?
    @Published var downloadToRemove: HistoryRecord?
    @Published var unsubscribeTarget: WatchVideo?
    @Published private(set) var writing = false

    func loadStatus(for video: WatchVideo, model: IllucetAppModel) async {
        let account = model.watchAccount
        let state = model.watchLibrary.engagement
        guard let owner = account.channel?.id else {
            if video.channelID != nil { await model.youtubeHome.prepareSubscriptionLabels() }
            return
        }
        let version = state.version(for: video.id)
        if let value = try? await account.rating(video: video.id, owner: owner), !Task.isCancelled,
           account.channel?.id == owner {
            state.received(value, for: video.id, version: version)
        }
        if let target = video.channelID, account.channel?.id == owner {
            await loadSubscription(target, model: model)
        }
    }

    func loadSubscription(_ target: String, model: IllucetAppModel) async {
        await loadSubscriptions([target], model: model)
    }

    func loadSubscriptions(_ targets: [String], model: IllucetAppModel) async {
        let account = model.watchAccount
        let state = model.watchLibrary.engagement
        if account.channel == nil, !targets.isEmpty { await model.youtubeHome.prepareSubscriptionLabels(); return }
        guard let owner = account.channel?.id, !writing, !Task.isCancelled else { return }
        let requested = targets.filter { $0 != owner }
        guard !requested.isEmpty else { return }
        let previous = state.subscriptions
        do {
            let values = try await account.subscriptions(targets: requested, owner: owner)
            guard !Task.isCancelled, account.channel?.id == owner, !writing, model.watchLibrary.engagement === state else { return }
            for target in requested where state.subscriptions[target] == previous[target] {
                state.subscription(values[target], for: target)
            }
        } catch { /* Retain the last confirmed state if YouTube is unavailable. */ }
    }

    @discardableResult
    func rate(_ intent: WatchRating, video: WatchVideo, model: IllucetAppModel) -> Bool {
        let account = model.watchAccount
        guard let owner = account.channel?.id, account.allowsActions else { sheet = .connect; return false }
        let state = model.watchLibrary.engagement
        return state.toggle(intent, id: video.id) { next in
            guard account.channel?.id == owner else { throw CancellationError() }
            try await account.rate(next, video: video.id, owner: owner)
        } failed: { [weak self] error in
            if account.channel?.id == owner { self?.report(error) }
        }
    }

    func subscribe(_ video: WatchVideo, model: IllucetAppModel, remove: Bool = false) {
        let account = model.watchAccount
        let state = model.watchLibrary.engagement
        guard !writing, let target = video.channelID else { return }
        guard let owner = account.channel?.id, account.allowsActions else { sheet = .connect; return }
        let existing = state.subscriptions[target]
        if !remove && existing != nil { unsubscribeTarget = video; return }
        writing = true
        Task {
            defer { writing = false }
            do {
                if remove {
                    guard let existing else { return }
                    try await account.unsubscribe(existing, target: target, owner: owner)
                    state.subscription(nil, for: target)
                    if model.watchLibrary.engagement === state {
                        model.watchLibrary.alerts.set(.none, channel: target, name: video.byline)
                    }
                    notice = "Unsubscribed on YouTube"
                } else if let found = try await account.subscription(target: target, owner: owner) {
                    state.subscription(found, for: target)
                    notice = "Already subscribed"
                } else {
                    state.subscription(try await account.subscribe(to: target, owner: owner), for: target)
                    state.refreshDirectoryOnReturn()
                    notice = "Subscribed on YouTube"
                }
            } catch { report(error) }
        }
    }

    func enqueue(_ video: WatchVideo, next: Bool, library: WatchLibrary) {
        library.enqueue(video, next: next)
        notice = next ? "Playing next in Illucet" : "Added to play queue"
    }

    func notInterested(_ video: WatchVideo, library: WatchLibrary) {
        library.hide(video)
        notice = "Video hidden from For you"
    }

    func download(_ video: WatchVideo, status: FlowDownloadStatus?, model: IllucetAppModel) {
        // A menu may still show Cancel when the transfer finishes. Never reinterpret
        // a stale button as permission to remove a saved file or cancel a newer job.
        guard let status else {
            model.startFlowDownload(video) { [weak self] in
                self?.failure = "Couldn’t prepare this download. Check your connection and Flow’s download settings."
            }
            return
        }
        guard status.videoID == video.id, let current = model.flowDownloadStatus(video.id),
              current.id == status.id else { return }
        if status.canStop, current.canStop {
            model.cancelFlowDownload(current)
        } else if status.phase == .failed, current.phase == .failed {
            model.retryFlowDownload(current)
        } else if status.phase == .saved, current.phase == .saved {
            downloadToRemove = model.flowFilesByVideo[video.id]
        }
    }

    func hideChannel(_ video: WatchVideo, model: IllucetAppModel) {
        let library = model.watchLibrary
        library.hide(video)
        if let channel = video.channelID {
            library.block(channel: channel, handle: video.handle)
            notice = "Channel hidden from For you"
            return
        }
        notice = "Hidden from For you"
        guard !model.fixtureMode else { return }
        let owner = library.profile
        Task {
            let details = try? await model.runtime.watchDetails(for: video.id)
            guard library.profile == owner, library.feedback.hidden.contains(video.id) else { return }
            guard let found = details?.video, found.id == video.id, let channel = found.channelID else {
                notice = "Video hidden. Couldn’t identify its channel."
                return
            }
            library.block(channel: channel, handle: found.handle ?? video.handle)
            notice = "Channel hidden from For you"
        }
    }

    func report(_ error: Error) {
        failure = (error as? YouTubeError)?.localizedDescription ?? "Couldn’t confirm the change. Check YouTube before trying again."
    }
}

struct WatchPlayerShare<Content: View>: View {
    @AppStorage("watch.shareTime") private var shareTime = false
    let video: WatchVideo
    let position: Double
    @ViewBuilder let content: () -> Content

    var body: some View {
        let start = shareTime ? position : 0
        if let url = video.shareURL(at: start) {
            ShareLink(item: url, label: content)
                .accessibilityLabel("Share video")
                .accessibilityValue(start >= 1 ? "From \(WatchTimeline.timeLabel(start))" : "From start")
                .accessibilityIdentifier("watch.share")
        }
    }
}

/// For transfers with an unknown length the spinner means work is ongoing.
struct FlowDownloadIcon: View {
    let status: FlowDownloadStatus?

    var body: some View {
        switch status?.phase {
        case .active, .preparing, .paused:
            ZStack {
                if let fraction = status?.fraction {
                    Circle().stroke(.secondary.opacity(0.35), lineWidth: 2.5)
                    Circle().trim(from: 0, to: fraction).stroke(.tint, style: .init(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.18), value: fraction)
                } else {
                    ProgressView().controlSize(.regular)
                }
                Image(systemName: "stop.fill").font(.system(size: 9, weight: .bold))
            }.frame(width: 24, height: 24)
        case .stopping: ProgressView().controlSize(.small)
        case .saved: Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
        case .failed: Image(systemName: "arrow.clockwise.circle")
        case nil: Image(systemName: "arrow.down.to.line")
        }
    }
}

struct WatchDownloadButton: View {
    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var actions: WatchActions
    let video: WatchVideo
    var labeled = false
    var menu = false
    var perform: (@escaping () -> Void) -> Void = { $0() }

    var body: some View {
        let status = model.flowDownloadStatus(video.id)
        let label = actionTitle(status)
        Button {
            perform { actions.download(video, status: status, model: model) }
        } label: {
            if menu {
                Label(label, systemImage: symbol(status))
            } else if labeled {
                HStack(spacing: 7) {
                    FlowDownloadIcon(status: status)
                    Text(status?.phase == .saved ? "Downloaded" : status?.percent ?? label)
                        .monospacedDigit()
                }
                .padding(.horizontal, 15).frame(height: 44)
                .background(.primary.opacity(0.095), in: Capsule())
            } else {
                FlowDownloadIcon(status: status)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
        }
        .disabled(status?.phase == .stopping)
        .accessibilityLabel(!menu && status == nil ? "Download video" : label)
        .accessibilityValue(status?.detail ?? "")
        .accessibilityIdentifier(menu ? "watch.downloadMenu" : "watch.downloadVideo")
    }

    private func actionTitle(_ status: FlowDownloadStatus?) -> String {
        guard let status else { return "Download" }
        switch status.phase {
        case .saved: return "Remove download"
        case .failed: return "Retry download"
        case .stopping: return "Cancelling"
        default:
            if menu, let percent = status.percent { return "Cancel download · " + percent }
            return "Cancel download"
        }
    }

    private func symbol(_ status: FlowDownloadStatus?) -> String {
        switch status?.phase {
        case nil: "arrow.down.circle"
        case .saved: "checkmark.circle.fill"
        case .failed: "arrow.clockwise"
        default: "stop.circle"
        }
    }
}

/// Also keep cancellation visible if the card's shortcuts don't include Download.
struct FlowCardTransfer: View {
    @EnvironmentObject private var model: IllucetAppModel
    let video: WatchVideo

    var body: some View {
        if let status = model.flowDownloadStatus(video.id), status.phase != .saved {
            WatchDownloadButton(video: video)
                .background(.ultraThinMaterial, in: Circle())
                .padding(8)
                .accessibilityIdentifier("watch.cardTransfer." + video.id)
        }
    }
}

struct WatchMenuItems: View {
    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var actions: WatchActions
    let video: WatchVideo
    var shortMenu = false
    var showDownload = true
    var playerActions = false
    var shortSharePosition: Double?
    // A Short presents these actions in a sheet. Dismiss it before showing
    // another sheet, such as the playlist picker or account connection.
    var perform: (@escaping () -> Void) -> Void = { $0() }

    var body: some View {
        if shortMenu { feedback }
        if !playerActions {
            if showDownload { WatchDownloadButton(video: video, menu: true, perform: perform) }
            if let position = shortSharePosition {
                WatchPlayerShare(video: video, position: position) { Label("Share", systemImage: "square.and.arrow.up") }
            } else if !shortMenu, let url = video.url {
                ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
            }
            if !shortMenu || showDownload || shortSharePosition != nil { Divider() }
        }
        if !shortMenu {
            if library.queue.first?.id == video.id {
                Button("Up next", systemImage: "checkmark") { }.disabled(true)
            } else {
                Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                    perform { actions.enqueue(video, next: true, library: library) }
                }
            }
            if library.queue.contains(where: { $0.id == video.id }) {
                Button("Remove from queue", systemImage: "text.badge.minus") { perform { library.dequeue(video) } }
            } else {
                Button("Add to queue", systemImage: "text.badge.plus") {
                    perform { actions.enqueue(video, next: false, library: library) }
                }
            }
            Button("Add to playlist", systemImage: "rectangle.stack.badge.plus") {
                perform { actions.sheet = .playlists(video) }
            }
            if video.identifiedShort {
                Button(model.watchLibrary.engagement.ratings[video.id] == .dislike ? "Remove dislike" : "Dislike on YouTube", systemImage: "hand.thumbsdown") {
                    perform { actions.rate(.dislike, video: video, model: model) }
                }.disabled(actions.writing)
            }
            Button(library.isSaved(video.id) ? "Remove from Saved" : (library.incognito ? "Save temporarily" : "Save in Illucet"),
                   systemImage: library.isSaved(video.id) ? "bookmark.slash" : "bookmark") {
                perform { library.toggleSaved(video) }
            }
            Divider()
        }
        if library.record(video.id) != nil {
            Button("Remove from Recent", systemImage: "clock.badge.xmark") { perform { library.remove(video.id) } }
        }
        if !shortMenu { feedback }
        if let url = video.url {
            Link(destination: url) { Label("Open in YouTube", systemImage: "play.rectangle.fill") }
        }
    }

    private var feedback: some View {
        Group {
            Button("Not interested", systemImage: "eye.slash") {
                perform { actions.notInterested(video, library: library) }
            }
            Button("Don’t recommend channel", systemImage: "minus.circle") {
                perform { actions.hideChannel(video, model: model) }
            }
        }
    }
}

struct WatchMoreButton: View {
    let video: WatchVideo
    var playerActions = false
    var iconSize: CGFloat?
    var body: some View {
        Menu { WatchMenuItems(video: video, playerActions: playerActions) } label: {
            WatchGlyph.more.sized(iconSize).frame(width: 44, height: 44).contentShape(Rectangle())
        }.accessibilityLabel("More actions for \(video.title)").accessibilityIdentifier("watch.more.\(video.id)")
    }
}

private struct WatchLikeBurst: View {
    let progress: CGFloat

    var body: some View {
        Canvas { context, size in
            let colors: [Color] = [.orange, .pink, .yellow, .purple, .mint]
            context.opacity = 1 - Double(progress * progress)
            context.translateBy(x: size.width / 2, y: size.height / 2 - 5)
            for n in 0..<12 {
                context.rotate(by: .degrees(30))
                let radius: CGFloat = 12 + (n.isMultiple(of: 2) ? 19 : 14) * sqrt(progress)
                let rect = CGRect(x: -1.2, y: -radius, width: 2.4, height: (1 - progress) * 5 + 1.5)
                context.fill(Path(roundedRect: rect, cornerRadius: 1.2), with: .color(colors[n % colors.count]))
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct WatchRatingButton: View {
    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var actions: WatchActions
    let video: WatchVideo
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var celebration = 0
    var rating = WatchRating.like
    var heart = false
    var count: Int64?
    var iconSize: CGFloat?
    private var active: Bool { model.watchLibrary.engagement.ratings[video.id] == rating }
    private var glyph: WatchGlyph {
        if heart { return active ? .heartFilled : .heart }
        if rating == .like { return active ? .liked : .like }
        return active ? .disliked : .dislike
    }

    var body: some View {
        Button {
            if actions.rate(rating, video: video, model: model), !reduceMotion { celebration &+= 1 }
        } label: {
            VStack(spacing: 3) {
                glyph.sized(iconSize).foregroundStyle(active ? Color.accentColor : .primary)
                    .keyframeAnimator(initialValue: CGFloat.zero, trigger: celebration) { thumb, progress in
                        let up = rating == .like
                        let jump = up ? -sin(progress * .pi) * 6 : pow(sin(progress * .pi * 2), 2) * 4
                        thumb
                            .rotationEffect(.degrees(up ? -12 * sin(Double(progress) * .pi) : 0))
                            .scaleEffect(up ? 1 + sin(progress * .pi) * 0.22 : 1)
                            .offset(y: jump)
                            .overlay {
                                if up && progress > 0 && progress < 0.85 {
                                    WatchLikeBurst(progress: progress / 0.85).frame(width: 74, height: 74)
                                }
                            }
                    } keyframes: { _ in
                        MoveKeyframe(0)
                        LinearKeyframe(1, duration: 0.46)
                    }
                if let count { Text(WatchFormat.compact(count)).font(.caption.weight(.medium)) }
            }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(rating == .like ? "Like on YouTube" : "Dislike on YouTube")
        .accessibilityValue(count.map(WatchFormat.compact) ?? "")
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("watch.\(rating.rawValue).\(video.id)")
    }
}

struct WatchSaveButton: View {
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var actions: WatchActions
    @State private var confirmRemoval: YouTubePlaylist?
    let video: WatchVideo
    var iconSize: CGFloat?
    var labeled = false
    var body: some View {
        let destination = library.engagement.destination
        let saved = library.contains(video.id, in: destination ?? .saved)
        let name = destination.flatMap { library.playlistName($0) }
        let glyph: WatchGlyph = video.identifiedShort ? (saved ? .shortSaved : .shortSave) : (saved ? .saved : .save)
        Button {
            guard let destination, name != nil else { actions.sheet = .playlists(video); return }
            if case .youtube(let list) = destination {
                guard model.watchAccount.allowsActions else { actions.sheet = .playlists(video); return }
                if library.engagement.playlistEntries[list.id]?[video.id]?.alreadyPresent == true {
                    confirmRemoval = list
                    return
                }
            }
            change(destination, add: !saved)
        } label: {
            HStack(spacing: 7) {
                glyph.sized(iconSize)
                if labeled { Text(saved ? "Saved" : "Save") }
            }
            .padding(.horizontal, labeled ? 15 : 0)
            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .disabled(library.engagement.saving)
        .contextMenu {
            Button("Add to playlist", systemImage: "rectangle.stack.badge.plus") { actions.sheet = .playlists(video) }
        }
        .confirmationDialog("Remove this existing YouTube playlist entry?", isPresented: Binding(
            get: { confirmRemoval != nil }, set: { if !$0 { confirmRemoval = nil } }
        ), titleVisibility: .visible, presenting: confirmRemoval) { list in
            Button("Remove from \(list.snippet.title)", role: .destructive) { change(.youtube(list), add: false) }
        }
        .accessibilityLabel(name.map { saved ? "Remove from \($0)" : "Save to \($0)" } ?? "Save to playlist")
        .accessibilityAddTraits(saved ? .isSelected : [])
        .accessibilityIdentifier("watch.save.\(video.id)")
    }

    private func change(_ destination: WatchSaveDestination, add: Bool) {
        let session = library.engagement
        Task {
            guard library.engagement === session, session.destination == destination, !session.saving else { return }
            do {
                actions.notice = try await library.setSaved(add, video: video, in: destination, account: model.watchAccount)
            } catch {
                guard library.engagement === session else { return }
                session.destination = nil
                actions.failure = "Couldn’t confirm this change. Check the playlist before trying again."
            }
        }
    }
}

struct WatchSubscribeButton: View {
    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var actions: WatchActions
    let video: WatchVideo
    var wide = false
    var identifier = "watch.subscribe"
    var preview = false

    private var owner: String? {
        model.watchAccount.channel?.id ?? model.youtubeHome.identity?.channel.id
    }

    private func readOnlySubscription(_ target: String) -> Bool {
        model.watchAccount.channel == nil && model.youtubeHome.directory?.ids.contains(target) == true
    }

    var body: some View {
        if let channel = video.channelID, channel != owner {
            let subscribed = model.watchLibrary.engagement.subscriptions[channel] != nil
            let readOnly = readOnlySubscription(channel)
            if preview {
                if subscribed || readOnly {
                    Image(systemName: readOnly ? "checkmark" : "bell").padding(8)
                        .background(.white.opacity(0.16), in: Capsule())
                } else {
                    Text("Subscribe").font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .foregroundStyle(.black).background(.white, in: Capsule())
                }
            } else if readOnly {
                Menu {
                    Button("Manage with Google", systemImage: "person.crop.circle") { actions.sheet = .connect }
                    if let url = URL(string: "https://www.youtube.com/channel/" + channel) {
                        Link("Open in YouTube", destination: url)
                    }
                } label: {
                    HStack(spacing: 6) {
                        if wide { Text("Subscribed") } else { Image(systemName: "checkmark") }
                        Image(systemName: "chevron.down").font(.caption.bold())
                    }
                    .frame(maxWidth: wide ? .infinity : nil, minHeight: 34)
                    .padding(.horizontal, 13)
                    .background(.primary.opacity(0.1), in: Capsule())
                    .frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel("Subscribed to \(video.byline)")
                    .accessibilityIdentifier(identifier)
            } else if subscribed {
                WatchBell(alerts: model.watchLibrary.alerts, channel: channel, name: video.creator ?? video.byline,
                          wide: wide, unsubscribe: { actions.unsubscribeTarget = video })
                    .disabled(actions.writing)
            } else {
                Button {
                    actions.subscribe(video, model: model)
                } label: {
                    Text("Subscribe").frame(maxWidth: wide ? .infinity : nil, minHeight: wide ? 27 : nil)
                }
                .font((wide ? Font.body : Font.subheadline).weight(.semibold))
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                .tint(.primary).foregroundStyle(Color(uiColor: .systemBackground))
                .disabled(actions.writing)
                .accessibilityIdentifier(identifier)
            }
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
                }
            }
            .confirmationDialog("Unsubscribe on YouTube?", isPresented: Binding(
                get: { actions.unsubscribeTarget != nil }, set: { if !$0 { actions.unsubscribeTarget = nil } }
            ), titleVisibility: .visible, presenting: actions.unsubscribeTarget) { video in
                Button("Unsubscribe from \(video.byline)", role: .destructive) {
                    actions.subscribe(video, model: model, remove: true)
                }
            }
            .flowRemovalConfirmation($actions.downloadToRemove)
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
