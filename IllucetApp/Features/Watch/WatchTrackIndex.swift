import AVFoundation
import UniformTypeIdentifiers

/// A direct MP4 can be fragmented inside one file. Loading it as a composition
/// may scan the entire track before returning a duration. For that layout, use
/// the file's flat segment index and let AVPlayer fetch just the ranges it needs.
struct WatchTrackIndex: Sendable {
    struct Segment: Sendable {
        let offset: Int
        let length: Int
        let seconds: Double
    }

    let initialization: Int
    let start: Double
    let duration: Double
    let segments: [Segment]

    /// nil means an ordinary MP4, which keeps the AVComposition path.
    /// Malformed, nested, protected and incomplete indexes fail closed.
    init?(header: Data, total: Int64, video: Bool) throws {
        let bad = YouTubeError.invalidResponse
        guard !header.isEmpty, header.count <= Self.prefixSize, total >= header.count else { throw bad }
        let bytes = [UInt8](header)
        func value(_ offset: Int, _ size: Int = 4) throws -> Int {
            guard offset >= 0, offset <= bytes.count - size else { throw bad }
            let word = bytes[offset..<(offset + size)].reduce(UInt64.zero) { ($0 << 8) | UInt64($1) }
            guard let result = Int(exactly: word) else { throw bad }
            return result
        }
        func tag(_ offset: Int) throws -> String {
            guard offset >= 0, offset <= bytes.count - 4 else { throw bad }
            return String(decoding: bytes[offset..<(offset + 4)], as: UTF8.self)
        }
        func box(_ offset: Int, _ name: String) throws -> Range<Int> {
            let size = try value(offset)
            guard size >= 8, size <= bytes.count - offset, try tag(offset + 4) == name else { throw bad }
            return (offset + 8)..<(offset + size)
        }
        func child(_ name: String, in parent: Range<Int>) throws -> Range<Int> {
            var result: Range<Int>?
            var offset = parent.lowerBound
            while offset < parent.upperBound {
                let size = try value(offset)
                guard size >= 8, size <= parent.upperBound - offset else { throw bad }
                if try tag(offset + 4) == name {
                    guard result == nil else { throw bad }
                    result = (offset + 8)..<(offset + size)
                }
                offset += size
            }
            guard let result else { throw bad }
            return result
        }

        let ftyp = try box(0, "ftyp")
        guard header.range(of: Data("mvex".utf8)) != nil || header.range(of: Data("sidx".utf8)) != nil else { return nil }
        let movie = try box(ftyp.upperBound, "moov")
        let index = try box(movie.upperBound, "sidx")
        guard !["pssh", "sinf", "tenc", "encv", "enca"].contains(where: {
            header.prefix(movie.upperBound).range(of: Data($0.utf8)) != nil
        }) else { throw bad }
        _ = try child("mvex", in: movie)
        let track = try child("trak", in: movie)
        let trackHeader = try child("tkhd", in: track)
        let media = try child("mdia", in: track)
        let handler = try child("hdlr", in: media)
        let table = try child("stbl", in: child("minf", in: media))
        let sample = try child("stsd", in: table)
        guard handler.count >= 12, try tag(handler.lowerBound + 8) == (video ? "vide" : "soun"),
              sample.count >= 16, try value(sample.lowerBound + 4) == 1,
              try (video ? ["avc1", "avc3", "hvc1", "hev1"] : ["mp4a"]).contains(tag(sample.lowerBound + 12))
        else { throw bad }

        let base = index.lowerBound
        let version = try value(base, 1)
        let field = version == 0 ? 4 : 8
        let entry = base + 16 + field * 2
        let trackVersion = try value(trackHeader.lowerBound, 1)
        let trackID = trackHeader.lowerBound + (trackVersion == 0 ? 12 : 20)
        guard version <= 1, entry <= index.upperBound, trackVersion <= 1, trackID + 4 <= trackHeader.upperBound,
              try value(trackID) == value(base + 4),
              try value(base + 12 + field, field) == 0 else { throw bad }
        let scale = Double(try value(base + 8))
        let count = try value(entry - 2, 2)
        guard scale > 0, (1...4096).contains(count), entry + count * 12 == index.upperBound else { throw bad }
        var parts = [Segment]()
        var offset = index.upperBound
        for i in 0..<count {
            let row = entry + i * 12
            // A high reference bit denotes another index, not a media range.
            let size = try value(row)
            let seconds = Double(try value(row + 4)) / scale
            guard (16...64 * 1024 * 1024).contains(size), offset + size <= total,
                  (0.0001...120).contains(seconds) else { throw bad }
            parts.append(Segment(offset: offset, length: size, seconds: seconds))
            offset += size
        }
        guard offset == total else { throw bad }
        initialization = movie.upperBound
        start = Double(try value(base + 12, field)) / scale
        guard start <= 0.5 else { throw bad }
        segments = parts
        duration = parts.reduce(0) { $0 + $1.seconds }
    }

    static let prefixSize = 64 * 1024

