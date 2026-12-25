import AVFoundation
import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// Files supplied by Photos, document providers and drags may disappear as soon as
/// their callbacks return. Take an owned copy while the provider still grants access.
struct UploadFiles: Sendable {
    static let live = UploadFiles(root: URL.applicationSupportDirectory.appending(path: "IllucetUploads", directoryHint: .isDirectory))
    static let preview = UploadFiles(root: URL.temporaryDirectory.appending(path: "UploadPreview", directoryHint: .isDirectory))
    let root: URL
    private var manager: FileManager { .default }

    struct Imported: Sendable {
        let id: UUID
        let title: String
        let fileExtension: String
    }

    private func directory(_ id: UUID) -> URL {
        root.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    private func checkDirectory(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw UploadIssue.source }
    }

    private func size(_ url: URL) throws -> Int64 {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let count = values.fileSize, count > 0 else { throw UploadIssue.source }
        return Int64(count)
    }

    private func ensureRoot() throws {
        var folder = root
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        try checkDirectory(folder)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
    }

    private func video(_ id: UUID, extension ext: String) throws -> URL {
        guard ext.wholeMatch(of: /[a-z0-9]{1,12}/) != nil else { throw UploadIssue.source }
        try checkDirectory(root)
        let folder = directory(id)
        try checkDirectory(folder)
        return folder.appending(path: "movie." + ext)
    }

