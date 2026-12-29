import Foundation
import UIKit
import Photos

/// Both an App Intent cold launch and SwiftUI resolve this same owner. Never
/// create a second Python runtime, persistence writer or background URLSession.
@MainActor
enum IllucetApplicationServices {
    static let model = IllucetAppModel()
}

struct PreparedShortcutDownload: Sendable {
    let metadata: MediaMetadata
    var configuration: DownloadConfiguration
    let version: String?
}

struct ShortcutHandoff: Identifiable, Sendable {
    let request: SharedLink
    let reason: String
    var prepared: PreparedShortcutDownload?
    var id: UUID { request.id }
}

enum ShortcutSubmissionResult: Sendable {
    case admitted(DownloadJob)
    case admittedBatch(DownloadBatch)
    case foreground(ShortcutHandoff)
}

private enum AutomaticDownloadPreparation {
    case ready(PreparedShortcutDownload)
    case review(String, PreparedShortcutDownload)
}

@MainActor
final class ShortcutDownloadOperation {
    private(set) var result: Result<ShortcutSubmissionResult, Error>?
    private var task: Task<Void, Never>?

    init(model: IllucetAppModel, request: SharedLink) {
        task = Task { [weak self] in
            do { self?.result = .success(try await model.submitShortcut(request)) }
            catch { self?.result = .failure(error) }
        }
    }

    func cancel() { task?.cancel() }
}

extension IllucetAppModel {
    func deferShortcut(_ request: SharedLink, message: String, automatic: Bool) async throws {
        try SharedLinkInbox.live().deferUntilForeground(request.id, automatic: automatic, message: message)
        refreshSharedLinks()
        if settings.notifyNeedsAttention {
            let jobID = await coordinator.currentJob(request.id)?.id
            Task { [notifications] in
                await notifications.send(id: "shortcut-wait-\(request.id)", title: "Open Illucet to continue",
                    body: message, jobID: jobID, requestID: request.id)
            }
        }
    }

    func resumeDeferredShortcuts() async {
        guard UIApplication.shared.applicationState == .active else { return }
        guard let inbox = try? SharedLinkInbox.live(), let pending = try? inbox.pending() else { return }
        for request in pending where request.foregroundMessage != nil && request.presentedAt == nil {
            guard shortcutOperations[request.id] == nil else { continue }
            // Claim once before awaiting; app activation and notification routing
            // can arrive together. A failed attempt remains in Saved shared links.
            do { try inbox.markPresented(request.id) } catch { continue }
            if request.resumeOnForeground == true {
                let operation = shortcutOperation(for: request)
                while operation.result == nil {
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                }
                shortcutOperations.removeValue(forKey: request.id)
                do {
                    switch try operation.result!.get() {
                    case let .foreground(handoff): presentShortcutHandoff(handoff)
                    case .admitted, .admittedBatch: break
                    }
                } catch { alert = .error(error) }
            } else {
                presentShortcutHandoff(.init(request: request, reason: request.foregroundMessage ?? "Continue this link."))
            }
        }
    }

    func openDownloadNotification(jobID: UUID?, requestID: UUID?) async {
        do { try await waitForShortcutStartup() } catch { return }
        await refreshQueueOnActivation()
        if let jobID, let job = await coordinator.currentJob(jobID) {
            selectedTab = .queue
            selectedJob = job
        } else if let requestID, let request = sharedLinkInbox.first(where: { $0.id == requestID }),
                  request.foregroundMessage == nil {
            await continueShortcutInApp(request)
        }
    }

    func waitForShortcutStartup() async throws {
        while startupState == .loading {
            try await Task.sleep(for: .milliseconds(50))
        }
        if case let .blocked(error) = startupState { throw error }
        try Task.checkCancellation()
    }

    func shortcutOperation(for request: SharedLink) -> ShortcutDownloadOperation {
        if let existing = shortcutOperations[request.id] { return existing }
        let operation = ShortcutDownloadOperation(model: self, request: request)
        shortcutOperations[request.id] = operation
        return operation
    }

