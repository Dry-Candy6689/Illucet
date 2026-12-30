import SwiftUI

struct UploadConnectionView: View {
    @ObservedObject var uploads: UploadCoordinator
    var body: some View {
        YouTubeConnectionView(account: uploads.account, mayDisconnect: !uploads.busy && !uploads.storageBlocked) {
            uploads.forgetChannel()
            return uploads.jobs.allSatisfy { $0.usesFlowAccount == true }
        }
    }
}

/// Both the account switch and the shortcut on You close the current
/// viewer. Ask before stopping a movie, including a minimized one.
struct WatchIncognitoControl<Content: View>: View {
    @EnvironmentObject private var model: IllucetAppModel
    @Environment(\.flowHasPlayer) private var hasPlayer
    @State private var confirm = false
    @ViewBuilder let content: (Binding<Bool>) -> Content

    var body: some View {
        let sessions = model.watchSessions
        let viewer = sessions.current
        let title = viewer.incognito ? "Leave Incognito" : "Turn on Incognito"
        content(Binding(get: { viewer.incognito }, set: { requested in
            guard viewer === sessions.current, requested != viewer.incognito else { return }
            if hasPlayer { confirm = true }
            else { sessions.setIncognito(requested) }
        }))
        .alert(title + "?", isPresented: $confirm) {
            Button(title) { sessions.setIncognito(!viewer.incognito) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Switching closes the current video.")
        }
    }
}

struct YouTubeConnectionView: View {
    enum Start: String, Identifiable {
        case overview, setup = "Google sign-in setup", google = "Google account"
        case youtubeKit = "YouTubeKit", privacy = "Privacy"
        var id: Self { self }
    }

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: IllucetAppModel
    @ObservedObject var account: YouTubeAuthorization
    var mayDisconnect = true
    var beforeDisconnect: () -> Bool = { true }
    var requestingActions = false
    var startAt: Start = .overview
    @State private var showSetup = false
    @State private var choosingUploadOverride = false
    @State private var clientID = ""
    @State private var copied = false
    @State private var message: String?
    @Environment(\.flowHasPlayer) private var flowHasPlayer
    @State private var confirmProfileChange = false
    @State private var confirmReadOnly = false
    @State private var partialApproval = false
    @State private var confirm = false
    @State private var working = false
    @State private var actions = false
    @State private var initializedActions = false
    @State private var confirmAccessChange = false
    private var needsActions: Bool {
        requestingActions && !uploading && account.channel != nil && !account.allowsActions
    }
    private var uploading: Bool { account.purpose == .upload }
    private var sharedChannel: YouTubeChannel? {
        guard uploading, account.channel == nil else { return nil }
        let destination = model.uploads.publishingAccount
        return destination.purpose == .watch ? destination.channel : nil
    }
    private var changingOwner: Bool {
        !uploading && model.uploads.jobs.contains { $0.usesFlowAccount == true && $0.state.active }
    }
    private var bundleID: String? { Bundle.main.bundleIdentifier }

