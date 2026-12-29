import Foundation
import Testing
@testable import Illucet

@MainActor
struct IllucetStartupRecoveryTests {
    @Test func onlyTheTabLauncherStartsFlowAtReducedSize() {
        for reduceMotion in [true, false] {
            #expect(WatchView.entryScale(from: nil, reduceMotion: reduceMotion) == 1)
        }
        for launcher in [AppTab.download, .settings, .history] {
            #expect(WatchView.entryScale(from: launcher, reduceMotion: false) < 1)
            #expect(WatchView.entryScale(from: launcher, reduceMotion: true) == 1)
        }
    }

    @Test func flowKeepsExistingStartPageAndBackupIdentity() throws {
        let data = Data(#""Watch""#.utf8)
        let page = try JSONDecoder().decode(AppStartPage.self, from: data)
        #expect(page == .watch)
        #expect(page.displayName == "Flow")
        #expect(AppTab.watch.displayName == page.displayName)
        #expect(try JSONEncoder().encode(page) == data)
    }

    @Test(arguments: [AppStartPage.download, .upload, .watch])
    func startPageAppliesToNewSessionsOnly(_ page: AppStartPage) async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let persistence = IllucetPersistence(rootURL: root)
        var snapshot = IllucetSnapshot.empty
        snapshot.settings.startPage = page
        try await persistence.save(snapshot)
        let model = IllucetAppModel(persistence: persistence, fixtureModeOverride: true)
        defer { stopObservation(model) }
        try await waitForPreparation(model)
        #expect(model.presentsUpload == (page == .upload))
        #expect(model.selectedTab == (page == .watch ? .watch : .download))
        model.presentsUpload = false
        model.selectTab(.history)
        model.settings.startPage = .watch
        await model.persistImmediately()
        #expect(model.selectedTab == .history)
        #expect(try await persistence.load().settings.startPage == .watch)
        let job = try #require(URL(string: "\(AppIdentity.URLScheme)://job/\(UUID())"))
        model.receiveDeepLink(job)
        #expect(model.selectedTab == .queue)
    }

    @Test(arguments: [true, false])
    func tappingAnUpdateOpensSettingsEvenWhenStartingInFlow(cold: Bool) async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let persistence = IllucetPersistence(rootURL: root)
        var snapshot = IllucetSnapshot.empty
        snapshot.settings.startPage = .watch
        try await persistence.save(snapshot)
        let model = IllucetAppModel(persistence: persistence, fixtureModeOverride: true)
        defer { stopObservation(model) }
        if !cold {
            try await waitForPreparation(model)
            #expect(model.selectedTab == .watch)
        }
        // A previously delivered update had an identifier but no userInfo.
        let tap = IllucetNotificationTarget(identifier: "extractor-update-2026.10.01", userInfo: [:])
        await tap.open(in: model)
        try await waitForPreparation(model)
        #expect(model.selectedTab == .settings)
        #expect(model.settingsNavigationPath == [.updates])
        #expect(model.settings.startPage == .watch)
        #expect(!model.extractorUpdateBusy)

