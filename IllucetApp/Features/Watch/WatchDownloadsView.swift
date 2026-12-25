import AVKit
import Combine
import SwiftUI

/// Index the actual exported files. Never pass a remote URL to the offline player.
struct WatchDownloadFile: Identifiable, Sendable {
    let id: UUID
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
                  ["mp4", "m4v", "mov", "mkv", "webm", "mp3", "m4a", "aac", "wav", "flac"].contains(original.pathExtension.lowercased()) else { return nil }
            let access = resolver.open(record, fallbackBookmark: fallbackBookmark)
            guard let local = access.urls[original], local.isFileURL,
                  let attributes = try? local.resourceValues(forKeys: [.isRegularFileKey, .ubiquitousItemDownloadingStatusKey]),
                  attributes.isRegularFile == true, attributes.ubiquitousItemDownloadingStatus != .notDownloaded,
                  seen.insert(local).inserted else { return nil }
            return Self(id: record.jobID, videoID: record.videoID, title: record.title, channel: record.channel,
                        duration: record.probe?.durationSeconds, url: local, access: access)
        }
    }
}

struct WatchDownloadsView: View {
    @EnvironmentObject private var model: IllucetAppModel
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [WatchDownloadFile]?
    @State private var selected: WatchDownloadFile?
    @State private var query = ""
    @State private var searching = false

    var body: some View {
        NavigationStack {
            GeometryReader { size in
                let pad = UIDevice.current.userInterfaceIdiom == .pad
                let count = pad && size.size.width >= 660 ? (size.size.width >= 990 && size.size.width > size.size.height ? 3 : 2) : 1
                ScrollView {
                    if searching {
                        TextField("Search downloads", text: $query)
                            .textFieldStyle(.roundedBorder).padding(.horizontal)
                    }
                    if let rows {
                        let matches = rows.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) ||
                            ($0.channel?.localizedCaseInsensitiveContains(query) == true) }
                        if matches.isEmpty {
                            ContentUnavailableView(rows.isEmpty ? "No offline downloads" : "No matches",
                                systemImage: rows.isEmpty ? "airplane" : "magnifyingglass",
                                description: Text(rows.isEmpty ? "Choose Download on a video to save a local copy. Bookmarks stay in Saved videos." : "Try another title or channel."))
                        }
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: count), spacing: 22) {
                            ForEach(matches) { item in
                                Button { selected = item } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        WatchLocalPoster(file: item)
                                        Text(item.title).font(.headline).lineLimit(2)
                                        Label(item.channel ?? item.url.pathExtension.uppercased(), systemImage: "checkmark.circle.fill")
                                            .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                    }.multilineTextAlignment(.leading).contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityIdentifier("watch.local.\(item.id)")
                            }
                        }.padding(.horizontal, 16)
                    } else { ProgressView().padding() }
                }.refreshable { await reload() }
            }
            .navigationTitle("Downloads").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Back", systemImage: "chevron.left") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Search downloads", systemImage: "magnifyingglass") { searching.toggle(); query = "" }
                    Button("Leave offline view", systemImage: "airplane") { dismiss() }
                        .accessibilityIdentifier("watch.leaveOffline")
                }
            }
            .task(id: model.history.map(\.id)) { await reload() }
            .fullScreenCover(item: $selected) { file in WatchLocalPlayer(file: file) }
        }
    }

    private func reload() async {
        let records = model.history
        let resolver = model.outputResolver, bookmark = model.outputFolderBookmark
        let result = await Task.detached(priority: .userInitiated) {
            WatchDownloadFile.available(records, resolver: resolver, fallbackBookmark: bookmark)
        }.value
        if !Task.isCancelled { rows = result }
    }
}

