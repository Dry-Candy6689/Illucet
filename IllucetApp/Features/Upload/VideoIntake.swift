import CoreTransferable
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

private struct PickedMovie: Transferable {
    let copy: UploadFiles.Imported

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { item in
            let fixtures = IllucetLaunchRouting.usesUITestFixtures(arguments: ProcessInfo.processInfo.arguments)
            let files = fixtures ? UploadFiles.preview : .live
            return PickedMovie(copy: try files.copy(item.file, coordinate: false))
        }
    }
}

/// Freeze the destination and visibility at selection. A preference change or a
/// new sign-in during provider export cancels automatic submission.
private struct Selection {
    let id = UUID()
    let options: UploadOptions
    let channel: String?
    let quickGrant: UUID?

    @MainActor func canSend(with uploads: UploadCoordinator) -> Bool {
        let owner = uploads.publishingAccount
        return quickGrant != nil && quickGrant == owner.authorizationID && uploads.willSendImmediately
            && uploads.options == options && channel == owner.channel?.id
    }
}

extension UploadCoordinator {
    private func beginImport() -> Selection? {
        guard canImport else { return nil }
        let selection = Selection(options: options, channel: publishingAccount.channel?.id,
                                  quickGrant: willSendImmediately ? publishingAccount.authorizationID : nil)
        importID = selection.id
        beginVideoWork(selection.id, extended: willSendImmediately) { [weak self] in
            guard let self, self.importID == selection.id else { return }
            self.cancelImport()
            self.issue = .importExpired
        }
        return selection
    }

    func cancelImport() {
        if let importID { endVideoWork(importID, success: false) }
        importID = nil
        intakeTask?.cancel()
        intakeTask = nil
        providerProgress?.cancel()
        providerProgress = nil
    }

    func selectPhoto(_ item: PhotosPickerItem) {
        guard let selection = beginImport() else { return }
        intakeTask = Task {
            do {
                guard let movie = try await item.loadTransferable(type: PickedMovie.self) else {
                    throw UploadIssue.invalidVideo
                }
                try await review(movie.copy, selection)
            } catch { failImport(error, selection) }
        }
    }

    func selectFile(_ url: URL) {
        guard let selection = beginImport() else { return }
        intakeTask = Task {
            do {
                let copy = try await Task.detached(priority: .userInitiated) { [files] in try files.copy(url) }.value
                try await review(copy, selection)
            } catch { failImport(error, selection) }
        }
    }

    func acceptDrop(_ provider: NSItemProvider) {
        guard let selection = beginImport() else { return }
        let files = files
        providerProgress = provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { url, _ in
            let result = Result { () -> UploadFiles.Imported in
                guard let url else { throw UploadIssue.invalidVideo }
                return try files.copy(url, coordinate: false)
            }
            Task { @MainActor in
                guard self.importID == selection.id else {
                    if case let .success(copy) = result { files.remove(copy.id) }
                    return
                }
                self.providerProgress = nil
                self.intakeTask = Task {
                    do { try await self.review(try result.get(), selection) }
                    catch { self.failImport(error, selection) }
                }
            }
        }
    }

    private func review(_ copy: UploadFiles.Imported, _ selection: Selection) async throws {
        guard selection.id == importID else { files.remove(copy.id); return }
        let source = try await files.inspect(copy)
        guard selection.id == importID else { files.remove(copy.id); return }
        let candidate = UploadDraft(source: source, title: copy.title, options: selection.options)
        if let channelID = selection.channel, selection.canSend(with: self) {
            if candidate.options.notify { await requestUploadAlertsIfNeeded() }
            guard selection.id == importID else { files.remove(copy.id); return }
            if selection.canSend(with: self) {
                do {
                    try submit(candidate, channelID: channelID)
                    endVideoWork(selection.id, success: true)
                    importID = nil
                    intakeTask = nil
                    return
                } catch {
                    // Keep the user's copy available for correction and retry.
                    draft = candidate
                    throw error
                }
            }
        }
        endVideoWork(selection.id, success: true)
        importID = nil
        intakeTask = nil
        draft = candidate
    }

    private func failImport(_ error: Error, _ selection: Selection) {
        guard selection.id == importID else { return }
        endVideoWork(selection.id, success: false)
        importID = nil
        intakeTask = nil
        if !(error is CancellationError) { issue = error as? UploadIssue ?? .source }
    }

    func confirm(_ draft: UploadDraft, channelID: String) async throws {
        guard self.draft?.id == draft.id else { throw UploadIssue.source }
        let grant = publishingAccount.authorizationID
        if draft.options.notify { await requestUploadAlertsIfNeeded() }
        guard grant != nil, grant == publishingAccount.authorizationID else { throw YouTubeError.channelChanged }
        guard self.draft?.id == draft.id else { throw UploadIssue.source }
        try submit(draft, channelID: channelID)
    }

