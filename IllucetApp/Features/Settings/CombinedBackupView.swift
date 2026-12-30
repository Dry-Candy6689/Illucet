import SwiftUI
import UniformTypeIdentifiers

extension IllucetAppModel {
    var flowProfileTitle: String {
        if watchSessions.current.incognito { return "Incognito" }
        if let title = watchAccount.channel?.title { return title }
        if youtubeHome.connection != nil { return youtubeHome.identity?.channel.title ?? "YouTubeKit" }
        return "Guest"
    }

    func requireBackupProfile(_ destination: String) throws {
        guard !startupState.blocksInteraction else { throw PersistenceError.stateNotLoaded }
        guard !watchSessions.current.incognito else { throw IllucetBackup.Failure.incognito }
        guard !watchSessions.current.storageUnavailable, !watchLibrary.historyUnavailable else {
            throw IllucetBackup.Failure.unavailable
        }
        guard watchLibrary.profile == destination else { throw WatchHistoryArchive.Failure.profileChanged }
    }

    func combinedBackup(for profile: String) async throws -> Data {
        try requireBackupProfile(profile)
        let illucet = PreferencesBackup(settings: settings, presets: quickStartPresets)
        let flow = try WatchPreferences.decode(watchLibrary.exportPreferences(breaks: watchBreaks, includeMemory: true))
        let archive = try await watchLibrary.historyForBackup()
        try requireBackupProfile(profile)
        let data = try await IllucetBackup(illucet: illucet, flow: flow, history: archive, upload: uploads.options).encoded()
        try requireBackupProfile(profile)
        return data
    }

    func restore(_ file: BackupFile, into profile: String) async throws -> String {
        switch file {
        case .illucet(let backup):
            try await importPreferences(backup)
            return "Preferences imported."
        case .flow(let backup):
            try watchLibrary.importPreferences(backup, into: profile, breaks: watchBreaks)
            return "Preferences imported."
        case .history(let backup):
            try requireBackupProfile(profile)
            let count = try watchLibrary.importHistory(backup, into: profile)
            return count == 0 ? "History is already up to date." :
                count == 1 ? "1 video added or updated." : "\(count.formatted()) videos added or updated."
        case .combined(let backup):
            try requireBackupProfile(profile)
            try backup.flow.validate()
            try backup.history.validate(allowEmpty: true)
            try await importPreferences(backup.illucet) {
                try self.requireBackupProfile(profile)
                if !backup.history.entries.isEmpty {
                    _ = try self.watchLibrary.importHistory(backup.history, into: profile)
                }
                try self.watchLibrary.importPreferences(backup.flow, into: profile, breaks: self.watchBreaks)
                self.uploads.restoreDefaults(backup.upload)
            }
            return "Illucet and Flow preferences restored. Watch history merged."
        }
    }
}

struct CombinedBackupView: View {
    @EnvironmentObject private var model: IllucetAppModel
    @Environment(\.dismiss) private var dismiss
    @State private var document: JSONBackupDocument?
    @State private var exporting = false
    @State private var working = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                if model.watchSessions.current.incognito {
                    Text("Leave Incognito to save your Flow history.")
                } else {
                    BackupSummary(library: model.watchLibrary)
                    Section {
                        Button("Save to Files", systemImage: "square.and.arrow.up") {
                            let profile = model.watchLibrary.profile
                            message = nil
                            working = true
                            Task {
                                defer { working = false }
                                do {
                                    document = JSONBackupDocument(data: try await model.combinedBackup(for: profile))
                                    exporting = true
                                } catch { message = error.localizedDescription }
                            }
                        }.accessibilityIdentifier("backup.files")
                        if working { ProgressView("Preparing your backup…") }
                    } footer: {
                        Text("Anyone with the file can see this profile’s history and recommendation memory. Sign-ins, downloads and Quick Upload permission stay on this device.")
                    }
                }
                if let message { Text(message).accessibilityIdentifier("backup.result") }
            }
            .disabled(working)
            .navigationTitle("Save history and preferences")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }.disabled(working).accessibilityIdentifier("backup.close")
                }
            }
        }
        .interactiveDismissDisabled(working)
        .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                      defaultFilename: "Illucet-Backup-\(Date.now.formatted(.iso8601.year().month().day()))") { result in
            defer { document = nil }
            do {
                if try model.completePreferencesExport(result) { message = "Backup saved." }
            } catch { message = "Couldn’t save the backup. Check the folder and try again." }
        }
    }
}

