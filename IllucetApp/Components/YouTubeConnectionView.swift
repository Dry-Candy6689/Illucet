import SwiftUI

struct UploadConnectionView: View {
    @ObservedObject var uploads: UploadCoordinator
    var body: some View {
        YouTubeConnectionView(account: uploads.account, mayDisconnect: !uploads.busy && !uploads.storageBlocked) {
            uploads.forgetChannel()
            return uploads.jobs.isEmpty
        }
    }
}

struct YouTubeConnectionView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var account: YouTubeAuthorization
    var mayDisconnect = true
    var beforeDisconnect: () -> Bool = { true }
    var requestingActions = false
    @State private var clientID = ""
    @State private var copied = false
    @State private var message: String?
    @State private var confirm = false
    @State private var working = false
    @State private var actions = false
    private var uploading: Bool { account.purpose == .upload }
    private var bundleID: String? { Bundle.main.bundleIdentifier }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let channel = account.channel {
                        Label(channel.title, systemImage: "checkmark.circle.fill")
                        Text(channel.id).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        Button(!uploading && actions != account.allowsActions ? "Update Google access" : "Reconnect this channel") { Task { await connect() } }
                            .disabled(account.connecting || working)
                            .accessibilityIdentifier("youtube.reconnect")
                        Button("Disconnect channel", role: .destructive) { confirm = true }
                            .disabled(!mayDisconnect || working || account.connecting)
                        if !mayDisconnect { Text("Finish or cancel active uploads first.").font(.footnote) }
                    } else if account.storageFailed {
                        Text(YouTubeError.storage.localizedDescription)
                        Button("Try again") { account.reload() }
                    } else {
                        clientField
                        Button {
                            Task { await connect() }
                        } label: {
                            if account.connecting { ProgressView() }
                            else { Label("Sign in with Google", systemImage: "person.crop.circle") }
                        }
                        .accessibilityIdentifier("youtube.connect")
                        .disabled(clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || account.connecting)
                    }
                } header: { Text(uploading ? "Upload channel" : "YouTube") } footer: {
                    Text(uploading
                         ? "This sign-in is for Upload only. Illucet can upload and check videos on this channel. Sign in separately for Flow and downloads."
                         : "Sign in for subscriptions and playlists. Guest viewing needs no setup. History stays on this device.")
                }
                if !uploading && !account.storageFailed {
                    Section {
                        Toggle("Allow YouTube actions", isOn: $actions)
                            .disabled(account.connecting || working)
                            .accessibilityIdentifier("watch.allowActions")
                    } footer: {
                        Text("Allow likes, comments, subscriptions and playlist changes you request. Sign in again to change this permission.")
                    }
                }
                if let message { Section { Text(message).foregroundStyle(IllucetTheme.danger) } }
                if account.channel == nil && !account.storageFailed { instructions }
                privacy
            }
            .navigationTitle(uploading ? "YouTube Upload" : "Flow account")
            .onAppear { actions = !uploading && (requestingActions || account.allowsActions) }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(working || account.connecting) }
            }
            .confirmationDialog("Disconnect YouTube?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Disconnect", role: .destructive) { Task { await disconnect() } }
            } message: {
                Text(uploading
                     ? "This clears local uploads, including interrupted copies. Videos already on YouTube stay there. Google may revoke other grants for this account in the same project."
                     : "This clears your subscription feed. Google may revoke other grants for this account in the same project.")
            }
            .interactiveDismissDisabled(working || account.connecting)
        }
    }

    private var clientField: some View {
        TextField("iOS OAuth client ID", text: $clientID)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .accessibilityIdentifier("youtube.clientID")
    }

    private var instructions: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Text("1. Open [Personal mode](https://console.cloud.google.com/auth/overview/personal) with the Google account you’ll use here. Choose a personal project, select **iOS** and paste this app’s bundle ID.")
                if let bundleID {
                    HStack {
                        Text(verbatim: bundleID).font(.callout.monospaced()).textSelection(.enabled)
                            .accessibilityIdentifier("youtube.bundleID")
                        Spacer()
                        Button {
                            UIPasteboard.general.string = bundleID
                            copied = true
                        } label: {
                            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                                .labelStyle(.iconOnly).frame(width: 44, height: 44)
                        }
                        .buttonStyle(.borderless).accessibilityIdentifier("youtube.copyBundleID")
                        .task(id: copied) {
                            guard copied else { return }
                            try? await Task.sleep(for: .seconds(2))
                            copied = false
                        }
                    }.padding(.leading, 12).background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
                }
                Text("2. Accept the terms and continue. Copy your **client ID**. In the same project, open [YouTube Data API v3](https://console.cloud.google.com/apis/library/youtube.googleapis.com) and tap **Enable** if needed.")
                Text("3. Paste the client ID above and tap **Sign in with Google**. Only the account that created the personal project can use it.")
            }
            .font(.subheadline)
            DisclosureGroup("Using an existing project?") {
                Text("Personal mode can’t be switched to or from External or Internal. In a standard project, open [Google Auth Platform](https://console.cloud.google.com/auth/overview). Tap **Get started** if prompted and finish [Branding](https://console.cloud.google.com/auth/branding). Choose your [Audience](https://console.cloud.google.com/auth/audience) and add yourself as a test user if testing. In [Clients](https://console.cloud.google.com/auth/clients), create an **iOS** client with the bundle ID above. Then follow steps 2 and 3.")
                    .font(.subheadline)
                Text("This ID reflects the installed build. If re-signing changes it, create a matching iOS client. Flow and Upload can use the same client ID with separate sign-ins.")
                    .font(.subheadline)
            }.accessibilityIdentifier("youtube.manualSetup")
        } header: { Text("One-time setup") } footer: {
            Text("Use only the iOS client ID. Keep your client secret private.")
        }
    }

    private var privacy: some View {
        Section("Privacy") {
            Text("Sign-in opens a private system browser. Illucet keeps the refresh token in this device’s Keychain. Disconnect to remove it and request revocation at Google.")
                .font(.footnote)
            Link("Manage Google access", destination: URL(string: "https://myaccount.google.com/connections")!)
            Link("YouTube Terms of Service", destination: URL(string: "https://www.youtube.com/t/terms")!)
            Link("Google Privacy Policy", destination: URL(string: "https://policies.google.com/privacy")!)
        }
    }

    private func connect() async {
        message = nil
        do {
            try await account.connect(clientID: clientID, actions: actions)
            clientID = ""
            dismiss()
        } catch YouTubeError.canceled { return }
        catch { message = (error as? YouTubeError ?? .signIn).localizedDescription }
    }

    private func disconnect() async {
        guard mayDisconnect, beforeDisconnect() else { message = "Couldn’t clear local data. Try again."; return }
        working = true
        defer { working = false }
        do { try await account.disconnect(); dismiss() }
        catch {
            message = account.channel == nil
                ? "Disconnected on this device. Use Manage Google access to finish revoking permission."
                : YouTubeError.storage.localizedDescription
        }
    }
}
