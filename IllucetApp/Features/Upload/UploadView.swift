import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

struct UploadPage: View {
    @ObservedObject var uploads: UploadCoordinator

    var body: some View {
        UploadView(uploads: uploads, account: uploads.publishingAccount)
    }
}

struct UploadView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: IllucetAppModel
    @Environment(\.illucetPalette) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var uploads: UploadCoordinator
    @ObservedObject var account: YouTubeAuthorization
    @State private var photo: PhotosPickerItem?
    @State private var pickingFile = false
    @State private var connection = false
    @State private var defaults = false
    @State private var removing: YouTubeUpload?

    var body: some View {
        NavigationStack {
            ZStack {
                IllucetBackground()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            if uploads.storageBlocked {
                                Text("Your uploads couldn’t be opened. Unlock this device to try again.")
                                Button("Try again") { uploads.start() }
                            }
                            accountRow
                            #if DEBUG && targetEnvironment(simulator)
                            if model.fixtureMode, let port = ProcessInfo.processInfo.environment["ILLUCET_LOOPBACK_UPLOAD"].flatMap(UInt16.init) {
                                Button("Send generated loopback movie") {
                                    Task { await uploads.simulateBackgroundUpload(port: port) }
                                }.accessibilityIdentifier("fixture.backgroundUpload")
                            }
                            #endif
                            picker
                            if !uploads.jobs.isEmpty {
                                Text("Recent uploads").font(.headline).padding(.top, 6)
                                ForEach(uploads.jobs) { job in
                                    UploadRow(job: job, sent: uploads.sent[job.id],
                                              resume: { uploads.resume(job.id) }, remove: { removing = job })
                                        .id(job.id)
                                }
                            }
                            Text("Switch apps or lock your screen once sending starts. Swiping Illucet away stops transfers. Reopen and tap Resume to continue.")
                                .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
                        }
                        .padding(.horizontal, 20).padding(.vertical, 12).illucetContentWidth()
                    }
                    .onChange(of: uploads.focus, initial: true) { _, id in
                        guard let id else { return }
                        Task { @MainActor in
                            await Task.yield()
                            proxy.scrollTo(id, anchor: .center)
                            uploads.focus = nil
                        }
                    }
                    .refreshable { await uploads.refreshProcessing() }
                }
            }
            .navigationTitle("Upload")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .accessibilityIdentifier("upload.close")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Upload settings", systemImage: "slider.horizontal.3") { defaults = true }
                        .accessibilityIdentifier("upload.defaults")
                }
            }
            .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.movie]) { result in
                switch result {
                case .success(let url): uploads.selectFile(url)
                case .failure(let error):
                    if (error as? CocoaError)?.code != .userCancelled { uploads.issue = .source }
                }
            }
            .onChange(of: photo) { _, item in
                if let item { photo = nil; uploads.selectPhoto(item) }
            }
            .sheet(isPresented: $connection) { UploadConnectionView(uploads: uploads) }
            .sheet(isPresented: $defaults) { UploadDefaultsView(uploads: uploads) }
            .sheet(item: $uploads.draft) { draft in
                UploadReview(uploads: uploads, account: account, draft: draft)
                    .interactiveDismissDisabled()
            }
            .alert("Couldn’t prepare upload", isPresented: Binding(
                get: { uploads.issue != nil && uploads.draft == nil }, set: { if !$0 { uploads.issue = nil } }
            )) { Button("OK") {} } message: { Text(uploads.issue?.localizedDescription ?? "") }
            .confirmationDialog(removing?.state.active == true ? "Cancel upload?" : "Remove from Illucet?",
                                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                                titleVisibility: .visible, presenting: removing) { job in
                Button(job.state.active ? "Cancel upload" : "Remove", role: .destructive) { uploads.remove(job.id) }
            } message: { _ in
                Text("This removes the local upload and any staged copy. Your original and any video already on YouTube stay intact.")
            }
            .task(id: uploads.jobs.filter { $0.state == .processing }.map(\.id)) {
                guard uploads.jobs.contains(where: { $0.state == .processing }) else { return }
                for delay in [5, 15, 30, 60, 120] {
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                    await uploads.refreshProcessing()
                }
            }
        }
    }

    @ViewBuilder private var accountRow: some View {
        if let channel = account.channel {
            HStack(spacing: 12) {
                Image(systemName: "person.crop.circle.badge.checkmark")
                    .font(.title).foregroundStyle(theme.foregroundAccent)
                    .frame(width: 33, height: 30).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(channel.title).font(.headline)
                    Text(account.purpose == .watch ? "Using your Flow Google account" : "Upload channel")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("upload.destination")
        } else {
            Button { connection = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "person.crop.circle").font(.title).foregroundStyle(theme.foregroundAccent)
                    Text("Connect YouTube").font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("upload.account")
        }
    }

    private var picker: some View {
        VStack(spacing: 14) {
            if uploads.importing {
                ProgressView().controlSize(.large)
                Text("Preparing video…").font(.headline)
                Button("Cancel", role: .cancel) { uploads.cancelImport() }
            } else {
                Image(systemName: "arrow.up.to.line.circle.fill")
                    .font(.system(size: 44, weight: .medium)).foregroundStyle(theme.foregroundAccent)
                VStack(spacing: 5) {
                    Text("Drop a video here").font(.system(.title2, design: .rounded, weight: .bold))
                    Text(uploads.willSendImmediately
                         ? "Picking or dropping starts your \(uploads.options.privacy.rawValue) upload."
                         : "Pick a video to review before uploading.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }.multilineTextAlignment(.center)
                let pickerLayout = typeSize >= .xxLarge
                    ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
                pickerLayout {
                    PhotosPicker(selection: $photo, matching: .videos, preferredItemEncoding: .current) {
                        Label("Photos", systemImage: "photo.on.rectangle").frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("upload.photos")
                    Button { pickingFile = true } label: {
                        Label("Files", systemImage: "folder").frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("upload.files")
                }
                .buttonStyle(PrimaryActionButtonStyle())
                .disabled(!uploads.canImport)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 185)
        .padding(18)
        .background(theme.raisedCard, in: RoundedRectangle(cornerRadius: 24))
        .overlay {
            RoundedRectangle(cornerRadius: 24)
                .strokeBorder(theme.foregroundAccent.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
        }
    }
}

private func visibilityNote(_ options: UploadOptions) -> String {
    switch options.privacy {
    case .unlisted: "Anyone with the link can watch and reshare it."
    case .everyone: "Anyone can find this video. Public uploads always require review."
    case .onlyMe: "Only you and people you invite on YouTube can watch. No link is shown."
    }
}

private struct VisibilityPicker: View {
    @Binding var options: UploadOptions
    var body: some View {
        Picker("Visibility", selection: $options.privacy) {
            ForEach(UploadPrivacy.allCases) { privacy in Text(privacy.label).tag(privacy) }
        }.pickerStyle(.segmented).accessibilityIdentifier("upload.visibility")
    }
}

struct UploadDefaultsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @EnvironmentObject private var model: IllucetAppModel
    @ObservedObject var uploads: UploadCoordinator
    @State private var denied = false
    @State private var connection = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { connection = true } label: {
                        HStack {
                            Label("Accounts", systemImage: "person.crop.circle")
                            Spacer()
                            Text(uploads.publishingAccount.channel?.title ?? "Connect YouTube")
                                .lineLimit(1).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("upload.accounts")
                }
                Section {
                    VisibilityPicker(options: $uploads.options)
                    if uploads.options.privacy == .everyone {
                        Toggle("Show share link", isOn: $uploads.options.showPublicLink)
                    }
                } header: { Text("Default visibility") } footer: { Text(visibilityNote(uploads.options)) }
                Section {
                    Toggle("Quick Upload", isOn: $uploads.quickUploadEnabled)
                        .accessibilityIdentifier("upload.quick")
                        .onChange(of: uploads.quickUploadEnabled) { _, enabled in
                            if enabled { prepareNotifications() }
                        }
                    Toggle("Made for kids", isOn: $uploads.options.madeForKids)
                    UploadCustomization(options: $uploads.options)
                } footer: {
                    Text("When connected, picking or dropping sends unlisted or private videos immediately. Illucet uses your file name as the title and leaves the description empty. Public videos always open review.")
                }
                Section {
                    Toggle("Allow cellular uploads", isOn: $uploads.options.allowCellular)
                    Toggle("Notify when away", isOn: $uploads.options.notify)
                        .onChange(of: uploads.options.notify) { _, enabled in
                            if enabled { prepareNotifications() }
                        }
                    if uploads.options.notify, denied,
                       let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        Link("Allow alerts in iOS Settings", destination: url)
                    }
                } footer: {
                    Text(denied && uploads.options.notify
                         ? "iOS notifications are disabled for Illucet. You can still check uploads in the app."
                         : "Notifications require iOS permission. YouTube can take additional time to process your video after transfer.")
                }
            }
            .task(id: phase) {
                if phase == .active, !model.fixtureMode {
                    denied = await model.notifications.authorizationStatus() == .denied
                }
            }
            .sheet(isPresented: $connection) { UploadConnectionView(uploads: uploads) }
            .navigationTitle("Upload settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func prepareNotifications() {
        guard !model.fixtureMode, uploads.options.notify else { return }
        Task {
            await uploads.requestUploadAlertsIfNeeded()
            denied = await model.notifications.authorizationStatus() == .denied
            await model.refreshNotificationAuthorization()
        }
    }
}

private struct UploadCustomization: View {
    @Binding var options: UploadOptions
    var source: UploadSource?

    var body: some View {
        NavigationLink {
            Form {
                Section {
                    LabeledContent("Quality", value: "Original")
                    if let quality = source?.quality {
                        if let dimensions = quality.dimensions { LabeledContent("Resolution", value: dimensions) }
                        if let fps = quality.frameRate {
                            LabeledContent("Frame rate", value: fps.formatted(.number.precision(.fractionLength(0...2))) + " fps")
                        }
                        LabeledContent("Dynamic range", value: quality.transfer ?? "Not specified")
                        if let primaries = quality.primaries { LabeledContent("Color primaries", value: primaries) }
                    }
                } header: { Text("Source video") } footer: {
                    Text("Illucet sends the file it receives unchanged. YouTube processes its own playback versions after upload.")
                }
                Section {
                    Picker("Category", selection: Binding(get: { options.category ?? .people }, set: { options.category = $0 })) {
                        ForEach(UploadCategory.allCases, id: \.self) { category in
                            Text(category.label).tag(category)
                        }
                    }.accessibilityIdentifier("upload.category")
                    Picker("Embedding", selection: $options.allowEmbedding) {
                        Text("YouTube default").tag(Bool?.none)
                        Text("Allow").tag(Optional(true))
                        Text("Disable").tag(Optional(false))
                    }.accessibilityIdentifier("upload.embedding")
                } header: { Text("YouTube") } footer: {
                    Text("Allow embedding for playback in other apps, including Discord. YouTube can still restrict playback. Private videos require access.")
                }
            }.navigationTitle("Customize upload").navigationBarTitleDisplayMode(.inline)
        } label: {
            LabeledContent("Customize upload", value: source?.quality?.dimensions ?? "Original")
        }.accessibilityIdentifier("upload.customize")
    }
}

private struct UploadReview: View {
    @ObservedObject var uploads: UploadCoordinator
    @ObservedObject var account: YouTubeAuthorization
    @State var draft: UploadDraft
    @State private var connecting = false
    @State private var submitting = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let channel = account.channel {
                        Label(channel.title, systemImage: "person.crop.circle")
                    } else {
                        Button("Connect YouTube") { connecting = true }
                    }
                } header: { Text("Upload channel") }
                Section {
                    TextField("Title", text: $draft.title, axis: .vertical)
                        .accessibilityIdentifier("upload.review.title")
                    TextField("Description (optional)", text: $draft.description, axis: .vertical)
                        .lineLimit(2...6)
                    LabeledContent("Video size", value: draft.source.byteCount.formatted(.byteCount(style: .file)))
                    UploadCustomization(options: $draft.options, source: draft.source)
                } footer: {
                    if !YouTubeUpload.valid(title: draft.title, description: draft.description) {
                        Text(UploadIssue.metadata.localizedDescription).foregroundStyle(IllucetTheme.danger)
                    }
                }
                Section {
                    VisibilityPicker(options: $draft.options)
                    if draft.options.privacy == .everyone {
                        Toggle("Show share link", isOn: $draft.options.showPublicLink)
                    }
                } header: { Text("Visibility") } footer: { Text(visibilityNote(draft.options)) }
                Section {
                    Toggle("Made for kids", isOn: $draft.options.madeForKids)
                    Toggle("Notify when away", isOn: $draft.options.notify)
                    Toggle("Allow cellular upload", isOn: $draft.options.allowCellular)
                }
                if let errorText { Text(errorText).foregroundStyle(IllucetTheme.danger) }
                Section {
                    Button(draft.options.privacy == .everyone ? "Publish publicly" : "Upload \(draft.options.privacy.rawValue)") {
                        guard let channel = account.channel else { return }
                        submitting = true
                        Task {
                            do { try await uploads.confirm(draft, channelID: channel.id) }
                            catch { errorText = UploadIssue(error).localizedDescription }
                            submitting = false
                        }
                    }
                    .accessibilityIdentifier("upload.submit")
                    .disabled(submitting || account.channel == nil || !YouTubeUpload.valid(title: draft.title, description: draft.description))
                } footer: {
                    Text("Only upload videos you have permission to share. By uploading you agree to the [YouTube Terms of Service](https://www.youtube.com/t/terms).")
                }
            }
            .navigationTitle("Review upload").navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if let issue = uploads.issue {
                    errorText = issue.localizedDescription
                    uploads.issue = nil
                }
            }
            .sheet(isPresented: $connecting) { YouTubeConnectionView(account: account) }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { uploads.discardDraft() }.disabled(submitting)
                }
            }
        }
    }
}

