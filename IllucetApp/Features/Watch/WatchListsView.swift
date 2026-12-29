import SwiftUI

struct WatchListsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var actions: WatchActions
    @ObservedObject var account: YouTubeAuthorization
    let queue: Bool
    let adding: WatchVideo?
    let play: (WatchVideo, [WatchVideo]) -> Void

    @State private var remote = [YouTubePlaylist]()
    @State private var token: String?
    @State private var loading = false
    @State private var create = false
    @State private var title = ""
    @State private var failure: String?
    @State private var connect = false
    @State private var clear = false
    @State private var deleting: WatchPlaylist?
    @State private var writingTo: YouTubePlaylist?

    var body: some View {
        NavigationStack {
            List {
                if queue {
                    queueRows
                } else {
                    localLists
                    if !library.incognito { remoteLists }
                }
                if let failure { Text(failure).foregroundStyle(IllucetTheme.danger) }
            }
            .navigationTitle(queue ? "Play queue" : adding != nil ? "Add to playlist" : "Playlists")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .alert("New playlist in Illucet", isPresented: $create) {
                TextField("Playlist name", text: $title)
                Button("Create") {
                    if library.createPlaylist(title, adding: adding) != nil {
                        if adding != nil { finish("Added to \(title)") }
                    } else { failure = "Choose a playlist name of 1–100 characters." }
                }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Clear your local play queue?", isPresented: $clear, titleVisibility: .visible) {
                Button("Clear queue", role: .destructive) { library.clearQueue() }
            }
            .confirmationDialog("Delete this local playlist?", isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }
            ), titleVisibility: .visible, presenting: deleting) { list in
                Button("Delete \(list.name)", role: .destructive) { library.deletePlaylist(list.id) }
            } message: { _ in Text("Videos and downloads stay intact.") }
            .confirmationDialog("Update this YouTube playlist?", isPresented: Binding(
                get: { writingTo != nil }, set: { if !$0 { writingTo = nil } }
            ), titleVisibility: .visible, presenting: writingTo) { list in
                if let adding {
                    let included = library.contains(adding.id, in: .youtube(list))
                    Button(included ? "Remove from \(list.snippet.title)" : "Add to \(list.snippet.title)",
                           role: included ? .destructive : nil) {
                        choose(.youtube(list), for: adding, add: !included)
                    }
                }
            } message: { list in
                if let adding, library.contains(adding.id, in: .youtube(list)) {
                    Text("This removes the video from the playlist on YouTube.")
                } else {
                    Text("People who can view this playlist can see the video. Save will use this playlist until you unsave, choose another playlist or quit Illucet.")
                }
            }
            .sheet(isPresented: $connect) { YouTubeConnectionView(account: account, requestingActions: adding != nil) }
            .task(id: account.channel?.id) {
                remote = []; token = nil; writingTo = nil
                if !queue, account.channel != nil { await load() }
            }
            .disabled(library.engagement.saving)
            .interactiveDismissDisabled(library.engagement.saving)
        }
    }

    private var queueRows: some View {
        Section {
            if library.queue.isEmpty {
                ContentUnavailableView("Queue is empty", systemImage: "text.badge.plus",
                    description: Text("Choose Add to queue from a video’s menu."))
            }
            ForEach(library.queue) { video in
                WatchListRow(video: video) { play(video, library.queue) }
                    .swipeActions {
                        Button("Remove", role: .destructive) { library.dequeue(video) }
                        if library.queue.first?.id != video.id { Button("Play next") { library.enqueue(video, next: true) } }
                    }
            }
            if !library.queue.isEmpty {
                Button("Play queue", systemImage: "play.fill") {
                    if let first = library.queue.first { play(first, library.queue) }
                }.accessibilityIdentifier("watch.playQueue")
                Button("Clear queue", role: .destructive) { clear = true }
            }
        } footer: { Text(library.incognito ? "This queue clears when you leave Incognito or quit Illucet." :
                            "Only in Illucet. Videos leave this queue when playback starts.") }
    }

    private var localLists: some View {
        Section {
            if let adding {
                let included = library.isSaved(adding.id)
                Button(library.incognito ? "Temporary saves" : "Saved in Illucet", systemImage: included ? "checkmark.circle.fill" : "circle") {
                    choose(.saved, for: adding, add: !included)
                }
                .accessibilityIdentifier("watch.pickSaved")
            }
            Button("New playlist", systemImage: "plus") { title = ""; create = true }
                .accessibilityIdentifier("watch.newPlaylist")
            ForEach(library.playlists) { list in
                if let adding {
                    let included = list.videos.contains { $0.id == adding.id }
                    Button {
                        choose(.local(list.id), for: adding, add: !included)
                    } label: {
                        Label(list.name, systemImage: included ? "checkmark.circle.fill" : "circle")
                    }
                } else {
                    NavigationLink {
                        WatchLocalList(id: list.id, play: play)
                    } label: {
                        LabeledContent(list.name, value: String(list.videos.count))
                    }
                    .swipeActions { Button("Delete", role: .destructive) { deleting = list } }
                }
            }
        } header: { Text(library.incognito ? "In Incognito" : "On this device") }
        footer: {
            if library.incognito {
                Text("These saves and playlists clear when you leave Incognito or quit Illucet.")
            } else if adding != nil {
                Text("Save will use your choice until you unsave or quit Illucet. Hold Save to choose a different playlist.")
            }
        }
    }

    private var remoteLists: some View {
        Section {
            if let owner = account.channel {
                ForEach(remote) { list in
                    if let adding {
                        let included = library.contains(adding.id, in: .youtube(list))
                        Button {
                            if account.allowsActions { writingTo = list } else { connect = true }
                        } label: {
                            Label {
                                VStack(alignment: .leading) {
                                    Text(list.snippet.title)
                                    Text(list.subtitle).foregroundStyle(.secondary).font(.caption)
                                }
                            } icon: { Image(systemName: included ? "checkmark.circle.fill" : "circle") }
                        }.disabled(loading)
                    } else {
                        NavigationLink(list.snippet.title) {
                            YouTubeListDetail(list: list, owner: owner, account: account, play: play)
                        }
                    }
                }
                if !loading, token != nil || failure != nil { Button("Load playlists") { Task { await load() } } }
                if remote.isEmpty && !loading && failure == nil { Text("No YouTube playlists").foregroundStyle(.secondary) }
                if loading { ProgressView() }
            } else {
                Button("Connect YouTube") { connect = true }
            }
        } header: { Text(account.channel.map { "YouTube · \($0.title)" } ?? "YouTube") }
    }

    private func load() async {
        guard !loading, let owner = account.channel?.id else { return }
        loading = true; failure = nil
        defer { loading = false }
        do {
            let result = try await account.playlists(owner: owner, pageToken: token)
            var seen = Set(remote.map(\.id))
            remote += result.items.filter { seen.insert($0.id).inserted }
            token = result.nextPageToken
        } catch { if !Task.isCancelled { failure = (error as? YouTubeError ?? .unavailable).localizedDescription } }
    }

    private func choose(_ destination: WatchSaveDestination, for video: WatchVideo, add: Bool) {
        failure = nil
        Task {
            do {
                let message = try await library.setSaved(add, video: video, in: destination, account: account)
                finish(message)
            } catch {
                failure = "Couldn’t confirm this change. Check the playlist before trying again."
            }
        }
    }

    private func finish(_ text: String) {
        dismiss()
        actions.notice = text
    }
}

