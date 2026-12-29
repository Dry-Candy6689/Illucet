import SwiftUI
import os

/// Sample at work boundaries. System warnings can still arrive between
/// samples, and should release disposable resources immediately.
enum WatchMemory {
    static var available: Int {
        let bytes = os_proc_available_memory()
        #if targetEnvironment(simulator)
        if bytes == 0 { return 1_024 * 1_048_576 }
        #endif
        return bytes
    }

    static func canPrepare(bytes: Int = available) -> Bool { bytes >= 192 * 1_048_576 }

    // Leave space for a decoder and a foreground transfer. Only use a
    // fraction of any surplus for author photos and recent discussions.
    static func discussionBudget(bytes: Int = available) -> Int {
        min(24 * 1_048_576, max(0, bytes - 192 * 1_048_576) / 80)
    }
}

extension EnvironmentValues {
    // The feed stays mounted behind offline playback to retain its position.
    @Entry var watchBrowsing = true
}

struct WatchArtwork: View {
    @Environment(\.watchBrowsing) private var browsing
    let video: WatchVideo
    let fixture: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var poster: UIImage?
    @State private var loadedID: String?
    @State private var failed = false
    static let loader: WatchArtworkLoader = {
        let options = URLSessionConfiguration.ephemeral
        options.httpCookieStorage = nil
        options.urlCredentialStorage = nil
        options.urlCache = nil
        options.timeoutIntervalForRequest = 2.5
        options.timeoutIntervalForResource = 3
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
        .onDisappear { poster = nil }
        .task(id: browsing && !fixture ? identity : nil) {
            guard browsing, !fixture else { return }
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

    static func image(for video: WatchVideo) async -> UIImage? {
        await loader.image(for: video)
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
    /// The open long-form player strongly owns just its two images. Caches
    /// can be emptied at any time. Weak references don't extend a player's life.
    @MainActor final class MoviePictures {
        let posterKey: String
        let channelID: String?
        let avatarID: String?
        var poster: UIImage?
        var avatar: UIImage?

        init(_ video: WatchVideo, loader: WatchArtworkLoader) {
            posterKey = WatchArtworkLoader.key(for: video)
            channelID = video.channelID
            let source = WatchPicture.source(video.channelPicture?.absoluteString)
                ?? WatchPicture.url(video.avatarID) ?? loader.avatarURL(for: channelID)
            avatarID = source.flatMap { WatchPicture.identifier($0.absoluteString) }
            poster = loader.cached(posterKey)
            if let source { avatar = loader.cachedAvatar(source, channelID: channelID) }
        }

        func image(_ key: String) -> UIImage? {
            if key == posterKey { return poster }
            if let avatarID, key == "avatar." + avatarID { return avatar }
            return nil
        }
    }
    private struct Owner { weak var pictures: MoviePictures? }
    private var players: [Owner] = []

    func retainMovie(_ video: WatchVideo) -> MoviePictures? {
        guard !video.identifiedShort else { return nil }
        let pictures = MoviePictures(video, loader: self)
        players.removeAll { $0.pictures == nil }
        players.append(Owner(pictures: pictures))
        return pictures
    }

    private func retained(_ key: String) -> UIImage? {
        for owner in players {
            if let image = owner.pictures?.image(key) { return image }
        }
        return nil
    }

    private struct Pending {
        let task: Task<Void, Never>
        var clients: [UUID: CheckedContinuation<Fetched?, Never>]
    }

    /// A full-size poster can cost more than a hundred avatars. Keep
    /// independent budgets and rehydrate older images from compact bytes
    /// when a lazy row reappears, before its first frame is drawn.
    @MainActor final class Shelf {
        static func comments() -> Shelf { Shelf(decodedMB: 1, originalMB: 1, count: 60) }
        private let decoded = NSCache<NSString, UIImage>()
        private var originals = [String: (data: Data, access: UInt64)]()
        private let byteLimit: Int
        private let countLimit: Int
        private var bytes = 0
        private var decodedEstimate = 0
        var estimatedBytes: Int { bytes + decodedEstimate }
        private var clock: UInt64 = 0

        init(decodedMB: Int, originalMB: Int, count: Int) {
            byteLimit = originalMB * 1_048_576
            countLimit = count
            decoded.totalCostLimit = decodedMB * 1_048_576
            decoded.countLimit = count
        }

        func image(_ key: String) -> UIImage? {
            clock &+= 1
            originals[key]?.access = clock
            if let image = decoded.object(forKey: key as NSString) { return image }
            guard let entry = originals[key], let image = UIImage(data: entry.data) else { return nil }
            keep(image, key: key)
            return image
        }

        private func keep(_ image: UIImage, key: String) {
            guard let pixels = image.cgImage else { return }
            let cost = pixels.bytesPerRow * pixels.height
            if cost <= decoded.totalCostLimit {
                // Conservative when NSCache evicts images under pressure.
                decodedEstimate = min(decoded.totalCostLimit, decodedEstimate + cost)
                decoded.setObject(image, forKey: key as NSString, cost: cost)
            }
        }

        fileprivate func insert(_ result: Fetched, key: String) {
            keep(result.image, key: key)
            let data = result.data
            guard data.count <= byteLimit / 4 else { return }
            bytes -= originals.removeValue(forKey: key)?.data.count ?? 0
            while bytes + data.count > byteLimit || originals.count >= countLimit {
                guard let oldest = originals.min(by: { $0.value.access < $1.value.access }) else { break }
                originals[oldest.key] = nil
                bytes -= oldest.value.data.count
            }
            clock &+= 1
            originals[key] = (data, clock)
            bytes += data.count
        }

        func clear() {
            decoded.removeAllObjects()
            originals.removeAll()
            bytes = 0
            decodedEstimate = 0
        }
    }

    fileprivate struct Fetched: Sendable {
        let image: UIImage
        let data: Data
    }

    typealias Request = @Sendable (URL) async throws -> (Data, URLResponse)
    private let request: Request
    private let posters = Shelf(decodedMB: 24, originalMB: 16, count: 256)
    private let avatars = Shelf(decodedMB: 10, originalMB: 6, count: 1_500)
    private let channelArt = NSCache<NSString, NSString>()
    private var pending: [String: Pending] = [:]
    private var generation = 0

    init(request: @escaping Request) {
        self.request = request
        channelArt.countLimit = 1_500
    }

    func releaseMemory() {
        generation &+= 1
        posters.clear()
        avatars.clear()
        channelArt.removeAllObjects()
    }

    static func key(for video: WatchVideo) -> String {
        video.id + (video.identifiedShort ? ".short." + (video.portrait ?? "oardefault") : ".movie")
    }

    func cached(_ key: String) -> UIImage? {
        posters.image(key) ?? retained(key)
    }

    func restorePoster(_ data: Data, for video: WatchVideo) {
        let key = Self.key(for: video)
        guard cached(key) == nil, data.count <= 380_000, let image = UIImage(data: data),
              let cg = image.cgImage, max(cg.width, cg.height) <= 1536,
              WatchArtwork.validPoster(status: 200, width: cg.width, height: cg.height) else { return }
        posters.insert(Fetched(image: image, data: data), key: key)
    }

    func image(for video: WatchVideo) async -> UIImage? {
        await image(key: Self.key(for: video), urls: video.thumbnails, avatar: false)
    }

    /// Each Home owns its own moving window. Replacing it keeps overlapping
    /// requests alive, even when scrolling several rows in a single frame.
    @MainActor final class Window {
        fileprivate var running = [String: Task<Void, Never>]()
        fileprivate var revision = 0

        func cancel() {
            revision &+= 1
            for task in running.values { task.cancel() }
            running.removeAll()
        }
    }

    func prefetch(_ rows: [WatchVideo], in window: Window = Window(), visibleCount: Int = 0) async {
        guard !Task.isCancelled else { return }
        guard !rows.isEmpty, WatchMemory.canPrepare() else { window.cancel(); return }
        let epoch = generation
        window.revision &+= 1
        let revision = window.revision
        var keys = Set<String>()
        let fresh = rows.filter { video in
            let key = Self.key(for: video)
            return keys.insert(key).inserted && window.running[key] == nil
        }
        for key in window.running.keys where !keys.contains(key) {
            window.running.removeValue(forKey: key)?.cancel()
        }
        // The initial posters can start together. Don't let a slow channel
        // image occupy a slot needed by the bottom of the first Shorts shelf.
        let visible = Set(rows.prefix(max(0, min(visibleCount, WatchRequestQueue.homeLimit))).map { Self.key(for: $0) })
        var queue = fresh.makeIterator()
        var remainingVisible = visible.subtracting(window.running.keys)
        await withTaskGroup(of: String.self) { group in
            for (key, task) in window.running {
                group.addTask { await task.value; return key }
            }
            while !Task.isCancelled, revision == window.revision {
                guard epoch == generation, WatchMemory.canPrepare() else { window.cancel(); return }
                while window.running.count < (remainingVisible.isEmpty ? 3 : max(3, visible.count)), let video = queue.next() {
                    let key = Self.key(for: video)
                    let foreground = remainingVisible.remove(key) != nil
                    let task = Task(priority: foreground ? .userInitiated : .utility) {
                        _ = await self.image(for: video)
                        guard !Task.isCancelled, self.generation == epoch, WatchMemory.canPrepare(),
                              let url = WatchPicture.source(video.channelPicture?.absoluteString)
                                ?? WatchPicture.url(video.avatarID) else { return }
                        _ = await self.avatar(url, channelID: video.channelID)
                    }
                    window.running[key] = task
                    group.addTask { await task.value; return key }
                }
                guard let key = await group.next(), revision == window.revision else { return }
                window.running[key] = nil
            }
        }
    }

    func avatarURL(for channelID: String?) -> URL? {
        guard let channelID else { return nil }
        if let token = channelArt.object(forKey: channelID as NSString) { return WatchPicture.url(token as String) }
        return WatchPicture.url(players.first { $0.pictures?.channelID == channelID }?.pictures?.avatarID)
    }

    /// Restore only the exact public photo supplied by the saved row. A more
    /// recent avatar for the same channel may already be in memory.
    func restoreAvatar(_ data: Data, for video: WatchVideo) {
        guard let token = video.avatarID, let url = WatchPicture.url(token),
              data.count <= 16_000, cachedAvatar(url) == nil,
              let image = UIImage(data: data), let cg = image.cgImage,
              min(cg.width, cg.height) >= 16, max(cg.width, cg.height) <= 144 else { return }
        avatars.insert(Fetched(image: image, data: data), key: "avatar." + token)
        if let id = video.channelID, YouTubeIdentity.isChannel(id), avatarURL(for: id) == nil {
            channelArt.setObject(token as NSString, forKey: id as NSString)
        }
    }

    func cachedAvatar(_ url: URL, channelID: String? = nil, discussion: Shelf? = nil) -> UIImage? {
        guard let token = WatchPicture.identifier(url.absoluteString) else { return nil }
        let key = "avatar." + token
        if let exact = avatars.image(key) ?? discussion?.image(key) ?? retained(key) { return exact }
        // Keep the last picture for this channel until its new token loads.
        guard let channelID, let previous = channelArt.object(forKey: channelID as NSString) else { return nil }
        return avatars.image("avatar." + (previous as String))
    }

    func avatar(_ url: URL, channelID: String? = nil, discussion: Shelf? = nil, cache: Bool = true) async -> UIImage? {
        guard let token = WatchPicture.identifier(url.absoluteString),
              let standard = WatchPicture.url(token) else { return nil }
        var urls = [url]
        if let alternate = URL(string: standard.absoluteString.replacingOccurrences(of: "yt3.ggpht.com", with: "yt3.googleusercontent.com")),
           !urls.contains(alternate) { urls.append(alternate) }
        if !urls.contains(standard) { urls.append(standard) }
        // The signed-in portrait has its own lifetime and is cleared on disconnect.
        if !cache { return await Self.fetch(urls, avatar: true, request: request)?.image }
        let key = "avatar." + token
        if discussion != nil, let shared = avatars.image(key) { return shared }
        let epoch = generation
        let image = await image(key: key, urls: urls, avatar: true, discussion: discussion)
        if image != nil, epoch == generation, !Task.isCancelled, let channelID, YouTubeIdentity.isChannel(channelID) {
            channelArt.setObject(token as NSString, forKey: channelID as NSString)
        }
        return image
    }

    func prepareComments(_ details: WatchDetails, pictures: Shelf, count: Int) async {
        let epoch = generation
        // Only the first few visible authors, with at most two requests at once.
        let urls = details.threads.prefix(count).compactMap { WatchPicture.url($0.avatarID) }
        for index in stride(from: 0, to: urls.count, by: 2) {
            guard !Task.isCancelled, epoch == generation, WatchMemory.canPrepare() else { return }
            await withTaskGroup(of: Void.self) { group in
                for url in urls[index...].prefix(2) {
                    group.addTask(priority: .utility) { _ = await self.avatar(url, discussion: pictures) }
                }
            }
        }
    }

    private func image(key: String, urls: [URL], avatar: Bool, discussion: Shelf? = nil) async -> UIImage? {
        guard !Task.isCancelled, !urls.isEmpty else { return nil }
        let shelf = discussion ?? (avatar ? avatars : posters)
        if let image = shelf.image(key) ?? retained(key) { return image }
        let client = UUID()
        let epoch = generation
        let fetched: Fetched? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if pending[key] != nil {
                    pending[key]?.clients[client] = continuation
                    return
                }
                let task = Task {
                    let result = await Self.fetch(urls, avatar: avatar, request: request)
                    guard !Task.isCancelled, let finished = pending.removeValue(forKey: key) else { return }
                    for waiter in finished.clients.values { waiter.resume(returning: result) }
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
        guard let fetched, !Task.isCancelled else { return nil }
        // A channel icon and a comment author can share a request but
        // have different lifetimes. Each consumer owns its cache entry.
        if epoch == generation, shelf.image(key) == nil { shelf.insert(fetched, key: key) }
        if discussion == nil {
            // A fetch started before a memory warning can still finish for the
            // current player. Never repopulate old rows on that late response.
            for owner in players {
                guard let player = owner.pictures else { continue }
                if key == player.posterKey { player.poster = fetched.image }
                if let token = player.avatarID, key == "avatar." + token { player.avatar = fetched.image }
            }
        }
        return fetched.image
    }

    /// Give the requested rendition a head start. A slow CDN must not
    /// hold every fallback hostage. Share the race across all visible copies.
    @concurrent private static func fetch(_ urls: [URL], avatar: Bool, request: @escaping Request) async -> Fetched? {
        await withTaskGroup(of: (timer: Bool, image: Fetched?).self) { group in
            @Sendable func load(_ index: Int) async -> Fetched? {
                guard !Task.isCancelled, let (bytes, response) = try? await request(urls[index]),
                      !Task.isCancelled, let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode), bytes.count <= 5_000_000,
                      let image = UIImage(data: bytes), let cg = image.cgImage else { return nil }
                if avatar {
                    guard min(cg.width, cg.height) >= 16, max(cg.width, cg.height) <= 2048 else { return nil }
                } else if !WatchArtwork.validPoster(status: http.statusCode, width: cg.width, height: cg.height) {
                    return nil
                }
                return Fetched(image: image, data: bytes)
            }
            var pending = Array(urls.indices.dropFirst())
            var active = 1
            group.addTask { (false, await load(0)) }
            if urls.count > 1 {
                group.addTask {
                    try? await Task.sleep(for: .milliseconds(650))
                    return (true, nil)
                }
            }
            while let result = await group.next() {
                if let image = result.image { group.cancelAll(); return image }
                guard !Task.isCancelled else { group.cancelAll(); return nil }
                if !result.timer { active -= 1 }
                if !pending.isEmpty {
                    // If the primary host stalls, race the alternative host
                    // before trying another size on the same host.
                    let alternative = pending.firstIndex { urls[$0].host != urls[0].host }
                    let index = pending.remove(at: result.timer ? alternative ?? 0 : 0)
                    active += 1
                    group.addTask { (false, await load(index)) }
                } else if active == 0 {
                    group.cancelAll()
                    return nil
                }
            }
            return nil
        }
    }
}

struct WatchAvatar: View {
    @Environment(\.watchBrowsing) private var browsing
    var avatarID: String?
    var source: URL?
    var channelID: String?
    var discussion: WatchArtworkLoader.Shelf?
    var size: CGFloat = 37
    @State private var photo: UIImage?
    @State private var displayed: URL?
    private var url: URL? {
        WatchPicture.source(source?.absoluteString) ?? WatchPicture.url(avatarID) ?? WatchArtwork.loader.avatarURL(for: channelID)
    }

    var body: some View {
        Group {
            if let url, let image = (displayed == url ? photo : nil) ?? WatchArtwork.loader.cachedAvatar(
                url, channelID: channelID, discussion: discussion) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color(uiColor: .systemGray5)
            }
        }
        .frame(width: size, height: size).clipShape(Circle()).accessibilityHidden(true)
        .onDisappear { photo = nil }
        .task(id: browsing ? url : nil) {
            guard browsing, let url else { return }
            let result = await WatchArtwork.loader.avatar(url, channelID: channelID, discussion: discussion)
            guard !Task.isCancelled else { return }
            displayed = url
            photo = result
        }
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
    var shelfOnly = false

    var body: some View {
        VStack(spacing: 15) {
            if shelfOnly { shelf }
            else if columns > 1 {
                if shown == 0 { row(shorts ? WatchFeed.firstShelf : columns) }
                if shorts { shelf }
                row(columns)
                row(shorts ? 2 : columns)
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

    private func itemWidth(_ count: Int) -> CGFloat {
        let inner = width * CGFloat(columns) + CGFloat(columns - 1) * 12
        return max(0, (inner - CGFloat(count - 1) * 12) / CGFloat(count))
    }

    private func row(_ count: Int) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(0..<count, id: \.self) { _ in WatchLoadingCard(tablet: true).frame(width: itemWidth(count)) }
        }.padding(.horizontal, 16)
    }

    private var shelf: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Shorts").font(.title3.bold()).hidden()
                .frame(minHeight: 36)
                .overlay(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.15)).frame(width: 78, height: 15)
                }.padding(.leading, 15)
            if columns > 1 {
                let tile = itemWidth(WatchFeed.shelfSize)
                HStack(spacing: 12) {
                    ForEach(0..<WatchFeed.shelfSize, id: \.self) { _ in
                        WatchLoadingPoster().frame(width: tile, height: tile * 5 / 3)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }.padding(.horizontal, 16)
            } else {
                Grid(horizontalSpacing: 5, verticalSpacing: 5) {
                    ForEach(0..<2, id: \.self) { _ in
                        GridRow {
                            ForEach(0..<2, id: \.self) { _ in
                                WatchLoadingPoster().aspectRatio(2 / 3, contentMode: .fit)
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                            }
                        }
                    }
                }.padding(.horizontal, 5)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension WatchCardShortcut {
    var label: String {
        switch self {
        case .like: "Like"
        case .comments: "Comments"
        case .save: "Save"
        case .more: "More"
        case .next: "Play next"
        case .queue: "Add to queue"
        case .playlist: "Add to playlist"
        case .download: "Download"
        case .share: "Share"
        case .youtube: "Open in YouTube"
        case .hide: "Not interested"
        case .hideChannel: "Don’t recommend channel"
        case .dislike: "Dislike"
        }
    }

    var symbol: String {
        switch self {
        case .like: "hand.thumbsup"
        case .comments: "text.bubble"
        case .save: "bookmark"
        case .more: "ellipsis"
        case .next: "text.line.first.and.arrowtriangle.forward"
        case .queue: "text.badge.plus"
        case .playlist: "rectangle.stack.badge.plus"
        case .download: "arrow.down.to.line"
        case .share: "arrowshape.turn.up.right"
        case .youtube: "play.rectangle.fill"
        case .hide: "eye.slash"
        case .hideChannel: "minus.circle"
        case .dislike: "hand.thumbsdown"
        }
    }
}

private struct WatchCardAction: View {
    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var actions: WatchActions
    let video: WatchVideo
    let item: WatchCardShortcut
    let comments: () -> Void

    @ViewBuilder var body: some View {
        switch item {
        case .like, .dislike:
            WatchRatingButton(video: video, rating: item == .like ? .like : .dislike, iconSize: 19)
        case .comments:
            Button(action: comments) { WatchGlyph.comment.sized(18).frame(width: 44, height: 44).contentShape(Rectangle()) }
                .accessibilityLabel(item.label).accessibilityIdentifier("watch.comments.\(video.id)")
        case .save:
            WatchSaveButton(video: video, iconSize: 19)
        case .more:
            WatchMoreButton(video: video, iconSize: 19)
        case .download:
            WatchDownloadButton(video: video).font(.body.weight(.medium))
        case .share:
            if let url = video.url { ShareLink(item: url) { icon() }.accessibilityLabel(item.label) }
        case .youtube:
            if let url = video.url { Link(destination: url) { icon() }.accessibilityLabel(item.label) }
        case .next:
            let next = library.queue.first?.id == video.id
            Button { actions.enqueue(video, next: true, library: library) } label: {
                icon(next ? "checkmark" : nil).foregroundStyle(next ? Color.accentColor : .primary)
            }.disabled(next).accessibilityLabel(next ? "Up next" : item.label)
                .accessibilityIdentifier("watch.next.\(video.id)")
        case .queue:
            let queued = library.queue.contains { $0.id == video.id }
            Button {
                if queued { library.dequeue(video) }
                else { actions.enqueue(video, next: false, library: library) }
            } label: { icon(queued ? "text.badge.minus" : nil) }
            .accessibilityLabel(queued ? "Remove from queue" : item.label)
            .accessibilityIdentifier("watch.enqueue.\(video.id)")
        case .playlist:
            Button { actions.sheet = .playlists(video) } label: { icon() }
                .accessibilityLabel(item.label).accessibilityIdentifier("watch.choosePlaylist.\(video.id)")
        case .hide:
            Button { actions.notInterested(video, library: library) } label: { icon() }.accessibilityLabel(item.label)
        case .hideChannel:
            Button { actions.hideChannel(video, model: model) } label: { icon() }.accessibilityLabel(item.label)
        }
    }

    private func icon(_ override: String? = nil) -> some View {
        Image(systemName: override ?? item.symbol).font(.system(size: 17, weight: .medium))
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }
}

struct WatchVideoCard: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject private var library: WatchLibrary
    @AppStorage("watch.showFeedStats") private var showStats = true
    @AppStorage("watch.resume") private var resume = true
    @AppStorage("watch.remember") private var remembering = true
    let video: WatchVideo
    let fixture: Bool
    var tablet = false
    var compact = false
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
                        WatchInlinePreview(video: video, start: resume && remembering ? library.playbackRecord(video.id)?.resumeAt ?? 0 : 0,
                            settings: library.playback, cornerRadius: tablet ? 10 : 0, position: $previewPosition, muted: $playingMuted,
                            open: { open(false, $0) }, unavailable: unavailable,
                            fallback: { poster })
                    } else { poster.clipShape(.rect(cornerRadius: tablet ? 10 : 0)) }
                }
                .contextMenu { WatchMenuItems(video: video) }
                .overlay(alignment: .topLeading) {
                    if library.shortcuts?.contains(.download) != true { FlowCardTransfer(video: video) }
                }
                .onScrollVisibilityChange(threshold: 0.82, visibility)
                .onDisappear { visibility(false); preparationVisibility(false) }
                .onChange(of: inline) { _, enabled in
                    if !enabled { previewPosition = nil; playingMuted = false }
                }
                .zIndex(1)
            if tablet && (library.shortcuts == [.more] || (library.shortcuts == nil && UIDevice.current.userInterfaceIdiom == .pad)) {
                HStack(alignment: .top, spacing: 8) {
                    WatchChannelButton(video: video, size: 36)
                    Button { open(false, previewPosition) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(video.title).font(.callout.weight(.semibold))
                                .lineLimit(typeSize.isAccessibilitySize ? 5 : compact ? 3 : 2)
                            if compact {
                                Text(video.creator ?? video.byline).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                            }
                            HStack(spacing: 7) {
                                if !compact { Text(video.creator ?? video.byline) }
                                if showStats, let views = video.viewLabel {
                                    HStack(spacing: 2) {
                                        Image(systemName: "play").font(.caption2)
                                        Text(views)
                                    }.fixedSize()
                                }
                                if showStats, let age = video.ageLabel { Text(age).fixedSize() }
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
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 2) { byline; actions }
                    } else {
                        HStack(spacing: 2) {
                            byline.frame(maxWidth: .infinity, alignment: .leading)
                            actions.fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
                .padding(.top, 12).padding(.bottom, 12).padding(.leading, tablet ? 0 : 13).padding(.trailing, tablet ? 0 : 6)
                .background(tablet ? .clear : scheme == .dark ? Color(white: 0.13) : Color(uiColor: .secondarySystemBackground))
                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 17, bottomTrailingRadius: 17))
                .contextMenu { WatchMenuItems(video: video) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("watch.card.\(video.id)")
        .onScrollVisibilityChange(threshold: 0.08, preparationVisibility)
    }

    private var poster: some View {
        let record = library.playbackRecord(video.id)
        return Button { open(false, inline ? previewPosition : nil) } label: {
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
                    Text(video.byline).font(.footnote).lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        .allowsTightening(true).minimumScaleFactor(0.82)
                    HStack(spacing: 7) {
                        if showStats, let views = video.viewLabel {
                            HStack(spacing: 3) {
                                Image(systemName: "play").font(.caption2).accessibilityHidden(true)
                                Text(views).accessibilityLabel("\(video.views.map(String.init) ?? views) views")
                            }
                        }
                        if showStats, let age = video.ageLabel { Text(age) }
                    }.font(.caption).lineLimit(1).minimumScaleFactor(0.82)
                }.foregroundStyle(.secondary)
            }
        }.buttonStyle(.plain)
    }

    private var actions: some View {
        HStack(spacing: 0) {
            ForEach(library.shortcuts ?? WatchCardShortcut.standard) { item in
                WatchCardAction(video: video, item: item) { open(true, previewPosition) }
            }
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
            // A poster stays tappable while the visible preview is starting.
            let id = video.id
            let startInfo = await navigation.playback.resolve(id, preview: true) { catalog in
                try await navigation.playback.opening(id, catalog: catalog, runtime: model.runtime)
            }
            let sources = startInfo?.sources ?? []
            for (index, source) in sources.enumerated() {
                guard !Task.isCancelled else { return }
                guard navigation.playback.canSpeculate() else { break }
                sourceInUse = source
                let prepared = navigation.playback.takeNext(id, source: source)
                await playback.playNative(source, start: start, speed: 1, hold: settings.holdSpeed,
                                          presentation: .preview, preferCaptions: preferCaptions, captionsAtZero: captionsAtZero,
                                          hasBackup: source.hasReadyBackup(in: sources.dropFirst(index + 1)), prepared: prepared,
                                          building: prepared == nil ? navigation.playback.takePair(id, source: source) : nil,
                                          captionLoader: WatchCaptions.loader(for: source, id: id, runtime: model.runtime))
                guard !Task.isCancelled else { return }
                if let issue = playback.startIssue {
                    navigation.playback.rejectOpening(id, source: source, issue: issue)
                    if issue.refusal != nil || issue == .interrupted { break }
                }
                if playback.hasPlayed { return }
            }
            if !Task.isCancelled {
                position = nil
                unavailable()
            }
        }
        .onChange(of: [preferCaptions, captionsAtZero]) { _, _ in
            playback.configureCaptions(preferred: preferCaptions, atZero: captionsAtZero)
        }
        .onChange(of: playback.native) { _, player in
            guard player != nil, let sourceInUse else { return }
            position = start
            navigation.stagePreview(sourceInUse, for: video.id, owner: playback)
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
        .onChange(of: playback.hasPlayed) { _, started in
            navigation.playback.previewPlaying(video.id, started: started)
        }
        .onDisappear {
            navigation.playback.previewPlaying(video.id, started: false)
            playback.pause()
        }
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
                WatchSeekTrack(style: settings.seek, position: seconds, duration: duration, bufferedUntil: playback.bufferedUntil,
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
    var fourAcross = false
    var home = false
    let entries: [WatchVideo]
    let fixture: Bool
    var visibility: (String, Bool) -> Void = { _, _ in }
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
            if let width = tabletTileWidth, fourAcross {
                // All four fit. Observe the vertical Home viewport directly.
                HStack(spacing: 12) { tabletTiles(width: width) }
                    .padding(.horizontal, 16)
                    .frame(height: width * 5 / 3)
            } else if let width = tabletTileWidth {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) { tabletTiles(width: width) }.scrollTargetLayout()
                }
                .contentMargins(.horizontal, 16, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .frame(height: width * 5 / 3)
                .scrollIndicators(.hidden)
                // Horizontal scroll content can otherwise paint behind
                // the Duo's side clock, beyond the Home column.
                .clipped()
            } else {
                Grid(horizontalSpacing: 5, verticalSpacing: 5) {
                    ForEach(0..<((entries.count + 1) / 2), id: \.self) { row in
                        GridRow {
                            ForEach(0..<2, id: \.self) { column in
                                let index = row * 2 + column
                                if entries.indices.contains(index) {
                                    let clip = entries[index]
                                    WatchShortTile(video: clip, fixture: fixture, home: home, open: open).id(clip.id)
                                        .onScrollVisibilityChange(threshold: 0.08) { visibility(clip.id, $0) }
                                        .onDisappear { visibility(clip.id, false) }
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

    private func tabletTiles(width: CGFloat) -> some View {
        ForEach(entries) { clip in
            WatchShortTile(video: clip, fixture: fixture, tablet: true, home: home, open: open)
                .frame(width: width)
                .onScrollVisibilityChange(threshold: 0.08) { visibility(clip.id, $0) }
                .onDisappear { visibility(clip.id, false) }
        }
    }

    @AppStorage("watch.showShorts") private var showShorts = true
}

struct WatchShortTile: View {
    @EnvironmentObject private var library: WatchLibrary
    let video: WatchVideo
    let fixture: Bool
    var history = false
    var tablet = false
    var home = false
    let open: (WatchVideo) -> Void

    private var badge: String? {
        if home {
            return WatchFormat.isNewShort(video, watched: library.hasWatched(video.id)) ? "New" : nil
        }
        guard !history, let record = library.playbackRecord(video.id) else { return nil }
        return record.finished ? "Watched" : "Resume"
    }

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
                                if !home, let views = video.views {
                                    Text("\(WatchFormat.compact(views)) views").font(.caption.weight(.medium))
                                }
                            }.foregroundStyle(.white).shadow(radius: 2).multilineTextAlignment(.leading).padding(10)
                        }
                        .overlay(alignment: .topLeading) {
                            if let badge {
                                Text(badge)
                                    .font(.caption2.bold()).foregroundStyle(.black).padding(.horizontal, 8).padding(.vertical, 4)
                                    .background(.white, in: Capsule()).padding(8)
                            }
                        }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(video.title)
                    .accessibilityValue(badge ?? "")
                    .accessibilityIdentifier((history ? "watch.history." : "watch.video.") + video.id)
                    .contextMenu { WatchMenuItems(video: video) }
            }
            .overlay(alignment: .topTrailing) { WatchMoreButton(video: video).foregroundStyle(.white).shadow(radius: 3) }
            .overlay(alignment: .trailing) { FlowCardTransfer(video: video) }
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}
