import Foundation
import Observation

/// Flow switches the entire browsing context together. Neither the Google
/// grant nor the YouTube Home session belongs to the temporary viewer.
@MainActor @Observable
final class WatchSessions {
    @MainActor
    final class Viewer {
        let account: YouTubeAuthorization
        let home: YouTubeHome
        let incognito: Bool
        private let preferences: UserDefaults
        private let fixture: Bool
        private let directory: URL?
        private(set) var browser = WatchBrowser()

        lazy var library: WatchLibrary = {
            let result = WatchLibrary(preferences: preferences, fixture: fixture, historyDirectory: directory,
                                      account: account, incognito: incognito)
            result.usePersonalHome(home)
            if !fixture && !incognito {
                result.homeOpening = WatchHomeOpening(directory: URL.cachesDirectory.appending(path: "Illucet/Flow"))
            }
            return result
        }()

        init(preferences: UserDefaults, fixture: Bool, incognito: Bool,
             account: YouTubeAuthorization? = nil, homeStorage: (any AccountSecureStorage)? = nil) {
            self.preferences = preferences
            self.fixture = fixture
            self.incognito = incognito
            let isolated = fixture || incognito
            let folder = isolated ? nil : URL.applicationSupportDirectory.appending(path: "Illucet/Watch")
            directory = folder
            self.account = account ?? YouTubeAuthorization(.watch, storage: isolated ? PreviewAccountStorage() : nil,
                                                           portraitDirectory: folder?.appending(path: "Account"))
            let storage: any AccountSecureStorage = homeStorage ?? (isolated ? PreviewAccountStorage() :
                KeychainAccountStorage(service: (Bundle.main.bundleIdentifier ?? "com.local.illucet") + ".flow-home"))
            home = YouTubeHome(storage: storage, portraitDirectory: folder?.appending(path: "HomeAccount"))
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
            var request = WatchBrowseRequest(section: .discover, search: "", shorts: enabled("showShorts"),
                personalized: personal, hideFinished: remember && enabled("hideFinished"),
                owner: account.channel?.id, available: library.topics, includeSubscriptions: enabled("includeSubscriptions"),
                interests: personal ? library.importedInterests : .init())
            request.homeConnection = home.connection
            return request
        }

        var connected: Bool {
            if home.connection != nil { return true }
            return account.channel != nil
        }

        var settingsScope: WatchSettingsSearch.Scope {
            let youtube = home.connection != nil
            return .init(incognito: incognito, google: account.channel != nil, youtube: youtube)
        }

        var storageUnavailable: Bool {
            if home.problem == .storage { return true }
            return account.storageFailed
        }

        func leave() {
            browser.suspendBrowsing()
            browser.releaseHome()
            browser.startupBuffer.clear()
            browser = WatchBrowser()
            home.history.cancel()
            home.discardPages()
        }
    }

    private let saved: Viewer
    private let preferences: UserDefaults
    private let fixture: Bool
    private(set) var current: Viewer

    init(preferences: UserDefaults, fixture: Bool, account: YouTubeAuthorization? = nil,
         homeStorage: (any AccountSecureStorage)? = nil) {
        self.preferences = preferences
        self.fixture = fixture
        #if DEBUG && targetEnvironment(simulator)
        let account = fixture && ProcessInfo.processInfo.arguments.contains("--ui-upload-flow-channel")
            ? YouTubeAuthorization.previewFlowChannel() : account
        #endif
        let viewer = Viewer(preferences: preferences, fixture: fixture, incognito: false,
                            account: account, homeStorage: homeStorage)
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
