import AVKit
import SwiftUI

/// Index the actual exported files. Never pass a remote URL to the offline player.
struct WatchDownloadFile: Identifiable, Sendable {
    let id: UUID
    let recordID: UUID
    let videoID: String
    let title: String
    let channel: String?
    let duration: Double?
    let url: URL
    // Keep access to an authorized folder alive for the player and its poster.
    let access: SavedOutputAccessSession

    static func available(_ records: [HistoryRecord], resolver: SavedOutputResolver = .init(),
                          fallbackBookmark: Data? = nil) -> [Self] {
        var seen = Set<URL>()
        return records.sorted { $0.completedAt > $1.completedAt }.compactMap { record in
            guard !Task.isCancelled, record.status == .completed, !record.isImageOutput, !record.isSubtitlesOnly,
                  let original = record.fileURL, original.isFileURL,
                  ["mp4", "m4v", "mov", "mkv", "webm", "mp3", "m4a", "aac", "wav", "flac", "ogg", "opus"].contains(original.pathExtension.lowercased()) else { return nil }
            let access = resolver.open(record, fallbackBookmark: fallbackBookmark)
            guard let local = access.urls[original], local.isFileURL,
                  let attributes = try? local.resourceValues(forKeys: [.isRegularFileKey, .ubiquitousItemDownloadingStatusKey]),
                  attributes.isRegularFile == true, attributes.ubiquitousItemDownloadingStatus != .notDownloaded,
                  seen.insert(local).inserted else { return nil }
            return Self(id: record.jobID, recordID: record.id, videoID: record.videoID, title: record.title, channel: record.channel,
                        duration: record.probe?.durationSeconds, url: local, access: access)
        }
    }
}

/// Only persist job identities. Exports added since the last rearrangement
/// lead the list. Missing files and repeated IDs never displace a playable row.
enum WatchDownloadOrder {
    static let key = "watch.downloadOrder"

    static func sorted<T: Identifiable>(_ files: [T], saved: [String]) -> [T] where T.ID == UUID {
        var byID = Dictionary(files.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let arranged = saved.compactMap { UUID(uuidString: $0) }.compactMap { byID.removeValue(forKey: $0) }
        return files.compactMap { byID.removeValue(forKey: $0.id) } + arranged
    }
}

struct WatchDownloadsView: View {
    @EnvironmentObject private var model: IllucetAppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var backDrag: CGFloat = 0
    @Binding var selected: WatchDownloadFile?
    let managing: Bool
    let dismiss: () -> Void
    @State private var rows: [WatchDownloadFile]?
    @State private var refreshID = UUID()
    @State private var removal: [HistoryRecord]?
    @State private var forgetting: HistoryRecord?
    @State private var query = ""
    @State private var searching = false
    @State private var editing = false
    @State private var marked: Set<UUID> = []
    @State private var mini = false
    @State private var full = false
    @AppStorage("watch.openFullScreen") private var openFullScreen = false

