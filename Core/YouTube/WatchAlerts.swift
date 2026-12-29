import BackgroundTasks
import Foundation
import Observation
import UserNotifications

/// An opt-in, per-profile inbox. YouTube's subscription state is independent
/// of these local choices. The first successful check is a silent baseline.
@MainActor @Observable
final class WatchAlerts {
    enum Choice: String, Codable, CaseIterable {
        case all = "Videos and posts", videos = "Videos", posts = "Posts", none = "None"
        var uploads: Bool { self == .videos || self == .all }
        var community: Bool { self == .posts || self == .all }
        var icon: String {
            switch self {
            case .all: "bell.badge.fill"
            case .videos: "play.rectangle"
            case .posts: "text.bubble"
            case .none: "bell.slash"
            }
        }
    }

    struct Rule: Codable, Identifiable {
        let id: String
        let name: String
        var choice: Choice
        var videos: [String]?
        var posts: [String]?
        var lastUploadCheck: Date?
        var lastPostCheck: Date?
    }

    struct Entry: Codable, Identifiable {
        let id: UUID
        let channel: String
        let name: String
        let videoID: String?
        let videoTitle: String?
        let isShort: Bool
        var video: WatchVideo? {
            guard let videoID, let videoTitle else { return nil }
            return WatchVideo(id: videoID, title: videoTitle, creator: name,
                              isShort: isShort, channelID: channel, accountMetadata: true)
        }
        let post: String?
        let date: Date
        var unread = true
        var title: String { videoTitle ?? "New community post" }
        var valid: Bool {
            guard YouTubeIdentity.isChannel(channel), WatchVideo.safeText(name) != nil, name.utf8.count <= 512 else { return false }
            if videoID != nil || videoTitle != nil {
                return video?.valid == true && WatchVideo.safeText(videoTitle) != nil && post == nil
            }
            return post?.wholeMatch(of: /Ug[A-Za-z0-9_\-]{10,98}/) != nil
        }
    }

    private struct Store: Codable {
        var rules = [String: Rule]()
        var entries = [Entry]()
    }

