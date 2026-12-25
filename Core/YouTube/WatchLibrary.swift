import Combine
import Foundation

struct WatchPlaylist: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var videos: [WatchVideo]
}

enum WatchHistoryFilter: String, CaseIterable, Sendable {
    case all = "All", videos = "Videos", shorts = "Shorts", podcasts = "Podcasts", music = "Music"

    func includes(_ video: WatchVideo) -> Bool {
        switch self {
        case .all: true
        case .videos: !video.identifiedShort
        case .shorts: video.identifiedShort
        case .podcasts: video.genre == .podcast
        case .music: video.genre == .music
        }
    }
}

struct WatchHistoryDay: Identifiable {
    let id: Date
    let blocks: [WatchFeedBlock]

    /// Group consecutive Shorts within a calendar day. Searching and
    /// filtering do not change the underlying history or skip long videos.
    static func group(_ history: [WatchRecord], filter: WatchHistoryFilter, query: String,
                      calendar: Calendar = .current) -> [Self] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = history.filter { record in
            let video = record.video
            return filter.includes(video) && (term.isEmpty || [video.title, video.creator, video.handle]
                .compactMap { $0 }.contains { $0.localizedStandardContains(term) })
        }
        let days = Dictionary(grouping: rows) { calendar.startOfDay(for: $0.watchedAt) }
        return days.keys.sorted(by: >).map { date in
            var blocks = [WatchFeedBlock]()
            var clips = [WatchVideo]()
            for record in days[date] ?? [] {
                if record.video.identifiedShort { clips.append(record.video) }
                else {
                    if !clips.isEmpty { blocks.append(.shorts(clips)); clips = [] }
                    blocks.append(.video(record.video))
                }
            }
            if !clips.isEmpty { blocks.append(.shorts(clips)) }
            return .init(id: date, blocks: blocks)
        }
    }
}

struct WatchFeedback: Codable, Equatable {
    var hidden = Set<String>()
    var blockedChannels = Set<String>()

    var isEmpty: Bool { hidden.isEmpty && blockedChannels.isEmpty }
    func includes(_ video: WatchVideo) -> Bool {
        !hidden.contains(video.id) && !(video.channelID.map(blockedChannels.contains) ?? false)
    }
}

/// A Watch override stores two choices. The full Download form owns the
/// destination, filename and advanced editing controls.
struct WatchDownloadOptions: Codable, Equatable, Sendable {
    static let resolutions = [144, 240, 360, 480, 720, 1080, 1440, 2160, 4320]
    static let formats: [OutputContainerChoice] = [.mp4, .mov, .mkv, .m4a, .mp3]
    var container = OutputContainerChoice.mp4
    var maximumResolution: Int? = 1080

    var valid: Bool {
        Self.formats.contains(container) && (maximumResolution.map(Self.resolutions.contains) ?? true)
    }
    var audioOnly: Bool { container == .mp3 || container == .m4a }
    var label: String {
        if audioOnly { return container.rawValue + " audio" }
        return container.rawValue + " · " + (maximumResolution.map { "\($0)p" } ?? "Best")
    }

    func configuration(using defaults: DownloadConfiguration) -> DownloadConfiguration {
        var output = DownloadConfiguration.standard
        output.destination = .appDocuments
        output.filenameTemplate = defaults.filenameTemplate
        output.thumbnailBehavior = .none
        output.container = container
        if audioOnly {
            output.mode = .audioOnly
            output.audioCodec = container == .mp3 ? .mp3 : .aac
        } else {
            let highResolution = maximumResolution.map { $0 > 1080 } ?? true
            output.videoCodec = highResolution ? .hevc : .h264
            output.preset = highResolution ? .best : .compatible
            output.maximumResolution = maximumResolution
            output.preserveSourceResolution = maximumResolution == nil
        }
        return OutputCapabilityMatrix.normalized(output)
    }
}

/// Recent and Saved belong to this installation. Signing in does not grant
/// access to them. Never retain a comment, thumbnail URL or player session.
@MainActor
final class WatchLibrary: ObservableObject {
    private let preferences: UserDefaults
    private var progress: WatchHistoryStore?
    private var channelChanges: AnyCancellable?
    private(set) var watchedIDs = Set<String>()
    private(set) var finishedIDs = Set<String>()
    @Published private(set) var profile = WatchHistoryStore.guest
    @Published private(set) var historyUnavailable = false
    private let savedKey = "watch.saved"
    private let queueKey = "watch.queue"
    private let playlistKey = "watch.playlists"
    private let feedbackKey = "watch.feedback"
    private let downloadKey = "watch.downloadOutput"
    private let topicsKey = "watch.feedTopics"
    private let playbackKey = "watch.playback"
    @Published var playback = WatchPlaybackSettings() {
        didSet {
            guard oldValue != playback else { return }
            if oldValue.videoSpeed != playback.videoSpeed { movieSpeed = WatchSessionSpeed() }
            if oldValue.shortSpeed != playback.shortSpeed { clipSpeed = WatchSessionSpeed() }
            if oldValue.holdSpeed != playback.holdSpeed { unlockSpeeds() }
            persist(playback, key: playbackKey)
        }
    }
    @Published private var movieSpeed = WatchSessionSpeed()
    @Published private var clipSpeed = WatchSessionSpeed()
    var canLockSpeed: Bool { preferences.object(forKey: "watch.speedLock") as? Bool != false }
    var showLockNotice: Bool { preferences.object(forKey: "watch.speedLockNotice") as? Bool != false }

