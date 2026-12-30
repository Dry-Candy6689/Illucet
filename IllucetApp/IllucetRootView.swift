import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct IllucetRootView: View {
    @Environment(\.illucetPalette) private var theme
    @EnvironmentObject private var model: IllucetAppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var keyboardVisible = false
    @State private var fullScreenMovie = false
    @State private var floatingBarHeight: CGFloat = 83
    // Only a tap in the main tab bar gives Flow a launcher to expand from.
    // A restored start page or notification has no underlying selection.
    @State private var coveredTab: AppTab?
    @State private var mountedMainTabs = false
    @State private var carryingMovie = false
    private var watchBrowser: WatchBrowser { model.watchSessions.current.browser }
    @State private var enteredFlow = false
    private var watching: Bool { model.selectedTab == .watch }
    private var usesFloatingBar: Bool { UIDevice.current.userInterfaceIdiom == .phone }
    private var visibleBarHeight: CGFloat { usesFloatingBar && !keyboardVisible ? floatingBarHeight : 0 }
    private var showingSelectionBar: Bool {
        switch model.selectedTab {
        case .queue: model.queueSelection.isActive
        case .history: model.historySelection.isActive
        default: false
        }
    }

    var body: some View {
        Group {
            if model.startupState.blocksInteraction {
                startupView
            } else {
                mainContent
            }
        }
        // The hosting screen, above TabView, owns edge gesture policy.
        .onPreferenceChange(WatchMovieExpanded.self) { fullScreenMovie = $0 }
        .defersSystemGestures(on: fullScreenMovie && model.selectedTab == .watch ? .top : [])
        .onOpenURL { model.receiveDeepLink($0) }
        .onChange(of: model.canPresentShortcutOptions) { _, available in
            if available { model.presentDeferredShortcutHandoff() }
        }
    }

    private var mainContent: some View {
        workspace
        .background {
            if !watching && !enteredFlow && !model.fixtureMode {
                FlowLaunchWarmup(browser: watchBrowser)
                    .defaultAppStorage(model.watchPreferences)
            }
        }
        .onChange(of: watching, initial: true) { _, active in
            if active { enteredFlow = true }
        }
        .modifier(UploadDropTarget(uploads: model.uploads))
        .onChange(of: model.selectedTab) { _, tab in
            if tab != .watch { coveredTab = nil }
        }
        .onChange(of: model.presentsPastePermissionTip) { _, shown in
            if shown {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { info in
            let frame = info.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
            updateKeyboard(visible: Self.keyboardCoversContent(frame))
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            updateKeyboard(visible: false)
        }
        .sheet(isPresented: $model.presentsUpload) {
            UploadPage(uploads: model.uploads)
                .modifier(UploadDropTarget(uploads: model.uploads))
                .accessibilityIdentifier("tab.upload")
        }
        .sheet(isPresented: $model.presentsMetadata) {
            if let metadata = model.analyzedMetadata {
                MetadataSheet(metadata: metadata)
                    .environmentObject(model)
            }
        }
        .sheet(item: $model.shortcutHandoff, onDismiss: model.shortcutHandoffDidDismiss) { handoff in
            ShortcutHandoffView(handoff: handoff).environmentObject(model)
        }
        .sheet(isPresented: $model.presentsConfiguration) {
            if let metadata = model.analyzedMetadata {
                DownloadConfigurationView(metadata: metadata)
                    .environmentObject(model)
            }
        }
        .sheet(isPresented: $model.presentsConfirmation) {
            if let metadata = model.analyzedMetadata {
                DownloadConfirmationView(metadata: metadata)
                    .environmentObject(model)
            }
        }
        .sheet(isPresented: $model.presentsQuickStartConfirmation) {
            if let metadata = model.analyzedMetadata {
                QuickStartConfirmationView(metadata: metadata)
                    .environmentObject(model)
            }
        }
        .sheet(isPresented: $model.presentsPlaylistBatch) {
            if model.playlistDraft != nil {
                PlaylistBatchFlowView()
                    .environmentObject(model)
            }
        }
        .sheet(isPresented: $model.presentsDownloadArchive) {
            DownloadArchiveView()
                .environmentObject(model)
        }
        .sheet(item: $model.selectedJob) { job in
            JobDetailView(job: job)
                .environmentObject(model)
        }
        .sheet(item: $model.selectedHistoryRecord) { record in
            OutputDetailView(record: record, context: .history)
                .environmentObject(model)
        }
        .sheet(
            item: pendingShareRequest,
            onDismiss: model.shareSheetDidDismiss
        ) { request in
            SystemShareSheet(request: request) { state, error in
                model.finishShare(
                    request,
                    state: state,
                    errorDescription: error
                )
            }
            .accessibilityIdentifier(
                "share.sheet.\(request.jobID.uuidString)"
            )
            .interactiveDismissDisabled()
        }
        .confirmationDialog(
            "A file with this name already exists",
            isPresented: duplicateDialogPresented,
            titleVisibility: .visible,
            presenting: model.pendingDuplicateConflict
        ) { conflict in
            Button("Replace Existing File", role: .destructive) {
                model.resolveDuplicate(
                    conflict,
                    handling: .overwrite
                )
            }
            Button("Keep Both — Add Number") {
                model.resolveDuplicate(
                    conflict,
                    handling: .addNumber
                )
            }
            Button("Keep Both — Add Video ID") {
                model.resolveDuplicate(
                    conflict,
                    handling: .addVideoID
                )
            }
            Button("Skip This Download") {
                model.resolveDuplicate(
                    conflict,
                    handling: .skip
                )
            }
            Button("Cancel Download", role: .cancel) {
                model.resolveDuplicate(
                    conflict,
                    handling: nil
                )
            }
        } message: { conflict in
            Text(
                "\(conflict.desiredURL.lastPathComponent) already exists. Choose how Illucet should handle this output."
            )
        }
        .confirmationDialog(
            "Use cellular data?",
            isPresented: networkDialogPresented,
            titleVisibility: .visible,
            presenting: model.pendingNetworkAccessRequest
        ) { request in
            Button("Continue Once") {
                model.resolveNetworkAccess(
                    request,
                    choice: .continueOnce
                )
            }
            Button("Always Allow Cellular") {
                model.resolveNetworkAccess(
                    request,
                    choice: .alwaysAllow
                )
            }
            Button("Wait for Wi-Fi") {
                model.resolveNetworkAccess(
                    request,
                    choice: .waitForWiFi
                )
            }
            Button("Cancel Download", role: .destructive) {
                model.resolveNetworkAccess(
                    request,
                    choice: .cancel
                )
            }
        } message: { request in
            Text(
                "\(request.title) is ready to transfer over cellular. Choose whether this job may continue."
            )
        }
        .appAlertPresenter(model: model)
        .overlay {
            if model.presentsPastePermissionTip {
                FirstPasteTipView()
                    .environmentObject(model)
            }
        }
    }

    private var workspace: some View {
        ZStack {
            // A direct Flow launch needs no hidden Download view. Once visited,
            // keep the tabs mounted to preserve navigation and unfinished edits.
            if !watching || mountedMainTabs {
                mainTabs
                    .onAppear { mountedMainTabs = true }
                    .allowsHitTesting(!watching)
                    .accessibilityHidden(watching)
                    .scaleEffect(watching && !reduceMotion ? 0.96 : 1)
                    .opacity(watching ? 0 : 1)
            }
            if watching || carryingMovie {
                WatchView(account: model.watchAccount, browser: watchBrowser, carryingMovie: $carryingMovie,
                          launcherTab: coveredTab)
                    .environmentObject(model.watchLibrary)
                    .id(ObjectIdentifier(model.watchSessions.current))
                    .environmentObject(model.watchBreaks)
                    .defaultAppStorage(model.watchPreferences)
                    .environment(\.illucetFloatingBarHeight, keyboardVisible ? 0 : floatingBarHeight)
                    .contentMargins(.bottom, keyboardVisible ? nil : floatingBarHeight)
                    .environment(\.symbolVariants, .none)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("tab.watch")
                    .zIndex(1)
                    .transition(reduceMotion ? .opacity : WatchView.workspaceTransition)
            }
        }
        .background(theme.background.ignoresSafeArea())
        .animation(reduceMotion ? .easeOut(duration: 0.14) : .smooth(duration: watching ? 0.35 : 0.28), value: watching)
    }

    // Folding or rotating can post a show notification with no keyboard.
    static func keyboardCoversContent(_ frame: CGRect?) -> Bool {
        guard let frame else { return false }
        return !frame.isEmpty && !frame.isInfinite
    }

    private func updateKeyboard(visible: Bool) {
        guard visible != keyboardVisible else { return }
        keyboardVisible = visible
    }

    private func selectWorkspace(_ tab: AppTab) {
        if tab == .watch && !watching { coveredTab = model.selectedTab.root }
        model.selectTab(tab)
    }

    private var mainTabs: some View {
        // Watch presents above the adaptive shell, so its own bar also
        // replaces an expanded iPad sidebar. Keep the other tabs mounted.
        TabView(selection: Binding(get: { watching ? (coveredTab ?? .download) : model.selectedTab.root }, set: selectWorkspace)) {
            if !usesFloatingBar {
                Tab(value: AppTab.watch) {
                    IllucetBackground()
                } label: {
                    Label {
                        Text("Open **Flow**")
                    } icon: {
                        Image(systemName: AppTab.watch.systemImage)
                    }
                }
            }
            Tab("Download", systemImage: AppTab.download.systemImage, value: AppTab.download) {
                DownloadView()
                    .toolbar(usesFloatingBar ? .hidden : .automatic, for: .tabBar)
                    .accessibilityIdentifier("tab.download")
            }
            .badge(model.queueTabBadge.map { Text($0.nativeText) })
            Tab("History", systemImage: AppTab.history.systemImage, value: AppTab.history) {
                HistoryView()
                    .toolbar(usesFloatingBar ? .hidden : .automatic, for: .tabBar)
                    .accessibilityIdentifier("tab.history")
            }
            Tab("Settings", systemImage: AppTab.settings.systemImage, value: AppTab.settings) {
                SettingsView()
                    .toolbar(usesFloatingBar ? .hidden : .automatic, for: .tabBar)
                    .accessibilityIdentifier("tab.settings")
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        // Let rows scroll behind the material. In selection mode the inline
        // actions reserve the bar's space through their own safe area inset.
        .contentMargins(.bottom, visibleBarHeight > 0 && !showingSelectionBar ? visibleBarHeight : nil)
        .environment(\.illucetFloatingBarHeight, visibleBarHeight)
        .environment(\.symbolVariants, .none)
        .toolbar(usesFloatingBar ? .hidden : .automatic, for: .tabBar)
        .overlay(alignment: .bottom) { floatingBar }
        .background(theme.background)
    }

    @ViewBuilder
    private var floatingBar: some View {
        if usesFloatingBar && !keyboardVisible && !watching {
            IllucetFloatingTabBar(items: AppTab.navigation, selected: model.selectedTab.root, prominent: .download,
                                  badge: model.queueTabBadge, select: selectWorkspace)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { floatingBarHeight = $0 }
        }
    }

    private var startupView: some View {
        ZStack {
            IllucetBackground()
            if let error = model.startupState.recoveryError {
                ScrollView {
                    EmptyStateView(
                        systemImage: "externaldrive.badge.exclamationmark",
                        title: "Your saved data is protected",
                        message: error.localizedDescription,
                        actionTitle: "Try Again",
                        action: model.retryStartupRecovery,
                        accessibilityPrefix: "startup.recovery"
                    )
                    .padding(.vertical, 32)
                }
                .defaultScrollAnchor(.center)
                .accessibilityIdentifier("app.recovery")
            } else {
                GeometryReader { geometry in
                    Image("IllucetLaunchBrand")
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                }
                .background(Color("LaunchBackground"))
                .ignoresSafeArea()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Opening Illucet")
                .accessibilityIdentifier("app.loading")
            }
        }
    }

    private var duplicateDialogPresented: Binding<Bool> {
        let requestID = model.pendingDuplicateConflict?.id
        return Binding(
            get: { model.pendingDuplicateConflict != nil },
            set: { presented in
                if !presented {
                    model.duplicateDialogDidDismiss(
                        requestID: requestID
                    )
                }
            }
        )
    }

    private var pendingShareRequest: Binding<SharePresentationRequest?> {
        Binding(
            get: { model.pendingShareRequest },
            set: { _ in }
        )
    }

    private var networkDialogPresented: Binding<Bool> {
        let requestID = model.pendingNetworkAccessRequest?.id
        return Binding(
            get: { model.pendingNetworkAccessRequest != nil },
            set: { presented in
                if !presented {
                    model.networkDialogDidDismiss(
                        requestID: requestID
                    )
                }
            }
        )
    }
}

private struct FilesFolderImporterModifier: ViewModifier {
    @ObservedObject var model: IllucetAppModel
    let source: FilesFolderPickerSource

    func body(content: Content) -> some View {
        folderPicker(content: content)
            .alert(
                aliasEditorTitle,
                isPresented: aliasEditorPresented
            ) {
                TextField("Folder alias", text: aliasDraft)
                    .accessibilityIdentifier("storage.filesFolderAliasField")
                Button(aliasSaveTitle) {
                    model.saveFilesFolderAlias()
                }
                Button(aliasCancelTitle, role: .cancel) {
                    model.cancelFilesFolderAliasEditing()
                }
            } message: {
                Text(aliasEditorMessage)
            }
    }

    @ViewBuilder
    private func folderPicker(content: Content) -> some View {
        if model.usesDeterministicFolderPicker {
            content.confirmationDialog(
                "Choose a Files folder",
                isPresented: isPresented,
                titleVisibility: .visible
            ) {
                if model.usesDocumentsFolderPickerFixture {
                    Button("Use Documents Folder") {
                        model.chooseFixtureDocumentsFolder()
                    }
                    Button("Use Different Folder") {
                        model.chooseFixtureAlternateFilesFolder()
                    }
                } else {
                    Button("Use Test Folder") {
                        model.chooseFixtureFilesFolder()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                brandedText("Select or reselect the folder Illucet may write to.")
            }
        } else {
            content.fileImporter(
                isPresented: isPresented,
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case let .success(URLs):
                    if let URL = URLs.first {
                        model.chooseFilesFolder(URL)
                    }
                case let .failure(error):
                    model.alert = .error(error)
                }
            }
        }
    }

    private var aliasEditorTitle: String {
        switch model.filesFolderAliasEditorMode {
        case .offer: "Name this Files folder?"
        case .edit: "Rename Files folder"
        case nil: "Rename Files folder"
        }
    }

    private var aliasEditorMessage: String {
        switch model.filesFolderAliasEditorMode {
        case .offer:
            "The provider resolved this location as Documents. You can assign a display-only alias such as VLC."
        case .edit, nil:
            "This name changes presentation only. Folder access and the saved destination stay unchanged."
        }
    }

    private var aliasSaveTitle: String {
        model.filesFolderAliasEditorMode == .offer ? "Save alias" : "Save"
    }

    private var aliasCancelTitle: String {
        model.filesFolderAliasEditorMode == .offer
            ? "Keep Documents"
            : "Cancel"
    }

    private var aliasEditorPresented: Binding<Bool> {
        Binding(
            get: { model.filesFolderAliasEditorMode != nil },
            set: { presented in
                if !presented {
                    Task { @MainActor in
                        await Task.yield()
                        model.cancelFilesFolderAliasEditing()
                    }
                }
            }
        )
    }

    private var aliasDraft: Binding<String> {
        Binding(
            get: { model.filesFolderAliasDraft },
            set: { model.updateFilesFolderAliasDraft($0) }
        )
    }

    private var isPresented: Binding<Bool> {
        Binding(
            get: { model.filesFolderPickerSource == source },
            set: { presented in
                if presented {
                    model.requestFilesFolderPicker(from: source)
                } else {
                    model.dismissFilesFolderPicker(from: source)
                }
            }
        )
    }
}

private struct AppAlertPresenterModifier: ViewModifier {
    @ObservedObject var model: IllucetAppModel

    func body(content: Content) -> some View {
        content.alert(item: $model.alert) { alert in
            Alert(
                title: brandedText(alert.title, font: .headline),
                message: brandedText(alert.message, font: .body),
                dismissButton: .default(Text("OK"))
            )
        }
    }
}

private struct UnusedSpaceKeyboardDismissalModifier: ViewModifier {
    let identifier: String
    let isFocused: Bool
    let dismiss: () -> Void

    func body(content: Content) -> some View {
        content
            .scrollDismissesKeyboard(.interactively)
            .background {
                KeyboardDismissalObserver(isFocused: isFocused, dismiss: dismiss)
                    .accessibilityHidden(true)
            }
            // Exposing a transparent background as a separate accessibility
            // element breaks descendant hit testing after rotation on iOS 27.
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(identifier)
    }
}

/// Observe taps without participating in SwiftUI's control gesture arbitration.
/// In particular, a Form Section's simultaneous TapGesture can swallow a menu.
private struct KeyboardDismissalObserver: UIViewRepresentable {
    let isFocused: Bool
    let dismiss: () -> Void

    func makeUIView(context: Context) -> ObserverView { ObserverView() }
    func updateUIView(_ view: ObserverView, context: Context) {
        view.isObserving = isFocused
        view.dismissKeyboard = dismiss
    }
    static func dismantleUIView(_ view: ObserverView, coordinator: ()) { view.detach() }

    final class ObserverView: UIView, UIGestureRecognizerDelegate {
        var isObserving = false
        var dismissKeyboard: (() -> Void)?
        private weak var observedWindow: UIWindow?
        private lazy var tap = UITapGestureRecognizer(target: self, action: #selector(tapped))

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard let window else { return }
            isUserInteractionEnabled = false
            tap.cancelsTouchesInView = false
            tap.delaysTouchesBegan = false
            tap.delaysTouchesEnded = false
            tap.delegate = self
            window.addGestureRecognizer(tap)
            observedWindow = window
        }
        func detach() {
            observedWindow?.removeGestureRecognizer(tap)
            observedWindow = nil
        }
        @objc private func tapped() {
            // Let the tapped control finish handling this event before focus
            // changes resize the form or bring the floating tab bar back.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isObserving else { return }
                self.dismissKeyboard?()
            }
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard isObserving, window != nil, bounds.contains(touch.location(in: self)) else { return false }
            var target = touch.view
            while let view = target {
                if view is UITextField || view is UITextView { return false }
                target = view.superview
            }
            return true
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
    }
}

extension View {
    func appAlertPresenter(model: IllucetAppModel) -> some View {
        modifier(AppAlertPresenterModifier(model: model))
    }

    func filesFolderImporter(
        model: IllucetAppModel,
        source: FilesFolderPickerSource
    ) -> some View {
        modifier(FilesFolderImporterModifier(model: model, source: source))
    }

    func dismissesKeyboardFromUnusedSpace(
        identifier: String,
        isFocused: Bool,
        dismiss: @escaping () -> Void
    ) -> some View {
        modifier(
            UnusedSpaceKeyboardDismissalModifier(
                identifier: identifier,
                isFocused: isFocused,
                dismiss: dismiss
            )
        )
    }
}
