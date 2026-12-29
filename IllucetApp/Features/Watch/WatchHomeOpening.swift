import CryptoKit
import UIKit

/// A short-lived, display-only first screen for a process relaunch. Stream
/// lookups, player state and account requests always start in the new process.
@MainActor
final class WatchHomeOpening {
    struct Scope: Equatable, Sendable {
        let key: Data
        let shorts: Bool

        init?(input: WatchBrowseRequest, profile: String, incognito: Bool, storageAvailable: Bool) {
            guard storageAvailable, !incognito, input.recommendationFeed, input.topic == nil,
                  input.personalized, !profile.isEmpty else { return nil }
            let components = [profile, input.owner ?? "", input.homeConnection?.uuidString ?? "",
                              input.available.map(\.rawValue).joined(separator: ","), String(input.shorts),
                              String(input.hideFinished), String(input.includeSubscriptions)]
            key = Data(SHA256.hash(data: Data(components.joined(separator: "\n").utf8)))
            shorts = input.shorts
        }
    }

    private struct Card: Codable, Sendable {
        var video: WatchVideo
        let views: String?
        let age: String?
        var image: Data?
        var avatar: Data?
        var needsAvatar: Bool { !video.identifiedShort && video.avatarID != nil && avatar == nil }
        var incomplete: Bool { image == nil || needsAvatar }

        init?(_ row: WatchVideo) {
            guard row.valid, WatchVideo.safeText(row.title) != nil else { return nil }
            // No transport, continuations, discussion or playback fields.
            // Reconstruct pictures from validated public identifiers only.
            let published = WatchVideo.safeText(row.publishedAt)
            video = WatchVideo(id: row.id, title: row.title, creator: WatchVideo.safeText(row.creator),
                               duration: row.duration, isShort: row.isShort, publishedAt: published,
                               views: row.views, handle: WatchVideo.safeText(row.handle), channelID: row.channelID,
                               portrait: row.portrait, topic: row.topic.flatMap(WatchTopic.init(rawValue:))?.rawValue,
                               avatarID: WatchPicture.identifier(row.channelPicture?.absoluteString) ?? row.avatarID,
                               genre: row.genre, accountMetadata: row.accountMetadata)
            views = WatchVideo.safeText(row.listingViews)
            age = WatchVideo.safeText(row.listingAge)
        }

        var listing: WatchVideo? {
            var row = video
            row.listingViews = views
            row.listingAge = age
            guard let checked = Card(row), checked.video == video, checked.views == views, checked.age == age else { return nil }
            return row
        }
    }

    private struct Page: Codable, Sendable {
        let created: Date
        let key: Data
        var cards: [Card]
    }

