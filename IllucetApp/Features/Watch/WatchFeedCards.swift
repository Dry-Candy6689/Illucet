import SwiftUI

struct WatchArtwork: View {
    let video: WatchVideo
    let fixture: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var poster: UIImage?
    @State private var loadedID: String?
    @State private var failed = false
    private static let loader: WatchArtworkLoader = {
        let options = URLSessionConfiguration.ephemeral
        options.httpCookieStorage = nil
        options.urlCredentialStorage = nil
        options.urlCache = nil
        options.timeoutIntervalForRequest = 7
        let session = URLSession(configuration: options)
        return WatchArtworkLoader { try await session.data(from: $0) }
    }()
    private var identity: String { WatchArtworkLoader.key(for: video) }

    nonisolated static func validPoster(status: Int, width: Int, height: Int) -> Bool {
        (200..<300).contains(status) && min(width, height) >= 135 && max(width, height) <= 4096
    }

    var body: some View {
        GeometryReader { bounds in
            if fixture {
                placeholder
            } else if let image = (loadedID == identity ? poster : nil) ?? Self.loader.cached(identity) {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: bounds.size.width, height: bounds.size.height).clipped()
            } else if failed && loadedID == identity {
                placeholder
            } else {
                WatchLoadingPoster()
            }
        }
        .clipped().allowsHitTesting(false).accessibilityHidden(true)
        .task(id: identity + String(fixture)) {
            guard !fixture else { return }
            let key = identity
            loadedID = key
            failed = false
            poster = Self.loader.cached(key)
            guard poster == nil else { return }
            let image = await Self.loader.image(for: video)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                poster = image
                failed = image == nil
            }
        }
    }

    static func savedArtwork(for video: WatchVideo) async -> Data? {
        let image = await loader.image(for: video)
        guard !Task.isCancelled else { return nil }
        return image?.jpegData(compressionQuality: 0.84)
    }

    private var placeholder: some View {
        let choice = video.id.utf8.reduce(0) { ($0 + Int($1)) % 5 }
        let colors: [Color] = [.teal, .orange, .blue, .purple, .indigo]
        return LinearGradient(colors: [colors[choice].opacity(0.7), .black], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                Image(systemName: fixture ? ["mountain.2.fill", "leaf.fill", "globe.americas.fill", "moon.stars.fill", "waveform"][choice] : "play.rectangle")
                    .font(.system(size: 38)).foregroundStyle(.white.opacity(0.75))
            }
    }
}

/// Visible cards and offline saves share both the request and its fallback
/// renditions. A disappearing card releases only its own interest.
@MainActor
final class WatchArtworkLoader {
    private struct Pending {
        let task: Task<Void, Never>
        var clients: [UUID: CheckedContinuation<UIImage?, Never>]
    }

    typealias Request = @Sendable (URL) async throws -> (Data, URLResponse)
    private let request: Request
    private let images = NSCache<NSString, UIImage>()
    private var pending: [String: Pending] = [:]

    init(request: @escaping Request) {
        self.request = request
        images.totalCostLimit = 32 * 1024 * 1024
        images.countLimit = 100
    }

    static func key(for video: WatchVideo) -> String {
        video.id + (video.identifiedShort ? ".short." + (video.portrait ?? "oardefault") : ".movie")
    }

    func cached(_ key: String) -> UIImage? {
        images.object(forKey: key as NSString)
    }

