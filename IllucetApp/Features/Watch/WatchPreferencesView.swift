import SwiftUI
import UniformTypeIdentifiers

struct WatchPreferencesView: View {
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var breaks: WatchBreakSession
    @AppStorage("watch.remember") private var remember = true
    @AppStorage("watch.personalized") private var personalized = true
    @State private var includeMemory = true
    @State private var exporting = false
    @State private var importing = false
    @State private var confirmForget = false
    @State private var document: JSONBackupDocument?
    @State private var profile = ""
    @State private var message: String?
    let name: String

    private var canLearn: Bool { remember && personalized }

    var body: some View {
        Form {
            Section {
                Toggle("Include recommendation memory", isOn: Binding(
                    get: { canLearn && includeMemory }, set: { includeMemory = $0 }))
                    .disabled(!canLearn).accessibilityIdentifier("watch.includeMemory")
                Button("Save preferences", systemImage: "square.and.arrow.up") {
                    do {
                        message = nil
                        document = JSONBackupDocument(data: try library.exportPreferences(breaks: breaks, includeMemory: includeMemory))
                        exporting = true
                    } catch { report(error) }
                }
                .accessibilityIdentifier("watch.savePreferences")
                Button("Import preferences", systemImage: "square.and.arrow.down") {
                    message = nil
                    importing = true
                }
                .accessibilityIdentifier("watch.importPreferences")
            } header: { Text("Flow settings") } footer: {
                Text("Save your player, feed and download settings to Files. This file excludes sign-ins, playlists, searches and history. Import also accepts a combined Illucet backup.")
            }
            Section {
                if !library.importedInterests.isEmpty {
                    Button("Forget imported memory", role: .destructive) {
                        profile = library.profile
                        confirmForget = true
                    }
                }
            } header: { Text("Recommendations for \(name)") } footer: {
                Text(canLearn
                    ? "Memory saves a small list of public channel IDs and topic scores. Anyone with the file can see these interests. Importing blends them with this profile’s viewing activity."
                    : "Turn on watch history and use it for recommendations to include memory. You can still save your settings.")
            }
            if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
        }
        .navigationTitle("Flow preferences").navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                      defaultFilename: "Illucet-Flow-Preferences") { result in
            document = nil
            switch result {
            case .success: message = "Preferences saved."
            case .failure(let error): report(error)
            }
        }
        .modifier(BackupImporter(kind: .flow, importing: $importing, message: $message))
        .confirmationDialog("Forget imported memory for \(name)?", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("Forget imported memory", role: .destructive) {
                if profile == library.profile { library.forgetInterests() }
            }
        }
        .onChange(of: library.profile) { _, _ in
            confirmForget = false
            message = nil
        }
    }

    private func report(_ error: Error) {
        guard (error as? CocoaError)?.code != .userCancelled, !(error is CancellationError) else { return }
        message = (error as? WatchPreferences.Failure)?.errorDescription ?? "Couldn’t open or save the preferences file."
    }
}
