import SwiftUI
import UIKit

struct LinkSettingsView: View {
    @State private var showsHelp = false
    @EnvironmentObject private var model: IllucetAppModel
    private var preferences: Binding<ShortcutPreferences> {
        Binding(get: { model.settings.shortcutPreferences }, set: { model.settings.shortcutPreferences = $0 })
    }
    private var installURL: URL? {
        Bundle.main.url(forResource: "Download with Illucet", withExtension: "shortcut")
    }
    var body: some View {
        ScrollViewReader { scroll in
        Form {
            Section("Shortcut") {
                if let installURL {
                    Button {
                        Task {
                            if !(await UIApplication.shared.open(installURL, options: [:])) {
                                model.alert = AppAlert(title: "Couldn’t open Shortcuts", message: "Open the Shortcuts app once, then try Get Illucet shortcut again.")
                            }
                        }
                    } label: { brandedText("Get Illucet shortcut") }
                        .accessibilityIdentifier("shortcuts.install")
                } else {
                    Text("The shortcut file is unavailable.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section("When run") {
                Picker("Action", selection: preferences.behavior) {
                    ForEach(ShortcutBehavior.allCases) { Text($0.rawValue).tag($0) }
                }.accessibilityIdentifier("shortcuts.action")
                Picker("When the app is needed", selection: Binding(get: { preferences.wrappedValue.foregroundPolicy ?? .whenNeeded }, set: {
                    preferences.wrappedValue.foregroundPolicy = $0
                })) {
                    ForEach(ShortcutForegroundPolicy.allCases) { Text($0.rawValue).tag($0) }
                }.accessibilityIdentifier("shortcuts.foreground")
                Picker("Download settings", selection: preferences.preferredPresetID) {
                    Text("Current download defaults").tag(UUID?.none)
                    ForEach(model.quickStartPresets) { Text($0.name).tag(Optional($0.id)) }
                    if let selected = preferences.wrappedValue.preferredPresetID,
                       !model.quickStartPresets.contains(where: { $0.id == selected }) {
                        Text("Unavailable preset — choose another").tag(Optional(selected))
                    }
                }
            }
            DownloadScreenSettingsSection()
                .id("downloadScreens")
        }
        .task(id: model.highlightsDownloadScreens) {
            guard model.highlightsDownloadScreens else { return }
            do {
                try await Task.sleep(for: .milliseconds(250))
                withAnimation { scroll.scrollTo("downloadScreens", anchor: .center) }
                try await Task.sleep(for: .seconds(2.5))
                model.highlightsDownloadScreens = false
            } catch { /* Leaving this page cancels its temporary spotlight. */ }
        }
        .onDisappear { model.highlightsDownloadScreens = false }
        .settingsFormBackground()
        .navigationTitle("Sharing & Shortcuts")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showsHelp = true } label: { Image(systemName: "info.circle") }
                    .accessibilityLabel("About Shortcuts")
                    .accessibilityIdentifier("shortcuts.info")
            }
        }
        .sheet(isPresented: $showsHelp) {
            NavigationStack {
                List {
                    brandedText("Install the shortcut once, then choose Download with Illucet when sharing supported links. If missing, enable Show in Share Sheet in the shortcut’s Details.")
                    brandedText("Immediate downloads start in the background when iOS allows. Choose whether Illucet can open when it needs your input, or keep the links saved for later.")
                    brandedText("The download-screen switches also apply to downloads started inside Illucet. Home presets keep their own confirmation choices.")
                }
                .navigationTitle("About Shortcuts")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showsHelp = false } } }
            }
        }
        }
    }
}

struct ClipboardSettingsView: View {
    @EnvironmentObject private var model: IllucetAppModel
    @State private var explainsClipboard = false

    private var preferences: Binding<ClipboardPreferences> {
        Binding(get: { model.settings.clipboard ?? ClipboardPreferences() }, set: { model.settings.clipboard = $0 })
    }
    private var automaticChecks: Binding<Bool> {
        Binding(get: { preferences.wrappedValue.checksAutomatically }, set: { enabled in
            if enabled && !preferences.wrappedValue.explained { explainsClipboard = true }
            else { setAutomaticChecks(enabled) }
        })
    }

    var body: some View {
        Form {
            Section {
                Picker("Start page", selection: Binding(
                    get: { model.settings.startPage ?? .download },
                    set: { model.settings.startPage = $0 }
                )) {
                    ForEach(AppStartPage.allCases, id: \.self) { page in
                        Text(page.displayName).tag(page)
                    }
                }
                .accessibilityValue((model.settings.startPage ?? .download).displayName)
                .accessibilityIdentifier("settings.startPage")
            } footer: {
                Text("Choose where a new session starts. Returning to Illucet keeps your place. Shared links and notifications open their own pages.")
            }
            Section {
                Toggle("Check copied links automatically", isOn: automaticChecks)
                    .accessibilityIdentifier("clipboard.automatic")
                Picker("When a copied link is found", selection: preferences.behavior) {
                    ForEach(ClipboardBehavior.allCases) { Text($0.rawValue).tag($0) }
                }.disabled(!automaticChecks.wrappedValue)
                Toggle("Replace existing URL", isOn: preferences.replacesExistingURL)
                    .disabled(!automaticChecks.wrappedValue)
                    .accessibilityIdentifier("clipboard.replace")
            } header: {
                Text("When Illucet opens or returns")
            } footer: {
                Text("Flow skips clipboard checks until you return to Download. Replace existing URL also applies your choice when a different link is in the field.")
            }
            Section("iOS paste permission") { PasteSettingsButton() }
        }
        .settingsFormBackground()
        .navigationTitle("App opening & clipboard")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Allow automatic clipboard checks?", isPresented: $explainsClipboard) {
            Button("Enable checks") {
                preferences.wrappedValue.explained = true
                setAutomaticChecks(true)
            }
            Button("Keep off", role: .cancel) { }
        } message: {
            brandedText("Illucet checks for supported links when you open or return to the app. Flow waits until you return to Download.")
        }
    }

    private func setAutomaticChecks(_ enabled: Bool) {
        var value = preferences.wrappedValue
        value.enabled = enabled
        value.checkAtStartup = enabled
        preferences.wrappedValue = value
        if enabled { model.lastAutomaticClipboardChange = nil }
        else { model.clipboardSuggestion = nil }
    }
}

struct HomeQuickStartSettingsView: View {
    @EnvironmentObject private var model: IllucetAppModel
    var body: some View {
        List {
            QuickStartPresetSections()
        }
        .settingsFormBackground()
        .navigationTitle("Home Quick Start")
        .navigationBarTitleDisplayMode(.inline)

    }
}

private struct PasteSettingsButton: View {
    var body: some View {
        Button("Open iOS paste settings") {
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        }
    }
}
