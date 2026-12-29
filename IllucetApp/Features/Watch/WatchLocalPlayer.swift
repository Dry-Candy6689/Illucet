import SwiftUI
import UIKit

/// Playback uses the same layer, controls and gestures as streaming. The
/// file lease and local snapshot are the only media inputs, even on Wi-Fi.
struct WatchLocalPlayer: View {
    let file: WatchDownloadFile
    @Binding var full: Bool
    @Binding var mini: Bool
    let previous: (() -> Void)?
    let advance: (() -> Void)?
    let close: () -> Void

    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var breaks: WatchBreakSession
    @Environment(\.scenePhase) private var phase
    @Environment(\.movieDetailsOpacity) private var pageOpacity
    @StateObject private var playback = YouTubePlayback()
    @StateObject private var movie = WatchMovieSession()
    @AppStorage("watch.autoplayQueue") private var autoplay = true
    @AppStorage("watch.movieCaptions") private var movieCaptions = false
    @AppStorage("watch.captionsAtZero") private var captionsAtZero = false
    private var media = WatchMoviePreferences()
    @State private var viewingID = UUID()
    @State private var options = false
    @State private var scrubbing: Double?
    @State private var unavailable = false
    @State private var startAttempt = 0
    @State private var snapshot: WatchOfflineSnapshot?
    @State private var artwork: UIImage?
    @State private var expanded = false

    private var video: WatchVideo {
        .init(id: file.videoID, title: file.title, creator: file.channel, duration: file.duration)
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let landscape = size.width > size.height
            let split = size.width >= 980 && size.height >= 540 && landscape && !full && !mini
            let layout = split ? AnyLayout(HStackLayout(alignment: .top, spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                surface(landscape: landscape)
                    .frame(width: split ? size.width * 0.64 : size.width,
                           height: full || mini || split ? size.height : min(size.width * 9 / 16, size.height * (landscape ? 0.78 : 0.64)))
                if !full && !mini { discussion.opacity(pageOpacity) }
            }
            .onAppear {
                if full && !mini { WatchMoviePreferences.requestOrientation(expanded: true, wide: landscape) }
            }
        }
        .foregroundStyle(.white).background(Color.black.opacity(pageOpacity).ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .statusBarHidden(full).persistentSystemOverlays(full ? .hidden : .automatic)
        .modifier(WatchMovieLifecycle(movie: movie, playback: playback, video: video, policy: media.policy,
                                      minimized: $mini, embedded: false, save: {}, source: .download(artwork)))
        .sheet(isPresented: $options, onDismiss: movie.startRequestedPicture) { playerSettings }
        .task(id: model.offlineRevision) {
            let value = await model.watchOffline.read(file.id, videoID: file.videoID)
            guard !Task.isCancelled else { return }
            snapshot = value
            artwork = value?.artwork.flatMap { UIImage(data: $0) }
        }
        .task(id: startAttempt) {
            playback.useSession(library, short: false, offline: true)
            await playback.playDownload(file.url, speed: library.speed(short: false), hold: library.playback.holdSpeed,
                                        preferCaptions: movieCaptions, captionsAtZero: captionsAtZero)
            if !Task.isCancelled { unavailable = true }
        }
        .onChange(of: [movieCaptions, captionsAtZero]) { _, _ in
            playback.configureCaptions(preferred: movieCaptions, atZero: captionsAtZero)
        }
        .onChange(of: playback.ended) { _, ended in
            guard ended, autoplay, phase == .active, !options, !breaks.blocksAutoplay else { return }
            advance?()
        }
        .onChange(of: playback.playing && playback.hasPlayed && !playback.buffering &&
                  scrubbing == nil && (phase == .active || movie.inPicture)) { _, playing in
            breaks.watching(viewingID, active: playing)
        }
        .onChange(of: breaks.status == .reminder && phase == .active, initial: true) { _, present in
            if present { options = false; playback.pause() }
        }
        .onDisappear {
            breaks.watching(viewingID, active: false)
            playback.pause()
            movie.finish()
        }
    }

    @ViewBuilder private func surface(landscape: Bool) -> some View {
        if unavailable {
            ZStack(alignment: .topLeading) {
                Color.black
                VStack(spacing: 16) {
                    if playback.startIssue == .interrupted {
                        Text("Playback was interrupted.").font(.headline)
                        Button("Try again") {
                            unavailable = false
                            startAttempt += 1
                        }.accessibilityIdentifier("watch.retryLocalPlayback")
                    } else {
                        Text("This file can’t play on this device.").font(.headline)
                        ShareLink("Open in another app", item: file.url)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                Button {
                    if full { WatchMoviePreferences.requestOrientation(expanded: false, wide: landscape) }
                    close()
                } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }.accessibilityLabel("Close video")
            }
        } else {
            let presentation = Binding(get: { full }, set: { enabled in
                full = enabled
                WatchMoviePreferences.requestOrientation(expanded: enabled, wide: landscape)
            })
            WatchVideoSurface(playback: playback, video: video, fixture: false, offline: true,
                              chapters: [], markers: [], fullScreen: presentation, minimized: $mini,
                              scrubbing: $scrubbing, autoplay: $autoplay, followsList: true,
                              previous: previous, advance: advance, close: close, options: { options = true },
                              next: nil, moreVideos: {}, contents: {}, seek: playback.seek) { EmptyView() }
        }
    }

    private var playerSettings: some View {
        NavigationStack {
            List {
                if playback.ready { WatchMovieSpeedPicker(playback: playback) }
                Toggle("Autoplay next download", isOn: $autoplay)
                    .accessibilityIdentifier("watch.autoplayDownloads")
                if media.systemPiP && movie.canStart {
                    Button("Picture in Picture", systemImage: "pip.enter") {
                        movie.preparePicture()
                        options = false
                    }.accessibilityIdentifier("watch.startPicture")
                }
            }
            .navigationTitle("Player settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { options = false } } }
        }
        .scrollContentBackground(.hidden)
        .presentationBackground { Color.clear.glassEffect(.regular, in: .rect(cornerRadius: 28)) }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }

    private var discussion: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Text(file.title).font(.title3.bold()).accessibilityIdentifier("watch.localTitle")
                if let channel = file.channel { Text(channel).font(.headline) }
                if let snapshot {
                    HStack(spacing: 14) {
                        WatchLocalVotes(likes: snapshot.likes)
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
