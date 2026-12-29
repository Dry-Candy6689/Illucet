import SwiftUI
import UIKit
import UserNotifications

final class IllucetApplicationDelegate:
    NSObject,
    UIApplicationDelegate, UNUserNotificationCenterDelegate
{
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        if session.role == .windowApplication { config.delegateClass = IllucetSceneDelegate.self }
        return config
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        notification.request.content.userInfo["flow_entry"] == nil ? [] : [.banner, .list, .sound]
    }

    // UIKit updates its restoration snapshot from this completion handler.
    // The async delegate shim can return on a background thread on iOS 27.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping @Sendable () -> Void
    ) {
        let request = response.notification.request
        let target = response.actionIdentifier == UNNotificationDefaultActionIdentifier
            ? IllucetNotificationTarget(identifier: request.identifier, userInfo: request.content.userInfo)
            : nil
        Task { @MainActor in
            defer { completionHandler() }
            await target?.open(in: IllucetApplicationServices.model)
        }
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == AppIdentity.backgroundSessionIdentifier || identifier == AppIdentity.uploadSessionIdentifier else {
            completionHandler()
            return
        }
        BackgroundSessionEventBroker.shared.register(
            sessionIdentifier: identifier,
            completion: completionHandler
        )
        if identifier == AppIdentity.uploadSessionIdentifier {
            let uploads = IllucetApplicationServices.model.uploads
            uploads.start()
            if uploads.storageBlocked {
                BackgroundSessionEventBroker.shared.finishEvents(sessionIdentifier: identifier)
            }
        }
    }
}

/// Save is always an explicit trip to Files. A shortcut never writes to a
/// default folder or interrupts an in-progress edit in the active scene.
final class IllucetSceneDelegate: NSObject, UIWindowSceneDelegate {
    static let backupType = "illucet.save-history-and-preferences"

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        if options.shortcutItem?.type == Self.backupType {
            IllucetApplicationServices.model.backupSceneID = session.persistentIdentifier
        }
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        guard shortcutItem.type == Self.backupType else { completionHandler(false); return }
        IllucetApplicationServices.model.backupSceneID = windowScene.session.persistentIdentifier
        completionHandler(true)
    }
}

enum IllucetNotificationTarget: Equatable, Sendable {
    case flow(UUID)
    case upload(UUID)
    case extractorUpdates
    case download(jobID: UUID?, requestID: UUID?)

    init(identifier: String, userInfo: [AnyHashable: Any]) {
        func id(_ key: String) -> UUID? {
            (userInfo[key] as? String).flatMap(UUID.init(uuidString:))
        }
        if let entry = id("flow_entry") {
            self = .flow(entry)
        } else if let upload = id("upload_id") {
            self = .upload(upload)
        } else if identifier.hasPrefix(JobNotificationMessage.extractorUpdatePrefix) {
            self = .extractorUpdates
        } else {
            self = .download(jobID: id("job_id"), requestID: id("request_id"))
        }
    }

    @MainActor func open(in model: IllucetAppModel) async {
        switch self {
        case .flow(let entry):
            let alerts = model.watchLibrary.alerts
            guard alerts.enabled, alerts.entries.contains(where: { $0.id == entry }) else { return }
            alerts.openInbox = true
            model.selectTab(.watch)
        case .upload(let id):
            model.uploads.focus = id
            model.presentsUpload = true
        case .extractorUpdates:
            // Selecting Settings a second time would pop its navigation stack.
            if model.selectedTab != .settings { model.selectTab(.settings) }
            model.settingsNavigationPath = [.updates]
        case .download(let jobID, let requestID):
            await model.openDownloadNotification(jobID: jobID, requestID: requestID)
        }
    }
}

