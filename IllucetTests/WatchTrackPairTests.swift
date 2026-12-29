import AVFoundation
import Network
import Synchronization
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Illucet

struct WatchTrackPairTests {
    private func pair(audio: String = "140") throws -> WatchStream {
        let root = "https://host.googlevideo.com/videoplayback?id=media&itag="
        return WatchStream(url: try #require(URL(string: root + "137")), height: 1080, hls: false,
                           availableAt: nil, audioURL: try #require(URL(string: root + audio)))
    }

    @MainActor @Test func limitsBlockNewPrerollsEvenWithACachedLinkAndTransportStaysPrivate() async throws {
        let buffer = WatchPlaybackBuffer()
        defer { buffer.clear() }
        let source = try pair()
        let clip = WatchVideo(id: "sampleFilm1", title: "First", isShort: true)
        let start = WatchPlaybackStart(id: clip.id, sources: [source])
        let debug = String(reflecting: start)
        var diagnostic = ""
        dump(start, to: &diagnostic)
        #expect(!debug.contains("googlevideo") && !diagnostic.contains("googlevideo"))
        var requests = 0
        _ = await buffer.resolve(clip.id) { _ in requests += 1; return start }
        buffer.suspendLookup("sampleFilm2", .limited)
        var builds = 0
        await buffer.prepareNext(clip, resumeAt: 0, speed: 1, makePair: { _ in
            builds += 1
            return AVPlayerItem(asset: AVMutableComposition())
        }) { _ in requests += 1; return start }
        #expect(requests == 1 && builds == 0 && buffer.preparedCount == 0)
        #expect(buffer.recent(clip.id)?.id == clip.id && !buffer.canSpeculate())
    }

    @MainActor @Test func failedTrackPreparationKeepsTheOtherSourceForTheFirstTap() async throws {
        let buffer = WatchPlaybackBuffer()
        defer { buffer.clear() }
        let video = WatchVideo(id: "sampleFilm1", title: "First")
        let broken = try pair()
        let fallback = WatchStream(url: try #require(URL(string: "https://host.googlevideo.com/another")),
                                   height: 720, hls: true, availableAt: nil)
        let summary = WatchDetails(video: video, likes: 45, commentCount: 6, commentsAvailable: false)
        var reads = 0
        await buffer.prepareNext(video, resumeAt: 0, speed: 1, makePair: { _ in throw YouTubeError.unavailable }) { _ in
            reads += 1
            return .init(id: video.id, sources: [broken, fallback], summary: summary)
        }
        // The failed slot must not disqualify the independent native source.
        let next = await buffer.resolve(video.id, playback: true) { _ in
            reads += 1
            throw YouTubeError.unavailable
        }
        #expect(reads == 1 && next?.sources.count == 1 && next?.sources.first?.sameMedia(as: fallback) == true)
        #expect(next?.summary?.likes == 45 && buffer.needsOpening(video.id))
        buffer.rejectOpening(video.id, source: broken, issue: .timedOut)
        #expect(buffer.recent(video.id)?.sources.first?.sameMedia(as: fallback) == true)

        buffer.discard(video.id)
        await buffer.prepareNext(video, resumeAt: 0, speed: 1,
                                 makePair: { _ in throw URLError(.userAuthenticationRequired) }) { _ in
            .init(id: video.id, sources: [broken, fallback], summary: summary)
        }
        #expect(buffer.recent(video.id) == nil && buffer.refusal(for: video.id)?.reason == .restricted)
    }

    @MainActor @Test func swipeClaimsTheExactPairDuringConstructionOnce() async throws {
        let buffer = WatchPlaybackBuffer()
        defer { buffer.clear() }
        let id = "sampleFilm1", source = try pair(), alternate = try pair(audio: "141")
        let item = AVPlayerItem(asset: AVMutableComposition())
        let (started, announce) = AsyncStream<Void>.makeStream()
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        var loads = 0
        let video = WatchVideo(id: id, title: "First", isShort: true)
        let make: @MainActor (WatchStream) async throws -> AVPlayerItem = { _ in
            loads += 1
            announce.finish()
            for await _ in gate {}
            try Task.checkCancellation()
            return item
        }
        let planner = Task {
            defer { announce.finish() }
            await buffer.prepareNext(video, resumeAt: 0, speed: 1, makePair: make) { _ in
                WatchPlaybackStart(id: id, sources: [source])
            }
        }
        for await _ in started {}
        #expect(buffer.takePair(id, source: alternate) == nil)
        #expect(buffer.takePair("sampleFilm2", source: source) == nil)
        planner.cancel()
        let claimed = try #require(buffer.takePair(id, source: source))
        #expect(buffer.takePair(id, source: source) == nil)
        buffer.keepPrepared([])
        buffer.clear(keepingPlayback: true)
        release.finish()
        let delivered = try await claimed.finish(for: source)
        await planner.value
        #expect(delivered === item)
        #expect(loads == 1 && claimed.takeItem() == nil && buffer.preparedCount == 0)
    }

    @MainActor @Test func pairConstructionHonorsCapacityEvictionAndRefusal() async throws {
        let buffer = WatchPlaybackBuffer()
        defer { buffer.clear() }
        let source = try pair(), alternate = try pair(audio: "141")
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let make: @MainActor (WatchStream) async throws -> AVPlayerItem = { _ in
            for await _ in gate {}
            return AVPlayerItem(asset: AVMutableComposition())
        }
        let first = try #require(buffer.beginPair("sampleFilm1", source: source, make: make))
        #expect(buffer.beginPair("sampleFilm1", source: source, make: make) === first)
        let second = try #require(buffer.beginPair("sampleFilm2", source: source, make: make))
        let third = try #require(buffer.beginPair("sampleFilm3", source: source, make: make))
        #expect(buffer.beginPair("sampleFilm4", source: source, make: make) == nil)
        let updated = try #require(buffer.beginPair("sampleFilm1", source: alternate, make: make))
        #expect(updated !== first && buffer.takePair("sampleFilm1", source: source) == nil)
        buffer.keepPrepared(["sampleFilm1", "sampleFilm2"])
        #expect(buffer.takePair("sampleFilm3", source: source) == nil)
        buffer.recordNativeRefusal(for: "sampleFilm2", issue: .refused(.restricted))
        #expect(buffer.beginPair("sampleFilm2", source: source, make: make) == nil)
        buffer.clear()
        #expect(buffer.takePair("sampleFilm1", source: alternate) == nil)
        release.finish()
        for build in [first, second, third, updated] {
            await build.waitForPreparation()
            #expect(build.takeItem() == nil)
        }
    }

    @MainActor @Test func stalledHeadersReleaseThePlayerForTheReadyAlternative() async throws {
        let source = try pair()
        let playback = YouTubePlayback()
        var cancelled = false
        let build = WatchPairBuild(source) { _ in
            defer { cancelled = Task.isCancelled }
            try await Task.sleep(for: .seconds(6))
            return AVPlayerItem(asset: AVMutableComposition())
        }
        let began = ContinuousClock.now
        await playback.playNative(source, start: 0, speed: 1, hold: 2, hasBackup: true, building: build)
        let elapsed = began.duration(to: .now)
        #expect(elapsed >= WatchStreamProgress.backupDelay && elapsed < .seconds(5))
        #expect(cancelled && playback.startIssue == .timedOut)
        #expect(build.takeItem() == nil && !playback.hasPlayed && !playback.playing)
    }

    @MainActor @Test func leavingWhileClaimedPairIsLoadingCancelsBothTracks() async throws {
        let buffer = WatchPlaybackBuffer()
        defer { buffer.clear() }
        let source = try pair()
        let (started, announce) = AsyncStream<Void>.makeStream()
        var cancelled = false
        _ = try #require(buffer.beginPair("sampleFilm1", source: source) { _ in
            announce.finish()
            defer { cancelled = Task.isCancelled }
            try await Task.sleep(for: .seconds(5))
            return AVPlayerItem(asset: AVMutableComposition())
        })
        for await _ in started {}
        let claimed = try #require(buffer.takePair("sampleFilm1", source: source))
        let playback = Task { _ = try await claimed.finish(for: source) }
        playback.cancel()
        await #expect(throws: CancellationError.self) { try await playback.value }
        #expect(cancelled && claimed.takeItem() == nil)
    }

    @MainActor @Test func abandonedPairPredictionReleasesItsSlot() async throws {
        let buffer = WatchPlaybackBuffer()
        defer { buffer.clear() }
        let source = try pair()
        let video = WatchVideo(id: "sampleFilm1", title: "First", isShort: true)
        let (started, announce) = AsyncStream<Void>.makeStream()
        var cancelled = false
        let planner = Task {
            defer { announce.finish() }
            await buffer.prepareNext(video, resumeAt: 0, speed: 1, makePair: { _ in
                announce.finish()
                defer { cancelled = Task.isCancelled }
                try await Task.sleep(for: .seconds(5))
                return AVPlayerItem(asset: AVMutableComposition())
            }) { _ in WatchPlaybackStart(id: video.id, sources: [source]) }
        }
        for await _ in started {}
        planner.cancel()
        await planner.value
        #expect(cancelled)
        #expect(buffer.takePair(video.id, source: source) == nil)
        #expect(buffer.preparedCount == 0)
    }

    @Test func requiresBothExactDirectFileIdentities() throws {
        let root = "https://host.googlevideo.com/videoplayback?id=media&itag="
        let movie = try #require(URL(string: root + "137"))
        let sound = try #require(URL(string: root + "140"))
        let stream = WatchStream(url: movie, height: 1080, hls: false, availableAt: nil, audioURL: sound)
        #expect(stream.valid(for: "sampleFilm1"))
        #expect(!stream.matches(AVURLAsset(url: movie)))
        #expect(!WatchStream(url: movie, height: 1080, hls: true, availableAt: nil, audioURL: sound).valid)
        var other = stream
        for invalid in [movie.absoluteString, "https://example.org/sample", "file:///private/audio",
                        root.replacingOccurrences(of: "id=media", with: "id=wrong") + "140",
                        root + "140&v=sampleFilm2", root + "140&range=100-200", root + "140&id=media"] {
            let candidate = try #require(URL(string: invalid))
            other.audioURL = candidate
            #expect(!other.valid(for: "sampleFilm1"))
            #expect(!stream.sameMedia(as: other))
        }
    }

    // ISO BMFF boxes with a flat segment index. The payload bytes are
    // intentionally opaque. The parser only needs the prefix and total size.
    private func indexedTrack(video: Bool, wide: Bool = false, seconds: Int = 8) -> Data {
        func word(_ n: Int) -> Data {
            Data([24, 16, 8, 0].map { UInt8(truncatingIfNeeded: n >> $0) })
        }
        func box(_ name: String, _ data: Data) -> Data {
            word(data.count + 8) + Data(name.utf8) + data
        }
        let description = box("stsd", word(0) + word(1) + box(video ? "avc1" : "mp4a", Data()))
        let handler = box("hdlr", word(0) + word(0) + Data((video ? "vide" : "soun").utf8))
        let media = box("mdia", handler + box("minf", box("stbl", description)))
        let header = box("tkhd", Data(repeating: 0, count: 12) + word(1))
        let movie = box("moov", box("trak", header + media) + box("mvex", Data()))
        let parts = video ? 2 : 1
        var index = word(wide ? 1 << 24 : 0) + word(1) + word(1000)
        index += Data(repeating: 0, count: wide ? 16 : 8) + word(parts)
        for _ in 0..<parts {
            index += word(100) + word(seconds * 1000 / parts) + word(0x90000000)
        }
        let prefix = box("ftyp", Data("iso6".utf8)) + movie + box("sidx", index)
        return prefix + Data(repeating: 0, count: 100 * parts)
    }

    @MainActor @Test func twoDirectIndexesGiveOneSeekableTimelineAndMatchOnlyTheOriginalPair() throws {
        let picture = indexedTrack(video: true)
        let sound = indexedTrack(video: false, wide: true)
        let video = try #require(try WatchTrackIndex(header: picture.dropLast(200), total: Int64(picture.count), video: true))
        let audio = try #require(try WatchTrackIndex(header: sound.dropLast(100), total: Int64(sound.count), video: false))
        #expect(video.duration == 8 && audio.duration == 8)
        #expect(video.segments.count == 2 && audio.segments.count == 1)
        #expect(video.segments[1].offset == picture.count - 100)
        let source = try pair()
        let loader = try WatchIndexLoader(source: source, video: video, audio: audio)
        let item = WatchIndexedItem(loader)
        #expect(source.matches(item.asset))
        let changed = try pair(audio: "141")
        #expect(!changed.matches(item.asset))
        let body = String(decoding: try video.playlist(source.url, target: 8), as: UTF8.self)
        #expect(body.contains("BYTERANGE=\"\(video.initialization)@0\""))
        #expect(body.contains("#EXT-X-BYTERANGE:100@\(picture.count - 100)\n{$source}\n#EXT-X-ENDLIST"))
        #expect(body.components(separatedBy: source.url.absoluteString).count == 2)
        let long = indexedTrack(video: false, seconds: 9)
        let wrong = try #require(try WatchTrackIndex(header: long, total: Int64(long.count), video: false))
        #expect(throws: YouTubeError.self) { try WatchIndexLoader(source: source, video: video, audio: wrong) }
    }

    private struct Headers: SubtitleHTTPNetworking {
        let video: SubtitleHTTPResponse
        let audio: SubtitleHTTPResponse

        func response(for request: URLRequest, maximumBytes: Int) async throws -> SubtitleHTTPResponse {
            #expect(maximumBytes == 65536)
            #expect(request.value(forHTTPHeaderField: "Range") == "bytes=0-65535")
            #expect(request.value(forHTTPHeaderField: "Accept-Encoding") == "identity")
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            return request.url?.query?.contains("itag=137") == true ? video : audio
        }
    }

    @Test func trackHeadersRequireAnExactRangeAndKeepRefusalsFromEitherTrack() async throws {
        let source = try pair()
        func range(_ data: Data) -> SubtitleHTTPResponse {
            .init(statusCode: 206, headers: ["Content-Range": "bytes 0-\(data.count-1)/\(data.count)"], body: data)
        }
        let video = range(indexedTrack(video: true))
        let audio = range(indexedTrack(video: false, wide: true))
        let loader = try await WatchIndexLoader.load(source, client: Headers(video: video, audio: audio))
        #expect(loader?.source.sameMedia(as: source) == true)
        let malformed = SubtitleHTTPResponse(statusCode: 206, headers: ["Content-Range": "bytes 1-23/24"], body: video.body)
        let denied = SubtitleHTTPResponse(statusCode: 403, headers: [:], body: Data())
        let busy = SubtitleHTTPResponse(statusCode: 429, headers: [:], body: Data())
        await #expect(throws: YouTubeError.self) {
            try await WatchIndexLoader.load(source, client: Headers(video: malformed, audio: audio))
        }
        for (first, second, reason) in [(denied, audio, WatchStreamRefusal.restricted),
                                        (malformed, denied, .restricted), (denied, busy, .limited)] {
            do {
                _ = try await WatchIndexLoader.load(source, client: Headers(video: first, audio: second))
                Issue.record("A refused track was used")
            } catch {
                #expect(WatchStartIssue.failure(status: nil, error: error, timedOut: false).refusal == reason)
            }
        }
    }

    @Test func malformedIndexesNeverBecomePlaybackInstructions() throws {
        let valid = indexedTrack(video: true)
        let full = Int64(valid.count)
        let marker = try #require(valid.range(of: Data("sidx".utf8))).upperBound
        let ordinary = valid.prefix(12)
        #expect(try WatchTrackIndex(header: ordinary, total: full, video: true) == nil)
        #expect(throws: YouTubeError.self) { try WatchTrackIndex(header: valid, total: full, video: false) }
        #expect(throws: YouTubeError.self) { try WatchTrackIndex(header: valid, total: full - 1, video: true) }
        #expect(throws: YouTubeError.self) { try WatchTrackIndex(header: valid, total: full + 1, video: true) }
        for position in [marker - 8, marker, marker + 10, marker + 23, marker + 47] {
            let prefix = valid.prefix(position)
            #expect(throws: YouTubeError.self) { try WatchTrackIndex(header: prefix, total: full, video: true) }
        }
        for position in [marker - 8, marker, marker + 4, marker + 16, marker + 23, marker + 24, marker + 28] {
            var corrupt = valid
            corrupt[position] = 255
            let broken = corrupt
            #expect(throws: YouTubeError.self) { try WatchTrackIndex(header: broken, total: full, video: true) }
        }
        for name in ["pssh", "encv", "sinf"] {
            var guarded = valid
            let type = try #require(guarded.range(of: Data("avc1".utf8)))
            guarded.replaceSubrange(type, with: name.utf8)
            let blocked = guarded
            #expect(throws: YouTubeError.self) { try WatchTrackIndex(header: blocked, total: full, video: true) }
        }
    }

    #if DEBUG
    @MainActor @Test func hlsSubtitlesStayIdleUntilSelected() async throws {
        final class Segments: NSObject, AVAssetWriterDelegate, Sendable {
            let data = Mutex<[Data]>([])
            func assetWriter(_ writer: AVAssetWriter, didOutputSegmentData data: Data, segmentType: AVAssetSegmentType) {
                self.data.withLock { $0.append(data) }
            }
        }
        let segments = Segments()
        let writer = AVAssetWriter(contentType: .mpeg4Movie)
        writer.outputFileTypeProfile = .mpeg4AppleHLS
        writer.initialSegmentStartTime = .zero
        writer.preferredOutputSegmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        writer.delegate = segments
        try await NativeBridgeCharacterizationTests.writeH264Frames(to: writer, frameCount: 60)
        let parts = segments.data.withLock { $0 }
        try #require(parts.count == 2)
        let master = """
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="cc",NAME="English",LANGUAGE="en",DEFAULT=NO,AUTOSELECT=YES,URI="cc.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=500000,SUBTITLES="cc"
        picture.m3u8

        """
        let playlist = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:2\n#EXT-X-PLAYLIST-TYPE:VOD\n"
        let media = playlist + "#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:2,\nsegment.m4s\n#EXT-X-ENDLIST\n"
        let text = playlist + "#EXTINF:2,\ntext.vtt\n#EXT-X-ENDLIST\n"
        let vtt = "WEBVTT\nX-TIMESTAMP-MAP=LOCAL:00:00:00.000,MPEGTS:0\n\n00:00:00.000 --> 00:00:02.000\nExample\n\n"
        let reads = Mutex<[String]>([])
        let server = try TrackServer { path in
            reads.withLock { $0.append(path) }
            switch path {
            case "/master.m3u8": return (Data(master.utf8), "application/vnd.apple.mpegurl")
            case "/picture.m3u8": return (Data(media.utf8), "application/vnd.apple.mpegurl")
            case "/cc.m3u8": return (Data(text.utf8), "application/vnd.apple.mpegurl")
            case "/init.mp4": return (parts[0], "video/mp4")
            case "/segment.m4s": return (parts[1], "video/mp4")
            case "/text.vtt": return (Data(vtt.utf8), "text/vtt")
            default: return nil
            }
        }
        let port = try await server.start()
        defer { server.stop() }
        let url = try #require(URL(string: "http://127.0.0.1:\(port)/master.m3u8"))
        let item = AVPlayerItem(url: url)
        let player = WatchCaptions.player(item: item)
        let layer = AVPlayerLayer(player: player)
        layer.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.layer.addSublayer(layer)
        defer { layer.removeFromSuperlayer() }
        let playback = YouTubePlayback()
        let play = Task {
            await playback.playCaptionFixture(player, presentation: .short, preferred: false) {
                Issue.record("A Short with native subtitles should never request separate captions.")
                return nil
            }
        }
        defer { play.cancel() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while !playback.hasPlayed || player.currentTime().seconds < 0.15,
              item.status != .failed, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let before = reads.withLock { $0 }
        try #require(playback.hasPlayed && player.currentTime().seconds >= 0.15, "Requests \(before)")
        #expect(playback.captions == false)
        #expect(!before.contains("/cc.m3u8") && !before.contains("/text.vtt"))
        playback.setCaptions(true)
        let end = ContinuousClock.now.advanced(by: .seconds(5))
        while !reads.withLock({ $0.contains("/text.vtt") }), ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(20))
        }
        let after = reads.withLock { $0 }
        #expect(after.contains("/cc.m3u8") && after.contains("/text.vtt"))
        #expect(playback.captions == true)
        playback.setCaptions(false)
        #expect(playback.captions == false)
        play.cancel()
        await play.value
    }
    #endif

    @MainActor @Test(arguments: [false, true])
    func matchingRemoteTracksUseOnePlayerAndSeekTogether(extensionless: Bool) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try generateSeparatedPlaybackFixtures(in: folder)
        let server = try TrackServer(video: Data(contentsOf: files.video), audio: Data(contentsOf: files.audio))
        let port = try await server.start()
        defer { server.stop() }
        let host = "http://127.0.0.1:\(port)"
        let video = try #require(URL(string: host + (extensionless ? "/play?track=video" : "/picture.mp4")))
        let audio = try #require(URL(string: host + (extensionless ? "/play?track=audio" : "/sound.m4a")))
        // Only exercise composition here. Production validation rejects
        // plain HTTP and local hosts before creating AVURLAssets.
        let pair = WatchStream(url: video, height: 360, hls: false, availableAt: nil, audioURL: audio)
        #expect(!pair.valid)
        let composition = try await WatchStream.synchronizedTracks(AVURLAsset(url: video), AVURLAsset(url: audio))
        #expect(pair.matches(composition))
        #expect(composition.tracks.count == 2)
        #expect(composition.tracks[0].timeRange == composition.tracks[1].timeRange)
        let item = AVPlayerItem(asset: composition)
        let player = AVPlayer(playerItem: item)
        defer { player.pause(); player.replaceCurrentItem(with: nil) }
        player.isMuted = true
        player.play()
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while player.currentTime().seconds < 0.12, item.status != .failed, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
        try #require(item.status == .readyToPlay && player.currentTime().seconds >= 0.12)
        player.pause()
        let mid = CMTime(seconds: item.duration.seconds / 2, preferredTimescale: 600)
        let moved = await player.seek(to: mid, toleranceBefore: .zero, toleranceAfter: .zero)
        #expect(moved && abs(player.currentTime().seconds - mid.seconds) < 0.05)
        #expect(item.tracks.filter(\.isEnabled).count == 2)
        await #expect(throws: (any Error).self) {
            _ = try await WatchStream.synchronizedTracks(AVURLAsset(url: audio), AVURLAsset(url: video))
        }
    }
}