    /// Bound both reads, disable cookies and caching and accept no redirects.
    /// The same validator as the downloader checks the returned byte interval.
    static func read(_ url: URL, video: Bool, client: any SubtitleHTTPNetworking) async throws -> Self? {
        var request = URLRequest(url: url)
        request.setValue("bytes=0-\(prefixSize - 1)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let response = try await client.response(for: request, maximumBytes: prefixSize)
        if let refusal = WatchStartIssue.failure(status: response.statusCode, error: nil, timedOut: false).refusal {
            throw refusal
        }
        try Task.checkCancellation()
        let contentRange = response.headers.first { $0.key.lowercased() == "content-range" }?.value
        guard response.statusCode == 206, let interval = try? StreamContentRange.parse(contentRange),
              interval.range.start == 0, interval.range.end == Int64(response.body.count) - 1,
              response.body.count == min(Int64(prefixSize), interval.totalBytes) else {
            throw YouTubeError.invalidResponse
        }
        return try Self(header: response.body, total: interval.totalBytes, video: video)
    }

    var peak: Int { segments.map { Int(ceil(Double($0.length) * 8 / $0.seconds)) }.max() ?? 0 }
    var longest: Double { segments.map(\.seconds).max() ?? 0 }

    func playlist(_ url: URL, target: Int) throws -> Data {
        let address = url.absoluteString
        guard !address.contains("\""), !address.contains("{$"), !address.contains("\\"),
              address.utf8.allSatisfy({ (33...126).contains($0) }) else { throw YouTubeError.invalidResponse }
        var body = """
        #EXTM3U
        #EXT-X-VERSION:8
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-TARGETDURATION:\(target)
        #EXT-X-MEDIA-SEQUENCE:0
        #EXT-X-DEFINE:NAME="source",VALUE="\(address)"
        #EXT-X-MAP:URI="{$source}",BYTERANGE="\(initialization)@0"

        """
        for part in segments {
            body += "#EXTINF:\(part.seconds),\n#EXT-X-BYTERANGE:\(part.length)@\(part.offset)\n{$source}\n"
        }
        return Data((body + "#EXT-X-ENDLIST\n").utf8)
    }
}

/// Only the three playlists are local. AVPlayer reads the original HTTPS
/// files directly. No listener, media cache, URL rewriting or temporary files.
final class WatchIndexLoader: NSObject, AVAssetResourceLoaderDelegate, Sendable {
    let source: WatchStream
    let root: URL
    private let files: [String: Data]

    private static let policy = SubtitleSessionPolicy(requestTimeout: 3, resourceTimeout: 4, maximumRedirects: 0,
                                                      acceptsCookies: false, usesCredentialStorage: false,
                                                      usesURLCache: false, usesDefaultTLSVerification: true)

    @concurrent static func load(_ source: WatchStream,
                                 client: any SubtitleHTTPNetworking = URLSessionSubtitleHTTPClient(policy: policy))
        async throws -> WatchIndexLoader? {
        guard source.valid, let sound = source.audioURL else { throw YouTubeError.invalidResponse }
        @Sendable func probe(_ url: URL, video: Bool) async -> Result<WatchTrackIndex?, Error> {
            do { return .success(try await WatchTrackIndex.read(url, video: video, client: client)) }
            catch { return .failure(error) }
        }
        async let picture = probe(source.url, video: true)
        async let audio = probe(sound, video: false)
        let pair = await (picture, audio)
        // A malformed response on one track must not hide a refusal on
        // the other. A service limit also pauses speculative requests.
        let refusals = [pair.0, pair.1].compactMap { result -> WatchStreamRefusal? in
            guard case let .failure(error) = result else { return nil }
            return error as? WatchStreamRefusal
        }
        if let reason = refusals.first { throw refusals.contains(.limited) ? WatchStreamRefusal.limited : reason }
        try Task.checkCancellation()
        switch try (pair.0.get(), pair.1.get()) {
        case (nil, nil): return nil
        case (.some(let video), .some(let audio)):
            return try WatchIndexLoader(source: source, video: video, audio: audio)
        default: throw YouTubeError.invalidResponse
        }
    }

    init(source: WatchStream, video: WatchTrackIndex, audio: WatchTrackIndex) throws {
        guard source.valid, let sound = source.audioURL,
              abs(video.start - audio.start) <= 0.1,
              abs(video.duration - audio.duration) <= min(0.5, max(0.1, min(video.duration, audio.duration) * 0.001)),
              let master = URL(string: "illucet-media://\(UUID().uuidString)/master.m3u8")
        else { throw YouTubeError.invalidResponse }
        self.source = source
        root = master
        let target = Int(ceil(max(video.longest, audio.longest)))
        let playlist = """
        #EXTM3U
        #EXT-X-VERSION:8
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="A",NAME="Audio",DEFAULT=YES,AUTOSELECT=YES,URI="audio.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=\(video.peak + audio.peak),AUDIO="A"
        video.m3u8

        """
        files = ["master.m3u8": Data(playlist.utf8),
                 "audio.m3u8": try audio.playlist(sound, target: target),
                 "video.m3u8": try video.playlist(source.url, target: target)]
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard let url = request.request.url, let body = files[url.lastPathComponent],
              url == root.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent) else { return false }
        request.contentInformationRequest?.contentType = UTType.m3uPlaylist.identifier
        request.contentInformationRequest?.contentLength = Int64(body.count)
        request.contentInformationRequest?.isByteRangeAccessSupported = false
        request.response = URLResponse(url: url, mimeType: "application/vnd.apple.mpegurl",
                                       expectedContentLength: body.count, textEncodingName: "utf-8")
        request.dataRequest?.respond(with: body)
        request.finishLoading()
        return true
    }
}

/// An asset's resource loader holds its delegate weakly. The item travels
/// with the player when a prediction becomes the on-screen video.
final class WatchIndexedItem: AVPlayerItem {
    private let index: WatchIndexLoader

    @MainActor init(_ loader: WatchIndexLoader) {
        index = loader
        let asset = AVURLAsset(url: loader.root, options: [AVURLAssetHTTPCookiesKey: [HTTPCookie]()])
        asset.resourceLoader.setDelegate(loader, queue: DispatchQueue(label: "Illucet.Watch.TrackIndex"))
        super.init(asset: asset, automaticallyLoadedAssetKeys: nil)
    }
}