@main
struct IllucetApp: App {
    @UIApplicationDelegateAdaptor(IllucetApplicationDelegate.self)
    private var applicationDelegate
    @StateObject private var model = IllucetApplicationServices.model
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            launchContent
                .preferredColorScheme(model.preferredColorScheme)
                .modifier(IllucetAppearanceModifier(settings: model.settings))
                .onAppear {
                    model.uploads.start()
                    UIDevice.current.isBatteryMonitoringEnabled = true
                    updatePowerState()
                }
                .onChange(of: model.startupState) { _, state in
                    if state == .ready { model.checkForUpdatesIfDue() }
                }
                .onChange(of: model.settings.automaticUpdateChecks) { _, _ in model.automaticUpdatePreferenceChanged() }
                .onReceive(NotificationCenter.default.publisher(for: .illucetSharedLinkReceived)) { _ in model.refreshSharedLinks() }
                .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in updatePowerState() }
                .modifier(IllucetSceneLifecycle(model: model))
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .background, !model.fixtureMode,
                  model.watchPreferences.bool(forKey: "watch.systemAlerts"),
                  !model.watchSessions.current.incognito else { return }
            Task { await model.watchLibrary.alerts.scheduleBackgroundCheck() }
        }
        .backgroundTask(.appRefresh(WatchAlerts.taskID)) {
            await Self.checkAlerts()
        }
    }

    @MainActor private static func checkAlerts() async {
        let model = IllucetApplicationServices.model
        guard !model.fixtureMode, model.watchPreferences.bool(forKey: "watch.systemAlerts"),
                  !model.watchSessions.current.incognito else { return }
        let alerts = model.watchLibrary.alerts
        await alerts.scheduleBackgroundCheck()
        await alerts.refresh(model: model, background: true)
    }

    private func updatePowerState() {
        let state = UIDevice.current.batteryState
        Task { await model.coordinator.updatePowerState(connected: state == .charging || state == .full) }
    }

    @ViewBuilder
    private var launchContent: some View {
        #if DEBUG
        if model.fixtureMode && ProcessInfo.processInfo.arguments.contains("--ui-screen=runtime-proof-inspection") {
            NavigationStack { DiagnosticsView().environmentObject(model) }
        } else if ProcessInfo.processInfo.arguments.contains("--shared-link-proof") {
            SharedLinkProofView()
        } else if ProcessInfo.processInfo.arguments.contains("--live-activity-proof") || ProcessInfo.processInfo.environment["ILLUCET_LIVE_ACTIVITY_PROOF"] == "1" {
            LiveActivityProofView()
        } else if ProcessInfo.processInfo.arguments.contains("--youtube-signin-probe") {
            YouTubeSignInProbeView(runtime: model.runtime)
        } else if IllucetLaunchRouting.usesStage0Harness(
            arguments: ProcessInfo.processInfo.arguments
        ) {
            Stage0HarnessView()
        } else {
            normalLaunchContent
        }
        #else
        normalLaunchContent
        #endif
    }

    private var normalLaunchContent: some View {
        IllucetRootView()
            .environmentObject(model)
    }
}


/// Each window reports its own scene; one inactive window cannot revoke another.
private struct IllucetSceneLifecycle: ViewModifier {
    @ObservedObject var model: IllucetAppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var sceneID = UUID()
    @State private var needsClipboardCheck = true

    func body(content: Content) -> some View {
        content
            .onAppear { report(scenePhase) }
            .task(id: scenePhase == .active && model.startupState == .ready ? model.backupSceneID : nil) {
                guard scenePhase == .active, model.startupState == .ready, let id = model.backupSceneID else { return }
                await presentBackup(in: id)
            }
            .onChange(of: scenePhase) { _, phase in report(phase) }
            .onChange(of: model.selectedTab) { old, tab in
                guard old == .watch, tab == .download, scenePhase == .active else { return }
                Task { await model.checkClipboardOnActivation() }
            }
            .onDisappear { model.sceneActivityChanged(id: sceneID, active: false) }
    }

    /// A warm launch can arrive with Flow settings already presented. Use
    /// the requested scene and present above its current sheet.
    private func presentBackup(in id: String) async {
        for _ in 0..<30 {
            guard !Task.isCancelled, model.backupSceneID == id else { return }
            if model.showingBackupShortcut { model.backupSceneID = nil; return }
            let scene = UIApplication.shared.connectedScenes.first { $0.session.persistentIdentifier == id } as? UIWindowScene
            if scene?.activationState == .foregroundActive, var host = scene?.keyWindow?.rootViewController {
                while let next = host.presentedViewController { host = next }
                if !host.isBeingDismissed && !host.isBeingPresented && host.viewIfLoaded?.window != nil {
                    model.showingBackupShortcut = true
                    model.backupSceneID = nil
                    let content = CombinedBackupView()
                        .environmentObject(model)
                        .preferredColorScheme(model.preferredColorScheme)
                        .modifier(IllucetAppearanceModifier(settings: model.settings))
                        .onDisappear { model.showingBackupShortcut = false }
                    host.present(UIHostingController(rootView: content), animated: true)
                    return
                }
            }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        model.backupSceneID = nil
        model.alert = .error(IllucetBackup.Failure.unavailable)
    }

    private func report(_ phase: ScenePhase) {
        model.sceneActivityChanged(id: sceneID, active: phase.permitsDownloadExecution)
        if phase == .background { needsClipboardCheck = true }
        if phase == .active {
            model.uploads.start()
            Task { await model.uploads.refreshProcessing() }
            Task { await model.refreshNotificationAuthorization() }
            let state = UIDevice.current.batteryState
            Task { await model.coordinator.updatePowerState(connected: state == .charging || state == .full) }
            model.refreshSharedLinks()
            if needsClipboardCheck {
                needsClipboardCheck = false
                Task { await model.checkClipboardOnActivation() }
            }
            model.checkForUpdatesIfDue()
        }
    }
}

extension ScenePhase {
    // Control Center, notification panels and system prompts leave the scene
    // foreground-inactive. Only a real background transition revokes execution.
    var permitsDownloadExecution: Bool { self != .background }
}

enum IllucetLaunchRouting {
    static func usesStage0Harness(arguments: [String]) -> Bool {
        #if DEBUG
        arguments.contains("--stage0-autorun")
        #else
        false
        #endif
    }

    static func usesUITestFixtures(arguments: [String], override: Bool? = nil) -> Bool {
        #if DEBUG
        override ?? arguments.contains("--ui-testing")
        #else
        false
        #endif
    }
}
