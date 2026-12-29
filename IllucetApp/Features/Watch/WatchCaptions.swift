import AVFoundation
import SwiftUI

extension AVPlayerItem {
    @discardableResult
    func selectCaptions(_ enabled: Bool, in group: AVMediaSelectionGroup) -> AVMediaSelectionOption? {
        let preferred = AVMediaSelectionGroup.mediaSelectionOptions(from: group.options,
            filteredAndSortedAccordingToPreferredLanguages: Locale.preferredLanguages)
        let choice = enabled ? preferred.first ?? group.defaultOption ?? group.options.first : nil
        select(choice, in: group)
        return choice
    }
}

/// Captions are consumed in memory, for one playing item. An embedded track
/// always takes priority. Use the same bounded VTT parser as subtitle exports.
struct WatchCaptions: Sendable {
    typealias Loader = @Sendable () async throws -> WatchCaptions?
    private let cues: [SubtitleRenderCue]

    /// Leave audio language selection alone. Flow enables optional caption
    /// tracks explicitly, including on players prepared before the view exists.
    @MainActor static func player(item: AVPlayerItem, queue: Bool = false) -> AVPlayer {
        let player: AVPlayer = queue ? AVQueuePlayer() : AVPlayer()
        player.setMediaSelectionCriteria(AVPlayerMediaSelectionCriteria(preferredLanguages: [],
            preferredMediaCharacteristics: []), forMediaCharacteristic: .legible)
        player.replaceCurrentItem(with: item)
        return player
    }

    static func loader(for source: WatchStream, id: String, runtime: RuntimeEnvironment) -> Loader? {
        guard let hint = source.captionHint, hint.id == id else { return nil }
        return {
            try Task.checkCancellation()
            guard let url = try await runtime.watchCaptionURL(hint) else { return nil }
            try Task.checkCancellation()
            return try await load(url)
        }
    }

    init?(data: Data) {
        guard let parsed = try? WebVTTProcessor.renderingCues(data), !parsed.isEmpty else { return nil }
        cues = parsed.sorted { $0.startSeconds < $1.startSeconds }
    }

    @concurrent static func load(_ url: URL) async throws -> Self? {
        try Task.checkCancellation()
        let policy = SubtitleSessionPolicy(requestTimeout: 8, resourceTimeout: 15, maximumRedirects: 0,
                                           acceptsCookies: false, usesCredentialStorage: false,
                                           usesURLCache: false, usesDefaultTLSVerification: true)
        let client = URLSessionSubtitleHTTPClient(policy: policy)
        let transport = SecureSubtitleTransport(resolver: SystemSubtitleDNSResolver(), networking: client, policy: policy)
        let data = try await transport.download(from: url)
        try Task.checkCancellation()
        return Self(data: data)
    }

    func text(at seconds: Double) -> String? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        var low = 0, high = cues.count
        while low < high {
            let middle = (low + high) / 2
            if cues[middle].startSeconds <= seconds { low = middle + 1 }
            else { high = middle }
        }
        guard low > 0, cues[low - 1].endSeconds > seconds else { return nil }
        let value = cues[low - 1].text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : String(value.prefix(320))
    }
}

/// The muted preview is independent of device volume. An explicit CC tap
/// follows this item, including a transition from the feed to the movie.
struct WatchCaptionPolicy {
    var preferred: Bool
    private(set) var manual: Bool?
    private var atZero = false

    init(preferred: Bool) { self.preferred = preferred }
    var enabled: Bool { manual ?? (preferred || atZero) }
    var followsVolume: Bool { !preferred && manual == nil }

    mutating func choose(_ value: Bool) { manual = value }
    mutating func volumeChanged(toZero zero: Bool) { atZero = zero }
}

struct WatchCaptionLine: View {
    @ObservedObject var playback: YouTubePlayback
    var large = false
    var compact = false

    var body: some View {
        if let text = playback.captionLine {
            Text(verbatim: text)
                .font((compact ? Font.caption : large ? .title3 : .callout).weight(.medium))
                .lineLimit(compact ? 2 : 3).minimumScaleFactor(0.82)
                .multilineTextAlignment(.center)
                .foregroundStyle(.white).padding(.horizontal, compact ? 6 : 9).padding(.vertical, compact ? 3 : 5)
                .background(.black.opacity(0.77), in: RoundedRectangle(cornerRadius: 5))
                .padding(.horizontal, compact ? 64 : 48)
                .allowsHitTesting(false)
                .accessibilityIdentifier("watch.captionLine")
        }
    }
}
