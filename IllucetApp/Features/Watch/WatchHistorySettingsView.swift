import SwiftUI
import UniformTypeIdentifiers

struct WatchHistorySettingsView: View {
    @EnvironmentObject private var library: WatchLibrary
    @ObservedObject var account: YouTubeAuthorization
    @AppStorage("watch.remember") private var remember = true
    @State private var exporting = false
    @State private var importing = false
    @State private var document: JSONBackupDocument?
    @State private var pending: WatchHistoryArchive?
    @State private var target = ""
    @State private var confirmImport = false
    @State private var confirmClear = false
    @State private var busy = false
    @State private var message: String?

    private var name: String { account.channel?.title ?? "Guest" }
    private var empty: Bool { library.watchedIDs.isEmpty }

    var body: some View {
        Form {
            Section {
                Toggle("Remember watched videos", isOn: $remember)
                    .accessibilityIdentifier("watch.remember")
                LabeledContent("Videos saved here", value: library.watchedIDs.count.formatted())
                    .accessibilityIdentifier("watch.historyCount")
                if library.historyUnavailable {
                    Label("Couldn’t access watch history. Check available storage.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            } header: { Text(name) } footer: {
                Text("Videos and play positions stay on this device until you delete them. Guest and each Flow channel have separate histories. Illucet doesn’t sync them with Google.")
            }

            Section {
                Button("Export history", systemImage: "square.and.arrow.up") { export() }
                    .disabled(empty).accessibilityIdentifier("watch.historyExport")
                Button("Import history", systemImage: "square.and.arrow.down") {
                    target = library.profile
                    message = nil
                    importing = true
                }.accessibilityIdentifier("watch.historyImport")
            } header: { Text("History file") } footer: {
                Text("Save a separate JSON file in Files. Anyone with it can see your viewing history. It contains no videos, sign-ins or app settings.")
            }

            if busy { ProgressView("Preparing history…") }
            if let message {
                Text(message).font(.callout).foregroundStyle(.secondary)
                    .accessibilityIdentifier("watch.historyResult")
            }
            if !empty {
                Section {
                    Button("Clear watch history", role: .destructive) {
                        target = library.profile
                        confirmClear = true
                    }.accessibilityIdentifier("watch.historyClear")
                }
            }
        }
        .disabled(busy)
        .navigationTitle("History").navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                      defaultFilename: "Illucet-Flow-History") { result in
            document = nil
            switch result {
            case .success: message = "History saved."
            case .failure(let error): report(error)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url): prepareImport(url)
            case .failure(let error): report(error)
            }
        }
        .alert("Import into \(name)?", isPresented: $confirmImport, presenting: pending) { archive in
            Button("Import") {
                defer { pending = nil }
                do {
                    let count = try library.importHistory(archive, into: target)
                    message = count == 0 ? "History is already up to date." :
                        count == 1 ? "1 video added or updated." : "\(count.formatted()) videos added or updated."
                } catch { report(error) }
            }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: { archive in
            let count = archive.entries.count
            let total = count == 1 ? "1 video" : "\(count.formatted()) videos"
            Text("\(total) saved \(archive.exportedAt.formatted(date: .abbreviated, time: .shortened)). If a video is already here, the newer play position wins. Nothing will be deleted.")
        }
        .confirmationDialog("Clear history for \(name) on this device?",
                            isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear history", role: .destructive) {
                guard target == library.profile else { return }
                message = nil
                library.clearHistory()
            }
        }
        .onChange(of: library.profile) { _, _ in
            confirmImport = false
            confirmClear = false
            pending = nil
            message = nil
        }
    }

    private func export() {
        busy = true
        message = nil
        Task {
            defer { busy = false }
            do {
                document = JSONBackupDocument(data: try await library.exportHistory())
                exporting = true
            } catch { report(error) }
        }
    }

    private func prepareImport(_ url: URL) {
        busy = true
        Task {
            defer { busy = false }
            do {
                let archive = try await WatchHistoryArchive.read(from: url)
                guard target == library.profile else { throw WatchHistoryArchive.Failure.profileChanged }
                pending = archive
                confirmImport = true
            } catch { report(error) }
        }
    }

    private func report(_ error: Error) {
        guard (error as? CocoaError)?.code != .userCancelled, !(error is CancellationError) else { return }
        message = (error as? WatchHistoryArchive.Failure)?.errorDescription ??
            "Couldn’t read or write watch history. Check the file and available storage."
    }
}