    private var matches: [WatchDownloadFile] {
        (rows ?? []).filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) ||
            ($0.channel?.localizedCaseInsensitiveContains(query) == true) }
    }

    private var pending: [FlowDownloadStatus] {
        model.pendingFlowDownloads.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
    }

    private var unavailable: [HistoryRecord] {
        guard managing else { return [] }
        return model.flowDownloadHistory.filter {
            $0.status == .completed && (model.missingFlowFiles.contains($0.id) || model.conflictingFlowFiles.contains($0.id)) &&
            (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.channel?.localizedCaseInsensitiveContains(query) == true)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if searching {
                    TextField("Search downloads", text: $query)
                        .textFieldStyle(.roundedBorder).padding(.horizontal).padding(.bottom, 8)
                }
                if editing { selectionBar }
                if managing { library } else { shelf }
            }
            .navigationTitle("Downloads").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back", systemImage: "chevron.left") { dismiss() }
                        .accessibilityIdentifier(managing ? "watch.leaveOffline" : "watch.downloadBack")
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if !editing {
                        Button("Search downloads", systemImage: "magnifyingglass") { searching.toggle(); query = "" }
                    }
                    if managing {
                        Button(editing ? "Done" : "Edit") {
                            searching = false
                            query = ""
                            marked.removeAll()
                            editing.toggle()
                        }.disabled(rows?.isEmpty != false && !editing)
                         .accessibilityIdentifier("watch.editDownloads")
                    } else {
                        Button("Leave offline view", systemImage: "airplane") { dismiss() }
                            .accessibilityIdentifier("watch.leaveOffline")
                    }
                }
            }
            .modifier(FlowRemovalConfirmation(records: $removal))
            .confirmationDialog("Remove from Flow?", isPresented: Binding(
                get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }
            ), titleVisibility: .visible, presenting: forgetting) { record in
                Button("Remove from Flow", role: .destructive) {
                    Task { await model.forgetUnavailableDownload(record) }
                }
                Button("Keep", role: .cancel) {}
            } message: { record in
                Text("This removes the entry for “\(record.title)” and its saved discussion. Media files stay where they are.")
            }
            .task(id: model.flowMediaRecords) { await reload() }
        }
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
        .accessibilityHidden(selected != nil && !mini)
        .gesture(WatchPageBackSwipe(translation: $backDrag, reduceMotion: reduceMotion,
                                    allowLeft: false, close: dismiss, enabled: selected == nil))
        .offset(x: reduceMotion ? 0 : backDrag)
        .overlay {
            if let file = selected {
                WatchFloatingPlayer(minimized: mini, bottomInset: 0) {
                    WatchLocalPlayer(file: file, full: $full, mini: $mini,
                                     previous: step(from: file, by: -1), advance: step(from: file, by: 1),
                                     close: { selected = nil })
                        .id(file.id)
                        .accessibilityAddTraits(mini ? [] : .isModal)
                }
            }
        }
    }

    private var selectionBar: some View {
        HStack {
            let all = !marked.isEmpty && marked.count == rows?.count
            Button(all ? "Deselect all" : "Select all") {
                marked = all ? [] : Set((rows ?? []).map(\.id))
            }.accessibilityIdentifier("watch.selectDownloads")
            Spacer()
            Button(role: .destructive) { confirm(marked) } label: {
                Label(marked.isEmpty ? "Delete" : "Delete (\(marked.count))", systemImage: "trash")
            }.disabled(marked.isEmpty || model.isRemovingHistoryFiles)
                .accessibilityIdentifier("watch.deleteDownloads")
        }.padding(.horizontal).frame(minHeight: 44)
    }

    @ViewBuilder private var status: some View {
        if rows == nil { ProgressView().padding() }
        else if matches.isEmpty && pending.isEmpty && unavailable.isEmpty {
            ContentUnavailableView(query.isEmpty ? "No offline downloads" : "No matches",
                systemImage: query.isEmpty ? "arrow.down.circle" : "magnifyingglass",
                description: Text(query.isEmpty ? "Tap Download on a video to watch it offline." : "Try another title or channel."))
        }
    }

    private var library: some View {
        List {
            ForEach(pending) { status in FlowTransferRow(status: status) }
            status.listRowSeparator(.hidden)
            ForEach(unavailable) { record in
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(record.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        Text(model.conflictingFlowFiles.contains(record.id)
                             ? "Another download uses this location." : "File unavailable. Pull to refresh.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !editing {
                        Button("Remove from Flow", systemImage: "minus.circle") { forgetting = record }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                            .accessibilityIdentifier("watch.unavailableLocal." + record.jobID.uuidString)
                    }
                }
            }
            ForEach(matches) { file in
                HStack(spacing: 8) {
                    Button {
                        if editing {
                            if !marked.insert(file.id).inserted { marked.remove(file.id) }
                        } else { play(file) }
                    } label: {
                        HStack(spacing: 10) {
                            if editing {
                                Image(systemName: marked.contains(file.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.title3).foregroundStyle(marked.contains(file.id) ? Color.accentColor : .secondary)
                            }
                            WatchLocalPoster(file: file, compact: true).frame(width: editing ? 80 : 110)
                            metadata(file)
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("watch.local.\(file.id)")
                    .accessibilityAddTraits(marked.contains(file.id) ? .isSelected : [])
                    if !editing {
                        Button(role: .destructive) { confirm([file.id]) } label: {
                            Image(systemName: "trash").frame(width: 44, height: 44).contentShape(Rectangle())
                        }.buttonStyle(.borderless)
                            .accessibilityLabel("Delete \(file.title)").accessibilityIdentifier("watch.removeLocal.\(file.id)")
                    }
                }
                .swipeActions(allowsFullSwipe: false) {
                    if !editing {
                        Button("Delete", systemImage: "trash", role: .destructive) { confirm([file.id]) }
                    }
                }
                .accessibilityAction(named: "Move up") { move(file, by: -1) }
                .accessibilityAction(named: "Move down") { move(file, by: 1) }
                .moveDisabled(!editing)
            }.onMove(perform: moveRows)
        }
        .listStyle(.plain)
        .environment(\.editMode, .constant(editing ? .active : .inactive))
        .refreshable { await reload() }
    }

    private var shelf: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let columns = size.width >= 990 && size.width > size.height ? 3 : size.width >= 660 ? 2 : 1
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(pending) { status in FlowTransferRow(status: status) }
                    status
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: columns), spacing: 22) {
                        ForEach(matches) { file in
                            Button { play(file) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    WatchLocalPoster(file: file)
                                    metadata(file)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityIdentifier("watch.local.\(file.id)")
                        }
                    }
                }.padding(.horizontal, 16).padding(.bottom, 24)
            }.refreshable { await reload() }
        }
    }

    private func metadata(_ file: WatchDownloadFile) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(file.title).font(managing ? .subheadline.weight(.semibold) : .headline).lineLimit(2)
            Label(file.channel ?? file.url.pathExtension.uppercased(), systemImage: "checkmark.circle.fill")
                .font(managing ? .caption : .subheadline).foregroundStyle(.secondary).lineLimit(1)
        }.multilineTextAlignment(.leading)
    }

    private func play(_ file: WatchDownloadFile) {
        guard model.flowMediaRecords.contains(where: { $0.id == file.recordID }) else { return }
        mini = false
        full = openFullScreen
        selected = file
    }

    /// A download is a local list, never a reason to start the online queue.
    private func step(from file: WatchDownloadFile, by delta: Int) -> (() -> Void)? {
        guard !editing, removal == nil, forgetting == nil, !model.isRemovingHistoryFiles,
              let rows, let i = rows.firstIndex(where: { $0.id == file.id }), rows.indices.contains(i + delta) else { return nil }
        return {
            guard selected?.recordID == file.recordID, !editing, removal == nil, forgetting == nil,
                  !model.isRemovingHistoryFiles, let current = self.rows,
                  let index = current.firstIndex(where: { $0.recordID == file.recordID }),
                  current.indices.contains(index + delta) else { return }
            let target = current[index + delta]
            guard model.flowMediaRecords.contains(where: { $0.id == target.recordID }) else { return }
            selected = target
        }
    }

    private func confirm(_ ids: Set<UUID>) {
        let records = model.flowDownloadHistory.filter { ids.contains($0.jobID) && $0.status == .completed }
        if !records.isEmpty { removal = records }
    }

    private func move(_ file: WatchDownloadFile, by step: Int) {
        guard query.isEmpty, let rows, let i = rows.firstIndex(where: { $0.id == file.id }),
              rows.indices.contains(i + step) else { return }
        moveRows(from: [i], to: step > 0 ? i + 2 : i - 1)
    }

    private func moveRows(from offsets: IndexSet, to index: Int) {
        guard var rows, query.isEmpty, offsets.allSatisfy(rows.indices.contains), (0...rows.count).contains(index) else { return }
        rows.move(fromOffsets: offsets, toOffset: index)
        self.rows = rows
        model.watchPreferences.set(rows.map { $0.id.uuidString }, forKey: WatchDownloadOrder.key)
    }

    private func reload() async {
        let id = UUID()
        refreshID = id
        let records = model.flowMediaRecords
        let resolver = model.outputResolver, bookmark = model.outputFolderBookmark
        let scan = Task.detached(priority: .userInitiated) {
            WatchDownloadFile.available(records, resolver: resolver, fallbackBookmark: bookmark)
        }
        let result = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
        guard !Task.isCancelled, refreshID == id, records == model.flowMediaRecords else { return }
        model.updateFlowAvailability(records: records, files: result)
        let saved = model.watchPreferences.stringArray(forKey: WatchDownloadOrder.key) ?? []
        rows = WatchDownloadOrder.sorted(result, saved: saved)
        let available = Set(result.map(\.id))
        if let selected {
            // Publication can issue a new history ID for the same job. Keep
            // its player mounted only while the same media is still present.
            self.selected = result.first {
                $0.id == selected.id && $0.videoID == selected.videoID && $0.url == selected.url
            }
        }
        marked.formIntersection(available)
        if result.isEmpty { editing = false }
    }
}

