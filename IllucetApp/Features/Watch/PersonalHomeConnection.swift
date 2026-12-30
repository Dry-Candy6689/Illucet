import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct PersonalSignInGuide: View {
    @State private var expanded = false

    var body: some View {
        Section {
            DisclosureGroup("What each sign-in adds", isExpanded: $expanded) {
                guide("Guest", "Search public videos. Flow learns what you like on this device.")
                guide("Google", "Flow uses your subscriptions and shows your playlists. Allow actions to like, comment, subscribe and edit playlists.")
                guide("YouTubeKit", "Get your YouTube Home feed, Shorts and subscriptions. Search with your account and pick up where you left off in Flow or YouTube.")
                guide("Both", "YouTubeKit picks Home and Shorts. Google handles your channel list, playlists and actions. If the channels match, YouTubeKit loads your Subscriptions feed.")
            }
            .accessibilityIdentifier("watch.signInGuide")
        }
    }

    private func guide(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.bold())
            Text(detail).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct PersonalHomeConnection: View {
    @EnvironmentObject private var model: IllucetAppModel
    @Environment(\.flowHasPlayer) private var flowHasPlayer
    @State private var importing = false
    @State private var confirmImport = false
    @State private var connecting: Task<Void, Never>?
    @State private var failure: String?
    @State private var confirmDisconnect = false

    private var home: YouTubeHome { model.youtubeHome }

    var body: some View {
        Section {
            if home.connection != nil {
                Label(home.identity?.handle ?? home.identity?.channel.title ?? "YouTube recommendations",
                      systemImage: "checkmark.circle.fill")
                    .accessibilityIdentifier("watch.youtubeHomeConnected")
                if let channel = model.watchAccount.channel, let feed = home.identity, channel.id != feed.channel.id {
                    Text("Different channels connected. \(feed.channel.title) supplies recommendations and any enabled sync or search. Subscriptions, actions and playlists use \(channel.title).")
                        .font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("watch.differentChannels")
                }
                Toggle("Search with my YouTube account", isOn: Binding(
                    get: { home.searchConnection != nil },
                    set: { enabled in
                        do { try home.usePersonalSearch(enabled); failure = nil }
                        catch { failure = error.localizedDescription }
                    }))
                    .accessibilityIdentifier("watch.youtubeHomeSearch")
                Text("YouTube can personalize results and save your searches. Suggestions and filtered searches always use guest mode.")
                    .font(.footnote).foregroundStyle(.secondary)
                PersonalHistoryControl(home: home)
            } else {
                NavigationLink {
                    HomeSignIn(home: home)
                } label: {
                    Label("Sign in with YouTubeKit", systemImage: "play.rectangle")
                }.accessibilityIdentifier("watch.youtubeHomeSignIn")
                Button("Import my YouTube cookies", systemImage: "doc") {
                    if flowHasPlayer && model.watchAccount.channel == nil { confirmImport = true }
                    else { importing = true }
                }
                    .accessibilityIdentifier("watch.youtubeHomeImport")
            }
            if home.stored {
                Button("Disconnect YouTubeKit", role: .destructive) { confirmDisconnect = true }
                    .accessibilityIdentifier("watch.youtubeHomeDisconnect")
            }
            if let failure = failure ?? home.problem?.localizedDescription {
                Text(failure).foregroundStyle(.secondary).font(.footnote)
            }
            if connecting != nil { ProgressView("Checking YouTube Home…") }
        } header: { Text("YouTubeKit · Optional") } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if home.connection == nil {
                    Text("By default, YouTube can save your searches and watch progress. You can turn either off here after signing in.")
                }
                Text("YouTubeKit is unofficial. Illucet saves your session in this device’s Keychain. Keep cookie files private. Anyone with a copy can use your account.")
            }
        }
        .disabled(connecting != nil)
        .confirmationDialog("Connect a YouTube channel?", isPresented: $confirmImport, titleVisibility: .visible) {
            Button("Continue") { importing = true }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Switching from Guest closes your current video. Guest history stays separate.") }
        .confirmationDialog("Disconnect YouTubeKit?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("Disconnect YouTubeKit", role: .destructive) {
                do { try home.disconnect(); failure = nil }
                catch { failure = error.localizedDescription }
            }
        } message: {
            Text((flowHasPlayer && model.watchAccount.channel == nil ? "Returning to Guest closes this video. " : "") +
                 "Home will use Flow’s recommendations. Google access and Upload won’t change.")
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .data]) { result in
            guard case .success(let url) = result else { return }
            failure = nil
            connecting = Task {
                defer { connecting = nil }
                do {
                    let values = try CookieFileImport.read(url, site: .youtube)
                    try await home.connect(values)
                } catch is CancellationError { }
                catch let error as YouTubeHome.Failure { failure = error.localizedDescription }
                catch { failure = "Choose a current Netscape cookie file from your YouTube account." }
            }
        }
        .onDisappear { connecting?.cancel() }
    }
}

