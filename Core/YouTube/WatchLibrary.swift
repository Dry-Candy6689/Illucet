import Combine
import CryptoKit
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
    // Feedback only needs an equality check. Do not persist untrusted
    // titles, names or handles in the local suppression list.
    var hiddenShorts: Set<Data>?
    var blockedHandles: Set<Data>?

    static func fingerprint(_ text: String) -> Data {
        Data(SHA256.hash(data: Data(text.utf8)))
    }

    var isEmpty: Bool { hidden.isEmpty && blockedChannels.isEmpty && hiddenShorts?.isEmpty != false && blockedHandles?.isEmpty != false }
    func includes(_ video: WatchVideo) -> Bool {
        if hidden.contains(video.id) || blockedChannels.contains(video.channelID ?? "") { return false }
        if let handle = video.handle, blockedHandles?.contains(Self.fingerprint(handle.lowercased())) == true { return false }
        if let hiddenShorts, let key = WatchFeed.shortKey(video), hiddenShorts.contains(Self.fingerprint(key)) { return false }
        return true
    }
}

/// Flow stores only the two output choices shown in Offline downloads.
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

    /// A previous version could follow the main app's preset. Snapshot it
    /// once, without copying destinations, sidecars or editing policies.
    static func fromLegacyDefaults(_ value: DownloadConfiguration) -> Self {
        guard value.hasMediaTimeline else { return Self() }
        if value.mode == .audioOnly {
            return Self(container: value.container == .mp3 || value.audioCodec == .mp3 ? .mp3 : .m4a)
        }
        let height = value.maximumResolution.map { limit in
            resolutions.last(where: { $0 <= limit }) ?? resolutions[0]
        }
        let format: OutputContainerChoice = [.mp4, .mov, .mkv].contains(value.container) ? value.container : .mp4
        return Self(container: format, maximumResolution: height)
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
    // Playback settings are app preferences. Viewing activity, queue and
    // saves have no backing store for an Incognito viewer.
    let incognito: Bool
    #if DEBUG
    private(set) lazy var playbackLog: WatchPlaybackLog? = incognito ? nil : WatchPlaybackLog(preferences: preferences)
    #else
    var playbackLog: WatchPlaybackLog? { nil }
    #endif
    private var activity: UserDefaults? { incognito ? nil : preferences }
    private var progress: WatchHistoryStore?
    var homeOpening: WatchHomeOpening?
    private var channelChanges: AnyCancellable?
    private weak var personalHome: YouTubeHome?
    private var googleOwner: String?

    /// Only explicit YouTube resumptions belong here. A more recent local
    /// completion or restart can suppress a stale server bookmark.
    var continueFromYouTube: [WatchVideo] {
        guard let home = personalHome, home.historyConnection != nil,
              preferences.object(forKey: "watch.remember") as? Bool != false else { return [] }
        return home.history.recent.rows.compactMap { row in
            guard let current = playbackRecord(row.id), current.resumeAt > 0 else { return nil }
            return row.video
        }
    }

    func usePersonalHome(_ home: YouTubeHome) {
        personalHome = home
        home.onChannelChanged = { [weak self] in
            self?.homeOpening?.clear()
            guard let self, self.googleOwner == nil else { return }
            self.selectProfile(channel: nil)
        }
        if googleOwner == nil { selectProfile(channel: nil) }
    }
    private(set) var watchedIDs = Set<String>()
    private(set) var finishedIDs = Set<String>()
    let alerts: WatchAlerts
    @Published private(set) var engagement = WatchEngagement()
    @Published private(set) var profile = WatchHistoryStore.guest
    @Published private(set) var historyUnavailable = false
    @Published private(set) var importedInterests = WatchInterests()
    private var interestKey: String { "watch.interests." + profile }
    private var importedAt: Date?
    // Intentionally not published. Seeing a card must not reshuffle the
    // current feed or change what is queued for autoplay beneath a finger.
    private var impressions = WatchSuggestionMemory()
    private var suggestionKey: String { "watch.suggestionRotation." + profile }
    private var learnsFromPlayback: Bool {
        !incognito && preferences.object(forKey: "watch.remember") as? Bool != false &&
            preferences.object(forKey: "watch.personalized") as? Bool != false
    }
    // Ephemeral public watch-next cards. Only actual play enters this small
    // pool, never a feed impression, preview or a neighbouring player's preroll.
    private var watchedSources = [(id: String, rows: [WatchVideo], until: ContinuousClock.Instant)]()

    func releaseSuggestions() { watchedSources.removeAll() }

    func publicSuggestions(now: ContinuousClock.Instant = .now) -> [WatchVideo] {
        guard learnsFromPlayback else { return [] }
        watchedSources.removeAll { $0.until <= now }
        let recent = Set(recommendationHistory.prefix(32).filter {
            WatchInterests.engaged($0) && feedback.includes($0.video)
        }.map(\.id))
        let rows = watchedSources.filter { recent.contains($0.id) }.flatMap(\.rows)
        return WatchVideo.unique(rows.filter(feedback.includes), showShorts: true)
    }

    var suggestionMemory: WatchSuggestionMemory { learnsFromPlayback ? impressions : .init() }

    func sawSuggestions(_ ids: Set<String>, profile expected: String, now: Date = .now) {
        guard profile == expected, learnsFromPlayback, impressions.record(ids, now: now) else { return }
        persist(impressions, key: suggestionKey)
    }

    func movedPastShort(_ record: WatchRecord, profile expected: String) {
        guard profile == expected, learnsFromPlayback, record.video.identifiedShort, !record.finished,
              record.seconds > 0, record.seconds <= 5, !finishedIDs.contains(record.id),
              impressions.record([record.id], swipe: true, now: record.watchedAt) else { return }
        persist(impressions, key: suggestionKey)
    }

    // The imported scores represent a snapshot. Only later playback should
    // change them. Keep older positions and watched flags in the full history.
    var recommendationHistory: [WatchRecord] {
        guard let importedAt else { return history }
        return history.filter { $0.watchedAt > importedAt }
    }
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
    @Published private(set) var offline = WatchOfflineOptions()
    var saveOfflineDetails: Bool {
        get { offline.includeDetails }
        set {
            offline = WatchOfflineOptions(includeDetails: newValue)
            persist(offline, key: "watch.offline")
        }
    }
    @Published var removeSkippedSegments = false {
        didSet { preferences.set(removeSkippedSegments, forKey: "watch.removeSkippedSegments") }
    }
    func downloadConfiguration(using defaults: DownloadConfiguration) -> DownloadConfiguration {
        var output = downloadOutput.configuration(using: defaults)
        output.splitChapters = false
        output.bundleStyle = .mediaOnly
        // A Flow download always stays on device.
        output.destination = .appDocuments
        output.duplicateHandlingOverride = .addNumber
        output.sponsorBlock = .disabled
        if removeSkippedSegments {
            let categories = Set(playback.sponsors.downloadCuts)
            if !categories.isEmpty {
                output.sponsorBlock = SponsorBlockPolicy(isEnabled: true, selectedCategories: categories,
                    categoryRules: SponsorBlockCategory.allCases.map {
                        .init(category: $0, action: categories.contains($0) ? .remove : .keep)
                    })
            }
        }
        return output
    }

    @Published private(set) var downloadOutput = WatchDownloadOptions()
    @Published private(set) var topics = WatchTopic.allCases
    @Published private(set) var shortcuts: [WatchCardShortcut]?

    func setShortcuts(_ values: [WatchCardShortcut]?) {
        guard values.map(WatchCardShortcut.valid) != false else { return }
        shortcuts = values
        preferences.set(values?.map(\.rawValue), forKey: "watch.cardShortcuts")
        preferences.set(true, forKey: "watch.showFeedActions")
    }

    init(preferences: UserDefaults, fixture: Bool, historyDirectory: URL? = nil, account: YouTubeAuthorization? = nil,
         incognito: Bool = false) {
        self.incognito = incognito
        self.preferences = preferences
        alerts = WatchAlerts(preferences: preferences)
        if preferences.object(forKey: "watch.systemPiP") == nil,
           let old = preferences.object(forKey: "watch.pip") as? Bool {
            preferences.set(old, forKey: "watch.systemPiP")
        }
        reloadSettings()
        guard !incognito else { return }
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
    }

    func reloadSettings() {
        let decoder = JSONDecoder()
        shortcuts = nil
        playback = .restore(from: preferences, key: playbackKey)
        if let stored = preferences.stringArray(forKey: "watch.cardShortcuts") {
            let items = stored.compactMap(WatchCardShortcut.init(rawValue:))
            if items.count == stored.count, WatchCardShortcut.valid(items) { shortcuts = items }
        } else if preferences.object(forKey: "watch.showFeedActions") as? Bool == false {
            shortcuts = [.more]
        }
        if let data = preferences.data(forKey: "watch.offline"),
           let value = try? decoder.decode(WatchOfflineOptions.self, from: data), value.valid {
            offline = WatchOfflineOptions(includeDetails: value.includeDetails)
        }
        removeSkippedSegments = preferences.bool(forKey: "watch.removeSkippedSegments")
        downloadOutput = WatchDownloadOptions()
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
        guard !incognito else { return }
        let next: String
        var accountChanged = false
        accountChanged = channel != googleOwner
        googleOwner = channel
        if let owner = channel ?? personalHome?.identity?.channel.id {
            next = WatchHistoryStore.profile(channel: owner)
        } else if let id = personalHome?.connection {
            // A signed-in viewer can have no public channel, or YouTube can
            // omit its header. Never use the guest's data for that session.
            let key = Data(("Illucet.Watch.Connection/" + id.uuidString).utf8)
            next = SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined()
        } else {
            next = WatchHistoryStore.guest
        }
        if accountChanged || next != profile {
            homeOpening?.clear()
            engagement = WatchEngagement()
        }
        profile = next
        alerts.selectProfile(next)
        reloadHistory()
    }

    @Published private(set) var recentSearches = [String]()
    private var searchKey: String { "watch.searches." + profile }

    func recordSearch(_ term: String) {
        guard !incognito, WatchSearchTerm.allowed(term), preferences.object(forKey: "watch.searchHistory") as? Bool != false else { return }
        let others = recentSearches.filter { $0.caseInsensitiveCompare(term) != .orderedSame }
        recentSearches = [term] + others.prefix(49)
        activity?.set(recentSearches, forKey: searchKey)
    }

    func forgetSearch(_ term: String? = nil) {
        if let term {
            recentSearches.removeAll { $0 == term }
            activity?.set(recentSearches, forKey: searchKey)
        } else {
            recentSearches = []
            activity?.removeObject(forKey: searchKey)
        }
    }

    private func reloadHistory() {
        releaseSuggestions()
        if let data = preferences.data(forKey: suggestionKey), data.count <= 40 * 1024,
           let value = try? JSONDecoder().decode(WatchSuggestionMemory.self, from: data), value.valid {
            impressions = value
        } else {
            impressions = .init()
        }
        if let data = preferences.data(forKey: interestKey), data.count <= 16_384,
           let value = try? JSONDecoder().decode(WatchInterests.self, from: data), value.valid {
            importedAt = preferences.object(forKey: interestKey + ".importedAt") as? Date
            importedInterests = value
        } else {
            importedAt = nil
            importedInterests = .init()
        }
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

    func historyForBackup() async throws -> WatchHistoryArchive {
        guard !incognito, !historyUnavailable, let progress else { throw WatchHistoryArchive.Failure.unavailable }
        let source = profile
        let file = try await progress.snapshot(profile: source)
        guard source == profile else { throw WatchHistoryArchive.Failure.profileChanged }
        return file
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

    /// Website positions are display and resume hints. Never put them in
    /// local exports, local history actions or the guest recommendation model.
    func playbackRecord(_ id: String) -> WatchRecord? {
        let local = record(id)
        if let personalHome, personalHome.historyConnection != nil,
           preferences.object(forKey: "watch.remember") as? Bool != false {
            return personalHome.history.progress(for: id, local: local)
        }
        return local
    }

    func hasWatched(_ id: String) -> Bool {
        if let personalHome, personalHome.historyConnection != nil,
           preferences.object(forKey: "watch.remember") as? Bool != false,
           personalHome.history.recent.seen.contains(id) { return true }
        return watchedIDs.contains(id)
    }
    func isSaved(_ id: String) -> Bool { saved.contains { $0.id == id } }

    /// Keep Up next, the player controls and the next prepared player in
    /// agreement. Include relevant results even on a long Home page.
    func recommendationFeed(at date: Date) -> WatchFeed {
        let day = Int(max(0, date.timeIntervalSince1970) / 86_400)
        return WatchFeed(topic: nil, round: day, history: learnsFromPlayback ? recommendationHistory : [],
                         available: topics, watched: learnsFromPlayback ? watchedIDs : [], finished: finishedIDs,
                         seed: learnsFromPlayback ? importedInterests : .init(), suggestions: suggestionMemory, now: date)
    }

    /// One movie owns one ordering. Clock, buffer and gesture updates all
    /// read it, while queue, history, profile and page changes invalidate it.
    @MainActor final class MovieOrder {
        private struct Input: Equatable {
            let page: [WatchVideo]
            let current: String
            let profile: String
            let queue: [WatchVideo]
            let feedback: WatchFeedback
            let watched, finished: Set<String>
            let remember, hideFinished: Bool
            let rotation: WatchSuggestionMemory
            let now: Date
        }
        private var previous: Input?
        private var rows = [WatchVideo]()

        func suggestions(in library: WatchLibrary, page: [WatchVideo], excluding current: String,
                         rotation: WatchSuggestionMemory, now: Date) -> [WatchVideo] {
            let input = Input(page: page, current: current, profile: library.profile, queue: library.queue,
                              feedback: library.feedback, watched: library.watchedIDs, finished: library.finishedIDs,
                              remember: library.preferences.object(forKey: "watch.remember") as? Bool != false,
                              hideFinished: library.preferences.object(forKey: "watch.hideFinished") as? Bool != false,
                              rotation: rotation, now: now)
            if previous != input {
                rows = library.recommendations(page, excluding: current, rotation: rotation, now: now, spaceCreators: true)
                previous = input
            }
            return rows
        }
    }

    func recommendations(_ candidates: [WatchVideo], related: [WatchVideo] = [], channel: [WatchVideo] = [],
                         excluding videoID: String, rotation: WatchSuggestionMemory? = nil, now: Date = .now,
                         spaceCreators: Bool = false) -> [WatchVideo] {
        let remember = preferences.object(forKey: "watch.remember") as? Bool != false
        let hideFinished = preferences.object(forKey: "watch.hideFinished") as? Bool != false
        let queued = Set(queue.map(\.id))
        var input = candidates
        if !related.isEmpty {
            input = []
            input.reserveCapacity(candidates.count + related.count)
            for index in 0..<max(candidates.count, related.count) {
                if index < related.count { input.append(related[index]) }
                if index < candidates.count { input.append(candidates[index]) }
            }
        }
        let rows = WatchVideo.unique(input + channel, showShorts: false).filter {
            $0.id != videoID && !queued.contains($0.id) && feedback.includes($0) && (!remember || !hideFinished || !finishedIDs.contains($0.id))
        }
        var ordered = rows
        if remember {
            let memory = rotation ?? suggestionMemory
            let ready = memory.isEmpty ? rows : rows.filter { !memory.cooling($0.id, now: now) }
            // Preserve a useful fallback for a direct link with very few results.
            let pool = ready.isEmpty ? rows : ready
            func first(_ item: WatchVideo) -> Bool { !watchedIDs.contains(item.id) }
            ordered = pool.filter(first) + pool.filter { !first($0) }
        }
        // Hiding queued or watched videos can leave two uploads next to
        // each other. Repair All only, leaving explicit creator lists intact.
        return spaceCreators ? WatchFeed.arranged(ordered, short: false) : ordered
    }

    func remember(_ video: WatchVideo, seconds: Double, related: [WatchVideo] = []) {
        guard let progress, preferences.object(forKey: "watch.remember") as? Bool != false,
              video.valid, seconds.isFinite, seconds > 0 else { return }
        let record = WatchRecord(video: video, seconds: seconds, watchedAt: .now)
        do { try progress.write(record, profile: profile) }
        catch { historyUnavailable = true; return }
        watchedIDs.insert(video.id)
        if !related.isEmpty, learnsFromPlayback, WatchInterests.engaged(record),
           watchedSources.first?.id != video.id {
            watchedSources.removeAll { $0.id == video.id }
            let rows = related.prefix(24).filter { $0.id != video.id && $0.accountMetadata != true && $0.valid }
            if !rows.isEmpty {
                watchedSources.insert((video.id, rows, .now.advanced(by: .seconds(900))), at: 0)
                if watchedSources.count > 6 { watchedSources.removeLast() }
            }
        }
        if learnsFromPlayback, (record.finished || WatchInterests.engaged(record)), impressions.forget(video.id) {
            persist(impressions, key: suggestionKey)
        }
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
        if impressions.forget(id) { persist(impressions, key: suggestionKey) }
        watchedSources.removeAll { $0.id == id }
        watchedIDs.remove(id)
        finishedIDs.remove(id)
        history.removeAll { $0.id == id }
        if history.count < WatchHistoryStore.pageSize { earlierWatches() }
    }

    func clearHistory() {
        forgetInterests()
        guard let progress else { return }
        do { try progress.clear(profile: profile) }
        catch { historyUnavailable = true; return }
        watchedIDs = []
        finishedIDs = []
        history = []
    }

    func exportPreferences(breaks: WatchBreakSession, includeMemory: Bool) throws -> Data {
        var switches = WatchPreferences.defaults
        for key in WatchPreferences.defaults.keys {
            if let value = preferences.object(forKey: "watch." + key) as? Bool { switches[key] = value }
        }
        let inline = preferences.string(forKey: "watch.inline").flatMap(WatchPreviewMode.init(rawValue:))
        let shareMemory = includeMemory && switches["remember"] == true && switches["personalized"] == true
        let memory = shareMemory ? importedInterests.learning(from: recommendationHistory, suggestions: suggestionMemory) : nil
        return try WatchPreferences(format: "Illucet.Flow.Preferences", version: 1, switches: switches,
            previews: inline ?? .wifi, topics: topics, playback: playback, downloads: downloadOutput,
            offline: offline, removeSkippedSegments: removeSkippedSegments, breaks: breaks.enabled,
            breakMode: breaks.mode, breakMinutes: breaks.minutes, interests: memory?.isEmpty == false ? memory : nil,
            shortcuts: shortcuts).encoded()
    }

    func importPreferences(_ archive: WatchPreferences, into target: String, breaks: WatchBreakSession) throws {
        guard target == profile else { throw WatchPreferences.Failure.profileChanged }
        try archive.validate()
        for (key, value) in archive.switches { preferences.set(value, forKey: "watch." + key) }
        setShortcuts(archive.shortcuts ?? (archive.switches["showFeedActions"] == false ? [.more] : nil))
        preferences.set(archive.previews.rawValue, forKey: "watch.inline")
        topics = WatchTopic.allCases.filter(archive.topics.contains)
        preferences.set(topics.map(\.rawValue), forKey: topicsKey)
        playback = archive.playback
        if !canLockSpeed { unlockSpeeds() }
        saveOfflineDetails = archive.offline.includeDetails
        removeSkippedSegments = archive.removeSkippedSegments
        // An old archive without its own output can't supply the exporting
        // device's preset. Keep this device's independent Flow choice.
        if let choice = archive.downloads { setDownloadOutput(choice) }
        breaks.minutes = archive.breakMinutes
        breaks.mode = archive.breakMode
        breaks.enabled = archive.breaks
        if !incognito, let memory = archive.interests {
            impressions = .init()
            activity?.removeObject(forKey: suggestionKey)
            persist(memory, key: interestKey)
            importedAt = .now
            preferences.set(importedAt, forKey: interestKey + ".importedAt")
            importedInterests = memory
        }
    }

    func forgetInterests() {
        homeOpening?.clear()
        releaseSuggestions()
        impressions = .init()
        activity?.removeObject(forKey: suggestionKey)
        activity?.removeObject(forKey: interestKey)
        activity?.removeObject(forKey: interestKey + ".importedAt")
        importedAt = nil
        importedInterests = .init()
    }

    func playlistName(_ destination: WatchSaveDestination) -> String? {
        switch destination {
        case .saved: "Saved in Illucet"
        case .local(let id): playlists.first { $0.id == id }?.name
        case .youtube(let list): "\(list.snippet.title) on YouTube"
        }
    }

    func contains(_ id: String, in destination: WatchSaveDestination) -> Bool {
        switch destination {
        case .saved: isSaved(id)
        case .local(let list): playlists.first { $0.id == list }?.videos.contains { $0.id == id } == true
        case .youtube(let list): engagement.playlistEntries[list.id]?[id] != nil
        }
    }

    /// Only a successful, explicit choice changes the session's quick-save target.
    /// A stale screen must never turn an intended add into a removal, or vice versa.
    @discardableResult
    func setSaved(_ add: Bool, video: WatchVideo, in destination: WatchSaveDestination,
                  account: YouTubeAuthorization) async throws -> String {
        let session = engagement
        guard video.valid, let name = playlistName(destination),
              !session.saving, contains(video.id, in: destination) != add else { throw YouTubeError.invalidResponse }
        var existing = false
        switch destination {
        case .saved:
            toggleSaved(video)
        case .local(let id):
            update(id, video: video, add: add)
        case .youtube(let list):
            let owner = list.snippet.channelId
            guard account.channel?.id == owner, profile == WatchHistoryStore.profile(channel: owner) else {
                throw YouTubeError.channelChanged
            }
            session.saving = true
            defer { session.saving = false }
            if add {
                let entry = try await account.addToPlaylist(list, video: video.id, owner: owner)
                existing = entry.alreadyPresent
                session.playlistEntries[list.id, default: [:]][video.id] = entry
            } else if let entry = session.playlistEntries[list.id]?[video.id] {
                try await account.removeFromPlaylist(list, video: video.id, owner: owner, entry: entry)
                session.playlistEntries[list.id]?[video.id] = nil
            }
            guard engagement === session, account.channel?.id == owner else { throw YouTubeError.channelChanged }
        }
        session.destination = add ? destination : nil
        if existing { return "Already in \(name)" }
        return add ? "Saved to \(name)" : "Removed from \(name)"
    }

    func toggleSaved(_ video: WatchVideo) {
        guard video.valid else { return }
        if isSaved(video.id) {
            saved.removeAll { $0.id == video.id }
            if engagement.destination == .saved { engagement.destination = nil }
        }
        else { saved.insert(video, at: 0) }
        if saved.isEmpty { activity?.removeObject(forKey: savedKey) }
        else if let data = try? JSONEncoder().encode(saved) { activity?.set(data, forKey: savedKey) }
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

    func clearQueue() { queue = []; activity?.removeObject(forKey: queueKey) }

    @discardableResult
    func createPlaylist(_ name: String, adding video: WatchVideo? = nil) -> UUID? {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 100, video?.valid != false else { return nil }
        let list = WatchPlaylist(id: UUID(), name: title, videos: video.map { [$0] } ?? [])
        playlists.insert(list, at: 0)
        if video != nil { engagement.destination = .local(list.id) }
        persist(playlists, key: playlistKey)
        return list.id
    }

    func update(_ id: UUID, video: WatchVideo, add: Bool) {
        guard video.valid, let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        if add {
            guard !playlists[index].videos.contains(where: { $0.id == video.id }) else { return }
            playlists[index].videos.append(video)
        } else {
            playlists[index].videos.removeAll { $0.id == video.id }
            if engagement.destination == .local(id) { engagement.destination = nil }
        }
        persist(playlists, key: playlistKey)
    }

    func deletePlaylist(_ id: UUID) {
        playlists.removeAll { $0.id == id }
        if engagement.destination == .local(id) { engagement.destination = nil }
        persist(playlists, key: playlistKey)
    }

    func hide(_ video: WatchVideo) {
        guard video.valid else { return }
        var updated = feedback
        updated.hidden.insert(video.id)
        if let key = WatchFeed.shortKey(video) {
            updated.hiddenShorts = (updated.hiddenShorts ?? []).union([WatchFeedback.fingerprint(key)])
        }
        feedback = updated
        persist(feedback, key: feedbackKey)
    }

    func block(channel: String, handle: String? = nil) {
        guard YouTubeIdentity.isChannel(channel) else { return }
        var updated = feedback
        updated.blockedChannels.insert(channel)
        if let handle, handle.hasPrefix("@"), handle.utf8.count <= 360 {
            updated.blockedHandles = (updated.blockedHandles ?? []).union([WatchFeedback.fingerprint(handle.lowercased())])
        }
        feedback = updated
        persist(feedback, key: feedbackKey)
    }

    func resetFeedback() {
        feedback = WatchFeedback()
        activity?.removeObject(forKey: feedbackKey)
    }

    func setTopic(_ item: WatchTopic, enabled: Bool) {
        let active = WatchTopic.allCases.filter { $0 == item ? enabled : topics.contains($0) }
        guard !active.isEmpty else { return }
        if topics != active { homeOpening?.clear() }
        topics = active
        preferences.set(topics.map(\.rawValue), forKey: topicsKey)
    }


    /// Only save output choices. Each download gets the current website
    /// preferences, account and network policy at admission time.
    func setDownloadOutput(_ output: WatchDownloadOptions) {
        guard output.valid else { return }
        downloadOutput = output
        persist(downloadOutput, key: downloadKey)
        preferences.removeObject(forKey: "watch.followDownload")
    }

    private func persist<T: Encodable>(_ value: T, key: String) {
        guard !incognito || key == playbackKey || key == downloadKey || key == "watch.offline" else { return }
        if let data = try? JSONEncoder().encode(value) { preferences.set(data, forKey: key) }
    }

}