private struct FlowTransferRow: View {
    @EnvironmentObject private var model: IllucetAppModel
    let status: FlowDownloadStatus

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text(status.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(status.detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                if let fraction = status.fraction, status.phase == .active {
                    ProgressView(value: fraction)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if status.phase == .failed || status.phase == .paused {
                Button(status.phase == .paused ? "Resume" : "Retry") { model.retryFlowDownload(status) }
                    .font(.subheadline.weight(.medium))
                    .accessibilityIdentifier("watch.retryLocal." + status.videoID)
            }
            Button { model.cancelFlowDownload(status) } label: {
                if status.phase == .failed { Image(systemName: "xmark.circle").font(.title2) }
                else { FlowDownloadIcon(status: status) }
            }
            .frame(width: 44, height: 44)
            .disabled(status.phase == .stopping)
            .accessibilityLabel(status.phase == .failed ? "Dismiss download" : "Cancel download")
            .accessibilityValue(status.detail)
            .accessibilityIdentifier("watch.cancelLocal." + status.videoID)
        }.buttonStyle(.borderless)
            .padding(12).background(.primary.opacity(0.07), in: .rect(cornerRadius: 14))
    }
}

extension View {
    func flowRemovalConfirmation(_ record: Binding<HistoryRecord?>) -> some View {
        modifier(FlowRemovalConfirmation(records: Binding(
            get: { record.wrappedValue.map { [$0] } },
            set: { record.wrappedValue = $0?.first }
        )))
    }
}

private struct FlowRemovalConfirmation: ViewModifier {
    @EnvironmentObject private var model: IllucetAppModel
    @Binding var records: [HistoryRecord]?