    func submitShortcut(_ request: SharedLink, behaviorOverride: ShortcutBehavior? = nil) async throws -> ShortcutSubmissionResult {
        try await waitForShortcutStartup()
        if let job = await coordinator.currentJob(request.id) {
            guard job.sourceURL == request.url else {
                throw IllucetError.internalFailure("This shared-link request belongs to a different video.")
            }
            try? SharedLinkInbox.live().remove(request.id)
            return .admitted(job)
        }
        if let record = history.first(where: { $0.jobID == request.id }) {
            throw IllucetError.internalFailure("This request is already in History: \(record.title)")
        }
        var preferences = settings.shortcutPreferences
        if let behaviorOverride { preferences.behavior = behaviorOverride }
        func handoff(_ message: String, _ prepared: PreparedShortcutDownload? = nil) -> ShortcutSubmissionResult {
            .foreground(ShortcutHandoff(request: request, reason: message, prepared: prepared))
        }
        guard preferences.behavior == .download else {
            return handoff(preferences.behavior == .ask ? "Choose how to download this link." : "Review the download options.")
        }
        guard let site = MediaSite.recognize(request.url) else { throw ExtractionError.unsupportedSite }
        if site != .youtube {
            do {
                let batch = try await submitShortcutBatch([request.url], id: request.id, preferences: preferences)
                try? SharedLinkInbox.live().remove(request.id)
                return .admittedBatch(batch)
            } catch is CancellationError { throw CancellationError() }
            catch { return handoff(error.localizedDescription) }
        }
        guard case .video = try YouTubeURLIntentClassifier.classify(request.url) else {
            return handoff("Choose the videos to download from this collection.")
        }
        let preset: QuickStartPreset
        if let id = preferences.preferredPresetID {
            guard let saved = quickStartPresets.first(where: { $0.id == id }) else {
                return handoff("Your selected preset is no longer available. Choose download options.")
            }
            preset = saved
        } else {
            preset = QuickStartPreset(name: "Download defaults", systemImage: "arrow.down", configuration: settings.configuration())
        }
        switch try await prepareAutomaticDownload(url: request.url, preset: preset) {
        case let .review(message, prepared):
            return handoff(message, prepared)
        case .ready(let prepared):
            await coordinator.configure(settings: settings, folderBookmark: snapshot.filesFolderBookmark)
            try Task.checkCancellation()
            let job = try await enqueueShortcut(metadata: prepared.metadata, configuration: prepared.configuration,
                version: prepared.version, request: request)
            return .admitted(try await waitForShortcutAdmission(job))
        }
    }

    var watchDownloadPreset: QuickStartPreset {
        let main = settings.configuration()
        return QuickStartPreset(name: "Flow downloads", systemImage: "arrow.down",
                                configuration: watchLibrary.downloadConfiguration(using: main))
    }

    /// Watch never consumes the draft, clipboard or Shortcuts inbox. Analysis
    /// follows the download account policy, independent of the Watch grant.
    func downloadFromWatch(_ video: WatchVideo, id: UUID = UUID(), guestOnly: Bool = false) async throws {
        // A transfer started privately stays guest-only if the user switches
        // back to their account while the job is waiting for admission.
        let privateDownload = guestOnly || watchLibrary.incognito
        try await waitForShortcutStartup()
        guard !fixtureMode, video.valid, let url = video.url else { throw ExtractionError.unsupportedSite }
        let choice = watchDownloadPreset
        let extras = watchLibrary.offline
        switch try await prepareAutomaticDownload(url: url, preset: choice, guestOnly: privateDownload) {
        case .review(let message, _): throw IllucetError.internalFailure(message)
        case .ready(let prepared):
            guard prepared.metadata.videoID == video.id, prepared.metadata.canonicalURL == url else {
                throw IllucetError.internalFailure("The resolved video did not match your selection.")
            }
            try Task.checkCancellation()
            guard choice.configuration == watchDownloadPreset.configuration else {
                throw IllucetError.internalFailure("Download defaults changed. Choose Download again.")
            }
            await coordinator.configure(settings: settings, folderBookmark: snapshot.filesFolderBookmark)
            try Task.checkCancellation()
            // Reserve before admission. A very fast completion must still find its offline options.
            try await watchOffline.reserve(id, videoID: video.id, options: extras)
            do {
                try Task.checkCancellation()
                // Wait for a free transfer slot without offering to override the user's limit.
                let job = try await coordinator.enqueue(metadata: prepared.metadata, configuration: prepared.configuration,
                    extractorVersion: prepared.version, flowDownloadID: id)
                handle(.upsertJob(job))
            } catch {
                await watchOffline.remove([id])
                throw error
            }
            // Cancellation can arrive while enqueue is crossing the actor boundary.
            if Task.isCancelled { await stopFlowTransfer(id) }
        }
    }