    var body: some View {
        NavigationStack {
            ScrollViewReader { reader in
                Form {
                    if !uploading && (incognito || account.channel != nil || feedConnected) {
                        incognitoSection
                    }
                    if !incognito { connections }
                    privacy.id(Start.privacy)
                }
                .navigationDestination(isPresented: $showSetup) { setup }
                .onAppear {
                    guard !initializedActions else { return }
                    actions = !uploading && (account.channel == nil ? requestingActions : account.allowsActions)
                    initializedActions = true
                    guard !uploading && !incognito else { return }
                    if startAt == .setup { showSetup = true }
                    else if startAt != .overview { reader.scrollTo(startAt, anchor: .top) }
                }
            }
            .navigationTitle(uploading ? "YouTube Upload" : "Flow account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.disabled(working || account.connecting)
                }
            }
            .onChange(of: account.allowsActions) { _, allowed in
                guard !account.connecting else { return }
                actions = allowed
            }
            .alert("Allow YouTube actions?", isPresented: $confirmReadOnly) {
                Button("Allow actions") { actions = true; Task { await connect() } }
                Button("Continue read-only") { Task { await connect() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("To like, comment, subscribe and edit playlists, allow actions now. Adding them later takes another Google sign-in." +
                     (flowHasPlayer && account.channel == nil ? " Switching to your channel closes this video." : ""))
            }
            .confirmationDialog("Switch to your channel?", isPresented: $confirmProfileChange, titleVisibility: .visible) {
                Button("Continue") { Task { await connect() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Changing channels closes this video. Each channel has its own local history.")
            }
            .confirmationDialog("Disconnect YouTube?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Disconnect", role: .destructive) { Task { await disconnect() } }
            } message: {
                Text(uploading
                     ? "This clears this connection’s local uploads, including interrupted copies. Videos already on YouTube stay there. Google may revoke other grants for this account in the same project."
                     : (flowHasPlayer ? "This closes your video and clears your subscription feed. " : "This clears your subscription feed. ") +
                       "Google may revoke other grants for this account in the same project.")
            }
            .alert(actions ? "Sign in to allow YouTube actions?" : "Switch to read-only access?",
                   isPresented: $confirmAccessChange) {
                Button("Sign in with Google") { Task { await connect() } }
                Button("Cancel", role: .cancel) { actions = account.allowsActions }
            } message: {
                Text("Sign in again with the same Google account to change this permission. Flow will use your saved client ID.")
            }
            .interactiveDismissDisabled(working || account.connecting)
        }
    }

    private var incognito: Bool { !uploading && model.watchSessions.current.incognito }

    private var feedConnected: Bool {
        model.youtubeHome.connection != nil
    }

    private var incognitoSection: some View {
        Section {
            WatchIncognitoControl { enabled in
                Toggle(isOn: enabled) { Label("Incognito", systemImage: "eyeglasses") }
                    .disabled(account.connecting || working)
                    .accessibilityIdentifier("watch.incognito")
            }
        } footer: {
            Text("Browse signed out. Flow won’t save searches or watch history. Saves and the queue are temporary. Downloads stay on this device.")
        }
    }

    @ViewBuilder private var connections: some View {
        if !uploading { PersonalSignInGuide() }
        Section {
            if let channel = account.channel {
                Label(channel.title, systemImage: "checkmark.circle.fill")
                Text(channel.id).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                if !uploading { actionsToggle }
                Button(needsActions ? "Sign in to allow actions" : "Reconnect this channel") {
                    if needsActions { requestActions(true) } else { beginSignIn() }
                }
                    .disabled(account.connecting || working)
                    .accessibilityIdentifier("youtube.reconnect")
                Button("Disconnect channel", role: .destructive) { confirm = true }
                    .disabled(!mayDisconnect || changingOwner || working || account.connecting)
                if !mayDisconnect { Text("Finish or cancel active uploads first.").font(.footnote) }
            } else if account.storageFailed {
                Text(YouTubeError.storage.localizedDescription)
                Button("Try again") { account.reload() }
            } else if let channel = sharedChannel, !choosingUploadOverride {
                Label(channel.title, systemImage: "checkmark.circle.fill")
                    .accessibilityIdentifier("upload.flowDestination")
                Text("Using your Flow Google account").foregroundStyle(.secondary)
                Button("Use a different channel") { choosingUploadOverride = true }
                    .accessibilityIdentifier("upload.changeDestination")
            } else {
                clientField
                if !uploading { actionsToggle }
                Button { beginSignIn() } label: {
                    if account.connecting { ProgressView() }
                    else { Label("Sign in with Google", systemImage: "person.crop.circle") }
                }
                .accessibilityIdentifier("youtube.connect")
                .disabled(clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || account.connecting)
            }
        } header: {
            HStack(spacing: 0) {
                Text(uploading ? "Upload channel" : "Google account")
                if !uploading {
                    NavigationLink { setup } label: {
                        Image(systemName: "info.circle")
                            .font(.body).foregroundStyle(.tint)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Google sign-in setup")
                    .accessibilityIdentifier("youtube.setup")
                }
            }
        } footer: {
            if uploading {
                if sharedChannel != nil {
                    if choosingUploadOverride {
                        Text("Signing in here changes the upload channel only. Flow keeps its Google account.")
                    }
                } else if account.channel != nil {
                    Text("This channel takes priority for uploads. Disconnect it to use your Flow Google account with YouTube actions enabled.")
                } else if !account.storageFailed {
                    Text("You can also use your Flow Google account by enabling YouTube actions in Flow.")
                }
            } else if !account.storageFailed {
                Text("Connect your subscriptions and playlists. Flow can use your subscriptions to help pick videos.")
            }
        }.id(Start.google)
        if let message { Section { Text(message).foregroundStyle(IllucetTheme.danger) } }
        if !uploading { PersonalHomeConnection().id(Start.youtubeKit) }
        if uploading, account.channel == nil, !account.storageFailed, sharedChannel == nil || choosingUploadOverride {
            instructions
        }
    }

    private var actionsToggle: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Allow YouTube actions", isOn: Binding(get: { actions }, set: requestActions))
                .disabled(account.connecting || working || changingOwner)
                .accessibilityIdentifier("watch.allowActions")
            Group {
                if account.channel == nil {
                    Text("Like, comment, subscribe, edit playlists and upload videos.")
                } else if partialApproval {
                    Text("Connected read-only. Google didn’t grant permission to make changes.")
                } else if account.allowsActions {
                    Text("You can like, comment, subscribe, edit playlists and upload videos.")
                } else {
                    Text("Read-only. Turning this on requires Google approval.")
                }
            }
            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var clientField: some View {
        TextField("iOS OAuth client ID", text: $clientID)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .accessibilityIdentifier("youtube.clientID")
    }

    private var setup: some View {
        Form { instructions }
            .navigationTitle(Start.setup.rawValue)
            .navigationBarTitleDisplayMode(.inline)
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
                Text("2. Copy the **iOS client ID**. In the same project, open [YouTube Data API v3](https://console.cloud.google.com/apis/library/youtube.googleapis.com) and tap **Enable** before signing in.")
                if uploading {
                    Text("3. Paste the client ID above and tap **Sign in with Google**.")
                } else {
                    Text("3. Go back and paste the client ID. Turn on **Allow YouTube actions** if you want to like, comment, subscribe or edit playlists.")
                    Text("4. Tap **Sign in with Google** and use the account that created the personal project.")
                }
            }
            .font(.subheadline)
            DisclosureGroup("Using an existing project?") {
                Text("Personal mode can’t be switched to or from External or Internal. In a standard project, open [Google Auth Platform](https://console.cloud.google.com/auth/overview). Tap **Get started** if prompted and finish [Branding](https://console.cloud.google.com/auth/branding). Choose your [Audience](https://console.cloud.google.com/auth/audience) and add yourself as a test user if testing. In [Clients](https://console.cloud.google.com/auth/clients), create an **iOS** client with the bundle ID above. Then return to step 2.")
                    .font(.subheadline)
                Text("This ID reflects the installed build. If re-signing changes it, create a matching iOS client. Upload can use Flow’s Google sign-in with YouTube actions enabled.")
                    .font(.subheadline)
            }.accessibilityIdentifier("youtube.manualSetup")
        } header: { Text("One-time setup for Google sign-in") } footer: {
            Text("The client ID identifies the app. Signing in lets you choose a channel and grant access. Keep your client secret private.")
        }
    }

    private var privacy: some View {
        Section("Privacy") {
            Text("Google sign-in opens a private system browser. Illucet keeps the refresh token in this device’s Keychain. Disconnect to remove it and request revocation at Google.")
                .font(.footnote)
            Link("Manage Google access", destination: URL(string: "https://myaccount.google.com/connections")!)
            Link("YouTube Terms of Service", destination: URL(string: "https://www.youtube.com/t/terms")!)
            Link("Google Privacy Policy", destination: URL(string: "https://policies.google.com/privacy")!)
        }
    }

    private func requestActions(_ enabled: Bool) {
        actions = enabled
        if account.channel != nil && enabled != account.allowsActions {
            confirmAccessChange = true
        }
    }

    private func beginSignIn() {
        if !uploading && !actions {
            confirmReadOnly = true
        } else if !uploading && flowHasPlayer && account.channel == nil {
            confirmProfileChange = true
        } else {
            Task { await connect() }
        }
    }

    private func connect() async {
        message = nil
        let requestedActions = actions
        do {
            try await account.connect(clientID: clientID, actions: requestedActions)
            clientID = ""
            actions = account.allowsActions
            partialApproval = requestedActions && !actions
            if !partialApproval { dismiss() }
        } catch {
            if account.channel != nil { actions = account.allowsActions }
            if error as? YouTubeError != .canceled {
                message = (error as? YouTubeError ?? .signIn).localizedDescription
            }
        }
    }

    private func disconnect() async {
        guard mayDisconnect, !changingOwner, beforeDisconnect() else { message = "Couldn’t clear local data. Try again."; return }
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