/// A temporary browser for the explicit connection step only. Never run
/// injected JavaScript or let the Home reader observe the sign-in pages.
private struct HomeSignIn: View {
    let home: YouTubeHome
    @EnvironmentObject private var model: IllucetAppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.flowHasPlayer) private var flowHasPlayer
    @State private var confirmConnect = false
    @StateObject private var session = YouTubeSignInSession(youtubeOnly: true)
    @State private var failure: String?
    @State private var saving: Task<Void, Never>?
    @State private var help = false
    @State private var slow = false
    @State private var handoff = YouTubeSignInHandoff()

    private var handoffRevision: UInt? {
        guard !model.fixtureMode, scenePhase == .active, !help, !confirmConnect,
              saving == nil, !handoff.finished else { return nil }
        return session.handoffRevision
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                if session.loading { ProgressView().controlSize(.small) }
                Text(session.location).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("Sign-in help") { help = true }
                    .font(.subheadline).frame(minHeight: 40)
                    .disabled(saving != nil)
                    .accessibilityIdentifier("watch.signInHelp")
            }.padding(.horizontal, 16)
            if saving != nil {
                ProgressView("Checking recommendations…")
            } else if session.issue == .blockedRedirect {
                Button("Continue to YouTube") {
                    failure = nil
                    session.open()
                }
                .accessibilityIdentifier("watch.continueToYouTube")
            } else if let message = failure ?? session.issue?.message {
                Text(message).font(.subheadline).multilineTextAlignment(.center)
                    .padding(.horizontal)
            } else if handoff.openingHome && session.loading && !slow {
                Text("Finishing sign-in on YouTube…").font(.subheadline)
            } else if slow && !session.onYouTube {
                Text("Still waiting after verification? Open Sign-in help.")
                    .font(.footnote).padding(.horizontal)
            } else {
                Text(session.onYouTube ? "Signed in to YouTube? Tap Use feed." : "Finish Google’s verification. When YouTube opens, tap Use feed.")
                    .font(.subheadline).multilineTextAlignment(.center).padding(.horizontal)
            }
            Text("YouTube can save searches and watch progress. You can turn either off in Accounts.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.horizontal).padding(.bottom, 4)
            YouTubeSignInBrowser(session: session)
                .id(ObjectIdentifier(session.webView))
                .allowsHitTesting(saving == nil)
        }
        .navigationTitle("YouTubeKit").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Use feed") {
                    if flowHasPlayer && model.watchAccount.channel == nil { confirmConnect = true }
                    else { save() }
                }.disabled(saving != nil || !session.onYouTube || (handoff.openingHome && session.loading))
                    .accessibilityIdentifier("watch.useYouTubeHome")
            }
        }
        .confirmationDialog("Sign-in help", isPresented: $help, titleVisibility: .visible) {
            Button("Open YouTube") {
                failure = nil
                session.openYouTube()
            }
            Button("Restart Google sign-in") {
                failure = nil
                handoff.stop()
                session.open()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Already approved the sign-in? Open YouTube in this window to check. If Google is still waiting for verification, finish that step first.")
        }
        .confirmationDialog("Use this channel?", isPresented: $confirmConnect, titleVisibility: .visible) {
            Button("Continue") { save() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Switching from Guest closes your current video. Guest history stays separate.") }
        .onAppear { if !model.fixtureMode && session.webView.url == nil { session.open() } }
        .task(id: handoffRevision) {
            guard let revision = handoffRevision else { return }
            // Give normal redirects priority. Navigation, leaving the app for
            // an authenticator, or presenting a dialog cancels this check.
            let delay: Duration = session.issue == .blockedRedirect || (handoff.openingHome && session.onYouTube)
                ? .milliseconds(300) : .seconds(2)
            do { try await Task.sleep(for: delay) } catch { return }
            guard let progress = await session.handoffProgress(for: revision), handoffRevision == revision else { return }
            switch handoff.next(at: session.webView.url, progress: progress, blockedReturn: session.issue == .blockedRedirect) {
            case .signIn: session.open()
            case .home: session.openYouTube()
            case nil: break
            }
        }
        .task(id: session.loading) {
            slow = false
            guard session.loading else { return }
            failure = nil
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            slow = true
        }
        .onDisappear { saving?.cancel(); Task { await session.clear() } }
    }

    private func save() {
        failure = nil
        saving = Task {
            defer { saving = nil }
            do {
                guard session.onYouTube, YouTubeSignInSession.isYouTubePage(session.webView.url)
                else { throw YouTubeHome.Failure.signedOut }
                let cookies = await YouTubeSignInHandoff.youTubeCookies(in: session.webView.configuration.websiteDataStore.httpCookieStore)
                try Task.checkCancellation()
                guard session.onYouTube, YouTubeSignInSession.isYouTubePage(session.webView.url)
                else { throw YouTubeHome.Failure.signedOut }
                try await home.connect(YouTubeAccountCookie.snapshot(cookies))
                dismiss()
            } catch is CancellationError { }
            catch let error as YouTubeHome.Failure { failure = error.localizedDescription }
            catch { failure = "Finish signing in to YouTube first." }
        }
    }
}