    func body(content: Content) -> some View {
        let count = records?.count ?? 0
        let legacy = records?.filter { !$0.isFlowDownload }.count ?? 0
        let title = count == 1 ? "Remove this download?" : "Remove \(count) downloads?"
        content.confirmationDialog(title, isPresented: Binding(
            get: { records != nil }, set: { if !$0 { records = nil } }
        ), titleVisibility: .visible, presenting: records) { items in
            Button(legacy > 0 ? "Remove from Flow" : count == 1 ? "Remove download" : "Remove downloads", role: .destructive) {
                Task { await model.removeFlowFiles(items) }
            }
            if legacy > 0 {
                Button("Delete including Illucet originals", role: .destructive) {
                    Task { await model.removeFlowFiles(items, deleteOriginals: true) }
                }
            }
            Button("Keep", role: .cancel) {}
        } message: { items in
            if legacy > 0 {
                Text("Removing from Flow deletes Flow copies and keeps \(legacy) older Illucet \(legacy == 1 ? "original" : "originals"). Deleting originals also removes their files and download history from Illucet.")
            } else if items.count == 1, let item = items.first {
                Text("This deletes the offline copy of “\(item.title)” from Flow.")
            } else {
                Text("This deletes the selected offline copies from Flow.")
            }
        }
    }
}

private struct WatchLocalPoster: View {
    @EnvironmentObject private var model: IllucetAppModel
    let file: WatchDownloadFile
    var compact = false
    @State private var likes: Int64?
    @State private var image: CGImage?

    var body: some View {
        Color(white: 0.13).aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else {
                    Image(systemName: "play.circle").font(.largeTitle).foregroundStyle(.white)
                }
            }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                if !compact, let likes {
                    WatchLocalVotes(likes: likes)
                        .font(.caption.bold()).foregroundStyle(.white)
                        .padding(5).background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 6)).padding(7)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !compact, let duration = file.duration, duration > 0 {
                    Text(WatchTimeline.timeLabel(duration)).font(.caption.bold()).foregroundStyle(.white)
                        .padding(5).background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 6)).padding(7)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .task(id: model.offlineRevision) {
                let snapshot = await model.watchOffline.read(file.id, videoID: file.videoID)
                guard !Task.isCancelled else { return }
                likes = snapshot?.likes
                if let data = snapshot?.artwork, let poster = UIImage(data: data)?.cgImage {
                    image = poster
                    return
                }
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file.url))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 860, height: 540)
                let seconds = min(12, (file.duration ?? 5) / 5)
                let result = try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600))
                if !Task.isCancelled { image = result?.image }
            }
    }
}

struct WatchLocalVotes: View {
    let likes: Int64?

    var body: some View {
        if let likes {
            Label(WatchFormat.compact(likes), systemImage: "hand.thumbsup").accessibilityLabel("\(likes) likes")
        }
    }
}
