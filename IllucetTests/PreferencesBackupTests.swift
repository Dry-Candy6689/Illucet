import Foundation
import Testing
@testable import Illucet

struct PreferencesBackupTests {
    @Test func customPreferencesRoundTripWithoutAccounts() throws {
        var settings = AppSettings.defaults
        settings.appearance = .dark
        settings.experience.skipDownloadReview = true
        settings.clipboard = ClipboardPreferences(enabled: true, explained: true)
        var presets = QuickStartPresetLibrary.defaults
        presets[0].name = "My video"
        presets[0].configuration.accountID = UUID()
        settings.sharedLinks = SharedLinkPreferences(behavior: .presetConfirmation, preferredPresetID: presets[0].id)
        let data = try PreferencesBackup(settings: settings, presets: presets).encoded()
        let restored = try PreferencesBackup.decode(data)
        #expect(restored.settings.appearance == .dark)
        #expect(restored.settings.experience.skipDownloadReview)
        #expect(restored.settings.clipboard?.enabled == true)
        #expect(restored.settings.clipboard?.explained == false)
        #expect(restored.settings.sharedLinks?.preferredPresetID == presets[0].id)
        #expect(restored.presets[0].name == "My video")
        #expect(restored.presets[0].configuration.accountID == nil)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["format", "version", "settings", "presets"])
    }

