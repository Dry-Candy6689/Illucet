import Foundation
import Observation

/// Incognito uses a separate browsing context without the saved Google grant.
@MainActor @Observable
final class WatchSessions {
    @MainActor
    final class Viewer {
        let account: YouTubeAuthorization
        let incognito: Bool
        private let preferences: UserDefaults
        private let fixture: Bool
        private let directory: URL?
        private(set) var browser = WatchBrowser()

        lazy var library: WatchLibrary = {
            let result = WatchLibrary(preferences: preferences, fixture: fixture, historyDirectory: directory,
                                      account: account, incognito: incognito)
            if !fixture && !incognito {
                result.homeOpening = WatchHomeOpening(directory: URL.cachesDirectory.appending(path: "Illucet/Flow"))
            }
            return result
        }()

        init(preferences: UserDefaults, fixture: Bool, incognito: Bool,
             account: YouTubeAuthorization? = nil) {
            self.preferences = preferences
            self.fixture = fixture
            self.incognito = incognito
            let isolated = fixture || incognito
            let folder = isolated ? nil : URL.applicationSupportDirectory.appending(path: "Illucet/Watch")
            directory = folder
            self.account = account ?? YouTubeAuthorization(.watch, storage: isolated ? PreviewAccountStorage() : nil,
                                                           portraitDirectory: folder?.appending(path: "Account"))
        }

        /// Only the default Home can start during workspace restoration.
        /// Respect the same section and filters the first view will read.
        func launchHome() -> WatchBrowseRequest? {
            guard !fixture, !incognito, !storageUnavailable,
                  (preferences.string(forKey: "watch.section") ?? WatchSection.discover.rawValue) == WatchSection.discover.rawValue,
                  (preferences.string(forKey: "watch.topic") ?? "").isEmpty else { return nil }
            func enabled(_ name: String) -> Bool { preferences.object(forKey: "watch." + name) as? Bool ?? true }
            let remember = enabled("remember")
            let personal = remember && enabled("personalized")
            return WatchBrowseRequest(section: .discover, search: "", shorts: enabled("showShorts"),
                personalized: personal, hideFinished: remember && enabled("hideFinished"),
                owner: account.channel?.id, available: library.topics, includeSubscriptions: enabled("includeSubscriptions"),
                interests: personal ? library.importedInterests : .init())
        }

        var connected: Bool {
            return account.channel != nil
        }

        var settingsScope: WatchSettingsSearch.Scope {
            return .init(incognito: incognito, google: account.channel != nil, youtube: false)
        }

        var storageUnavailable: Bool {
            return account.storageFailed
        }

        func leave() {
            browser.suspendBrowsing()
            browser.releaseHome()
            browser.startupBuffer.clear()
            browser = WatchBrowser()
        }
    }

    private let saved: Viewer
    private let preferences: UserDefaults
    private let fixture: Bool
    private(set) var current: Viewer

    init(preferences: UserDefaults, fixture: Bool, account: YouTubeAuthorization? = nil) {
        self.preferences = preferences
        self.fixture = fixture
        #if DEBUG && targetEnvironment(simulator)
        let account = fixture && ProcessInfo.processInfo.arguments.contains("--ui-upload-flow-channel")
            ? YouTubeAuthorization.previewFlowChannel() : account
        #endif
        let viewer = Viewer(preferences: preferences, fixture: fixture, incognito: false,
                            account: account)
        saved = viewer
        current = viewer
        if preferences.bool(forKey: "watch.incognito") {
            // A locked Keychain must never silently end a private session.
            if viewer.connected || viewer.storageUnavailable {
                current = Viewer(preferences: preferences, fixture: fixture, incognito: true)
            } else {
                preferences.removeObject(forKey: "watch.incognito")
            }
        }
    }

    /// Already confirmed background uploads keep their owner across a viewer
    /// switch. A new selection can only use the current viewer's grant.
    func uploadAccount(existingJob: Bool) -> YouTubeAuthorization {
        existingJob ? saved.account : current.account
    }

    func setIncognito(_ enabled: Bool) {
        guard enabled != current.incognito, !current.account.connecting, !enabled || saved.connected else { return }
        current.leave()
        if enabled {
            preferences.set(true, forKey: "watch.incognito")
            current = Viewer(preferences: preferences, fixture: fixture, incognito: true)
        } else {
            preferences.removeObject(forKey: "watch.incognito")
            saved.library.reloadSettings()
            current = saved
        }
    }
}