    func speedLocked(short: Bool) -> Bool { canLockSpeed && (short ? clipSpeed.locked : movieSpeed.locked) }

    func speed(short: Bool) -> Double {
        speedLocked(short: short) ? playback.holdSpeed : baseSpeed(short: short)
    }

    func baseSpeed(short: Bool) -> Double {
        short ? clipSpeed.selected ?? playback.shortSpeed : movieSpeed.selected ?? playback.videoSpeed
    }

    func selectSpeed(_ rate: Double, short: Bool) {
        guard WatchTimeline.rates.contains(rate) else { return }
        if short { clipSpeed = .init(selected: rate) }
        else { movieSpeed = .init(selected: rate) }
    }

    func setSpeedLocked(_ locked: Bool, short: Bool) {
        guard !locked || canLockSpeed else { return }
        if short { clipSpeed.locked = locked } else { movieSpeed.locked = locked }
    }

    func unlockSpeeds() {
        if clipSpeed.locked { clipSpeed.locked = false }
        if movieSpeed.locked { movieSpeed.locked = false }
    }
    @Published private(set) var history = [WatchRecord]()
    @Published private(set) var saved = [WatchVideo]()
    @Published private(set) var queue = [WatchVideo]()
    @Published private(set) var playlists = [WatchPlaylist]()
    @Published private(set) var feedback = WatchFeedback()
    @Published private(set) var downloading = Set<String>()
    @Published var dislikeEstimates = false {
        didSet { preferences.set(dislikeEstimates, forKey: "watch.dislikeEstimates") }
    }
    @Published var offline = WatchOfflineOptions() {
        didSet { if offline.valid { persist(offline, key: "watch.offline") } }
    }
    @Published var removeSkippedSegments = false {
        didSet { preferences.set(removeSkippedSegments, forKey: "watch.removeSkippedSegments") }
    }
    func downloadConfiguration(using defaults: DownloadConfiguration) -> DownloadConfiguration {
        var output = downloadOutput?.configuration(using: defaults) ?? defaults
        output.sponsorBlock = .disabled
        if removeSkippedSegments {
            let categories = Set(SponsorBlockCategory.allCases.filter { playback.sponsors[$0].mode == .skip })
            if !categories.isEmpty {
                output.sponsorBlock = SponsorBlockPolicy(isEnabled: true, selectedCategories: categories,
                    categoryRules: SponsorBlockCategory.allCases.map {
                        .init(category: $0, action: categories.contains($0) ? .remove : .keep)
                    })
            }
        }
        return output
    }

    @Published private(set) var downloadOutput: WatchDownloadOptions?
    @Published private(set) var topics = WatchTopic.allCases

    init(preferences: UserDefaults, fixture: Bool, historyDirectory: URL? = nil, account: YouTubeAuthorization? = nil) {
        self.preferences = preferences
        playback = .restore(from: preferences, key: playbackKey)
        let decoder = JSONDecoder()
        do {
            let store = try WatchHistoryStore(directory: historyDirectory)
            progress = store
            let legacyKey = fixture ? "watch.history.fixture" : "watch.history"
            if let data = preferences.data(forKey: legacyKey) {
                let records = try decoder.decode([WatchRecord].self, from: data)
                try store.migrate(records)
                if historyDirectory != nil { preferences.removeObject(forKey: legacyKey) }
            }
        } catch { historyUnavailable = true }
        selectProfile(channel: account?.channel?.id)
        channelChanges = account?.$channel.map { $0?.id }.removeDuplicates().dropFirst()
            .sink { [weak self] in self?.selectProfile(channel: $0) }
        if let data = preferences.data(forKey: savedKey),
           let videos = try? decoder.decode([WatchVideo].self, from: data) {
            saved = WatchVideo.unique(videos, showShorts: true)
        }
        if let data = preferences.data(forKey: queueKey),
           let videos = try? decoder.decode([WatchVideo].self, from: data) {
            queue = WatchVideo.unique(videos, showShorts: true)
        }
        if let data = preferences.data(forKey: playlistKey),
           let lists = try? decoder.decode([WatchPlaylist].self, from: data) {
            var seen = Set<UUID>()
            playlists = lists.filter { seen.insert($0.id).inserted }.map {
                WatchPlaylist(id: $0.id, name: $0.name, videos: WatchVideo.unique($0.videos, showShorts: true))
            }
        }
        if let data = preferences.data(forKey: feedbackKey),
           let choices = try? decoder.decode(WatchFeedback.self, from: data) {
            feedback = choices
        }
        if let data = preferences.data(forKey: "watch.offline"),
           let value = try? decoder.decode(WatchOfflineOptions.self, from: data), value.valid { offline = value }
        dislikeEstimates = preferences.bool(forKey: "watch.dislikeEstimates")
        removeSkippedSegments = preferences.bool(forKey: "watch.removeSkippedSegments")
        if !preferences.bool(forKey: "watch.followDownload") { downloadOutput = WatchDownloadOptions() }
        if let data = preferences.data(forKey: downloadKey),
           let options = try? decoder.decode(WatchDownloadOptions.self, from: data), options.valid {
            downloadOutput = options
        }
        if let stored = preferences.stringArray(forKey: topicsKey) {
            let active = WatchTopic.allCases.filter { stored.contains($0.rawValue) }
            if !active.isEmpty { topics = active }
        }
    }

