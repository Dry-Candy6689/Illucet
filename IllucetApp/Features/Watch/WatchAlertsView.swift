import SwiftUI
import UserNotifications

struct WatchSubscriptionsView: View {
    @Environment(\.scenePhase) private var phase
    @EnvironmentObject private var model: IllucetAppModel
    @EnvironmentObject private var navigation: WatchPresentation
    @EnvironmentObject private var library: WatchLibrary
    private var webSource: UUID? {
        model.watchAccount.channel == nil ? model.youtubeHome.connection : nil
    }
    private var rows: [WatchVideo] {
        if webSource != nil { return model.youtubeHome.directory?.channels.map(\.destination) ?? [] }
        return library.engagement.directory?.rows.map(\.target) ?? []
    }
    @State private var loading = false
    @State private var failure: String?
    private var cursor: String? { library.engagement.directory?.next }
    private var more: Bool {
        if webSource != nil { return model.youtubeHome.directory?.next != nil }
        return cursor != nil
    }
    @State private var query = ""
    @State private var generation = UUID()

    var body: some View {
        List {
            ForEach(rows.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }) { row in
                HStack(spacing: 12) {
                    Button { navigation.showChannel(row) } label: {
                        HStack(spacing: 14) {
                            WatchAvatar(avatarID: row.avatarID, source: row.channelPicture, channelID: row.id, size: 48)
                            Text(row.title).font(.headline).foregroundStyle(.primary)
                            Spacer()
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("watch.subscriptionChannel")
                    if webSource == nil { WatchSubscribeButton(video: row) }
                    else { Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true) }
                }
            }
            if loading { ProgressView().frame(maxWidth: .infinity) }
            if let failure {
                Text(failure).foregroundStyle(.secondary)
                Button("Try again") { Task { await load(reset: rows.isEmpty) } }
            } else if more && !loading {
                Button("Load more channels") { Task { await load(reset: false) } }
                    .onAppear { if query.isEmpty { Task { await load(reset: false) } } }
            } else if rows.isEmpty && !loading {
                ContentUnavailableView("No subscriptions", systemImage: "person.2")
            }
        }
        .listStyle(.plain).safeAreaPadding(.bottom, 84)
        .searchable(text: $query, prompt: "Filter loaded channels")
        .navigationTitle("Subscriptions").navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task(id: phase == .active ? webSource?.uuidString ?? library.profile : nil) {
            guard phase == .active else { return }
            if webSource != nil {
                // A first-page refresh would drop the reader's place in a
                // longer list. It can still be refreshed with a pull.
                if model.youtubeHome.directory?.hasAppendedPages != true { await load(reset: true) }
                return
            }
            if library.engagement.directory == nil || library.engagement.directoryNeedsRefresh {
                await load(reset: true)
            }
        }
        .refreshable { await load(reset: true) }
    }

    private func load(reset: Bool) async {
        guard reset || !loading && more else { return }
        let id = UUID()
        generation = id
        let session = library.engagement
        let token = reset ? nil : cursor
        failure = nil
        loading = true
        defer { if generation == id { loading = false } }
        do {
            if let source = webSource {
                try await model.youtubeHome.loadDirectory(source: source, reset: reset)
                return
            }
            guard let owner = model.watchAccount.channel?.id else { return }
            let next = try await model.watchAccount.subscribedChannels(owner: owner, pageToken: token)
            guard !Task.isCancelled, generation == id, model.watchAccount.channel?.id == owner,
                  session === library.engagement else { return }
            session.receiveChannels(next, after: token)
        } catch {
            if generation == id && !Task.isCancelled && !(error is CancellationError) {
                failure = (error as? YouTubeError ?? .unavailable).localizedDescription
            }
        }
    }
}

struct WatchBell: View {
    let alerts: WatchAlerts
    let channel: String
    let name: String
    var wide = false
    var unsubscribe: (() -> Void)?

