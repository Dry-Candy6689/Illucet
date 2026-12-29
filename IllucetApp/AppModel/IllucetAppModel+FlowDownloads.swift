import Foundation

/// The request belongs to the app so closing a card, sheet or player never cancels it.
struct FlowDownloadPreparation {
    let id: UUID
    let video: WatchVideo
    let task: Task<Void, Never>
}

struct FlowDownloadStatus: Identifiable, Equatable {
    enum Phase { case preparing, active, paused, failed, stopping, saved }
    let id: UUID
    let videoID: String
    let title: String
    var phase: Phase
    var stage: String
    var fraction: Double?

    var percent: String? { fraction.map { "\(Int($0 * 100))%" } }
    var detail: String { [stage, percent].compactMap { $0 }.joined(separator: " · ") }
    var canStop: Bool { phase == .preparing || phase == .active || phase == .paused }

    init(id: UUID, videoID: String, title: String, phase: Phase, stage: String, fraction: Double? = nil) {
        self.id = id
        self.videoID = videoID
        self.title = title
        self.phase = phase
        self.stage = stage
        self.fraction = fraction.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
    }

    init(job: DownloadJob) {
        let presentation = JobStatusPresentation(job: job)
        let phase: Phase = switch job.state {
        case .failed, .needsAttention: .failed
        case .paused: .paused
        default: .active
        }
        self.init(id: job.id, videoID: job.videoID, title: job.title, phase: phase,
                  stage: presentation.stage, fraction: presentation.fraction)
    }
}

extension IllucetAppModel {
    var flowDownloadHistory: [HistoryRecord] {
        history.filter { $0.isFlowDownload || legacyFlowDownloads.contains($0.jobID) }
    }

    var flowMediaRecords: [HistoryRecord] {
        flowDownloadHistory.filter {
            $0.status == .completed && $0.fileURL?.isFileURL == true && !$0.isImageOutput &&
                !$0.isSubtitlesOnly && !conflictingFlowFiles.contains($0.id)
        }
    }

    // A later export can overwrite an older shared file without changing
    // its history ID. Protect every ambiguous path, including sidecars.
    // Compare recorded locations only. Never resolve folder bookmarks here.
    func flowOutputConflicts(_ candidates: [HistoryRecord]) -> (unavailable: Set<UUID>, shared: Set<UUID>) {
        guard !candidates.isEmpty else { return ([], []) }
        var owners = [String: [UUID]]()
        var conflicts = Set<UUID>()
        var shared = Set<UUID>()
        for record in history {
            for url in record.ownedFileURLs where url.isFileURL {
                let reference = record.outputReferences?.files.first(where: { $0.recordedURL == url })
                    ?? outputResolver.references(for: [url])?.files.first
                let location: URL
                switch reference?.location {
                case .downloads(let path): location = outputResolver.downloadsURL.appending(path: path)
                case .external(let path): location = record.outputReferences?.folderURL?.appending(path: path) ?? url
                case nil: location = url
                }
                let key = location.standardizedFileURL.path.lowercased()
                owners[key, default: []].append(record.id)
            }
        }
        let byID = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for ids in owners.values where ids.count > 1 {
            var affected = Set(ids)
            guard affected.count > 1 else { continue }
            shared.formUnion(affected)
            // A missing Flow file can be re-downloaded to the same path.
            // Only the latest copy of the same video can be played. Keep
            // deletion blocked until the stale entries have been removed.
            let copies = affected.compactMap { byID[$0] }
            if copies.count == affected.count, let newest = copies.max(by: { $0.completedAt < $1.completedAt }),
               copies.allSatisfy({ $0.isFlowDownload && $0.status == .completed && $0.videoID == newest.videoID &&
                                   ($0.id == newest.id || $0.completedAt < newest.completedAt) }) {
                affected.remove(newest.id)
            }
            conflicts.formUnion(affected)
        }
        return (conflicts.intersection(byID.keys), shared.intersection(byID.keys))
    }

    func flowDownloadStatus(_ videoID: String) -> FlowDownloadStatus? {
        var status: FlowDownloadStatus
        if let job = flowJobsByVideo[videoID], job.state != .completed {
            status = FlowDownloadStatus(job: job)
        } else if let request = preparingFlowDownloads[videoID] {
            status = FlowDownloadStatus(id: request.id, videoID: videoID, title: request.video.title,
                                        phase: .preparing, stage: "Preparing download")
        } else if let file = flowFilesByVideo[videoID] {
            status = FlowDownloadStatus(id: file.jobID, videoID: videoID, title: file.title,
                                        phase: .saved, stage: "Downloaded")
        } else { return nil }
        if stoppingFlowDownloads.contains(status.id) {
            status.phase = .stopping
            status.stage = "Cancelling"
            status.fraction = nil
        }
        return status
    }