    private func prepareAutomaticDownload(url: URL, preset: QuickStartPreset,
                                          guestOnly: Bool = false) async throws -> AutomaticDownloadPreparation {
        let accountID = guestOnly ? nil : (preset.configuration.accountID ?? preferredAccountID(for: .youtube))
        var enginePreferences = settings.extractionPreferences(for: .youtube)
        if guestOnly { enginePreferences.accountAccess = .guestOnly }
        let metadata: MediaMetadata
        let version: String?
        if fixtureMode {
            metadata = DeveloperFixtures.media
            version = nil
        } else {
            let extractor = try await runtime.extractor(accountID: accountID, preferences: enginePreferences)
            metadata = try await extractor.analyze(url: url)
            version = try? await extractor.versions().ytDLP
        }
        try Task.checkCancellation()
        var config: DownloadConfiguration
        do { config = try preset.resolvedConfiguration(metadata: metadata) }
        catch { return .review(error.localizedDescription, PreparedShortcutDownload(metadata: metadata, configuration: settings.configuration(), version: version)) }
        config.accountID = accountID
        config.enginePreferences = enginePreferences
        // The same discovery and launch policy used by the picker. Automatic
        // rules need no UI; only unresolved Ask rules require foreground review.
        if config.effectiveSponsorBlock.isEnabled {
            var policy = config.sponsorBlock
            do {
                let segments = try await sponsorBlockService.segments(videoID: metadata.videoID, categories: policy.requestedDiscoveryCategories)
                try Task.checkCancellation()
                policy.replaceSelection(videoID: metadata.videoID, queriedCategories: policy.requestedDiscoveryCategories, segments: segments)
            } catch is CancellationError { throw CancellationError() }
            catch { policy.markLookupUnavailable() }
            config.sponsorBlock = policy
        }
        let prepared = PreparedShortcutDownload(metadata: metadata, configuration: config, version: version)
        if [.photos, .filesAndPhotos].contains(config.destination),
           PHPhotoLibrary.authorizationStatus(for: .addOnly) != .authorized {
            return .review("Allow Photos access in Illucet before starting this download.", prepared)
        }
        var hasFolder = false
        if [.filesFolder, .filesAndPhotos].contains(config.destination), let bookmark = snapshot.filesFolderBookmark {
            hasFolder = (try? await exporter.testFolderAccessDetail(bookmark: bookmark)) != nil
        }
        do {
            try QuickStartLaunchPolicy.validate(configuration: config, metadata: metadata, hasFilesFolder: hasFolder,
                availableBytes: storageManager.availableCapacity(), reserveBytes: settings.minimumFreeSpaceReserveBytes)
        } catch { return .review(error.localizedDescription, prepared) }
        try Task.checkCancellation()
        return .ready(prepared)
    }