    @Test func accentAndOLEDPreferencesRoundTripAndRejectInvalidComponents() throws {
        var settings = AppSettings.defaults
        #expect(settings.accentColor == nil)
        #expect(settings.oledDarkBackground == nil)
        settings.accentColor = .init(red: 0, green: 0, blue: 0)
        settings.oledDarkBackground = true
        let restored = try PreferencesBackup.decode(PreferencesBackup(settings: settings, presets: []).encoded())
        #expect(restored.settings.accentColor == settings.accentColor)
        #expect(restored.settings.oledDarkBackground == true)
        #expect(settings.accentColor?.luminance == 0)
        #expect(AppAccentColor(red: 1, green: 1, blue: 1).luminance == 1)
        settings.accentColor = .init(red: -0.1, green: 0, blue: 1)
        #expect(throws: (any Error).self) {
            try PreferencesBackup.decode(PreferencesBackup(settings: settings, presets: []).encoded())
        }
    }

    @Test func olderBackupUsesDefaultsForMissingSettings() throws {
        let data = try PreferencesBackup(settings: .defaults, presets: []).encoded()
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["settings"] = ["appearance": "Dark"]
        let restored = try PreferencesBackup.decode(JSONSerialization.data(withJSONObject: object))
        #expect(restored.settings.appearance == .dark)
        #expect(restored.settings.maximumSimultaneousDownloads == AppSettings.defaults.maximumSimultaneousDownloads)
        #expect(restored.presets.isEmpty)
    }

    @Test func invalidOrFutureBackupsAreRejected() throws {
        let data = try PreferencesBackup(settings: .defaults, presets: QuickStartPresetLibrary.defaults).encoded()
        let original = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var future = original
        future["version"] = 999
        #expect(throws: (any Error).self) { try PreferencesBackup.decode(JSONSerialization.data(withJSONObject: future)) }
        var wrong = original
        wrong["format"] = "unrelated"
        #expect(throws: (any Error).self) { try PreferencesBackup.decode(JSONSerialization.data(withJSONObject: wrong)) }
        var settings = AppSettings.defaults
        settings.maximumSimultaneousDownloads = -1
        #expect(throws: (any Error).self) { try PreferencesBackup.decode(PreferencesBackup(settings: settings, presets: []).encoded()) }
        let preset = QuickStartPresetLibrary.defaults[0]
        #expect(throws: (any Error).self) { try PreferencesBackup.decode(PreferencesBackup(settings: .defaults, presets: [preset, preset]).encoded()) }
        #expect(throws: (any Error).self) { try PreferencesBackup.decode(Data(repeating: 0, count: PreferencesBackup.maximumBytes + 1)) }
        #expect(throws: (any Error).self) { try PreferencesBackup.decode(Data("{broken".utf8)) }
    }

    #if DEBUG
    @Test @MainActor func exportTimestampRequiresSuccessAndStaysLocal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let persistence = IllucetPersistence(rootURL: root)
        let model = IllucetAppModel(persistence: persistence, fixtureModeOverride: true)
        defer { model.saveTask?.cancel(); model.sponsorBlockPreviewTask?.cancel() }
        for _ in 0..<200 where model.startupState.blocksInteraction { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.lastPreferencesExportAt == nil)
        #expect(try !model.completePreferencesExport(.failure(CocoaError(.userCancelled))))
        #expect(throws: CocoaError.self) {
            try model.completePreferencesExport(.failure(CocoaError(.fileWriteNoPermission)))
        }
        #expect(model.lastPreferencesExportAt == nil)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try model.completePreferencesExport(.success(root.appendingPathComponent("export.json")), at: date)
        await model.persistImmediately()
        let restored = try await IllucetPersistence(rootURL: root).load()
        #expect(restored.lastPreferencesExportAt == date)
        let backup = PreferencesBackup(settings: model.settings, presets: model.quickStartPresets)
        #expect(!String(decoding: try backup.encoded(), as: UTF8.self).contains("lastPreferencesExportAt"))
        try await model.importPreferences(backup)
        #expect(model.lastPreferencesExportAt == date)
        #expect(model.snapshot.lastPreferencesExportAt == date)
        #expect(try !model.completePreferencesExport(.failure(CocoaError(.userCancelled))))
        #expect(model.lastPreferencesExportAt == date)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(restored)) as? [String: Any])
        object.removeValue(forKey: "lastPreferencesExportAt")
        let legacy = try JSONDecoder().decode(IllucetSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(legacy.lastPreferencesExportAt == nil)
    }

    @Test @MainActor func combinedFileWorksInEveryPickerAndMergesOnlyCurrentHistory() async throws {
        let name = "IllucetTests." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: name))
        let root = URL.temporaryDirectory.appending(path: name)
        defer {
            prefs.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let store = IllucetPersistence(rootURL: root)
        let model = IllucetAppModel(persistence: store, fixtureModeOverride: true)
        for _ in 0..<200 where model.startupState.blocksInteraction { try await Task.sleep(for: .milliseconds(20)) }
        try #require(model.startupState == .ready)
        defer { model.saveTask?.cancel() }
        model.watchSessions = WatchSessions(preferences: prefs, fixture: true)
        model.watchBreaks = WatchBreakSession(preferences: prefs)
        let library = model.watchLibrary
        let owner = library.profile
        library.clearHistory()
        let empty = try await model.combinedBackup(for: owner)
        #expect(try IllucetBackup.decode(empty).history.entries.isEmpty)
        library.selectProfile(channel: "UC0123456789012345678901")
        let hidden = library.profile
        library.remember(.init(id: "accountclip", title: "Private profile", duration: 100), seconds: 45)
        library.selectProfile(channel: nil)
        let movie = WatchVideo(id: "YE7VzlLtp-4", title: "One", duration: 202)
        let short = WatchVideo(id: "olderclip01", title: "Two", duration: 40, isShort: true)
        library.remember(movie, seconds: 54)
        library.remember(short, seconds: 17)
        library.recordSearch("my-private-query")
        prefs.set("never export", forKey: "watch.auth")
        prefs.set(true, forKey: "watch.showUpload")
        prefs.set(true, forKey: "watch.short.mediaKeys")
        library.setShortcuts([.like, .queue, .download])
        model.settings.startPage = .watch
        model.settings.oledDarkBackground = true
        model.quickStartPresets[0].name = "Saved preset"
        model.uploads.options.quickUpload = true
        model.uploads.options.privacy = .onlyMe
        let data = try await model.combinedBackup(for: owner)
        let json = String(decoding: data, as: UTF8.self)
        for term in ["Private profile", hidden, "my-private-query", "never export", "Authorization",
                     "accessToken", "channelPicture", "googlevideo.com", "watch.incognito"] {
            #expect(!json.contains(term))
        }
        let backup = try IllucetBackup.decode(data)
        #expect(!backup.upload.quickUpload)
        #expect(backup.history.entries.count == 2)
        #expect(backup.flow.switches["showUpload"] == true)
        #expect(backup.flow.switches["short.mediaKeys"] == true)

        let file = root.appending(path: "Saved.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        let previous = model.jobs
        for path: BackupFile.Kind in [.illucet, .flow, .history] {
            model.settings.startPage = .download
            model.settings.oledDarkBackground = false
            model.quickStartPresets[0].name = "Temporary"
            model.uploads.options.privacy = .unlisted
            model.uploads.options.quickUpload = path == .flow
            library.clearHistory()
            library.remember(movie, seconds: 89)
            library.setShortcuts([.comments])
            prefs.set(false, forKey: "watch.showUpload")
            let selected = try await BackupFile.read(from: file, expecting: path)
            _ = try await model.restore(selected, into: owner)
            #expect(library.record(movie.id)?.seconds == 89)
            #expect(library.record(short.id)?.seconds == 17)
            #expect(library.shortcuts == [.like, .queue, .download])
            #expect(prefs.bool(forKey: "watch.showUpload"))
            #expect(model.settings.startPage == .watch)
            #expect(model.settings.oledDarkBackground == true)
            #expect(model.quickStartPresets[0].name == "Saved preset")
            #expect(model.jobs == previous)
            #expect(model.uploads.options.privacy == .onlyMe)
            #expect(!model.uploads.willSendImmediately && !model.uploads.quickUploadEnabled)
        }

        model.settings.startPage = .download
        library.selectProfile(channel: "UC0123456789012345678901")
        await #expect(throws: WatchHistoryArchive.Failure.profileChanged) {
            try await model.restore(.combined(backup), into: owner)
        }
        #expect(model.settings.startPage == .download)
        #expect(library.record(short.id) == nil)
        #expect(library.record("accountclip")?.seconds == 45)
        for key in ["illucet", "flow", "history", "version"] {
            var bad = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            bad[key] = key == "version" ? 99 : nil
            let broken = try JSONSerialization.data(withJSONObject: bad)
            #expect(throws: (any Error).self) { try IllucetBackup.decode(broken) }
        }

        var invalid = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var history = try #require(invalid["history"] as? [String: Any])
        let entries = try #require(history["entries"] as? [[String: Any]])
        history["entries"] = entries + entries
        invalid["history"] = history
        try JSONSerialization.data(withJSONObject: invalid).write(to: file)
        await #expect(throws: (any Error).self) {
            try await BackupFile.read(from: file, expecting: .flow)
        }
        #expect(model.settings.startPage == .download)
    }

    @Test @MainActor func failedHistoryCommitRollsBackSavedIllucetSettings() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = IllucetPersistence(rootURL: root)
        let model = IllucetAppModel(persistence: store, fixtureModeOverride: true)
        for _ in 0..<200 where model.startupState.blocksInteraction { try await Task.sleep(for: .milliseconds(20)) }
        try #require(model.startupState == .ready)
        defer { model.saveTask?.cancel() }
        let before = model.settings
        var changed = before
        changed.appearance = before.appearance == .light ? .dark : .light
        await #expect(throws: WatchHistoryArchive.Failure.profileChanged) {
            try await model.importPreferences(PreferencesBackup(settings: changed, presets: [])) {
                throw WatchHistoryArchive.Failure.profileChanged
            }
        }
        #expect(model.settings == before)
        let saved = try await IllucetPersistence(rootURL: root).load()
        #expect(saved.settings == before)
    }

    @Test @MainActor func failedSaveDoesNotApplyImportedPreferences() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let persistence = IllucetPersistence(rootURL: root)
        let model = IllucetAppModel(persistence: persistence, fixtureModeOverride: true)
        for _ in 0..<200 where model.startupState.blocksInteraction { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.startupState == .ready)
        model.saveTask?.cancel()
        let before = model.settings
        let presets = model.quickStartPresets
        let stateURL = await persistence.persistedStateURL
        // An unwritable state destination must leave the active preferences alone.
        if FileManager.default.fileExists(atPath: stateURL.path) { try FileManager.default.removeItem(at: stateURL) }
        try FileManager.default.createDirectory(at: stateURL, withIntermediateDirectories: true)
        var imported = before
        imported.appearance = .dark
        imported.experience.skipDownloadReview.toggle()
        await #expect(throws: (any Error).self) {
            try await model.importPreferences(PreferencesBackup(settings: imported, presets: []))
        }
        #expect(model.settings == before)
        #expect(model.quickStartPresets == presets)
        model.saveTask?.cancel()
    }

    @Test @MainActor func importPreservesMediaStateAndPersistsPreferences() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let persistence = IllucetPersistence(rootURL: root)
        let model = IllucetAppModel(persistence: persistence, fixtureModeOverride: true)
        for _ in 0..<200 where model.startupState.blocksInteraction { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.startupState == .ready)
        let jobs = model.jobs, history = model.history, recent = model.recentLinks
        let bookmark = model.snapshot.filesFolderBookmark
        let updates = model.updateStatus
        var settings = model.settings
        settings.experience.skipVideoDetails = true
        settings.appearance = .dark
        var presets = model.quickStartPresets
        presets[0].name = "Imported preset"
        try await model.importPreferences(PreferencesBackup(settings: settings, presets: presets))
        #expect(model.settings.appearance == .dark)
        #expect(model.settings.experience.skipVideoDetails)
        #expect(model.quickStartPresets[0].name == "Imported preset")
        #expect(model.jobs == jobs)
        #expect(model.history == history)
        #expect(model.recentLinks == recent)
        #expect(model.snapshot.filesFolderBookmark == bookmark)
        #expect(model.updateStatus == updates)
        model.saveTask?.cancel()
        let restored = try await IllucetPersistence(rootURL: root).load()
        #expect(restored.settings.appearance == .dark)
        #expect(restored.quickStartPresets[0].name == "Imported preset")
        var invalid = settings
        invalid.automaticRetryCount = -2
        let before = model.settings
        await #expect(throws: (any Error).self) { try await model.importPreferences(PreferencesBackup(settings: invalid, presets: presets)) }
        #expect(model.settings == before)
    }
    #endif
}
