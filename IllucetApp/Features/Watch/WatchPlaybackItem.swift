import AVFoundation

/// Paired files have to load both track headers before a player can exist.
/// The buffer owns this work until a matching foreground player claims it.
/// Keep the item on the main actor and deliver it to exactly one AVPlayer.
@MainActor
final class WatchPairBuild {
    let source: WatchStream
    var prediction = UUID()
    private var item: AVPlayerItem?
    private var loading: Task<Void, Error>?

    init(_ source: WatchStream, make: @escaping @MainActor (WatchStream) async throws -> AVPlayerItem) {
        self.source = source
        loading = Task { [weak self] in
            try Task.checkCancellation()
            let item = try await make(source)
            try Task.checkCancellation()
            self?.item = item
        }
    }

    func cancel() {
        loading?.cancel()
        loading = nil
        item = nil
    }

    /// A cancelled prediction can still be replaced by a tap or a new
    /// prediction. Only eviction or the foreground owner cancels the load.
    @discardableResult
    func waitForPreparation() async -> WatchStartIssue? {
        guard let loading else { return .interrupted }
        do { try await loading.value; return nil }
        catch is CancellationError { return .interrupted }
        catch { return .failure(status: nil, error: error, timedOut: false) }
    }

    func takeItem() -> AVPlayerItem? {
        defer { item = nil }
        return item
    }

    func finish(for requested: WatchStream, hasBackup: Bool = false) async throws -> AVPlayerItem {
        defer { cancel() }
        guard source.sameMedia(as: requested), let loading else { throw YouTubeError.invalidResponse }
        // Header reads happen before AVPlayer can report a stall. A tap
        // should not wait for both tracks if a playable alternative exists.
        let deadline = hasBackup && item == nil ? Task {
            try await Task.sleep(for: WatchStreamProgress.backupDelay)
            loading.cancel()
        } : nil
        defer { deadline?.cancel() }
        do {
            try await withTaskCancellationHandler {
                try await loading.value
            } onCancel: {
                loading.cancel()
            }
        } catch {
            guard deadline != nil, !Task.isCancelled, self.loading != nil, loading.isCancelled,
                  WatchStartIssue.failure(status: nil, error: error, timedOut: false).refusal == nil else { throw error }
            throw URLError(.timedOut)
        }
        try Task.checkCancellation()
        guard let item = takeItem() else { throw CancellationError() }
        return item
    }
}

extension WatchStream {
    /// A single player owns the clock, seeks, interruptions and buffering.
    /// HLS already carries its audio group. Only direct files need a composition.
    @MainActor
    func makeItem() async throws -> AVPlayerItem {
        guard valid else { throw YouTubeError.invalidResponse }
        if audioURL != nil, let loader = try await WatchIndexLoader.load(self) {
            try Task.checkCancellation()
            return WatchIndexedItem(loader)
        }
        let movie = AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: [HTTPCookie]()])
        guard let audioURL else { return AVPlayerItem(asset: movie) }
        let audio = AVURLAsset(url: audioURL, options: [AVURLAssetHTTPCookiesKey: [HTTPCookie]()])
        let paired = try await Self.synchronizedTracks(movie, audio)
        try Task.checkCancellation()
        return AVPlayerItem(asset: paired)
    }

    func matches(_ asset: AVAsset) -> Bool {
        guard let audioURL else { return (asset as? AVURLAsset)?.url == url }
        if let indexed = asset as? AVURLAsset, let loader = indexed.resourceLoader.delegate as? WatchIndexLoader {
            return indexed.url == loader.root && sameMedia(as: loader.source)
        }
        guard let composition = asset as? AVComposition, composition.tracks.count == 2 else { return false }
        return composition.tracks.allSatisfy { track in
            guard track.segments.count == 1, let media = track.segments.first?.sourceURL else { return false }
            return track.mediaType == .video ? media == url : track.mediaType == .audio && media == audioURL
        } && composition.tracks.first?.mediaType != composition.tracks.last?.mediaType
    }

    /// Compose by reference without writing a file or decoding on the UI thread.
    /// Reject protected, disjoint or materially different timelines.
    @concurrent
    static func synchronizedTracks(_ movie: AVURLAsset, _ audio: AVURLAsset) async throws -> AVComposition {
        try Task.checkCancellation()
        let deadline = Task {
            try await Task.sleep(for: .seconds(6))
            movie.cancelLoading()
            audio.cancelLoading()
        }
        defer { deadline.cancel() }
        return try await withTaskCancellationHandler {
            async let picture = movie.load(.isComposable, .hasProtectedContent, .tracks)
            async let sound = audio.load(.isComposable, .hasProtectedContent, .tracks)
            let (videoOK, protectedVideo, movies) = try await picture
            let (audioOK, protectedAudio, sounds) = try await sound
            try Task.checkCancellation()
            guard videoOK, audioOK, !protectedVideo, !protectedAudio,
                  movies.count == 1, sounds.count == 1,
                  let video = movies.first, video.mediaType == .video,
                  let track = sounds.first, track.mediaType == .audio else { throw YouTubeError.unavailable }
            let (videoRange, orientation) = try await video.load(.timeRange, .preferredTransform)
            let audioRange = try await track.load(.timeRange)
            let common = CMTimeRangeGetIntersection(videoRange, otherRange: audioRange)
            let length = common.duration.seconds
            let tolerance = min(0.5, max(0.1, length * 0.001))
            guard common.isValid, length.isFinite, length > 0,
                  videoRange.duration.seconds - length <= tolerance,
                  audioRange.duration.seconds - length <= tolerance else { throw YouTubeError.unavailable }
            let result = AVMutableComposition()
            guard let image = result.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
                  let music = result.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw YouTubeError.unavailable }
            try Task.checkCancellation()
            try image.insertTimeRange(common, of: video, at: .zero)
            image.preferredTransform = orientation
            try music.insertTimeRange(common, of: track, at: .zero)
            guard let composition = result.copy() as? AVComposition else { throw YouTubeError.unavailable }
            return composition
        } onCancel: {
            movie.cancelLoading()
            audio.cancelLoading()
        }
    }
}
