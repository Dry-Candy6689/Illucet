import SwiftUI

/// If the initial tab is Download, get the same first page ready before the
/// first tap on Flow. Don't mount a second feed, preview or history reporter.
struct FlowLaunchWarmup: View {
    @EnvironmentObject private var model: IllucetAppModel
    @Environment(\.scenePhase) private var phase
    let browser: WatchBrowser
    @State private var path = NetworkPathSnapshot.unavailable
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var thermal = ProcessInfo.processInfo.thermalState
    @AppStorage("watch.section") private var section = WatchSection.discover
    @AppStorage("watch.topic") private var topic = ""
    @AppStorage("watch.showShorts") private var shorts = true
    @AppStorage("watch.hideFinished") private var hideFinished = true
    @AppStorage("watch.remember") private var remember = true
    @AppStorage("watch.personalized") private var personalized = true
    @AppStorage("watch.includeSubscriptions") private var includeSubscriptions = true
    @AppStorage("watch.resume") private var resume = true

    private var request: WatchBrowseRequest? {
        #if DEBUG
        // A hosted unit test owns its own runtime and live-test switches.
        // Starting a second extractor from the host's Download tab races
        // Python initialization and can turn an offline suite into a live one.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              NSClassFromString("XCTestCase") == nil else { return nil }
        #endif
        guard phase == .active, path.isUnmeteredLocalNetwork, !lowPower,
              thermal == .nominal || thermal == .fair, section == .discover || model.watchSessions.current.incognito,
              !model.watchBreaks.blocksAutoplay, WatchMemory.available > AdaptivePlaybackEngine.reserve else { return nil }
        let library = model.watchLibrary
        return .init(section: .discover, search: "", topic: library.incognito ? nil : WatchTopic(rawValue: topic), shorts: shorts,
                     personalized: !library.incognito && remember && personalized,
                     hideFinished: !library.incognito && remember && hideFinished,
                     owner: model.watchAccount.channel?.id, available: library.topics,
                     includeSubscriptions: includeSubscriptions,
                     interests: remember && personalized ? library.importedInterests : .init(),
                     homeConnection: model.youtubeHome.connection)
    }

    private func stop() {
        guard model.selectedTab != .watch else { return }
        browser.suspendBrowsing()
        browser.startupBuffer.clear()
    }

    var body: some View {
        Color.clear
            .task {
                let monitor = NetworkPathMonitorService()
                defer { withExtendedLifetime(monitor) {} }
                for await value in monitor.updates {
                    if Task.isCancelled { break }
                    path = value
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
                lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
            .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
                thermal = ProcessInfo.processInfo.thermalState
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                stop()
                WatchArtwork.loader.releaseMemory()
            }
            .onDisappear { stop() }
            .task(id: request) {
                guard let input = request else { stop(); return }
                // Keep this read alive if Flow enters while the first page is
                // still arriving. Its normal load coalesces with this one.
                let loading = browser.requestPage(input, model: model, initial: true)
                await AdaptivePlaybackEngine.prime(model.runtime)
                await loading.value
                guard !Task.isCancelled, !loading.isCancelled, request == input else { return }
                let rows = AdaptivePlaybackEngine.targets(home: browser.results(for: input), visible: [], upcoming: [], excluding: [])
                guard !rows.isEmpty else { return }
                async let posters: Void = WatchArtwork.loader.prefetch(rows, in: browser.posterWindow)
                await AdaptivePlaybackEngine.fill(Array(rows.prefix(2)), transferring: nil, buffer: browser.startupBuffer,
                                      library: model.watchLibrary, resume: remember && resume, runtime: model.runtime)
                await posters
            }
    }
}
