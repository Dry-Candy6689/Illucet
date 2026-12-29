import SwiftUI
import UniformTypeIdentifiers

struct JSONBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct PreferencesBackupView: View {
    @EnvironmentObject private var model: IllucetAppModel
    @State private var document = JSONBackupDocument(data: Data())
    @State private var exporting = false
    @State private var importing = false
    @State private var combined = false
    @State private var resultMessage: String?

    var body: some View {
        Form {
            Section {
                Button("Save preferences", systemImage: "square.and.arrow.up.fill") {
                    do {
                        document = JSONBackupDocument(data: try PreferencesBackup(settings: model.settings, presets: model.quickStartPresets).encoded())
                        exporting = true
                    } catch { model.alert = .error(error) }
                }
                .accessibilityIdentifier("preferences.export")
                if let savedAt = model.lastPreferencesExportAt {
                    LabeledContent("Last saved", value: savedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("preferences.lastSaved")
                }
                Button("Import preferences", systemImage: "square.and.arrow.down.fill") { importing = true }
                    .accessibilityIdentifier("preferences.import")
            } footer: {
                Text("Includes settings and Quick Start presets. Accounts, downloads, history, and folder access stay on this device.")
            }
            Section {
                Button("Save history and preferences", systemImage: "square.and.arrow.up.on.square") {
                    combined = true
                }.accessibilityIdentifier("preferences.saveAll")
            } footer: {
                Text("One file for Illucet, Flow and the current profile’s watch history. Restore it with Import preferences here or in Flow.")
            }
            if let resultMessage { Text(resultMessage).foregroundStyle(.secondary).accessibilityIdentifier("preferences.result") }
        }
        .settingsFormBackground()
        .navigationTitle("Save & restore preferences")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: "Illucet-Preferences") { result in
            do {
                if try model.completePreferencesExport(result) { resultMessage = "Preferences saved." }
            } catch { model.alert = .error(error) }
        }
        .modifier(BackupImporter(kind: .illucet, importing: $importing, message: $resultMessage))
        .sheet(isPresented: $combined) { CombinedBackupView() }
    }
}

extension IllucetAppModel {
    @discardableResult
    func completePreferencesExport(_ result: Result<URL, Error>, at date: Date = .now) throws -> Bool {
        if case .failure(let error) = result {
            if (error as? CocoaError)?.code == .userCancelled { return false }
            throw error
        }
        lastPreferencesExportAt = date
        snapshot.lastPreferencesExportAt = date
        scheduleSave()
        return true
    }

    func importPreferences(_ backup: PreferencesBackup, afterSave: () throws -> Void = {}) async throws {
        guard !startupState.blocksInteraction else { throw PersistenceError.stateNotLoaded }
        // Validate again at the mutation boundary, including programmatic callers.
        let validated = try PreferencesBackup.decode(backup.encoded())
        var importedSettings = validated.settings
        importedSettings.clipboard?.explained = settings.clipboard?.explained ?? false
        saveTask?.cancel()
        let updated = IllucetAppPersistedState(
            settings: importedSettings, jobs: jobs, batches: batches,
            downloadArchive: downloadArchive, history: history, recentLinks: recentLinks,
            quickStartPresets: validated.presets, firstRunState: firstRunState,
            updateStatus: updateStatus
        ).applying(to: snapshot)
        try await persistence.save(updated)
        do {
            // Keep the previous settings active until the history transaction
            // has succeeded. Roll back the durable copy if that merge fails.
            try afterSave()
        } catch {
            try await saveSnapshot()
            throw error
        }
        settings = importedSettings
        quickStartPresets = validated.presets
        snapshot.settings = importedSettings
        snapshot.quickStartPresets = validated.presets
        settingsChanged()
    }
}
