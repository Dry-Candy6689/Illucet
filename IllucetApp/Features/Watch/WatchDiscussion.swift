import SwiftUI

@MainActor
final class WatchVideoPage: ObservableObject {
    @Published private(set) var value: WatchDetails?
    @Published private(set) var loading = false
    @Published private(set) var failed = false
    @Published private(set) var expanded = false
    @Published private(set) var order = WatchCommentOrder.top
    private var request = UUID()
    private var openingID: String?
    var waitingForInitialDiscussion: Bool { openingID != nil && loading }

    func begin(_ video: WatchVideo) {
        request = UUID()
        openingID = video.id
        value = nil
        loading = true
        failed = false
        expanded = false
        order = .top
    }

    /// Publish the video metadata before any requests for comment threads.
    func received(_ summary: WatchDetails?, for id: String) {
        guard openingID == id, let summary, summary.valid(for: id, expanded: false) else { return }
        value = summary
        loading = !summary.commentsAvailable
    }

    func load(_ video: WatchVideo, model: IllucetAppModel, order: WatchCommentOrder = .top, expanded: Bool = false) async {
        openingID = nil
        let stamp = UUID()
        request = stamp
        if value?.video.id != video.id { value = nil }
        loading = true
        failed = false
        defer { if request == stamp { loading = false } }
        do {
            let details: WatchDetails
            if WatchBrowser.useFixture(for: video, model: model) {
                #if DEBUG
                details = Self.sample(video)
                #else
                throw YouTubeError.invalidResponse
                #endif
            } else {
                details = try await model.runtime.watchDetails(for: video.id, sort: order, expanded: expanded)
            }
            guard request == stamp, !Task.isCancelled else { return }
            value = details
            self.order = order
            self.expanded = expanded
        } catch {
            if request == stamp && !Task.isCancelled { failed = true }
        }
    }

    #if DEBUG
    private static func sample(_ video: WatchVideo) -> WatchDetails {
        let chapters = [ExtractedChapter(title: "Opening", startTimeSeconds: 0, endTimeSeconds: 45),
                        .init(title: "In the meadow", startTimeSeconds: 45, endTimeSeconds: 175),
                        .init(title: "Finale", startTimeSeconds: 175, endTimeSeconds: nil)]
        let comments = [
            WatchComment(id: "first", author: "@filmclub", text: "The timing in the opening scene is so good.", likes: 18),
            WatchComment(id: "reply", parent: "first", author: "@studio", text: "Thanks for watching!", likes: 2, creator: true),
            WatchComment(id: "second", author: "@storyboard", text: "Love the way the light changes here.", likes: 6)
        ]
        let description = video.isShort ? """
        Sketchbook in motion
        Materials
        Paper and ink
        Pencil
        Soft eraser
        Colored chalk
        A little patience
        """ : "An offline preview."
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
                        WatchAvatar(name: first.author, avatarID: first.avatarID, size: 28)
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
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var page: WatchVideoPage
    let video: WatchVideo
    var onClose: (() -> Void)?
    @State private var revealed = Set<String>()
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
                    if page.loading { ProgressView().frame(maxWidth: .infinity) }
                    if page.failed {
                        Button("Comments unavailable. Try again") { retry += 1 }.font(.subheadline)
                    }
                    if let details = page.value, details.video.id == video.id, page.order == order {
                        if details.threads.isEmpty && !page.loading && !page.failed {
                            ContentUnavailableView("No public comments available", systemImage: "bubble.left",
                                description: Text("Comments may be turned off or unavailable here."))
                        } else {
                            ForEach(details.threads) { item in
                                thread(item, replies: details.replies(to: item.id))
                            }
                            if !page.expanded && !page.loading &&
                                (details.comments.count >= 16 || (details.commentCount ?? 0) > details.comments.count) {
                                Button("Load more comments") { expanded = true }
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .accessibilityIdentifier("watch.moreComments")
                            }
                            if !details.threads.isEmpty {
                                Text("Showing \(details.comments.count) public comments and replies.")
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
            WatchCommentButton(account: model.watchAccount, video: video)
                .padding(.horizontal, 13).padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(uiColor: .systemBackground))
        .onChange(of: order) { expanded = false; revealed = [] }
        .task(id: "\(order.rawValue)-\(expanded)-\(retry)") {
            guard page.value?.video.id != video.id || page.value?.commentsAvailable != true ||
                order != page.order || expanded != page.expanded || page.failed else { return }
            if page.waitingForInitialDiscussion && retry == 0 && order == .top && !expanded { return }
            await page.load(video, model: model, order: order, expanded: expanded)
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

    private func thread(_ item: WatchComment, replies: [WatchComment]) -> some View {
        let visible = revealed.contains(item.id)
        return VStack(alignment: .leading, spacing: 0) {
            WatchCommentRow(comment: item)
                .background(alignment: .topLeading) {
                    if !replies.isEmpty {
                        Rectangle().fill(.secondary.opacity(0.35)).frame(width: 1).padding(.top, 37).padding(.leading, 16)
                    }
                }
            if !replies.isEmpty {
                if visible {
                    ForEach(replies) { reply in
                        WatchCommentRow(comment: reply).padding(.leading, 45).padding(.top, 16)
                            .background { ReplyConnector(continues: true, anchor: 29) }
                    }
                }
                Button {
                    if !revealed.insert(item.id).inserted { revealed.remove(item.id) }
                } label: {
                    HStack(spacing: 5) {
                        Text(visible ? "Hide replies" : (replies.count == 1 ? "1 reply" : "\(replies.count) replies"))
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

private struct WatchCommentRow: View {
    let comment: WatchComment
    @State private var expanded = false
    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            WatchAvatar(name: comment.author, avatarID: comment.avatarID, size: comment.parent == nil ? 34 : 26)
            VStack(alignment: .leading, spacing: 6) {
                if comment.pinned { Label("Pinned", systemImage: "pin.fill").font(.caption2.bold()) }
                HStack(spacing: 5) {
                    Text(comment.author).lineLimit(1).fontWeight(.medium)
                    if comment.creator { Text("Creator").fontWeight(.bold) }
                    if let age = WatchFormat.age(comment.publishedAt) { Text("· \(age)") }
                }.font(.caption).foregroundStyle(.secondary)
                Text(verbatim: comment.text).font(.body).lineLimit(expanded ? nil : 5).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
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
    let video: WatchVideo
    @State private var connect = false
    @State private var writer: YouTubeChannel?
    @State private var posted = false

    var body: some View {
        Button {
            if let channel = account.channel, account.allowsActions { writer = channel }
            else { connect = true }
        } label: {
            HStack {
                Text(posted ? "Comment submitted" : account.channel == nil ? "Sign in to comment" :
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
            WatchCommentComposer(account: account, video: video, owner: owner, posted: $posted)
        }
    }
}

private struct WatchCommentComposer: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var account: YouTubeAuthorization
    let video: WatchVideo
    let owner: YouTubeChannel
    @Binding var posted: Bool
    @State private var text = ""
    @State private var sending = false
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(video.title).font(.headline)
                    TextField("Write a public comment…", text: $text, axis: .vertical)
                        .lineLimit(4...10).disabled(sending || failed)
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