    func selectProfile(channel: String?) {
        profile = WatchHistoryStore.profile(channel: channel)
        reloadHistory()
    }

    @Published private(set) var recentSearches = [String]()
    private var searchKey: String { "watch.searches." + profile }

    func recordSearch(_ term: String) {
        guard WatchSearchTerm.allowed(term), preferences.object(forKey: "watch.searchHistory") as? Bool != false else { return }
        let others = recentSearches.filter { $0.caseInsensitiveCompare(term) != .orderedSame }
        recentSearches = [term] + others.prefix(49)
        preferences.set(recentSearches, forKey: searchKey)
    }

    func forgetSearch(_ term: String? = nil) {
        if let term {
            recentSearches.removeAll { $0 == term }
            preferences.set(recentSearches, forKey: searchKey)
        } else {
            recentSearches = []
            preferences.removeObject(forKey: searchKey)
        }
    }

    private func reloadHistory() {
        recentSearches = Array((preferences.stringArray(forKey: searchKey) ?? []).filter(WatchSearchTerm.allowed).prefix(50))
        watchedIDs = []
        finishedIDs = []
        history = []
        guard let progress else { return }
        do {
            (watchedIDs, finishedIDs) = try progress.index(profile: profile)
            history = try progress.records(profile: profile, limit: WatchHistoryStore.pageSize)
        } catch { historyUnavailable = true }
    }

    func exportHistory() async throws -> Data {
        guard let progress else { throw WatchHistoryArchive.Failure.unavailable }
        let source = profile
        let data = try await progress.export(profile: source)
        guard profile == source else { throw WatchHistoryArchive.Failure.profileChanged }
        return data
    }

    func importHistory(_ archive: WatchHistoryArchive, into destination: String) throws -> Int {
        guard profile == destination else { throw WatchHistoryArchive.Failure.profileChanged }
        guard let progress else { throw WatchHistoryArchive.Failure.unavailable }
        let count = try progress.merge(archive, profile: destination)
        reloadHistory()
        return count
    }

    var hasEarlierWatches: Bool { history.count < watchedIDs.count }

    func earlierWatches() {
        guard let progress, hasEarlierWatches else { return }
        do { history = try progress.records(profile: profile, limit: history.count + WatchHistoryStore.pageSize) }
        catch { historyUnavailable = true }
    }

    func matchingHistory(_ query: String, filter: WatchHistoryFilter, limit: Int) -> [WatchRecord] {
        if filter == .all, query.isEmpty, !hasEarlierWatches || limit <= history.count {
            return Array(history.prefix(limit))
        }
        guard let progress else { return [] }
        do { return try progress.records(profile: profile, limit: limit, filter: filter, query: query) }
        catch { historyUnavailable = true; return [] }
    }

    func record(_ id: String) -> WatchRecord? {
        guard watchedIDs.contains(id) else { return nil }
        if let row = history.first(where: { $0.id == id }) { return row }
        return try? progress?.record(id, profile: profile)
    }
    func isSaved(_ id: String) -> Bool { saved.contains { $0.id == id } }

    func recommendations(_ candidates: [WatchVideo], excluding videoID: String) -> [WatchVideo] {
        let remember = preferences.object(forKey: "watch.remember") as? Bool != false
        let hideFinished = preferences.object(forKey: "watch.hideFinished") as? Bool != false
        let queued = Set(queue.map(\.id))
        let rows = WatchVideo.unique(candidates, showShorts: false).filter {
            $0.id != videoID && !queued.contains($0.id) && feedback.includes($0) && (!remember || !hideFinished || !finishedIDs.contains($0.id))
        }
        guard remember else { return rows }
        func first(_ item: WatchVideo) -> Bool { !watchedIDs.contains(item.id) }
        return rows.filter(first) + rows.filter { !first($0) }
    }

