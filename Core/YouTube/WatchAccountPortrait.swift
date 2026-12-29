import Foundation
import Observation
import UIKit

/// One small portrait belongs to the connected Flow channel. It is independent
/// of browsing history and of the evictable artwork used by the feed.
@MainActor @Observable
final class WatchAccountPortrait {
    private struct Record: Codable {
        let profile: String
        let pictureID: String
        let png: Data
    }

    private let file: URL?
    private var owner: String?
    private var image: UIImage?
    @ObservationIgnored private var pictureID: String?
    @ObservationIgnored private var request = UUID()
    private static let byteLimit = 256 * 1024

    init(directory: URL?) {
        file = directory?.appending(path: "portrait.plist")
    }

    func image(for channel: String) -> UIImage? {
        owner == channel ? image : nil
    }

    /// Restore before the first frame, even when the network is unavailable.
    func restore(for channel: String?) {
        guard channel != owner else { return }
        reset()
        guard let channel, YouTubeIdentity.isChannel(channel) else { return }
        owner = channel
        guard let file, let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true, let count = values.fileSize,
              (1...Self.byteLimit).contains(count), let bytes = try? Data(contentsOf: file),
              let record = try? PropertyListDecoder().decode(Record.self, from: bytes),
              record.profile == WatchHistoryStore.profile(channel: channel), WatchPicture.url(record.pictureID) != nil,
              let restored = UIImage(data: record.png), let pixels = restored.cgImage,
              (16...224).contains(pixels.width), pixels.width == pixels.height else { return }
        pictureID = record.pictureID
        image = restored
    }

    func disconnect() {
        reset()
        if let file { try? FileManager.default.removeItem(at: file) }
    }

    private func reset() {
        request = UUID()
        owner = nil
        pictureID = nil
        image = nil
    }

    /// Keep the previous image until a new one has actually loaded. Checking
    /// the request also covers disconnecting and reconnecting to the same ID.
    func refresh(from profile: WatchChannelProfile, load: (URL) async -> UIImage?) async {
        guard let owner, owner == profile.channel.id else { return }
        let ticket = UUID()
        request = ticket
        guard let url = profile.picture, let id = WatchPicture.identifier(url.absoluteString),
              pictureID != id, !Task.isCancelled,
              let source = await load(url), ticket == request, !Task.isCancelled,
              let result = await Self.thumbnail(source), ticket == request, !Task.isCancelled else { return }
        image = result.image
        pictureID = id
        guard var directory = file?.deletingLastPathComponent(), let file else { return }
        let record = Record(profile: WatchHistoryStore.profile(channel: owner), pictureID: id, png: result.png)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
            let bytes = try PropertyListEncoder().encode(record)
            guard bytes.count <= Self.byteLimit else { return }
            try bytes.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch { /* The current session can still display the portrait. */ }
    }

    /// Redraw only the visible square. Source metadata and URLs never reach disk.
    @concurrent private static func thumbnail(_ source: UIImage) async -> (image: UIImage, png: Data)? {
        guard let pixels = source.cgImage, min(pixels.width, pixels.height) >= 16 else { return nil }
        let side = CGFloat(min(224, pixels.width, pixels.height))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let size = CGSize(width: side, height: side)
        let output = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let ratio = side / min(source.size.width, source.size.height)
            let width = source.size.width * ratio, height = source.size.height * ratio
            source.draw(in: CGRect(x: (side - width) / 2, y: (side - height) / 2, width: width, height: height))
        }
        guard let data = output.pngData() else { return nil }
        return (output, data)
    }
}