private struct WatchLocalPoster: View {
    @EnvironmentObject private var model: IllucetAppModel
    let file: WatchDownloadFile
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
                if let likes {
                    WatchLocalVotes(likes: likes, dislikes: nil)
                        .font(.caption.bold()).foregroundStyle(.white)
                        .padding(5).background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 6)).padding(7)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let duration = file.duration, duration > 0 {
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

private struct WatchLocalVotes: View {
    @EnvironmentObject private var library: WatchLibrary
    let likes: Int64?
    let dislikes: Int64?

    var body: some View {
        if let likes {
            Label(WatchFormat.compact(likes), systemImage: "hand.thumbsup").accessibilityLabel("\(likes) likes")
        }
        if library.dislikeEstimates, let dislikes {
            Label(WatchFormat.compact(dislikes), systemImage: "hand.thumbsdown")
                .accessibilityLabel("Estimated dislikes, \(dislikes)")
        }
    }
}

private struct WatchLocalPlayer: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: IllucetAppModel
    let file: WatchDownloadFile
    @AppStorage("watch.movieCaptions") private var movieCaptions = false
    @AppStorage("watch.captionsAtZero") private var captionsAtZero = false
    @State private var player: AVPlayer?
    @State private var unavailable = false
    @State private var snapshot: WatchOfflineSnapshot?
    @State private var expanded = false

    var body: some View {
        GeometryReader { size in
            let wide = size.size.width >= 880 && size.size.width > size.size.height
            let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                ZStack(alignment: .topLeading) {
                    Color.black
                    if let player { VideoPlayer(player: player).id(file.id) }
                    else if unavailable {
                        VStack(spacing: 16) {
                            Text("This file can’t play on this device.").font(.headline)
                            ShareLink("Open in another app", item: file.url)
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.down").frame(width: 44, height: 44).background(.black.opacity(0.55), in: Circle())
                    }.accessibilityLabel("Close video").padding(6)
                }
                .frame(width: wide ? size.size.width * 0.65 : size.size.width,
                       height: wide ? size.size.height : min(size.size.width * 9 / 16, size.size.height * 0.55))
                discussion
            }
        }
        .foregroundStyle(.white).background(.black).environment(\.colorScheme, .dark)
        .task(id: model.offlineRevision) { snapshot = await model.watchOffline.read(file.id, videoID: file.videoID) }
        .task {
            let asset = AVURLAsset(url: file.url)
            guard (try? await asset.load(.isPlayable)) == true else { unavailable = true; return }
            guard !Task.isCancelled else { return }
            let item = AVPlayerItem(asset: asset)
            let next = AVPlayer(playerItem: item)
            let group = try? await asset.loadMediaSelectionGroup(for: .legible)
            guard !Task.isCancelled else { return }
            let policy = WatchCaptionPolicy(preferred: movieCaptions)
            if let group { item.selectCaptions(policy.enabled, in: group) }
            player = next
            next.play()
            // When captions start on, the system player already owns the
            // choice. Lowering the volume must not undo a subsequent Off.
            guard let group, captionsAtZero, policy.followsVolume else { return }
            let volume = AVAudioSession.sharedInstance().publisher(for: \.outputVolume, options: [.initial, .new])
                .map { $0 == 0 }.removeDuplicates()
            var temporary: AVMediaSelectionOption?
            for await zero in volume.values {
                guard !Task.isCancelled, player === next else { return }
                let selected = item.currentMediaSelection.selectedMediaOption(in: group)
                if zero {
                    guard selected == nil else { return } // User selected a language.
                    temporary = item.selectCaptions(true, in: group)
                } else if !zero, let automatic = temporary {
                    // If the system controls changed language or selected Off,
                    // stop following volume for the rest of this video.
                    guard selected == automatic else { return }
                    item.select(nil, in: group)
                    temporary = nil
                }
            }
        }
        .onDisappear { player?.pause(); player = nil }
    }

    private var discussion: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Text(file.title).font(.title3.bold())
                if let channel = file.channel { Text(channel).font(.headline) }
                if let snapshot {
                    HStack(spacing: 14) {
                        WatchLocalVotes(likes: snapshot.likes, dislikes: snapshot.dislikes)
                        if let date = WatchFormat.uploadDate(snapshot.publishedAt, format: .dateTime.month(.abbreviated).day().year()) {
                            Text(verbatim: date)
                        }
                    }.font(.subheadline).foregroundStyle(.secondary)
                    if let description = snapshot.description, !description.isEmpty {
                        Button { expanded.toggle() } label: {
                            Text(verbatim: description).font(.subheadline).lineLimit(expanded ? nil : 4)
                                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12).background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
                        }.buttonStyle(.plain)
                    }
                    if snapshot.requested > 0 {
                        Divider()
                        Text("Top comments").font(.headline)
                        if snapshot.comments.isEmpty { Text("No comments saved.").foregroundStyle(.secondary) }
                        ForEach(snapshot.comments.filter { $0.parent == nil }) { comment in
                            WatchLocalThread(comment: comment, replies: snapshot.comments.filter { $0.parent == comment.id })
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding()
        }
    }
}

private struct WatchLocalThread: View {
    let comment: WatchComment
    let replies: [WatchComment]
    @State private var expanded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            row(comment)
            if !replies.isEmpty {
                Button { expanded.toggle() } label: {
                    Label(expanded ? "Hide replies" : (replies.count == 1 ? "1 reply" : "\(replies.count) replies"),
                          systemImage: expanded ? "chevron.up" : "chevron.down")
                        .font(.subheadline.bold()).frame(minHeight: 36)
                }
                if expanded { ForEach(replies) { reply in row(reply).padding(.leading, 22) } }
            }
            Divider()
        }
    }
    private func row(_ item: WatchComment) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: item.author).font(.caption.bold()).foregroundStyle(.secondary)
            Text(verbatim: item.text).font(.subheadline).textSelection(.enabled)
            if let count = item.likes {
                Label(WatchFormat.compact(count), systemImage: "hand.thumbsup").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