    var pendingFlowDownloads: [FlowDownloadStatus] {
        let ids = Set(preparingFlowDownloads.keys).union(flowJobsByVideo.compactMap { key, job in
            job.state.isTerminal && job.state != .failed ? nil : key
        })
        return ids.compactMap { flowDownloadStatus($0) }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func startFlowDownload(_ video: WatchVideo, onFailure: @escaping @MainActor () -> Void) {
        guard video.valid, flowDownloadStatus(video.id) == nil else { return }
        let id = UUID()
        let guestOnly = watchLibrary.incognito
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                if preparingFlowDownloads[video.id]?.id == id { preparingFlowDownloads[video.id] = nil }
                stoppingFlowDownloads.remove(id)
            }
            do {
                #if DEBUG
                if fixtureMode, ProcessInfo.processInfo.arguments.contains("--ui-watch-transfer"), let url = video.url {
                    try await Task.sleep(for: .milliseconds(160))
                    var job = DownloadJob(id: id, sourceURL: url, videoID: video.id, title: video.title,
                        createdAt: .now, updatedAt: .now, configuration: watchDownloadPreset.configuration,
                        state: .running, stage: .downloadingVideo, progress: .zero, priority: 0, retryCount: 0,
                        maximumRetries: 0, selectedFormatIDs: [], fromFlow: true)
                    job.progress.totalBytes = 100
                    job.progress.bytesDownloaded = 36
                    handle(.upsertJob(job))
                    return
                }
                #endif
                try await downloadFromWatch(video, id: id, guestOnly: guestOnly)
            } catch is CancellationError { }
            catch { if !Task.isCancelled { onFailure() } }
        }
        preparingFlowDownloads[video.id] = FlowDownloadPreparation(id: id, video: video, task: task)
    }

    func cancelFlowDownload(_ status: FlowDownloadStatus) {
        guard let current = flowDownloadStatus(status.videoID), current.id == status.id,
              current.canStop || current.phase == .failed,
              stoppingFlowDownloads.insert(status.id).inserted else { return }
        if let preparing = preparingFlowDownloads[status.videoID], preparing.id == status.id {
            preparing.task.cancel()
            if flowJobsByVideo[status.videoID]?.id != status.id { return }
        }
        discardActionPresentations(for: status.id)
        Task { await stopFlowTransfer(status.id) }
    }

    func stopFlowTransfer(_ id: UUID) async {
        defer { stoppingFlowDownloads.remove(id) }
        if fixtureMode {
            jobs.removeAll { $0.id == id && $0.isFlowDownload && $0.state != .completed }
            return
        }
        guard await coordinator.discardFlowTransfer(id) else { return }
        await watchOffline.remove([id])
        history.removeAll { $0.isFlowDownload && $0.jobID == id && $0.status == .failed }
        scheduleSave()
    }

    func retryFlowDownload(_ status: FlowDownloadStatus) {
        guard let job = flowJobsByVideo[status.videoID], job.id == status.id, !stoppingFlowDownloads.contains(job.id) else { return }
        Task {
            if job.state == .paused { await coordinator.resume(job.id) }
            else if job.state == .failed || job.state == .needsAttention { await coordinator.retry(job.id) }
        }
    }

    func removeFlowFile(_ record: HistoryRecord) async {
        await removeFlowFiles([record])
    }

    /// A missing or ambiguous copy may reappear. Forget only the selected
    /// entry and snapshot. Never claim the file currently at its old path.
    func forgetUnavailableDownload(_ record: HistoryRecord) async {
        guard !isRemovingHistoryFiles, !isDeletingIllucetFiles,
              missingFlowFiles.contains(record.id) || conflictingFlowFiles.contains(record.id),
              flowDownloadHistory.contains(record), !protectedTemporaryJobIDs.contains(record.jobID) else { return }
        if record.isFlowDownload {
            await removeHistoryRecords([record.id], includingFiles: false)
            if !history.contains(where: { $0.jobID == record.jobID }) {
                await coordinator.removeTerminalJobs([record.jobID])
            }
        } else {
            await removeFlowFile(record)
        }
    }

    func removeFlowFiles(_ records: [HistoryRecord], deleteOriginals: Bool = false) async {
        guard !isRemovingHistoryFiles, !isDeletingIllucetFiles else { return }
        // Keep the exact records from confirmation. A new download of the same
        // video, or an entry replaced while the dialog was open, is unrelated.
        var legacy = Set<UUID>()
        for record in records where !record.isFlowDownload && legacyFlowDownloads.contains(record.jobID) {
            if await watchOffline.hasSnapshot(for: record) { legacy.insert(record.jobID) }
        }
        let current = Dictionary(history.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let active = Set(jobs.lazy.filter { !$0.state.isTerminal }.map(\.id))
        let eligible = records.filter {
            $0.status == .completed && current[$0.id] == $0 && !active.contains($0.jobID) &&
                ($0.isFlowDownload || (legacy.contains($0.jobID) && legacyFlowDownloads.contains($0.jobID)))
        }
        let deleting = eligible.filter { $0.isFlowDownload || deleteOriginals }
        if deleting.contains(where: { sharedFlowFiles.contains($0.id) || missingFlowFiles.contains($0.id) }) {
            alert = AppAlert(title: "Check your downloads",
                             message: "Remove unavailable entries from Flow in Downloads before deleting these files.")
            return
        }
        if !deleting.isEmpty {
            await removeHistoryRecords(Set(deleting.map(\.id)), includingFiles: true)
            let removed = Set(deleting.map(\.jobID)).subtracting(history.map(\.jobID))
            if !removed.isEmpty {
                legacyFlowDownloads.subtract(removed)
                if fixtureMode { await watchOffline.remove(Array(removed.intersection(legacy))) }
                await coordinator.removeTerminalJobs(removed)
            }
        }
        if !deleteOriginals {
            let unlink = eligible.filter { !$0.isFlowDownload }.map(\.jobID)
            guard !unlink.isEmpty else { return }
            await watchOffline.remove(unlink)
            var removed = Set(unlink)
            for record in eligible where removed.contains(record.jobID) {
                if await watchOffline.hasSnapshot(for: record) { removed.remove(record.jobID) }
            }
            legacyFlowDownloads.subtract(removed)
            if removed.count < unlink.count {
                alert = AppAlert(title: "Couldn’t remove some downloads",
                                 message: "Their original files are still in Illucet. Please try again.")
            }
        }
    }
}
