import Foundation

enum WatchCardShortcut: String, Codable, CaseIterable, Identifiable, Sendable {
    case like, comments, save, more, next, queue, playlist, download, share, youtube, hide, hideChannel, dislike
    var id: Self { self }
    static let standard: [Self] = [.like, .comments, .save, .more]
    static let maximum = 4

    static func valid(_ items: [Self]) -> Bool {
        items.count <= maximum && Set(items).count == items.count
    }
}

/// Only Flow settings are portable. No wildcard UserDefaults copy, sign-in,
/// notification grants, playlists, playback positions or downloaded files.
struct WatchPreferences: Codable, Sendable {
    enum Failure: LocalizedError {
        case invalid, profileChanged

        var errorDescription: String? {
            switch self {
            case .invalid: "Choose an Illucet Flow preferences file."
            case .profileChanged: "The active Flow profile changed. Open the file again."
            }
        }
    }

    static let maximumBytes = 64 * 1024
    static let defaults: [String: Bool] = [
        "autoFullScreenBar": false, "automaticPiP": true, "autoplayQueue": true, "autoplaySuggestions": false,
        "backgroundAudio": false, "captionsAtZero": false, "fullScreenMoreVideos": true, "fullScreenTitle": true,
        "hideFinished": true, "includeSubscriptions": true, "keepOnExit": false, "lockScreen": true,
        "minimalControls": false, "movieCaptions": false, "openFullScreen": false, "personalized": true,
        "pip": true, "previewCaptions": false, "remember": true, "resume": true,
        "searchHistory": true, "searchPredictions": true, "shareTime": false, "short.captions": false,
        "short.channel": true, "short.comments": true, "short.download": false, "short.like": true, "short.save": true,
        "short.share": true, "short.sound": false, "short.speed": false, "short.subscribe": true,
        "short.timeline": true, "short.title": true, "short.mediaKeys": false, "shortCaptions": false, "shortReplayBeforeAutoscroll": true,
        "showFeedActions": true, "showFeedStats": true, "showOffline": true, "showShorts": true, "showUpload": false,
        "showUpNext": true, "speedLock": true, "speedLockNotice": true, "systemPiP": true, "twoFingerPause": false
    ]

    let format: String
    let version: Int
    let switches: [String: Bool]
    let previews: WatchPreviewMode
    let topics: [WatchTopic]
    let playback: WatchPlaybackSettings
    let downloads: WatchDownloadOptions?
    let offline: WatchOfflineOptions
    let removeSkippedSegments: Bool
    let breaks: Bool
    let breakMode: WatchBreakSession.Mode
    let breakMinutes: Int
    let interests: WatchInterests?
    var shortcuts: [WatchCardShortcut]?

    func validate() throws {
        guard format == "Illucet.Flow.Preferences", version == 1,
              switches.keys.allSatisfy({ Self.defaults[$0] != nil }),
              shortcuts.map(WatchCardShortcut.valid) != false,
              !topics.isEmpty, topics.count == Set(topics).count,
              playback.valid, downloads?.valid != false, offline.valid,
              WatchBreakSession.intervals.contains(breakMinutes), interests?.valid != false
        else { throw Failure.invalid }
    }

    func encoded() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(self)
        guard data.count <= Self.maximumBytes else { throw Failure.invalid }
        return data
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximumBytes, let value = try? JSONDecoder().decode(Self.self, from: data)
        else { throw Failure.invalid }
        try value.validate()
        return value
    }

    @concurrent static func read(from url: URL) async throws -> Self {
        try decode(BackupFile.contents(of: url, maximumBytes: maximumBytes, sizeError: Failure.invalid))
    }
}
