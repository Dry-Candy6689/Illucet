import SwiftUI
import UniformTypeIdentifiers

struct WatchHistorySettingsView: View {
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var model: IllucetAppModel
    let name: String
    @AppStorage("watch.remember") private var remember = true
    @State private var exporting = false
    @State private var importing = false
    @State private var document: JSONBackupDocument?
    @State private var target = ""
    @State private var confirmClear = false
    @State private var busy = false
    @State private var message: String?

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
                Text("Guest and each connected channel have separate histories. When both services are connected, local history uses the Google channel. Clearing local history doesn’t change YouTube history.")
            }
            if model.youtubeHome.connection != nil {
                Section("YouTubeKit") { PersonalHistoryControl(home: model.youtubeHome) }.id("YouTubeKit")
            }

            Section {
                Button("Export history", systemImage: "square.and.arrow.up") { export() }
                    .disabled(empty).accessibilityIdentifier("watch.historyExport")
                Button("Import history", systemImage: "square.and.arrow.down") {
                    message = nil
                    importing = true
                }.accessibilityIdentifier("watch.historyImport")
            } header: { Text("History file") } footer: {
                Text("Save a separate JSON file in Files. Anyone with it can see your viewing history. It contains no videos, sign-ins or app settings.")
            }.id("History file")

            Section {
                NavigationLink {
                    WatchPreferencesView(name: name)
                } label: {
                    Label("Save preferences", systemImage: "square.and.arrow.up")
                }.accessibilityIdentifier("watch.preferences")
            } footer: {
                Text("Save Flow settings and optional recommendation memory without your full history.")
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
                    }.accessibilityIdentifier("watch.historyClear").id("Clear watch history")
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
        .modifier(BackupImporter(kind: .history, importing: $importing, message: $message))
        .confirmationDialog("Clear history for \(name) on this device?",
                            isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear history", role: .destructive) {
                guard target == library.profile else { return }
                message = nil
                library.clearHistory()
            }
        }
        .onChange(of: library.profile) { _, _ in
            confirmClear = false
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

    private func report(_ error: Error) {
        guard (error as? CocoaError)?.code != .userCancelled, !(error is CancellationError) else { return }
        message = (error as? WatchHistoryArchive.Failure)?.errorDescription ??
            "Couldn’t read or write watch history. Check the file and available storage."
    }
}