struct WatchLocalList: View {
    @EnvironmentObject private var library: WatchLibrary
    let id: UUID
    let play: (WatchVideo, [WatchVideo]) -> Void
    var body: some View {
        if let list = library.playlists.first(where: { $0.id == id }) {
            List {
                if list.videos.isEmpty { Text("Use a video’s menu to add it to this playlist.") }
                ForEach(list.videos) { video in
                    WatchListRow(video: video) { play(video, list.videos) }
                        .swipeActions {
                            Button("Remove", role: .destructive) { library.update(id, video: video, add: false) }
                        }
                }
            }.navigationTitle(list.name)
        }
    }
}

struct YouTubeListDetail: View {
    let list: YouTubePlaylist
    let owner: YouTubeChannel
    @ObservedObject var account: YouTubeAuthorization
    let play: (WatchVideo, [WatchVideo]) -> Void
    @State private var rows = [WatchVideo]()
    @State private var token: String?
    @State private var loading = false
    @State private var failure: String?
    var body: some View {
        List {
            ForEach(rows) { video in WatchListRow(video: video) { play(video, rows) } }
            if loading { ProgressView() }
            if let failure { Text(failure).foregroundStyle(.secondary) }
            if !loading && (token != nil || failure != nil) {
                Button(failure == nil ? "Load more" : "Try again") { Task { await load() } }
            } else if !loading && rows.isEmpty { Text("No available videos in this playlist.") }
        }
        .navigationTitle(list.snippet.title)
        .task { if rows.isEmpty { await load() } }
    }
    private func load() async {
        guard !loading else { return }
        loading = true; failure = nil
        defer { loading = false }
        do {
            let result = try await account.playlistItems(list, owner: owner.id, pageToken: token)
            rows = WatchVideo.unique(rows + result.items, showShorts: true)
            token = result.nextPageToken
        } catch { if !Task.isCancelled { failure = (error as? YouTubeError ?? .unavailable).localizedDescription } }
    }
}

struct WatchListRow: View {
    @EnvironmentObject private var model: IllucetAppModel
    let video: WatchVideo
    let play: () -> Void

    var body: some View {
        Button(action: play) {
            HStack(spacing: 12) {
                WatchArtwork(video: video, fixture: model.fixtureMode && !WatchBrowser.liveFeed)
                    .frame(width: 96, height: 54).clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 4) {
                    Text(video.title).font(.subheadline.weight(.medium)).lineLimit(2)
                    Text(video.byline).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }.buttonStyle(.plain).accessibilityIdentifier("watch.listItem.\(video.id)")
    }
}

/// A compact view of the same local queue as the full queue editor.
struct WatchQueuePanel: View {
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var actions: WatchActions
    let currentID: String
    let choose: (WatchSelection) -> Void
    @State private var collapsed = false

    var body: some View {
        let videos = library.queue.filter { $0.id != currentID }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button { actions.sheet = .queue } label: {
                    HStack {
                        Text("Queue").font(.headline)
                        Text(String(videos.count)).font(.subheadline).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption)
                    }.frame(minHeight: 44)
                }.accessibilityIdentifier("watch.manageQueue")
                Spacer()
                Button { collapsed.toggle() } label: {
                    Image(systemName: collapsed ? "chevron.down" : "chevron.up").frame(width: 44, height: 44)
                }.accessibilityLabel(collapsed ? "Expand queue" : "Collapse queue")
            }
            if !collapsed {
                ForEach(videos.prefix(3)) { item in
                    HStack(spacing: 4) {
                        WatchListRow(video: item) {
                            choose(WatchSelection(video: item, collection: videos, isQueue: true))
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        WatchMoreButton(video: item, iconSize: 17)
                    }
                }
                if videos.count > 3 { Button("Show full queue") { actions.sheet = .queue }.frame(minHeight: 44) }
            }
        }
        .buttonStyle(.plain).padding(.horizontal, 10).padding(.bottom, collapsed ? 0 : 12)
        .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 15))
        .accessibilityElement(children: .contain).accessibilityIdentifier("watch.queuePanel")
    }
}