    func submitShortcutBatch(_ urls: [URL], id: UUID, preferences: ShortcutPreferences) async throws -> DownloadBatch {
        try await waitForShortcutStartup()
        if let current = await batchController.currentBatches().first(where: { $0.id == id && $0.admissionPaused != true }) {
            return current
        }
        let preset: QuickStartPreset?
        if let presetID = preferences.preferredPresetID {
            guard let saved = quickStartPresets.first(where: { $0.id == presetID }) else {
                throw IllucetError.internalFailure("Your selected Shortcut preset is unavailable. Choose download options.")
            }
            preset = saved
        } else { preset = nil }
        let base = preset?.configuration ?? settings.configuration()
        if [.photos, .filesAndPhotos].contains(base.destination),
           PHPhotoLibrary.authorizationStatus(for: .addOnly) != .authorized {
            throw IllucetError.internalFailure("Allow Photos access in Illucet before starting this batch.")
        }
        if [.filesFolder, .filesAndPhotos].contains(base.destination) {
            guard let bookmark = snapshot.filesFolderBookmark,
                  (try? await exporter.testFolderAccessDetail(bookmark: bookmark)) != nil else {
                throw IllucetError.internalFailure("Choose a Files folder in Illucet before starting this batch.")
            }
        }
        var items: [BulkMediaItem] = []
        var identities = Set<String>()
        for url in urls {
            try Task.checkCancellation()
            guard let site = MediaSite.recognize(url) else { throw ExtractionError.unsupportedSite }
            let accountID = preferredAccountID(for: site)
            let engine = settings.extractionPreferences(for: site)
            let assets: [MediaMetadata]
            if site == .youtube {
                guard case .video = try YouTubeURLIntentClassifier.classify(url) else {
                    throw IllucetError.internalFailure("Choose which videos to download from the shared playlist.")
                }
                assets = if fixtureMode { [DeveloperFixtures.media] }
                    else { [try await runtime.extractor(accountID: accountID, preferences: engine).analyze(url: url)] }
            } else if fixtureMode {
                assets = DeveloperFixtures.externalAssets.filter { $0.sourceIdentity?.site == site }
            } else {
                assets = try await runtime.externalPost(url: url, accountID: accountID, preferences: engine).assets
            }
            for media in assets {
                let identity = media.sourceIdentity?.archiveID ?? "youtube:\(media.videoID)"
                guard identities.insert(identity).inserted else { continue }
                guard items.count < 500 else { throw BulkImportError.tooManyLinks }
                var configuration = configurationForImportedMedia(media, preferences: engine)
                if var preset, media.sourceIdentity?.kind != .image {
                    preset.configuration.sourceIdentity = media.sourceIdentity
                    preset.configuration.assetFingerprint = media.assetFingerprint
                    if site != .youtube {
                        preset.configuration.sponsorBlock = .disabled
                        preset.configuration.subtitleSelections = nil
                        preset.configuration.subtitleDelivery = .none
                        preset.configuration.thumbnailBehavior = .none
                    }
                    configuration = try preset.resolvedConfiguration(metadata: media)
                }
                configuration.enginePreferences = engine
                configuration.accountID = accountID
                try OutputCapabilityMatrix.validate(configuration, metadata: media)
                items.append(.init(id: identity, metadata: media, configuration: configuration))
            }
        }
        guard !items.isEmpty else { throw IllucetError.internalFailure("No supported media was found in the shared links.") }
        await coordinator.configure(settings: settings, folderBookmark: snapshot.filesFolderBookmark)
        return try await enqueueImportedBatch(items, baseConfiguration: base, title: "Shared media", admissionID: id, skipArchived: false)
    }

    /// Options and automatic submissions use the same durable request identity.
    func enqueueShortcut(metadata: MediaMetadata, configuration: DownloadConfiguration,
                         version: String?, request: SharedLink, transferLimitOverride: Bool = false) async throws -> DownloadJob {
        guard metadata.canonicalURL == request.url else {
            throw IllucetError.internalFailure("The analyzed video does not match this shared link.")
        }
        let job = try await coordinator.enqueue(metadata: metadata, configuration: configuration, extractorVersion: version, admissionID: request.id, transferLimitOverride: transferLimitOverride)
        do {
            jobs = await coordinator.currentJobs()
            saveTask?.cancel()
            try await saveSnapshot()
        } catch {
            await coordinator.discardAdmission(request.id)
            jobs = await coordinator.currentJobs()
            throw error
        }
        // Once committed, cancellation of the Shortcuts overlay must not cancel
        // an independently owned queue job. Queue controls own it from here.
        await coordinator.commitAdmission(job.id)
        scheduleSave()
        try? SharedLinkInbox.live().remove(request.id)
        sharedLinkInbox.removeAll { $0.id == request.id }
        return job
    }