        model.settingsNavigationPath = [.appearance]
        await tap.open(in: model)
        await tap.open(in: model)
        #expect(model.settingsNavigationPath == [.updates])
    }

    @Test func notificationTargetsPreserveExistingDestinations() {
        let id = UUID()
        func target(_ key: String) -> IllucetNotificationTarget {
            IllucetNotificationTarget(identifier: "other", userInfo: [key: id.uuidString])
        }
        #expect(target("flow_entry") == .flow(id))
        #expect(target("upload_id") == .upload(id))
        #expect(target("job_id") == .download(jobID: id, requestID: nil))
        #expect(target("request_id") == .download(jobID: nil, requestID: id))
        #expect(IllucetNotificationTarget(identifier: "playlist-\(id)", userInfo: [:])
                == .download(jobID: nil, requestID: nil))
    }

    @Test func notificationWinsOverWatchStartPage() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let persistence = IllucetPersistence(rootURL: root)
        var snapshot = IllucetSnapshot.empty
        snapshot.settings.startPage = .watch
        try await persistence.save(snapshot)
        let model = IllucetAppModel(persistence: persistence, fixtureModeOverride: true)
        defer { stopObservation(model) }
        model.presentsUpload = true
        try await waitForPreparation(model)
        #expect(model.selectedTab == .download && model.presentsUpload)
        #expect(try JSONDecoder().decode(AppStartPage.self, from: Data(#""Unsupported""#.utf8)) == .download)
    }

    @Test
    func futureSchemaBlocksNewWorkAndRetryKeepsTheOriginalFile() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let persistence = IllucetPersistence(rootURL: root)
        let stateURL = await persistence.persistedStateURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let future = IllucetSnapshot.currentSchemaVersion + 1
        let original = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": future,
            "unknownFutureData": "Preserve this exactly",
        ])
        try original.write(to: stateURL)
        let model = IllucetAppModel(persistence: persistence)
        defer { stopObservation(model) }
        try await waitForPreparation(model)

        #expect(model.startupState == .blocked(.unsupportedSchemaVersion(future)))
        #expect(model.startupState.blocksInteraction)
        #expect(model.alert == nil)
        model.URLText = DeveloperFixtures.RickURL.absoluteString
        model.analyze()
        #expect(!model.isAnalyzing)
        #expect(model.analyzedMetadata == nil)
        model.analyzedMetadata = DeveloperFixtures.media
        model.confirmDownload()
        #expect(model.jobs.isEmpty)
        #expect(await model.coordinator.currentJobs().isEmpty)

        // External share/deep-link entry also remains deferred behind recovery.
        model.URLText = "keep current input"
        let link = try #require(URL(
            string: "\(AppIdentity.URLScheme)://add?url=https%3A%2F%2Fyoutu.be%2FjNQXAC9IVRw"
        ))
        model.receiveDeepLink(link)
        #expect(model.URLText == "keep current input")
        #expect(!model.isAnalyzing)
        await model.persistImmediately()
        #expect(try Data(contentsOf: stateURL) == original)

        model.retryStartupRecovery()
        #expect(model.startupState == .loading)
        model.retryStartupRecovery()
        try await waitForPreparation(model)
        #expect(model.startupState == .blocked(.unsupportedSchemaVersion(future)))
        #expect(try Data(contentsOf: stateURL) == original)
        #expect(try FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil
        ) == [stateURL])
    }

    @Test
    func retryRestoresExistingStateAndUnblocksOnlyAfterPreparationSucceeds()
        async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let persistence = IllucetPersistence(rootURL: root)
        let stateURL = await persistence.persistedStateURL
        try FileManager.default.createDirectory(at: stateURL, withIntermediateDirectories: true)
        let model = IllucetAppModel(persistence: persistence)
        defer { stopObservation(model) }
        try await waitForPreparation(model)
        #expect(model.startupState == .blocked(.stateUnavailable))

        try FileManager.default.removeItem(at: stateURL)
        var original = IllucetSnapshot.empty
        original.settings.automaticallyCleanTemporaryFiles = false
        original.firstRunState.completeWithoutNotifications()
        original.filesFolderAlias = "Original folder label"
        original.recentLinks = [RecentLink(
            url: DeveloperFixtures.RickURL,
            title: "Restored link",
            thumbnailURL: nil
        )]
        try JSONEncoder.illucetEncoder.encode(original).write(to: stateURL)

        model.retryStartupRecovery()
        #expect(model.startupState == .loading)
        #expect(model.startupState.blocksInteraction)
        model.retryStartupRecovery()
        try await waitForPreparation(model)

        #expect(model.startupState == .ready)
        #expect(model.startupState.recoveryError == nil)
        #expect(!model.startupState.blocksInteraction)
        #expect(model.alert == nil)
        #expect(model.recentLinks.map(\.title) == ["Restored link"])
        #expect(model.snapshot.filesFolderAlias == "Original folder label")
        await model.persistImmediately()
        let saved = try await IllucetPersistence(rootURL: root).load()
        #expect(saved.recentLinks.map(\.title) == ["Restored link"])
        #expect(saved.filesFolderAlias == "Original folder label")
        model.retryStartupRecovery()
        #expect(model.startupState == .ready)
    }

    private func waitForPreparation(_ model: IllucetAppModel) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while model.isPreparing && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(!model.isPreparing, "Startup did not finish its current attempt.")
    }

    private func stopObservation(_ model: IllucetAppModel) {
        model.updateTask?.cancel()
        model.batchUpdateTask?.cancel()
        model.saveTask?.cancel()
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appending(
            path: "Illucet-Startup-Recovery-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
    }
}