    /// All reads, image encoding and publication run away from the UI thread.
    /// A delayed write may never recreate a page after sign-out or a refresh.
    private actor File {
        let url: URL
        private var revision = 0
        private static let maximum = 1_600_000
        init(_ url: URL) { self.url = url }

        func remove(_ version: Int) {
            guard version >= revision else { return }
            revision = version
            try? FileManager.default.removeItem(at: url)
        }

        func load(_ key: Data, now: Date, version: Int) -> Page? {
            guard version >= revision, !Task.isCancelled else { return nil }
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= Self.maximum,
                  let data = try? Data(contentsOf: url), data.count <= Self.maximum,
                  let page = try? PropertyListDecoder().decode(Page.self, from: data),
                  page.key == key, (0..<600).contains(now.timeIntervalSince(page.created)),
                  (1...6).contains(page.cards.count), page.cards.allSatisfy({ $0.listing != nil }) else {
                remove(version)
                return nil
            }
            return page
        }

        func save(_ page: Page, version: Int, pictures: [String: UIImage]) -> Page? {
            guard version >= revision, !Task.isCancelled else { return nil }
            revision = version
            var result = page
            // Two small channel photos fit beside the display fields. Encode
            // pixels only, never the response, its headers or image metadata.
            for i in result.cards.indices where result.cards[i].needsAvatar {
                guard !Task.isCancelled else { return nil }
                guard let token = result.cards[i].video.avatarID, let image = pictures["avatar." + token]?.cgImage else { continue }
                let photo = UIImage(cgImage: image)
                let tiny = max(image.width, image.height) > 144
                    ? photo.preparingThumbnail(of: CGSize(width: 144, height: 144)) : photo
                if let data = tiny?.jpegData(compressionQuality: 0.84), data.count <= 16_000 {
                    result.cards[i].avatar = data
                }
            }
            var budget = Self.maximum - 48_000 - page.cards.reduce(0) { $0 + ($1.image?.count ?? 0) }
            for i in result.cards.indices where result.cards[i].image == nil {
                guard !Task.isCancelled else { return nil }
                guard let image = pictures[result.cards[i].video.id]?.cgImage else { continue }
                let poster = UIImage(cgImage: image)
                let small = max(image.width, image.height) > 1280
                    ? poster.preparingThumbnail(of: CGSize(width: 1280, height: 1280)) : poster
                let allowance = min(budget, 380_000)
                guard let small, let jpeg = small.jpegData(compressionQuality: 0.76) else { continue }
                let encoded: Data
                if jpeg.count <= min(allowance, 250_000) {
                    encoded = jpeg
                } else {
                    // A busy image should not consume the next tile’s share.
                    let reduced = small.preparingThumbnail(of: CGSize(width: 960, height: 960))
                    guard let compact = reduced?.jpegData(compressionQuality: 0.67),
                          compact.count <= min(allowance, 250_000) else { continue }
                    encoded = compact
                }
                budget -= encoded.count
                result.cards[i].image = encoded
            }
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            guard let data = try? encoder.encode(result), data.count <= Self.maximum, !Task.isCancelled else { return nil }
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: [.atomic, .completeFileProtection])
                return result
            } catch { return nil }
        }
    }

    private let file: File
    private(set) var revision = 0
    private var pending: Task<Void, Never>?
    private var attempted = false
    deinit { pending?.cancel() }
    init(directory: URL) {
        file = File(directory.appending(path: "opening-v1.plist"))
    }

    func clear() {
        attempted = true
        revision += 1
        pending?.cancel()
        pending = Task { [file, revision] in await file.remove(revision) }
    }

    /// One read per process. A pull, tab change or retry never rewinds Home.
    func restore(_ scope: Scope, now: Date = .now, loader: WatchArtworkLoader = WatchArtwork.loader) async -> [WatchVideo] {
        guard !attempted else { return [] }
        attempted = true
        let version = revision
        guard let page = await file.load(scope.key, now: now, version: version),
              version == revision, !Task.isCancelled else { return [] }
        let rows = page.cards.compactMap(\.listing)
        guard Self.opening(rows, shorts: scope.shorts) == rows else { return [] }
        for card in page.cards {
            if let data = card.image { loader.restorePoster(data, for: card.video) }
            if let avatar = card.avatar { loader.restoreAvatar(avatar, for: card.video) }
        }
        // A previous process can exit after receiving text but before all
        // six images arrive. Fill those gaps without advancing the expiry.
        if page.cards.contains(where: \.incomplete) {
            pending = capture(page, loader: loader, saveImmediately: false)
        }
        return rows
    }

    static func opening(_ rows: [WatchVideo], shorts: Bool) -> [WatchVideo] {
        let unique = WatchVideo.unique(rows, showShorts: shorts)
        let movies = unique.lazy.filter { !$0.identifiedShort }.prefix(2)
        let clips = unique.lazy.filter(\.identifiedShort).prefix(4)
        guard !movies.isEmpty else { return [] }
        return Array(movies) + (shorts && movies.count == 2 && clips.count == 4 ? Array(clips) : [])
    }

    @discardableResult
    func remember(_ rows: [WatchVideo], scope: Scope, now: Date = .now,
                  loader: WatchArtworkLoader = WatchArtwork.loader) -> Task<Void, Never> {
        attempted = true
        revision += 1
        pending?.cancel()
        let head = Self.opening(rows, shorts: scope.shorts)
        let cards = head.compactMap(Card.init)
        let task: Task<Void, Never>
        if cards.isEmpty || cards.count != head.count {
            task = Task { [file, revision] in await file.remove(revision) }
        } else {
            task = capture(Page(created: now, key: scope.key, cards: cards), loader: loader, saveImmediately: true)
        }
        pending = task
        return task
    }

    private func capture(_ initial: Page, loader: WatchArtworkLoader, saveImmediately: Bool) -> Task<Void, Never> {
        Task(priority: .utility) { [file, revision] in
            var page = initial
            // Capture images from the visible feed, never download copies.
            // Slow portrait thumbnails can arrive after the first two movies.
            // Retry only missing entries. A completed image is encoded once.
            for delay in [0, 350, 900, 2_000, 4_000] {
                if delay > 0 {
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                }
                guard !Task.isCancelled, WatchMemory.canPrepare() else { return }
                var pictures = [String: UIImage]()
                for card in page.cards where card.incomplete {
                    if card.image == nil {
                        pictures[card.video.id] = loader.cached(WatchArtworkLoader.key(for: card.video))
                    }
                    if card.needsAvatar, let token = card.video.avatarID, let url = WatchPicture.url(token) {
                        // No channel fallback here. Never store an older picture under a new identifier.
                        pictures["avatar." + token] = loader.cachedAvatar(url)
                    }
                }
                if pictures.isEmpty && (!saveImmediately || delay > 0) { continue }
                guard let updated = await file.save(page, version: revision, pictures: pictures) else { return }
                guard updated.cards.contains(where: \.incomplete) else { return }
                page = updated
            }
        }
    }
}