    /// Keep the intent's execution window alive until a native transfer owns the
    /// work, or the queue has a genuine reason to wait. Enqueue alone is not a
    /// background transfer handoff.
    private func waitForShortcutAdmission(_ admitted: DownloadJob) async throws -> DownloadJob {
        while true {
            try Task.checkCancellation()
            guard let current = await coordinator.currentJob(admitted.id) else { throw CancellationError() }
            if current.state == .failed {
                throw IllucetError.internalFailure(current.errorMessage ?? "The download could not start.")
            }
            let waiting = [.waitingForNetwork, .waitingForWiFi, .waitingForPower,
                           .waitingForCellularApproval, .waitingForRetry, .needsAttention,
                           .paused, .completed, .cancelled].contains(current.state)
            let hasTransfer = current.activeTransferDescriptors?.isEmpty == false
            let otherJobs = await coordinator.currentJobs().filter { $0.id != admitted.id && $0.state == .running }
            let waitingForSlot = (current.state == .queued || current.stage == .waitingForTransfer) && !otherJobs.isEmpty
            if waiting || hasTransfer || waitingForSlot {
                jobs = await coordinator.currentJobs()
                saveTask?.cancel()
                try await saveSnapshot()
                return current
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    func continueShortcutInApp(_ request: SharedLink) async {
        do {
            try await waitForShortcutStartup()
            if let job = await coordinator.currentJob(request.id) {
                selectedTab = .queue
                selectedJob = job
                return
            }
            presentShortcutHandoff(ShortcutHandoff(request: request, reason: "Continue this saved Shortcut request."))
        } catch { alert = .error(error) }
    }

    var canPresentShortcutOptions: Bool {
        !presentsUpload && backupSceneID == nil && !showingBackupShortcut
            && !isAnalyzing && !presentsBulkImport && !presentsMetadata && !presentsConfiguration
            && !presentsConfirmation && !presentsQuickStartConfirmation && !presentsPlaylistBatch
            && !presentsDownloadArchive && !presentsSharedLinkChoice
            && selectedJob == nil && selectedHistoryRecord == nil
            && pendingShareRequest == nil && pendingDuplicateConflict == nil
            && pendingNetworkAccessRequest == nil && alert == nil
    }

    func presentShortcutHandoff(_ handoff: ShortcutHandoff) {
        guard canPresentShortcutOptions, shortcutHandoff == nil else {
            if !deferredShortcutHandoffs.contains(where: { $0.id == handoff.id }) {
                deferredShortcutHandoffs.append(handoff)
            }
            return
        }
        if settings.shortcutPreferences.behavior == .options,
           URLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            openShortcutOptions(handoff)
        } else {
            shortcutHandoff = handoff
        }
    }

    func requestShortcutOptions(_ handoff: ShortcutHandoff) {
        guard canPresentShortcutOptions else { return }
        pendingShortcutOptions = handoff
        shortcutHandoff = nil
    }

    func shortcutHandoffDidDismiss() {
        if let handoff = pendingShortcutOptions {
            pendingShortcutOptions = nil
            openShortcutOptions(handoff)
        } else {
            presentDeferredShortcutHandoff()
        }
    }

    func presentDeferredShortcutHandoff() {
        guard canPresentShortcutOptions, shortcutHandoff == nil, !deferredShortcutHandoffs.isEmpty else { return }
        presentShortcutHandoff(deferredShortcutHandoffs.removeFirst())
    }

    func openShortcutOptions(_ handoff: ShortcutHandoff) {
        guard canPresentShortcutOptions else { return }
        shortcutHandoff = nil
        selectedTab = .download
        activeShortcutRequest = handoff.request
        // Reuse the draft protection and explicit replacement choice. Never
        // silently overwrite another video's open editor or a typed link.
        if !URLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pendingSharedLink = handoff.request.url
            presentsSharedLinkChoice = true
            return
        }
        if let prepared = handoff.prepared {
            URLText = handoff.request.url.absoluteString
            analyzedMetadata = prepared.metadata
            configuration = OutputCapabilityMatrix.normalized(prepared.configuration)
            if configuration.selectedFormatIDs.isEmpty {
                FormatSelection.applyAutomaticSelection(to: &configuration, metadata: prepared.metadata)
            }
            extractionVersions = nil
            selectDefaultSubtitlesIfNeeded()
            beginSponsorBlockPreview()
            presentsConfiguration = true
        } else {
            pendingSharedLink = handoff.request.url
            applySharedLinkBehavior(.options)
        }
        try? SharedLinkInbox.live().markPresented(handoff.request.id)
    }
}