    func image(for video: WatchVideo) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        let key = Self.key(for: video)
        if let image = cached(key) { return image }
        let client = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if pending[key] != nil {
                    pending[key]?.clients[client] = continuation
                    return
                }
                let task = Task {
                    let image = await Self.fetch(video.thumbnails, request: request)
                    guard !Task.isCancelled, let finished = pending.removeValue(forKey: key) else { return }
                    if let image, let pixels = image.cgImage {
                        images.setObject(image, forKey: key as NSString, cost: pixels.bytesPerRow * pixels.height)
                    }
                    for waiter in finished.clients.values { waiter.resume(returning: image) }
                }
                pending[key] = Pending(task: task, clients: [client: continuation])
            }
        } onCancel: {
            Task { @MainActor in
                self.pending[key]?.clients.removeValue(forKey: client)?.resume(returning: nil)
                if self.pending[key]?.clients.isEmpty == true {
                    self.pending.removeValue(forKey: key)?.task.cancel()
                }
            }
        }
    }

    @concurrent private static func fetch(_ urls: [URL], request: Request) async -> UIImage? {
        // Missing renditions may return a decodable grey tile with an HTTP error.
        for url in urls {
            guard !Task.isCancelled else { return nil }
            guard let (bytes, response) = try? await request(url),
                  let http = response as? HTTPURLResponse, bytes.count <= 5_000_000,
                  let image = UIImage(data: bytes), let cg = image.cgImage,
                  WatchArtwork.validPoster(status: http.statusCode, width: cg.width, height: cg.height)
            else { continue }
            return image
        }
        return nil
    }
}

struct WatchAvatar: View {
    private final class Photo {
        let image: Image
        init(_ image: Image) { self.image = image }
    }
    private static let photos: NSCache<NSURL, Photo> = {
        let cache = NSCache<NSURL, Photo>()
        cache.countLimit = 100
        return cache
    }()
    let name: String
    var avatarID: String?
    var source: URL?
    var size: CGFloat = 37