    func copy(_ url: URL, coordinate: Bool = true) throws -> Imported {
        guard url.isFileURL else { throw UploadIssue.source }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        guard UTType(filenameExtension: ext)?.conforms(to: .movie) == true else { throw UploadIssue.invalidVideo }
        let id = UUID()
        try ensureRoot()
        try manager.createDirectory(at: directory(id), withIntermediateDirectories: false)
        do {
            let target = try video(id, extension: ext)
            func takeCopy(_ local: URL) throws {
                let count = try size(local)
                try manager.copyItem(at: local, to: target)
                guard try size(target) == count else { throw UploadIssue.source }
                try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                          ofItemAtPath: target.path)
            }
            if coordinate {
                var coordinationError: NSError?
                var result: Result<Void, Error> = .failure(UploadIssue.source)
                NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { local in
                    result = Result { try takeCopy(local) }
                }
                guard coordinationError == nil else { throw UploadIssue.source }
                try result.get()
            } else {
                // The item provider is already coordinating access in its callback.
                try takeCopy(url)
            }
            let name = url.deletingPathExtension().lastPathComponent
                .filter { !$0.isNewline && !"<>".contains($0) }
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = "Video · " + Date.now.formatted(date: .abbreviated, time: .shortened)
            return Imported(id: id, title: name.isEmpty || UUID(uuidString: name) != nil ? fallback : String(name.prefix(100)),
                            fileExtension: ext)
        } catch {
            remove(id)
            throw error as? UploadIssue ?? .disk
        }
    }

    func inspect(_ copy: Imported) async throws -> UploadSource {
        do {
            let file = try video(copy.id, extension: copy.fileExtension)
            let count = try size(file)
            let asset = AVURLAsset(url: file)
            guard let tracks = try? await asset.loadTracks(withMediaType: .video), !tracks.isEmpty,
                  let duration = try? await asset.load(.duration), duration.isNumeric, duration.seconds > 0,
                  let mime = UTType(filenameExtension: copy.fileExtension)?.preferredMIMEType,
                  mime.hasPrefix("video/") else { throw UploadIssue.invalidVideo }
            let quality = await Self.quality(of: tracks[0])
            let hash = try digest(file, length: count)
            return UploadSource(id: copy.id, byteCount: count, sha256: hash, mediaType: mime,
                                fileExtension: copy.fileExtension, quality: quality)
        } catch {
            remove(copy.id)
            throw error
        }
    }

    /// Read just the display properties of the provider's file. Missing
    /// metadata must never prevent an otherwise valid upload.
    private static func quality(of track: AVAssetTrack) async -> UploadSource.Quality {
        var result = UploadSource.Quality()
        if let size = try? await track.load(.naturalSize) {
            let transform = (try? await track.load(.preferredTransform)) ?? .identity
            let dimensions = CGRect(origin: .zero, size: size).applying(transform).standardized.size
            if (1...65536).contains(dimensions.width), (1...65536).contains(dimensions.height) {
                result.dimensions = "\(Int(dimensions.width.rounded())) × \(Int(dimensions.height.rounded()))"
            }
        }
        if let fps = try? await track.load(.nominalFrameRate), fps.isFinite, fps > 0 {
            result.frameRate = Double(fps)
        }
        if let description = try? await track.load(.formatDescriptions).first,
           let properties = CMFormatDescriptionGetExtensions(description) as? [String: Any] {
            switch properties[kCMFormatDescriptionExtension_TransferFunction as String] as? String {
            case "SMPTE_ST_2084_PQ": result.transfer = "HDR · PQ"
            case "ITU_R_2100_HLG": result.transfer = "HDR · HLG"
            case "ITU_R_709_2": result.transfer = "SDR · Rec. 709"
            case "sRGB": result.transfer = "SDR · sRGB"
            default: break
            }
            switch properties[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String {
            case "ITU_R_2020": result.primaries = "Rec. 2020"
            case "ITU_R_709_2": result.primaries = "Rec. 709"
            case "P3_D65": result.primaries = "P3 D65"
            default: break
            }
        }
        return result
    }

    private func digest(_ url: URL, length: Int64, tail: FileHandle? = nil, offset: Int64 = 0) throws -> String {
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        var hash = SHA256()
        var count: Int64 = 0
        while let chunk = try reader.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
            if let tail, count + Int64(chunk.count) > offset {
                try tail.write(contentsOf: chunk.dropFirst(Int(max(0, offset - count))))
            }
            count += Int64(chunk.count)
        }
        guard count == length else { throw UploadIssue.source }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Background URLSession requires a file body. Only build a suffix when the server
    /// has acknowledged a nonzero prefix, verifying the whole source in the same pass.
    func body(_ source: UploadSource, offset: Int64, attempt: UUID) throws -> URL {
        let url = try video(source.id, extension: source.fileExtension)
        guard try size(url) == source.byteCount, (0..<source.byteCount).contains(offset),
              UTType(filenameExtension: source.fileExtension)?.preferredMIMEType == source.mediaType,
              source.mediaType.hasPrefix("video/") else { throw UploadIssue.source }
        if offset == 0 {
            guard try digest(url, length: source.byteCount) == source.sha256 else { throw UploadIssue.source }
            return url
        }
        let tail = directory(source.id).appending(path: attempt.uuidString + ".body")
        try Data().write(to: tail, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
        do {
            let writer = try FileHandle(forWritingTo: tail)
            defer { try? writer.close() }
            guard try digest(url, length: source.byteCount, tail: writer, offset: offset) == source.sha256,
                  try size(tail) == source.byteCount - offset else { throw UploadIssue.source }
            return tail
        } catch {
            removeBody(source.id, attempt: attempt)
            throw error
        }
    }

    func removeBody(_ id: UUID, attempt: UUID) {
        guard (try? checkDirectory(root)) != nil, (try? checkDirectory(directory(id))) != nil else { return }
        try? manager.removeItem(at: directory(id).appending(path: attempt.uuidString + ".body"))
    }

    func remove(_ id: UUID) {
        guard (try? checkDirectory(root)) != nil, (try? checkDirectory(directory(id))) != nil else { return }
        try? manager.removeItem(at: directory(id))
    }

    func load() throws -> [YouTubeUpload] {
        try ensureRoot()
        let catalog = root.appending(path: "uploads.json")
        guard manager.fileExists(atPath: catalog.path) else { return [] }
        guard try size(catalog) <= 4_000_000 else { throw UploadIssue.disk }
        let jobs = try JSONDecoder().decode([YouTubeUpload].self, from: Data(contentsOf: catalog))
        guard Set(jobs.map(\.id)).count == jobs.count, Set(jobs.map(\.attempt)).count == jobs.count, jobs.allSatisfy({
            YouTubeIdentity.isChannel($0.channelID) && $0.source.byteCount > 0 &&
            $0.source.sha256.wholeMatch(of: /[a-f0-9]{64}/) != nil &&
            $0.source.fileExtension.wholeMatch(of: /[a-z0-9]{1,12}/) != nil &&
            $0.source.mediaType.hasPrefix("video/") &&
            UTType(filenameExtension: $0.source.fileExtension)?.preferredMIMEType == $0.source.mediaType &&
            (!$0.state.uploaded || ($0.videoID.map(YouTubeIdentity.isVideo) == true && $0.returnedPrivacy != nil)) &&
            ($0.state != .sending || ($0.sessionCreated && $0.accepted < $0.source.byteCount)) &&
            (0...$0.source.byteCount).contains($0.accepted) && YouTubeUpload.valid(title: $0.title, description: $0.description)
        }) else { throw UploadIssue.disk }
        return jobs
    }

    func save(_ jobs: [YouTubeUpload]) throws {
        try ensureRoot()
        let data = try JSONEncoder().encode(jobs)
        guard data.count <= 4_000_000 else { throw UploadIssue.disk }
        try data.write(to: root.appending(path: "uploads.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func cleanOrphans(keeping ids: Set<UUID>) {
        guard (try? checkDirectory(root)) != nil,
              let entries = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for entry in entries {
            if let id = UUID(uuidString: entry.lastPathComponent), !ids.contains(id) { remove(id) }
        }
    }
}