    private let preferences: UserDefaults
    private var key = ""
    private var store = Store()
    private var refreshingRevision: UUID?
    private var revision = UUID()
    private(set) var refreshID = UUID()
    private(set) var lastCheckFailed = false
    var openInbox = false
    var enabled: Bool {
        didSet {
            preferences.set(enabled, forKey: "watch.alerts")
            if !enabled {
                for id in Array(store.rules.keys) {
                    store.rules[id]?.videos = nil
                    store.rules[id]?.posts = nil
                    store.rules[id]?.lastUploadCheck = nil
                    store.rules[id]?.lastPostCheck = nil
                }
                openInbox = false
                system = false
            }
            changed()
        }
    }
    var system: Bool {
        didSet {
            preferences.set(system, forKey: "watch.systemAlerts")
            if !system && oldValue {
                withdraw(store.entries)
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskID)
            }
            refreshID = UUID()
        }
    }

    var entries: [Entry] { store.entries }
    var hasRules: Bool { !store.rules.isEmpty }
    var unread: Int { entries.filter(\.unread).count }
    var badge: String? { unread == 0 ? nil : unread > 99 ? "99+" : String(unread) }
    var rules: [Rule] { store.rules.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
    var hasBackgroundWork: Bool { enabled && system && store.rules.values.contains { $0.choice.uploads } }

    init(preferences: UserDefaults) {
        self.preferences = preferences
        enabled = preferences.object(forKey: "watch.alerts") as? Bool != false
        system = preferences.bool(forKey: "watch.systemAlerts")
    }

    func selectProfile(_ profile: String) {
        let next = "watch.alerts." + profile
        guard next != key else { return }
        if system { withdraw(store.entries) }
        key = next
        store = Store()
        openInbox = false
        lastCheckFailed = false
        if profile != WatchHistoryStore.guest, let data = preferences.data(forKey: key),
           var saved = try? JSONDecoder().decode(Store.self, from: data) {
            saved.entries = Array(saved.entries.filter(\.valid).prefix(200))
            saved.rules = saved.rules.filter { id, rule in
                id == rule.id && YouTubeIdentity.isChannel(id) && rule.choice != .none &&
                WatchVideo.safeText(rule.name) != nil && rule.name.utf8.count <= 512
            }
            store = saved
        }
        revision = UUID()
        refreshID = UUID()
    }

    func choice(_ channel: String) -> Choice { store.rules[channel]?.choice ?? .none }

    func set(_ choice: Choice, channel: String, name: String) {
        guard YouTubeIdentity.isChannel(channel), !key.isEmpty, key != "watch.alerts." + WatchHistoryStore.guest,
              !name.isEmpty, name.utf8.count <= 512, choice != self.choice(channel) else { return }
        if choice == .none {
            store.rules[channel] = nil
            withdraw(store.entries.filter { $0.channel == channel })
        } else {
            let displayName = WatchVideo.safeText(name) ?? "YouTube channel"
            var rule = store.rules[channel] ?? Rule(id: channel, name: displayName, choice: choice)
            rule.choice = choice
            if !choice.uploads { rule.videos = nil; rule.lastUploadCheck = nil }
            if !choice.community { rule.posts = nil; rule.lastPostCheck = nil }
            store.rules[channel] = rule
        }
        changed()
    }

    func markRead(_ entry: Entry? = nil) {
        for index in store.entries.indices where entry == nil || store.entries[index].id == entry?.id {
            store.entries[index].unread = false
        }
        withdraw(entry.map { [$0] } ?? store.entries)
        save()
    }

    func clear() {
        withdraw(store.entries)
        store.entries.removeAll()
        save()
    }

    private func changed() {
        revision = UUID()
        requestRefresh()
        save()
    }

    func requestRefresh() { refreshID = UUID() }

    private func save() {
        if !key.isEmpty, let data = try? JSONEncoder().encode(store) { preferences.set(data, forKey: key) }
    }

    /// Upload lists are chronological. Public posts may also have pinned items,
    /// so compare all their IDs with the previous results.
    @discardableResult
    func receive(_ videos: [WatchVideo]?, posts: [String]?, for channel: String, now: Date = .now) -> [Entry] {
        guard enabled, var rule = store.rules[channel] else { return [] }
        var new = [Entry]()
        if let videos, rule.choice.uploads {
            let rows = WatchVideo.unique(videos.filter { $0.channelID == channel }, showShorts: true)
            let ids = rows.map(\.id)
            if let seen = rule.videos {
                for video in rows.prefix(while: { !seen.contains($0.id) }) where !store.entries.contains(where: { $0.videoID == video.id }) {
                    new.append(.init(id: UUID(), channel: channel, name: rule.name, videoID: video.id,
                                     videoTitle: WatchVideo.safeText(video.title) ?? "New video",
                                     isShort: video.identifiedShort, post: nil, date: now))
                }
            }
            rule.videos = Self.remember(ids, previous: rule.videos)
            rule.lastUploadCheck = now
        }
        if let posts, rule.choice.community {
            var unique = Set<String>()
            let ids = posts.filter { $0.wholeMatch(of: /Ug[A-Za-z0-9_\-]{10,98}/) != nil && unique.insert($0).inserted }
            if let seen = rule.posts {
                for post in ids where !seen.contains(post) && !entries.contains(where: { $0.post == post }) {
                    new.append(.init(id: UUID(), channel: channel, name: rule.name, videoID: nil,
                                     videoTitle: nil, isShort: false, post: post, date: now))
                }
            }
            rule.posts = Self.remember(ids, previous: rule.posts)
            rule.lastPostCheck = now
        }
        store.rules[channel] = rule
        if !new.isEmpty {
            let updated = new + store.entries
            if system { withdraw(Array(updated.dropFirst(200))) }
            store.entries = Array(updated.prefix(200))
        }
        save()
        return new
    }

    private static func remember(_ ids: [String], previous: [String]?) -> [String] {
        var seen = Set<String>()
        return Array((ids + (previous ?? [])).filter { seen.insert($0).inserted }.prefix(60))
    }

    /// Bound each poll and rotate through large subscription lists. A missing
    /// playlist or broken posts tab gets a retry without starving other channels.
    func dueChannels(_ kind: Choice, before: Date, limit: Int) -> [String] {
        func previous(_ rule: Rule) -> Date {
            (kind == .videos ? rule.lastUploadCheck : rule.lastPostCheck) ?? .distantPast
        }
        return store.rules.values.filter { rule in
            (kind == .videos ? rule.choice.uploads : rule.choice.community) && previous(rule) < before
        }.sorted { (previous($0), $0.id) < (previous($1), $1.id) }
            .prefix(limit).map(\.id)
    }

    func refresh(model: IllucetAppModel, background: Bool = false, force: Bool = false) async {
        guard enabled, !store.rules.isEmpty, refreshingRevision != revision, !model.fixtureMode,
              !background || hasBackgroundWork, let owner = model.watchAccount.channel?.id,
              key == "watch.alerts." + WatchHistoryStore.profile(channel: owner) else { return }
        let snapshot = revision
        refreshingRevision = snapshot
        defer { if refreshingRevision == snapshot { refreshingRevision = nil } }
        let before = Date.now.addingTimeInterval(force ? -30 : -900)
        let uploads = dueChannels(.videos, before: before, limit: background ? 4 : 8)
        var checked = !uploads.isEmpty
        var failed = false
        var fresh = [Entry]()
        if !uploads.isEmpty {
            do {
                let token = try await model.watchAccount.accessToken(for: owner)
                let rows = try await model.watchAccount.api.recentUploads(token: token, ids: uploads)
                guard !Task.isCancelled, revision == snapshot, model.watchAccount.channel?.id == owner else { return }
                for id in uploads {
                    guard let matches = rows[id] else {
                        store.rules[id]?.lastUploadCheck = .now
                        failed = true
                        continue
                    }
                    fresh += receive(matches, posts: nil, for: id)
                }
            } catch { failed = true }
        }
        // Community posts are not part of the Data API. Keep this serial
        // public extraction out of iOS's short background refresh window.
        if !background {
            for id in dueChannels(.posts, before: before, limit: 2) {
                checked = true
                guard !Task.isCancelled, revision == snapshot else { return }
                let page = try? await model.runtime.watchChannel(id, tab: .posts)
                guard !Task.isCancelled, revision == snapshot, model.watchAccount.channel?.id == owner else { return }
                if let posts = page?.posts {
                    fresh += receive(nil, posts: posts.map(\.id), for: id)
                } else {
                    store.rules[id]?.lastPostCheck = .now
                    failed = true
                }
            }
        }
        guard revision == snapshot, !Task.isCancelled else { return }
        if checked { lastCheckFailed = failed }
        if failed { save() }
        if system, let first = fresh.first {
            let content = UNMutableNotificationContent()
            content.title = fresh.count == 1 ? first.name : "Illucet Flow"
            content.body = fresh.count == 1 ? first.title : "\(fresh.count) new updates from your channels"
            content.sound = .default
            content.userInfo = ["flow_entry": first.id.uuidString]
            try? await UNUserNotificationCenter.current().add(.init(identifier: "flow-" + first.id.uuidString,
                                                                    content: content, trigger: nil))
            if !system || !entries.contains(where: { $0.id == first.id && $0.unread }) {
                withdraw([first])
            }
        }
    }

    private func withdraw(_ entries: [Entry]) {
        guard !entries.isEmpty else { return }
        let ids = entries.map { "flow-" + $0.id.uuidString }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
    }

    static let taskID = (Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String])?
        .first { $0.hasSuffix(".flow-refresh") } ?? "com.local.illucet.flow-refresh"

    func scheduleBackgroundCheck() async {
        let identifier = Self.taskID
        guard hasBackgroundWork else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date.now.addingTimeInterval(30 * 60)
        if #available(iOS 27.0, *) { try? await BGTaskScheduler.shared.submitTaskRequest(request) }
        else { try? BGTaskScheduler.shared.submit(request) }
    }
}