    var body: some View {
        Group {
            if let url = source ?? WatchPicture.url(avatarID) {
                if let photo = Self.photos.object(forKey: url as NSURL) {
                    photo.image.resizable().scaledToFill()
                } else {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFill()
                                .onAppear { Self.photos.setObject(Photo(image), forKey: url as NSURL) }
                        case .failure: fallback
                        default: Circle().fill(Color.secondary.opacity(0.16))
                        }
                    }.id(url)
                }
            } else { fallback }
        }
        .frame(width: size, height: size).clipShape(Circle()).accessibilityHidden(true)
    }

    private var fallback: some View {
        let color: [Color] = [.blue, .indigo, .teal, .purple, .pink, .orange]
        let hue = color[name.utf8.reduce(0) { ($0 + Int($1)) % color.count }]
        return Text(String(name.trimmingCharacters(in: CharacterSet(charactersIn: "@ ")).prefix(1)).uppercased())
            .font(.system(size: size * 0.45, weight: .bold, design: .rounded)).foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(LinearGradient(colors: [hue, hue.opacity(0.6), .black.opacity(0.62)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
            .background(Color(white: 0.10), in: Circle())
            .accessibilityHidden(true)
    }
}

/// Use the same poster geometry before we know the title and while artwork loads.
private struct WatchLoadingPoster: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let base = scheme == .dark ? 0.115 : 0.91
        LinearGradient(colors: [Color(white: base + 0.025), Color(white: base)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct WatchLoadingCard: View {
    var tablet: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WatchLoadingPoster()
                .aspectRatio(16 / 9, contentMode: .fit).frame(minHeight: tablet ? 0 : 200)
                .clipShape(RoundedRectangle(cornerRadius: tablet ? 10 : 0))
            if tablet {
                HStack(alignment: .top, spacing: 9) {
                    Circle().frame(width: 36, height: 36)
                    VStack(alignment: .leading, spacing: 9) {
                        Capsule().frame(height: 13)
                        Capsule().frame(height: 10).padding(.trailing, 64).opacity(0.65)
                    }.padding(.trailing, 28)
                }.padding(.top, 13).padding(.bottom, 14)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Capsule().frame(height: 15).padding(.trailing, 46)
                    HStack(spacing: 10) {
                        Circle().frame(width: 36, height: 36)
                        VStack(alignment: .leading, spacing: 7) {
                            Capsule().frame(width: 130, height: 11)
                            Capsule().frame(width: 84, height: 9).opacity(0.65)
                        }
                    }
                }.padding(16)
            }
        }
        .foregroundStyle(.primary.opacity(0.15))
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct WatchLoadingRows: View {
    let columns: Int
    let width: CGFloat
    let shown: Int
    let shorts: Bool

    var body: some View {
        VStack(spacing: 15) {
            if columns > 1 {
                if shown == 0 { row }
                if shorts { shelf }
                row
                row
            } else {
                ForEach(0..<max(0, 2 - shown), id: \.self) { _ in WatchLoadingCard(tablet: false) }
                if shorts { shelf }
                else { WatchLoadingCard(tablet: false) }
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading videos")
        .accessibilityIdentifier("watch.loadingFeed")
    }

    private var row: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(0..<columns, id: \.self) { _ in WatchLoadingCard(tablet: true).frame(width: width) }
        }.padding(.horizontal, 16)
    }

    private var shelf: some View {
        VStack(alignment: .leading, spacing: 10) {
            Capsule().fill(.primary.opacity(0.15)).frame(width: 78, height: 15)
                .frame(height: 36).padding(.leading, 15)
            if columns > 1 {
                let tile = (width - 16) / 2
                HStack(spacing: 12) {
                    ForEach(0..<(columns * 2), id: \.self) { _ in
                        WatchLoadingPoster().frame(width: tile, height: tile * 5 / 3)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }.padding(.leading, 16)
            } else {
                ForEach(0..<2, id: \.self) { _ in
                    HStack(spacing: 5) {
                        ForEach(0..<2, id: \.self) { _ in
                            WatchLoadingPoster().aspectRatio(2 / 3, contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                    }.padding(.horizontal, 5)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct WatchVideoCard: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject private var library: WatchLibrary
    @AppStorage("watch.showFeedActions") private var showActions = true
    @AppStorage("watch.showFeedStats") private var showStats = true
    @AppStorage("watch.resume") private var resume = true
    @AppStorage("watch.remember") private var remembering = true
    let video: WatchVideo
    let fixture: Bool
    var tablet = false
    var inline = false
    var visibility: (Bool) -> Void = { _ in }
    var preparationVisibility: (Bool) -> Void = { _ in }
    let unavailable: () -> Void
    let open: (_ comments: Bool, _ seconds: Double?) -> Void

    @State private var previewPosition: Double?
    @State private var playingMuted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RoundedRectangle(cornerRadius: tablet ? 10 : 0).fill(.black)
                .aspectRatio(16 / 9, contentMode: .fit).frame(minHeight: tablet ? 0 : 200)
                .overlay {
                    if inline && !fixture {
                        WatchInlinePreview(video: video, start: resume && remembering ? library.record(video.id)?.resumeAt ?? 0 : 0,
                            settings: library.playback, cornerRadius: tablet ? 10 : 0, position: $previewPosition, muted: $playingMuted,
                            open: { open(false, $0) }, unavailable: unavailable,
                            fallback: { poster })
                    } else { poster.clipShape(.rect(cornerRadius: tablet ? 10 : 0)) }
                }
                .onScrollVisibilityChange(threshold: 0.82, visibility)
                .onDisappear { visibility(false); preparationVisibility(false) }
                .onChange(of: inline) { _, enabled in
                    if !enabled { previewPosition = nil; playingMuted = false }
                }
                .zIndex(1)
            if tablet {
                HStack(alignment: .top, spacing: 8) {
                    WatchChannelButton(video: video, size: 36)
                    Button { open(false, previewPosition) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(video.title).font(.callout.weight(.semibold))
                                .lineLimit(typeSize.isAccessibilitySize ? 5 : 2)
                            HStack(spacing: 7) {
                                Text(video.creator ?? video.byline)
                                if showStats, let views = video.views {
                                    HStack(spacing: 2) {
                                        Image(systemName: "play").font(.caption2)
                                        Text(WatchFormat.compact(views))
                                    }.fixedSize()
                                }
                                if showStats, let age = WatchFormat.age(video.publishedAt) { Text(age).fixedSize() }
                            }.font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle()).multilineTextAlignment(.leading)
                    }
                    .accessibilityIdentifier("watch.video.\(video.id)")
                    .accessibilityValue(playingMuted ? "Playing muted preview" : "")
                    WatchMoreButton(video: video, iconSize: 19).padding(.top, -8)
                }
                .buttonStyle(.plain).padding(.top, 11).padding(.bottom, 6)
                .contextMenu { WatchMenuItems(video: video) }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Button { open(false, previewPosition) } label: {
                        Text(video.title)
                            .font(.system(.callout, design: .default, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(typeSize.isAccessibilitySize ? 5 : 2)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("watch.video.\(video.id)")
                    .accessibilityValue(playingMuted ? "Playing muted preview" : "")
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 4) {
                            byline.frame(minWidth: 130, maxWidth: .infinity, alignment: .leading)
                            actions
                        }
                        VStack(alignment: .leading, spacing: 2) { byline; actions }
                    }
                }
                .padding(.top, 13).padding(.bottom, 14).padding(.leading, 16).padding(.trailing, 9)
                .background(scheme == .dark ? Color(white: 0.13) : Color(uiColor: .secondarySystemBackground))
                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 17, bottomTrailingRadius: 17))
                .contextMenu { WatchMenuItems(video: video) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("watch.card.\(video.id)")
        .onScrollVisibilityChange(threshold: 0.35, preparationVisibility)
    }

    private var poster: some View {
        let record = library.record(video.id)
        return Button { open(false, nil) } label: {
            WatchArtwork(video: video, fixture: fixture)
                .overlay(alignment: .bottomTrailing) {
                    if let duration = video.duration, duration > 0 {
                        Text(WatchTimeline.timeLabel(duration)).font(.caption.weight(.semibold)).monospacedDigit()
                            .padding(.horizontal, 7).padding(.vertical, 4).foregroundStyle(.white)
                            .background(.black.opacity(0.77), in: RoundedRectangle(cornerRadius: 6)).padding(9)
                    }
                }
                .overlay(alignment: .bottom) {
                    WatchSavedProgress(seconds: record?.seconds, duration: record?.video.duration ?? video.duration,
                                       color: library.playback.seek.color.watchColor)
                }
                .contentShape(Rectangle())
        }
        .contextMenu { WatchMenuItems(video: video) }
        .buttonStyle(.plain).accessibilityLabel("Play \(video.title)")
        .accessibilityValue(record?.positionLabel ?? "")
        .accessibilityIdentifier("watch.poster.\(video.id)")
    }

    private var byline: some View {
        HStack(spacing: 5) {
            WatchChannelButton(video: video)
            Button { open(false, previewPosition) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(video.byline).font(.subheadline).lineLimit(1)
                    HStack(spacing: 9) {
                        if showStats, let views = video.views {
                            HStack(spacing: 3) {
                                Image(systemName: "play").font(.caption2).accessibilityHidden(true)
                                Text(WatchFormat.compact(views)).accessibilityLabel("\(views) views")
                            }
                        }
                        if showStats, let age = WatchFormat.age(video.publishedAt) { Text(age) }
                    }.font(.footnote).lineLimit(1).minimumScaleFactor(0.8)
                }.foregroundStyle(.secondary)
            }
        }.buttonStyle(.plain)
    }

    private var actions: some View {
        HStack(spacing: 0) {
            if showActions {
                WatchRatingButton(video: video, iconSize: 20)
                Button { open(true, previewPosition) } label: {
                    WatchGlyph.comment.frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("Comments").accessibilityIdentifier("watch.comments.\(video.id)")
                WatchSaveButton(video: video, iconSize: 21)
            }
            WatchMoreButton(video: video, iconSize: 20)
        }.foregroundStyle(.primary).buttonStyle(.plain)
    }
}

private struct WatchInlinePreview<Fallback: View>: View {
    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var navigation: WatchPresentation
    @StateObject private var playback = YouTubePlayback()
    @State private var sourceInUse: WatchStream?
    @AppStorage("watch.previewCaptions") private var preferCaptions = false
    @AppStorage("watch.captionsAtZero") private var captionsAtZero = false
    let video: WatchVideo
    let start: Double
    let settings: WatchPlaybackSettings
    let cornerRadius: CGFloat
    @Binding var position: Double?
    @Binding var muted: Bool
    let open: (Double) -> Void
    let unavailable: () -> Void
    @ViewBuilder let fallback: () -> Fallback

    private var active: Bool {
        playback.ready && playback.hasPlayed && !playback.ended && playback.error == nil
    }

    @State private var scrubbing: Double?

    var body: some View {
        ZStack {
            if !active { fallback() }
            if let player = playback.native, !playback.ended {
                Button { open(playback.position) } label: {
                    MovieLayer(player: player)
                        .allowsHitTesting(false)
                        .overlay(alignment: .bottom) {
                            WatchCaptionLine(playback: playback, compact: true).padding(.bottom, 7)
                        }
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .opacity(active ? 1 : 0)
                    .allowsHitTesting(active)
                    .accessibilityHidden(!active)
                    .accessibilityLabel("Watch \(video.title)")
                    .accessibilityIdentifier("watch.previewVideo")
            }
        }
        // Clip the image before adding the timeline so the lower half of the
        // handle can straddle the bottom edge just like the full video player.
        .clipShape(.rect(cornerRadius: cornerRadius))
        .task(id: video.id) {
            // No embedded chrome in the feed. A poster is still tappable if
            // the owner or format requires the official player on opening.
            let id = video.id
            let startInfo = await navigation.playback.resolve(id) { try await model.runtime.watchPlayback(for: id) }
            let sources = startInfo?.sources ?? []
            for source in sources {
                guard !Task.isCancelled else { return }
                sourceInUse = source
                await playback.playNative(source, start: start, speed: 1, hold: settings.holdSpeed,
                                          presentation: .preview, preferCaptions: preferCaptions, captionsAtZero: captionsAtZero)
                if playback.hasPlayed { return }
            }
            if !Task.isCancelled { unavailable() }
        }
        .onChange(of: [preferCaptions, captionsAtZero]) { _, _ in
            playback.configureCaptions(preferred: preferCaptions, atZero: captionsAtZero)
        }
        .onChange(of: playback.hasPlayed) { _, started in
            if started, let sourceInUse { navigation.stagePreview(sourceInUse, for: video.id, owner: playback) }
        }
        .overlay(alignment: .topTrailing) {
            if active && playback.playing { controls }
        }
        .overlay(alignment: .bottom) {
            if active && playback.duration > 0 && (playback.playing || scrubbing != nil) { progress }
        }
        .onChange(of: playback.position) { _, value in
            if playback.hasPlayed && playback.playing && Int(position ?? -1) != Int(value) {
                position = value
            }
        }
        .onChange(of: playback.playing && playback.muted) { _, value in muted = value }
        .onDisappear { playback.pause() }
    }

    private var controls: some View {
        VStack(spacing: 4) {
            Button { playback.setMuted(!playback.muted) } label: {
                previewIcon(playback.muted ? .muted : .sound)
            }
            .accessibilityLabel(playback.muted ? "Unmute preview" : "Mute preview")
            .accessibilityIdentifier("watch.previewSound")
            Button {
                guard let enabled = playback.captions else { return }
                playback.setCaptions(!enabled)
            } label: {
                previewIcon(playback.captions == true ? .captioned : .captions)
            }
            .disabled(playback.captions == nil)
            .accessibilityLabel("Preview captions")
            .accessibilityValue(playback.captions.map { $0 ? "On" : "Off" } ?? "Unavailable")
            .accessibilityIdentifier("watch.previewCaptions")
        }
        .padding(.top, 10).padding(.trailing, 4)
        .buttonStyle(.plain)
    }

    private func previewIcon(_ glyph: WatchGlyph) -> some View {
        glyph.foregroundStyle(.white).frame(width: 36, height: 36)
            .background(.black.opacity(0.38), in: Circle())
            .frame(width: 44, height: 44).contentShape(Circle())
    }

    private var progress: some View {
        let seconds = scrubbing ?? playback.position
        let duration = playback.duration
        return GeometryReader { bounds in
            let width = max(1, bounds.size.width)
            ZStack(alignment: .bottomTrailing) {
                Text(WatchTimeline.timeLabel(scrubbing == nil ? duration - seconds : seconds))
                    .font(.footnote.weight(.medium)).monospacedDigit().foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(.trailing, 8).padding(.bottom, 8)
                WatchSeekTrack(style: settings.seek, position: seconds, duration: duration,
                               compact: true, dragging: scrubbing != nil, bottomAligned: true)
            }
            .frame(width: width, height: bounds.size.height, alignment: .bottom)
            .contentShape(Rectangle())
            .onTapGesture { point in seek(to: point.x / width * duration) }
            .simultaneousGesture(DragGesture(minimumDistance: 8)
                .onChanged { value in
                    guard scrubbing != nil || abs(value.translation.width) > abs(value.translation.height) else { return }
                    scrubbing = min(1, max(0, value.location.x / width)) * duration
                }
                .onEnded { value in
                    if scrubbing != nil { seek(to: value.location.x / width * duration) }
                    scrubbing = nil
                })
        }
        .frame(height: 40)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview position")
        .accessibilityValue("\(WatchTimeline.timeLabel(seconds)) of \(WatchTimeline.timeLabel(duration))")
        .accessibilityAdjustableAction { direction in
            seek(to: seconds + Double(settings.jump) * (direction == .increment ? 1 : -1))
        }
        .accessibilityIdentifier("watch.previewTimeline")
    }

    private func seek(to seconds: Double) {
        playback.seek(seconds)
        position = playback.position
    }
}

struct WatchShortGrid: View {
    var tabletTileWidth: CGFloat?
    let entries: [WatchVideo]
    let fixture: Bool
    let open: (WatchVideo) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Shorts").font(.title3.bold())
                Spacer()
                Menu {
                    Button("Hide Shorts", systemImage: "eye.slash") { showShorts = false }
                } label: { Image(systemName: "ellipsis").frame(width: 44, height: 36) }
                    .foregroundStyle(.primary).accessibilityLabel("Shorts options")
            }.padding(.horizontal, 15)
            if let width = tabletTileWidth {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) {
                        ForEach(entries) { clip in
                            WatchShortTile(video: clip, fixture: fixture, tablet: true, open: open)
                                .frame(width: width)
                        }
                    }.scrollTargetLayout()
                }
                .contentMargins(.horizontal, 16, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .frame(height: width * 5 / 3)
                .scrollIndicators(.hidden)
            } else {
                Grid(horizontalSpacing: 5, verticalSpacing: 5) {
                    ForEach(0..<((entries.count + 1) / 2), id: \.self) { row in
                        GridRow {
                            ForEach(0..<2, id: \.self) { column in
                                let index = row * 2 + column
                                if entries.indices.contains(index) {
                                    WatchShortTile(video: entries[index], fixture: fixture, open: open).id(entries[index].id)
                                }
                                else { Color.clear.gridCellUnsizedAxes(.vertical) }
                            }
                        }
                    }
                }.padding(.horizontal, 5)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("watch.shelf.\(entries.first?.id ?? "")")
    }

    @AppStorage("watch.showShorts") private var showShorts = true

}

struct WatchShortTile: View {
    @EnvironmentObject private var library: WatchLibrary
    let video: WatchVideo
    let fixture: Bool
    var history = false
    var tablet = false
    let open: (WatchVideo) -> Void

    var body: some View {
        Color.black.aspectRatio(tablet ? 3 / 5 : 2 / 3, contentMode: .fit)
            .overlay {
                Button { open(video) } label: {
                    WatchArtwork(video: video, fixture: fixture)
                        .overlay {
                            LinearGradient(colors: [.black.opacity(0.35), .clear, .clear, .black.opacity(0.86)],
                                           startPoint: .top, endPoint: .bottom)
                        }
                        .overlay(alignment: .bottomLeading) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(video.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                if let views = video.views {
                                    Text("\(WatchFormat.compact(views)) views").font(.caption.weight(.medium))
                                }
                            }.foregroundStyle(.white).shadow(radius: 2).multilineTextAlignment(.leading).padding(10)
                        }
                        .overlay(alignment: .topLeading) {
                            if !history, let record = library.record(video.id) {
                                Text(record.finished ? "Watched" : "Resume")
                                    .font(.caption2.bold()).foregroundStyle(.black).padding(.horizontal, 8).padding(.vertical, 4)
                                    .background(.white, in: Capsule()).padding(8)
                            }
                        }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(video.title)
                    .accessibilityIdentifier((history ? "watch.history." : "watch.video.") + video.id)
                    .contextMenu { WatchMenuItems(video: video) }
            }
            .overlay(alignment: .topTrailing) { WatchMoreButton(video: video).foregroundStyle(.white).shadow(radius: 3) }
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}