    func requestUploadAlertsIfNeeded() async {
        let center = UNUserNotificationCenter.current()
        if await center.notificationSettings().authorizationStatus == .notDetermined,
           UIApplication.shared.applicationState == .active {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
    }
}

struct UploadDropTarget: ViewModifier {
    @EnvironmentObject private var model: IllucetAppModel
    @ObservedObject var uploads: UploadCoordinator
    @State private var active = false

    func body(content: Content) -> some View {
        content
            #if DEBUG
            .overlay(alignment: .bottomLeading) {
                if model.fixtureMode, ProcessInfo.processInfo.arguments.contains("--ui-drag-movie") {
                    MovieDragFixture()
                }
            }
            #endif
            .overlay(alignment: .top) {
                if !model.presentsUpload, !model.watchSessions.current.incognito, !active, let id = uploads.foregroundNotice,
                   let job = uploads.jobs.first(where: { $0.id == id }) {
                    HStack(spacing: 12) {
                        Button {
                            uploads.focus = id
                            model.presentsUpload = true
                        } label: {
                            let ok = job.state.uploaded && job.issue == nil
                            Label(ok ? "Upload complete" : "Check upload",
                                  systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.circle")
                                .font(.subheadline.bold())
                        }
                        if let link = job.shareURL {
                            Button("Copy link") {
                                UIPasteboard.general.url = link
                                uploads.foregroundNotice = nil
                            }.font(.subheadline)
                        }
                        Button("Dismiss", systemImage: "xmark") { uploads.foregroundNotice = nil }
                            .labelStyle(.iconOnly).frame(minHeight: 44)
                    }
                    .padding(.horizontal, 16).background(.regularMaterial, in: Capsule())
                    .padding(.top, 8).padding(.horizontal)
                }
            }
            .task(id: uploads.foregroundNotice) {
                guard let id = uploads.foregroundNotice else { return }
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                if uploads.foregroundNotice == id { uploads.foregroundNotice = nil }
            }
            .onChange(of: model.presentsUpload) { _, shown in
                if shown { uploads.foregroundNotice = nil }
            }
            .onDrop(of: [.movie], delegate: MovieDropDelegate(
                active: $active, model: model, uploads: uploads
            ))
            .overlay {
                if active {
                    RoundedRectangle(cornerRadius: 30)
                        .fill(.ultraThinMaterial)
                        .overlay {
                            RoundedRectangle(cornerRadius: 30)
                                .strokeBorder(.green, style: StrokeStyle(lineWidth: 3, dash: [8, 7]))
                        }
                        .overlay {
                            VStack(spacing: 12) {
                                Image(systemName: "plus.circle.fill").font(.system(size: 60)).foregroundStyle(.green)
                                Text(uploads.willSendImmediately ? "Drop to upload" : "Drop to review")
                                    .font(.title2.bold())
                                Text(uploads.options.privacy.label + " on YouTube").font(.headline)
                            }
                        }
                        .padding(14).allowsHitTesting(false)
                }
            }
    }
}

extension UploadCoordinator {
    var willSendImmediately: Bool {
        let owner = publishingAccount
        return quickUploadEnabled && options.privacy != .everyone && owner.channel != nil
            && !owner.connecting && !owner.storageFailed
    }
}

@MainActor
private struct MovieDropDelegate: DropDelegate {
    @Binding var active: Bool
    let model: IllucetAppModel
    let uploads: UploadCoordinator
    func validateDrop(info: DropInfo) -> Bool {
        !model.watchSessions.current.incognito && uploads.canImport && info.hasItemsConforming(to: [.movie])
    }
    func dropEntered(info: DropInfo) { active = true }
    func dropExited(info: DropInfo) { active = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }
    func performDrop(info: DropInfo) -> Bool {
        active = false
        let items = info.itemProviders(for: [.movie])
        guard validateDrop(info: info) else { return false }
        model.presentsUpload = true
        guard items.count == 1, let item = items.first else {
            uploads.issue = .selectOne
            return false
        }
        uploads.acceptDrop(item)
        return true
    }
}

#if DEBUG
/// Drag source for the isolated UI test. The destination is the real app-wide target.
private struct MovieDragFixture: View {
    @State private var movie: URL?
    var body: some View {
        Group {
            if let movie {
                Text("Test movie").padding().background(.regularMaterial, in: Capsule())
                    .onDrag { NSItemProvider(contentsOf: movie) ?? NSItemProvider() }
                    .accessibilityIdentifier("fixture.dragMovie")
            } else {
                ProgressView()
            }
        }
        .padding(.bottom, 140)
        .task {
            movie = try? await Task.detached {
                let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                return try NativeMediaFixtures.generate(in: folder).video
            }.value
        }
        .onDisappear {
            if let movie { try? FileManager.default.removeItem(at: movie.deletingLastPathComponent()) }
            movie = nil
        }
    }
}
#endif