/// Loopback-only range responses for generated media.
private final class TrackServer: Sendable {
    private let contents: @Sendable (String) -> (Data, String)?
    private let listener: NWListener
    private let queue = DispatchQueue(label: "Illucet.Tests.SplitPlayback")

    convenience init(video: Data, audio: Data) throws {
        try self.init { path in
            switch path {
            case "/picture.mp4", "/play?track=video": (video, "video/mp4")
            case "/sound.m4a", "/play?track=audio": (audio, "audio/mp4")
            default: nil
            }
        }
    }

    init(contents: @escaping @Sendable (String) -> (Data, String)?) throws {
        self.contents = contents
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: listener.port!.rawValue)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [self] client in
                client.start(queue: queue)
                client.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [self] data, _, _, _ in
                    let request = String(decoding: data ?? Data(), as: UTF8.self)
                    let path = request.split(separator: " ").dropFirst().first
                    guard let path, let (payload, type) = contents(String(path)) else { client.cancel(); return }
                    let range = request.lowercased().components(separatedBy: "\r\n").first { $0.hasPrefix("range: bytes=") }
                    let parts = range?.dropFirst(13).split(separator: "-", omittingEmptySubsequences: false) ?? []
                    let lower = parts.first.flatMap { Int($0) } ?? 0
                    let upper = min(parts.last.flatMap { Int($0) } ?? payload.count - 1, payload.count - 1)
                    guard lower >= 0, lower <= upper else { client.cancel(); return }
                    let status = range == nil ? "200 OK" : "206 Partial Content"
                    let content = range == nil ? "" : "Content-Range: bytes \(lower)-\(upper)/\(payload.count)\r\n"
                    let response = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nAccept-Ranges: bytes\r\n"
                        + "Content-Length: \(upper-lower+1)\r\n\(content)Connection: close\r\n\r\n"
                    var message = Data(response.utf8)
                    if !request.hasPrefix("HEAD ") { message.append(payload[lower...upper]) }
                    client.send(content: message, completion: .contentProcessed { _ in client.cancel() })
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.newConnectionHandler = nil; listener.cancel() }
}