    func remember(_ video: WatchVideo, seconds: Double) {
        guard let progress, preferences.object(forKey: "watch.remember") as? Bool != false,
              video.valid, seconds.isFinite, seconds > 0 else { return }
        let record = WatchRecord(video: video, seconds: seconds, watchedAt: .now)
        do { try progress.write(record, profile: profile) }
        catch { historyUnavailable = true; return }
        watchedIDs.insert(video.id)
        if record.finished { finishedIDs.insert(video.id) }
        if history.first?.id == video.id {
            history[0] = record
        } else {
            let size = max(history.count, WatchHistoryStore.pageSize)
            var page = history.filter { $0.id != video.id }
            page.insert(record, at: 0)
            history = Array(page.prefix(size))
        }
    }

    func remove(_ id: String) {
        guard let progress else { return }
        do { try progress.remove(id, profile: profile) }
        catch { historyUnavailable = true; return }
        watchedIDs.remove(id)
        finishedIDs.remove(id)
        history.removeAll { $0.id == id }
        if history.count < WatchHistoryStore.pageSize { earlierWatches() }
    }

    func clearHistory() {
        guard let progress else { return }
        do { try progress.clear(profile: profile) }
        catch { historyUnavailable = true; return }
        watchedIDs = []
        finishedIDs = []
        history = []
    }

    func toggleSaved(_ video: WatchVideo) {
        guard video.valid else { return }
        if isSaved(video.id) { saved.removeAll { $0.id == video.id } }
        else { saved.insert(video, at: 0) }
        if saved.isEmpty { preferences.removeObject(forKey: savedKey) }
        else if let data = try? JSONEncoder().encode(saved) { preferences.set(data, forKey: savedKey) }
    }

    func enqueue(_ video: WatchVideo, next: Bool = false) {
        guard video.valid else { return }
        if !next && queue.contains(where: { $0.id == video.id }) { return }
        queue.removeAll { $0.id == video.id }
        if next { queue.insert(video, at: 0) } else { queue.append(video) }
        persist(queue, key: queueKey)
    }

    func dequeue(_ video: WatchVideo) {
        queue.removeAll { $0.id == video.id }
        persist(queue, key: queueKey)
    }

    func clearQueue() { queue = []; preferences.removeObject(forKey: queueKey) }

    @discardableResult
    func createPlaylist(_ name: String, adding video: WatchVideo? = nil) -> UUID? {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 100, video?.valid != false else { return nil }
        let list = WatchPlaylist(id: UUID(), name: title, videos: video.map { [$0] } ?? [])
        playlists.insert(list, at: 0)
        persist(playlists, key: playlistKey)
        return list.id
    }

    func update(_ id: UUID, video: WatchVideo, add: Bool) {
        guard video.valid, let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        if add {
            guard !playlists[index].videos.contains(where: { $0.id == video.id }) else { return }
            playlists[index].videos.append(video)
        } else { playlists[index].videos.removeAll { $0.id == video.id } }
        persist(playlists, key: playlistKey)
    }

    func deletePlaylist(_ id: UUID) {
        playlists.removeAll { $0.id == id }
        persist(playlists, key: playlistKey)
    }

    func hide(_ video: WatchVideo) {
        guard video.valid else { return }
        feedback.hidden.insert(video.id)
        persist(feedback, key: feedbackKey)
    }

    func block(channel: String) {
        guard YouTubeIdentity.isChannel(channel) else { return }
        feedback.blockedChannels.insert(channel)
        persist(feedback, key: feedbackKey)
    }

    func resetFeedback() {
        feedback = WatchFeedback()
        preferences.removeObject(forKey: feedbackKey)
    }

    func setTopic(_ item: WatchTopic, enabled: Bool) {
        let active = WatchTopic.allCases.filter { $0 == item ? enabled : topics.contains($0) }
        guard !active.isEmpty else { return }
        topics = active
        preferences.set(topics.map(\.rawValue), forKey: topicsKey)
    }

    func beginDownload(_ id: String) -> Bool { downloading.insert(id).inserted }
    func endDownload(_ id: String) { downloading.remove(id) }

    /// Only save output choices. Each download gets the current website
    /// preferences, account and network policy at admission time.
    func setDownloadOutput(_ output: WatchDownloadOptions?) {
        guard output?.valid != false else { return }
        downloadOutput = output
        preferences.set(output == nil, forKey: "watch.followDownload")
        if let downloadOutput { persist(downloadOutput, key: downloadKey) }
        else { preferences.removeObject(forKey: downloadKey) }
    }

    private func persist<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) { preferences.set(data, forKey: key) }
    }

}