private struct BackupSummary: View {
    @EnvironmentObject private var model: IllucetAppModel
    @ObservedObject var library: WatchLibrary

    var body: some View {
        Section {
            Label("Illucet settings and Quick Start presets", systemImage: "slider.horizontal.3")
            Label("Flow settings", systemImage: "play.rectangle")
            LabeledContent("History for \(model.flowProfileTitle)", value: library.watchedIDs.count.formatted())
        } header: { Text("In this file") } footer: {
            Text("To restore, choose Import preferences in Illucet or Flow. Save outside the Illucet folder if you plan to delete the app.")
        }
    }
}

struct BackupImporter: ViewModifier {
    @EnvironmentObject private var model: IllucetAppModel
    let kind: BackupFile.Kind
    @Binding var importing: Bool
    @Binding var message: String?
    @State private var pending: BackupFile?
    @State private var confirming = false
    @State private var busy = false
    @State private var profile = ""
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .disabled(busy)
            .overlay { if busy { ProgressView().padding().background(.regularMaterial, in: Circle()) } }
            .onChange(of: importing) { _, opened in
                if opened {
                    profile = model.watchLibrary.profile
                    name = model.flowProfileTitle
                    message = nil
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                busy = true
                Task {
                    defer { busy = false }
                    do {
                        let file = try await BackupFile.read(from: result.get(), expecting: kind)
                        if case .combined = file { try model.requireBackupProfile(profile) }
                        pending = file
                        confirming = true
                    } catch { report(error) }
                }
            }
            .alert(title, isPresented: $confirming, presenting: pending) { file in
                Button("Import") {
                    busy = true
                    Task {
                        defer { busy = false; pending = nil }
                        do { message = try await model.restore(file, into: profile) }
                        catch { report(error) }
                    }
                }
                Button("Cancel", role: .cancel) { pending = nil }
            } message: { file in Text(summary(file)) }
    }

    private var title: String {
        switch pending {
        case .combined: "Restore Illucet and Flow?"
        case .flow: "Replace Flow settings?"
        case .history: "Import into \(name)?"
        default: "Replace preferences?"
        }
    }

    private func summary(_ file: BackupFile) -> String {
        switch file {
        case .illucet:
            return "Replace your current settings and Quick Start presets with this backup?"
        case .flow(let value):
            return value.interests == nil
                ? "Replace Flow settings on this device? Your videos and history are kept."
                : "Replace Flow settings and imported memory for \(name)? Your videos and history are kept."
        case .history(let history):
            return "\(count(history)) saved \(history.exportedAt.formatted(date: .abbreviated, time: .shortened)). The newer play position wins. Nothing will be deleted."
        case .combined(let backup):
            return "Replace Illucet and Flow settings and Quick Start presets. Merge \(count(backup.history)) into \(name)’s local history, keeping newer play positions. Sign-ins and downloads stay as they are. Changing upload defaults turns off Quick Upload."
        }
    }

    private func count(_ history: WatchHistoryArchive) -> String {
        history.entries.count == 1 ? "1 video" : "\(history.entries.count.formatted()) videos"
    }

    private func report(_ error: Error) {
        guard (error as? CocoaError)?.code != .userCancelled, !(error is CancellationError) else { return }
        message = (error as? LocalizedError)?.errorDescription ?? "Couldn’t restore this file. Check the backup and try again."
    }
}