private struct UploadRow: View {
    @Environment(\.illucetPalette) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    let job: YouTubeUpload
    let sent: Int64?
    let resume: () -> Void
    let remove: () -> Void
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(job.title).font(.headline).lineLimit(2)
                    let privacy = job.returnedPrivacy ?? job.options.privacy
                    Label(privacy.label, systemImage: privacy.symbol).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(job.state.active ? "Cancel upload" : "Remove upload",
                       systemImage: job.state.active ? "xmark.circle" : "trash", action: remove)
                    .labelStyle(.iconOnly).foregroundStyle(.secondary).frame(minWidth: 44, minHeight: 44)
            }
            switch job.state {
            case .preparing:
                ProgressView("Preparing upload…")
            case .sending:
                let bytes = sent ?? job.accepted
                ProgressView(value: Double(bytes), total: Double(job.source.byteCount))
                Text(bytes == job.source.byteCount ? "Waiting for YouTube confirmation…" :
                     "\(bytes.formatted(.byteCount(style: .file))) sent of \(job.source.byteCount.formatted(.byteCount(style: .file)))")
                    .font(.caption).monospacedDigit()
            case .interrupted:
                if job.accepted > 0 {
                    Text("\(job.accepted.formatted(.byteCount(style: .file))) confirmed by YouTube").font(.caption)
                }
                Button("Resume", systemImage: "arrow.clockwise", action: resume).buttonStyle(.bordered)
            case .complete, .processing:
                Label(job.state == .processing ? "Uploaded · YouTube is processing" : "Upload complete",
                      systemImage: "checkmark.circle.fill").font(.subheadline).foregroundStyle(IllucetTheme.success)
            case .unknown:
                Label("Check YouTube Studio", systemImage: "questionmark.circle")
            case .rejected:
                Label("Video unavailable on YouTube", systemImage: "exclamationmark.triangle")
            }
            if let issue = job.issue {
                Text(issue.localizedDescription).font(.footnote).foregroundStyle(IllucetTheme.danger)
            }
            if let url = job.shareURL {
                if job.state == .complete, job.embeddable == false {
                    Label("YouTube has disabled embedding. This link can still open on YouTube.",
                          systemImage: "info.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if job.state == .processing {
                    Text("For a video preview in chat, wait for YouTube to finish processing.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Text(url.absoluteString).font(.callout).textSelection(.enabled).lineLimit(1).minimumScaleFactor(0.8)
                let actions = typeSize >= .xxLarge
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout())
                actions {
                    Button(copied ? "Copied" : "Copy link", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        UIPasteboard.general.url = url
                        copied = true
                    }.buttonStyle(.borderedProminent).tint(theme.actionFill).foregroundStyle(theme.actionText)
                        .accessibilityIdentifier("upload.copy.\(job.id)")
                    ShareLink(item: url).buttonStyle(.bordered).accessibilityIdentifier("upload.share.\(job.id)")
                }
                .task(id: copied) {
                    if copied { try? await Task.sleep(for: .seconds(2)); copied = false }
                }
            }
        }
        .illucetCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("upload.row.\(job.id)")
    }
}