    var body: some View {
        let current = alerts.choice(channel)
        Menu {
            if alerts.enabled {
                Section("Flow notifications") {
                    ForEach(WatchAlerts.Choice.allCases, id: \.self) { choice in
                        Button { alerts.set(choice, channel: channel, name: name) } label: {
                            Label(choice.rawValue, systemImage: current == choice ? "checkmark" : choice.icon)
                        }
                    }
                }
            }
            if let unsubscribe {
                Button("Unsubscribe", systemImage: "person.badge.minus", role: .destructive, action: unsubscribe)
            }
        } label: {
            HStack(spacing: 7) {
                if alerts.enabled {
                    Image(systemName: current == .none ? "bell.slash" : "bell.fill")
                }
                if wide || !alerts.enabled { Text("Subscribed") }
                Image(systemName: "chevron.down").font(.caption.bold())
            }
            .frame(maxWidth: wide ? .infinity : nil, minHeight: 34)
            .padding(.horizontal, 13)
            .background(.primary.opacity(0.1), in: Capsule())
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Subscribed to \(name)")
        .accessibilityValue(alerts.enabled ? current.rawValue : "Notifications off")
        .accessibilityIdentifier("watch.subscribe")
    }
}

struct WatchNotificationSettings: View {
    @EnvironmentObject private var model: IllucetAppModel
    @Bindable var alerts: WatchAlerts
    @State private var denied = false
    @State private var requesting = false
    @State private var clearInbox = false

    var body: some View {
        Form {
            Section {
                Toggle("Flow notifications", isOn: $alerts.enabled).accessibilityIdentifier("watch.alertsEnabled")
                if alerts.enabled {
                    Toggle("Also notify me on this device", isOn: Binding(
                        get: { alerts.system },
                        set: { choice in
                            denied = false
                            guard choice else { alerts.system = false; return }
                            requesting = true
                            Task {
                                let allowed = await model.notifications.requestAuthorization()
                                requesting = false
                                guard alerts.enabled else { return }
                                alerts.system = allowed
                                denied = !allowed
                            }
                        }))
                        .disabled(requesting).accessibilityIdentifier("watch.alertsSystem")
                    if denied, let settings = URL(string: UIApplication.openSettingsURLString) {
                        Link("Allow notifications in iOS Settings", destination: settings)
                    }
                }
            } footer: {
                Text(WatchSettingsSearch.notifications)
            }
            if alerts.enabled && !alerts.rules.isEmpty {
                Section("Channels") {
                    ForEach(alerts.rules) { rule in
                        HStack {
                            Text(rule.name)
                            Spacer()
                            WatchBell(alerts: alerts, channel: rule.id, name: rule.name)
                        }
                    }
                }
            }
            if !alerts.entries.isEmpty {
                Button("Clear notifications", role: .destructive) { clearInbox = true }
                    .id("Clear notifications")
                    .confirmationDialog("Clear this profile’s notifications?", isPresented: $clearInbox) {
                        Button("Clear notifications", role: .destructive) { alerts.clear() }
                    }
            }
        }
        .task {
            if alerts.system, await model.notifications.authorizationStatus() == .denied {
                alerts.system = false
                denied = true
            }
        }
        .navigationTitle("Notifications").navigationBarTitleDisplayMode(.inline)
    }
}

struct WatchInbox: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: IllucetAppModel
    let alerts: WatchAlerts
    let open: (WatchAlerts.Entry) -> Void

    var body: some View {
        NavigationStack {
            List {
                if alerts.lastCheckFailed {
                    Text("Couldn’t check every channel. Pull down to try again.").font(.footnote).foregroundStyle(.secondary)
                }
                if alerts.entries.isEmpty {
                    ContentUnavailableView("No notifications yet", systemImage: "bell",
                        description: Text("Tap the bell on a subscribed channel to follow new videos and posts."))
                } else {
                    ForEach(alerts.entries) { entry in
                        Button {
                            alerts.markRead(entry)
                            open(entry)
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                Circle().fill(entry.unread ? Color.accentColor : .clear).frame(width: 8, height: 8)
                                if let clip = entry.video {
                                    WatchArtwork(video: clip, fixture: model.fixtureMode)
                                        .frame(width: 90, height: 51).clipShape(.rect(cornerRadius: 6))
                                } else {
                                    Image(systemName: "text.bubble").font(.title2).frame(width: 52, height: 52)
                                }
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(entry.title).font(.subheadline.weight(entry.unread ? .semibold : .regular)).lineLimit(2)
                                    Text(entry.name).font(.caption).foregroundStyle(.secondary)
                                    Text(entry.date, style: .relative).font(.caption2).foregroundStyle(.secondary)
                                }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
            .listStyle(.plain)
            .refreshable { await alerts.refresh(model: model, force: true) }
            .navigationTitle("Notifications").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button("Mark all as read", systemImage: "checkmark") { alerts.markRead() }.disabled(alerts.unread == 0)
                        NavigationLink { WatchNotificationSettings(alerts: alerts) } label: {
                            Label("Settings", systemImage: "gearshape")
                        }
                    } label: { Image(systemName: "ellipsis") }
                }
            }
        }
    }
}
