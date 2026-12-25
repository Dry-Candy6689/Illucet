import AVFoundation
import Combine
import SwiftUI
import WebKit

enum WatchShortBuffer {
    /// Estimate headroom using the media actually delivered, not the Wi-Fi link rate.
    static func depth(observed: Double, indicated: Double, speed: Double, stalled: Bool,
                      buffered: Double, elapsed: Double) -> Int {
        guard !stalled, speed.isFinite, speed > 0 else { return 1 }
        let rate = max(1, speed)
        if observed.isFinite, indicated.isFinite, indicated > 0, observed > 0 {
            let ratio = observed / indicated / rate
            return ratio >= 8 ? 3 : ratio >= 4 ? 2 : 1
        }
        guard elapsed > 0, buffered.isFinite, buffered >= 2 else { return 1 }
        let ratio = buffered / elapsed / rate
        return ratio >= 6 ? 3 : ratio >= 3 ? 2 : 1
    }
}

/// Owned by one Watch window. No media or transport is written to disk.
/// Share the pending resolution when a tap replaces an inline preview.
@MainActor
final class WatchPlaybackBuffer {
    private struct Entry {
        var value: WatchPlaybackStart
        let until: ContinuousClock.Instant
    }
    private struct Pending {
        let task: Task<WatchPlaybackStart?, Never>
        let ticket: UUID
    }
    private struct Prepared {
        let start: WatchPlaybackStart
        let player: AVPlayer
        let until: ContinuousClock.Instant
    }
    private var prepared = [String: Prepared]()
    // This slot only takes ownership of a player that was already playing.
    // Forward predictions can change without evicting the page just left.
    private var previousShort: Prepared?
    private var previousChoice: Bool?
    private var retiringShortID: String?
    private var expiry: Task<Void, Never>?
    private(set) var epoch = 0
    var preparedCount: Int { prepared.count }
    private var entries = [String: Entry]()
    private var pending = [String: Pending]()

    func recent(_ id: String, now: ContinuousClock.Instant = .now) -> WatchPlaybackStart? {
        if let prior = previousShort {
            if prior.until <= now || prior.player.status == .failed { releasePrevious() }
            else if prior.start.id == id { return prior.start }
        }
        for (key, item) in prepared where item.until <= now { release(key) }
        if let item = prepared[id] { return item.start }
        entries = entries.filter { $0.value.until > now }
        return entries[id]?.value
    }

    func discussion(_ page: WatchDetails) {
        let id = page.video.id
        if page.commentsAvailable, page.valid(for: id, expanded: false) { entries[id]?.value.summary = page }
    }

    func resolve(_ id: String, load: @escaping @MainActor () async throws -> WatchPlaybackStart) async -> WatchPlaybackStart? {
        guard !Task.isCancelled else { return nil }
        if let cached = recent(id) { return cached }
        let ticket = UUID()
        let task = pending[id]?.task ?? Task { try? await load() }
        pending[id] = Pending(task: task, ticket: ticket)
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { @MainActor [weak self] in
                // Allow the new viewer to claim a preview in the same transition.
                try? await Task.sleep(for: .milliseconds(250))
                if self?.pending[id]?.ticket == ticket { self?.discard(id) }
            }
        }
        guard pending[id]?.ticket == ticket else { return nil }
        pending[id] = nil
        guard let result, result.valid(for: id), !result.sources.isEmpty else { return nil }
        if entries.count >= 3, let oldest = entries.min(by: { $0.value.until < $1.value.until }) {
            entries[oldest.key] = nil
        }
        entries[id] = Entry(value: result, until: .now.advanced(by: .seconds(90)))
        return result
    }

    /// A single queue head or a rolling window of up to three Shorts.
    /// The second and third are muted, paused items with smaller buffer targets.
    func prepareNext(_ video: WatchVideo, resumeAt: Double, speed: Double, distance: Int = 1,
                     load: @escaping @MainActor () async throws -> WatchPlaybackStart) async {
        let id = video.id
        if let existing = prepared[id], existing.until > .now {
            if distance == 1, existing.player.status == .readyToPlay,
               existing.player.currentItem?.status == .readyToPlay {
                existing.player.currentItem?.preferredForwardBufferDuration = min(12, max(5, speed * 5))
                existing.player.preroll(atRate: Float(speed)) { _ in }
            }
            return
        }
        release(id)
        guard (1...3).contains(distance), prepared.count < 3, distance == 1 || video.identifiedShort else { return }
        let started = epoch
        guard let result = await resolve(video.id, load: load), !Task.isCancelled,
              let source = result.sources.first else { return }
        do { try await MediaAvailability.waitUntilReady(MediaAvailability.date(timestamp: source.availableAt)) }
        catch { return }
        guard !Task.isCancelled, started == epoch, prepared.count < 3, prepared[id] == nil else { return }
        let item = AVPlayerItem(asset: AVURLAsset(url: source.url, options: [AVURLAssetHTTPCookiesKey: [HTTPCookie]()]))
        let player = AVPlayer(playerItem: item)
        let presentation: YouTubePlayback.Presentation = video.identifiedShort ? .short : .movie
        presentation.configure(player, source: source)
        player.isMuted = true
        player.allowsExternalPlayback = false
        item.preferredForwardBufferDuration = distance == 1 ? min(15, max(5, speed * 5)) : 3
        let until = ContinuousClock.now.advanced(by: .seconds(900))
        prepared[id] = Prepared(start: result, player: player, until: until)
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while player.status == .unknown || item.status == .unknown {
            guard prepared[id]?.player === player else { return }
            guard !Task.isCancelled, ContinuousClock.now < deadline else { release(id); return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard prepared[id]?.player === player else { return }
        guard !Task.isCancelled, player.status == .readyToPlay, item.status == .readyToPlay else { release(id); return }
        if resumeAt > 0 && resumeAt < item.duration.seconds {
            await player.seek(to: CMTime(seconds: resumeAt, preferredTimescale: 600))
        }
        guard distance == 1, !Task.isCancelled, prepared[id]?.player === player,
              player.status == .readyToPlay else { return }
        player.preroll(atRate: Float(speed)) { _ in }
    }

    /// Sample the first clip before doing any extra work. Do not probe the
    /// network with a synthetic speed test or wait on the active player's clock.
    func shortDepth(after id: String, speed: Double, since began: ContinuousClock.Instant) async -> Int {
        guard let item = prepared[id]?.player.currentItem else { return 1 }
        for _ in 0..<10 {
            guard !Task.isCancelled, prepared[id]?.player.currentItem === item else { return 1 }
            let event = item.accessLog()?.events.last
            let seconds = item.loadedTimeRanges.first?.timeRangeValue.duration.seconds ?? 0
            let elapsed = began.duration(to: .now).components
            let depth = WatchShortBuffer.depth(observed: event?.observedBitrate ?? 0, indicated: event?.indicatedBitrate ?? 0,
                speed: speed, stalled: (event?.numberOfStalls ?? 0) > 0, buffered: seconds,
                elapsed: Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
            if depth > 1 || seconds >= 3 { return depth }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return 1
    }

    func movingToShort(_ id: String, fromPrevious previous: String?) {
        retiringShortID = previous
        if previousShort?.start.id != id { releasePrevious() }
    }

    /// Called at the end of the old page's playback task. Late cancellation
    /// from a rapid swipe must never replace the actual previous page.
    func retainShort(_ start: WatchPlaybackStart, player: AVPlayer, choice: Bool?, epoch: Int) -> Bool {
        let system = ProcessInfo.processInfo
        guard epoch == self.epoch, start.id == retiringShortID, start.valid(for: start.id),
              !system.isLowPowerModeEnabled, system.thermalState != .serious, system.thermalState != .critical,
              let source = start.sources.first,
              let item = player.currentItem, item.status == .readyToPlay, player.status == .readyToPlay,
              (item.asset as? AVURLAsset)?.url == source.url else { return false }
        retiringShortID = nil
        releasePrevious()
        player.pause()
        player.isMuted = true
        item.preferredForwardBufferDuration = 1
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = false
        previousChoice = choice
        let until = ContinuousClock.now.advanced(by: .seconds(120))
        previousShort = Prepared(start: start, player: player, until: until)
        expiry = Task { [weak self] in
            do { try await Task.sleep(until: until, clock: .continuous) } catch { return }
            self?.releasePrevious()
        }
        return true
    }

    func previousCaptions(for id: String) -> Bool? {
        previousShort?.start.id == id ? previousChoice : nil
    }

    func endShorts() {
        retiringShortID = nil
        releasePrevious()
    }

    private func releasePrevious() {
        expiry?.cancel()
        expiry = nil
        previousShort?.player.replaceCurrentItem(with: nil)
        previousShort = nil
        previousChoice = nil
    }

    func takeNext(_ id: String, source: WatchStream) -> AVPlayer? {
        let returning = previousShort?.start.id == id
        guard let prepared = returning ? previousShort : prepared[id], prepared.start.id == id,
              prepared.start.sources.first?.url == source.url, prepared.until > .now else { return nil }
        if returning {
            previousShort = nil
            releasePrevious()
        } else {
            self.prepared[id] = nil
        }
        prepared.player.cancelPendingPrerolls()
        prepared.player.currentItem?.cancelPendingSeeks()
        prepared.player.currentItem?.preferredForwardBufferDuration = 0
        entries[id] = Entry(value: prepared.start, until: .now.advanced(by: .seconds(90)))
        return prepared.player.status == .failed ? nil : prepared.player
    }

    func keepPrepared(_ ids: Set<String>) {
        for key in prepared.keys where !ids.contains(key) { release(key) }
    }

    private func release(_ id: String) {
        guard let prepared = prepared.removeValue(forKey: id) else { return }
        prepared.player.cancelPendingPrerolls()
        prepared.player.replaceCurrentItem(with: nil)
    }

    func discard(_ id: String) {
        if previousShort?.start.id == id { releasePrevious() }
        release(id)
        pending.removeValue(forKey: id)?.task.cancel()
        entries[id] = nil
    }

    func prepareVisible(_ id: String, load: @escaping @MainActor () async throws -> WatchPlaybackStart) async {
        // Low-priority work must never take ownership away from a preview or tap.
        guard pending[id] == nil, recent(id) == nil else { return }
        _ = await resolve(id, load: load)
    }

    func prioritize(_ id: String) {
        for other in pending.keys where other != id { discard(other) }
    }

    func clear() {
        epoch &+= 1
        endShorts()
        keepPrepared([])
        for item in pending.values { item.task.cancel() }
        pending.removeAll()
        entries.removeAll()
    }
}

/// One playback state for an AVPlayer stream or the embedded player.
/// The latter uses a nonpersistent cookie store and owns its controls.
@MainActor
final class YouTubePlayback: NSObject, ObservableObject, WKScriptMessageHandler, WKNavigationDelegate, UIGestureRecognizerDelegate {
    @Published private(set) var playing = false
    @Published private(set) var ready = false
    @Published private(set) var position: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var rate: Double = 1
    @Published private(set) var held = false
    @Published private(set) var error: String?
    @Published private(set) var rates = WatchTimeline.rates
    @Published private(set) var hasPlayed = false
    @Published private(set) var muted = false
    /// Nil when this player doesn't expose a selectable caption track.
    @Published private(set) var captions: Bool?
    @Published private(set) var ended = false
    @Published private(set) var native: AVPlayer?
    @Published private(set) var buffering = false
    var displayedDimensions: String? {
        guard let size = native?.currentItem?.presentationSize,
              (1...16384).contains(size.width), (1...16384).contains(size.height) else { return nil }
        return "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
    }

    static func movieSizes(_ variants: [CGSize]) -> [Int: CGSize] {
        var sizes = [Int: CGSize]()
        for size in variants where (144...8192).contains(size.width) && (144...8192).contains(size.height) {
            let edge = Int(min(size.width, size.height).rounded())
            guard edge <= 2160 else { continue }
            if let old = sizes[edge], old.width * old.height >= size.width * size.height { continue }
            sizes[edge] = size
        }
        return sizes
    }
    private var movieSizes = [Int: CGSize]()
    private var legibleGroup: AVMediaSelectionGroup?
    private var shortAudioGroup: AVMediaSelectionGroup?
    @Published private(set) var shortAudioIndex: Int?
    @Published private(set) var shortQuality: Int?
    @Published private(set) var shortMaximum: Int?
    var shortAudioTracks: [String] { shortAudioGroup?.options.map(\.displayName) ?? [] }
    var shortResolution: Int? {
        guard let size = native?.currentItem?.presentationSize else { return nil }
        let edge = min(size.width, size.height)
        return (1...16384).contains(edge) ? Int(edge.rounded()) : nil
    }

    func selectShortAudio(_ index: Int) {
        guard let item = native?.currentItem, let group = shortAudioGroup, group.options.indices.contains(index) else { return }
        item.select(group.options[index], in: group)
        shortAudioIndex = group.options.firstIndex { $0 == item.currentMediaSelection.selectedMediaOption(in: group) }
    }

    func selectShortQuality(_ cap: Int?) {
        guard let item = native?.currentItem, let maximum = shortMaximum, (144...maximum).contains(cap ?? maximum) else { return }
        shortQuality = cap
        item.preferredMaximumResolution = Presentation.short.maximumSize(cap ?? maximum)
    }
    @Published private(set) var movieHeights: [Int] = []
    @Published private(set) var movieQuality: Int?
    @Published private(set) var minimizeRequest = 0

    func selectMovieQuality(_ cap: Int?) {
        guard let maximum = movieHeights.last, movieHeights.contains(cap ?? maximum) else { return }
        movieQuality = cap
        native?.currentItem?.preferredMaximumResolution = cap.flatMap { movieSizes[$0] } ?? .zero
    }

    private var volumeObservation: AnyCancellable?
    private var trackObservation: AnyCancellable?
    private var captionPolicy = WatchCaptionPolicy(preferred: false)
    private(set) var previewSeconds = 0.0
    private var previewOutput: AVPlayerItemLegibleOutput?
    @Published private var previewText: String?
    private var timedCaptions: WatchCaptions?
    var captionLine: String? { captions == true ? (timedCaptions?.text(at: position) ?? previewText) : nil }
    private var id = ""
    private var preferredRate: Double = 1
    private var touchDownRate: Double?
    private var requestedRate: Double?
    private var rateChange: Task<Void, Never>?
    var holdRate: Double = 2
    struct SpeedNotice: Equatable {
        let locking: Bool
        let pending: Bool
        let speed: Double
        var text: String {
            let rate = WatchTimeline.speedLabel(speed)
            if pending { return locking ? "Release to lock at \(rate)" : "Release to return to \(rate)" }
            return locking ? "Locked at \(rate)" : "Unlocked · \(rate)"
        }
    }
    @Published private(set) var speedNotice: SpeedNotice?
    @Published private(set) var shortDescriptionRequest = 0
    private weak var library: WatchLibrary?
    private var short = false
    private var drag: WatchSpeedDrag?
    private var clearNotice: Task<Void, Never>?
    private weak var web: WKWebView?
    private var timeout: Task<Void, Never>?
    private var timeBeforeSeek: Date?
    private var preview = false

    func makeView(id: String, start: Double, speed: Double, hold: Double, captionsOn: Bool = false) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = false
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(self, name: "illucetPlayer")
        let view = WKWebView(frame: .zero, configuration: config)
        view.scrollView.isScrollEnabled = false
        view.isOpaque = true
        view.backgroundColor = .black
        view.navigationDelegate = self
        let press = UILongPressGestureRecognizer(target: self, action: #selector(press(_:)))
        press.minimumPressDuration = 0.35
        press.allowableMovement = 20
        press.cancelsTouchesInView = false
        press.delegate = self
        view.addGestureRecognizer(press)
        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swipeDown))
        swipe.direction = .down
        swipe.delegate = self
        swipe.cancelsTouchesInView = false
        view.addGestureRecognizer(swipe)
        web = view
        self.id = id
        preferredRate = speed
        holdRate = hold
        guard YouTubeIdentity.isVideo(id),
              let origin = Self.origin(Bundle.main.bundleIdentifier) else {
            fail("This video can’t be opened.")
            return view
        }
        let offset = start.isFinite ? Int(min(max(start, 0), 100_000_000)) : 0
        let html = """
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1">
        <meta name="referrer" content="strict-origin-when-cross-origin">
        <style>html,body,#player{margin:0;width:100%;height:100%;background:black;border:0;overflow:hidden}</style>
        </head><body><div id="player"></div>
        <script>
        let player, timer;
        const send = body => window.webkit.messageHandlers.illucetPlayer.postMessage({id:"\(id)", ...body});
        function sample(rateChanged) {
          if (!player || !player.getPlayerState) return;
          const url = player.getVideoUrl();
          const current = url && new URL(url,location.href).searchParams.get("v");
          if (current && current !== "\(id)") { player.pauseVideo(); clearInterval(timer); send({error: -1}); return; }
          send({state:player.getPlayerState(), position:player.getCurrentTime()||0,
                duration:player.getDuration()||0,rate:player.getPlaybackRate()||1,
                muted:player.isMuted(), rates:player.getAvailablePlaybackRates(), rateChanged:rateChanged === true});
        }
        function onYouTubeIframeAPIReady() {
          player = new YT.Player("player", {
            width:"100%",height:"100%",videoId:"\(id)",
            playerVars:{playsinline:1,controls:1,cc_load_policy:\(captionsOn ? 1 : 0),fs:1,autoplay:1,start:\(offset),origin:"\(origin.absoluteString)"},
            events:{
              onReady:()=>{send({ready:true});sample();timer=setInterval(sample,400)},
              onStateChange:sample,onPlaybackRateChange:()=>sample(true),onApiChange:sample,
              onError:event=>{clearInterval(timer);send({error:event.data})}
            }
          });
        }
        </script>
        <script src="https://www.youtube.com/iframe_api"></script></body></html>
        """
        view.loadHTMLString(html, baseURL: origin)
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(25)) } catch { return }
            if self?.ready == false { self?.fail("YouTube didn’t load. Check your connection and try again.") }
        }
        return view
    }

    static func origin(_ bundle: String?) -> URL? {
        guard let bundle, bundle.wholeMatch(of: /[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+/) != nil else { return nil }
        return URL(string: "https://" + bundle.lowercased())
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.webView === web, message.frameInfo.isMainFrame, message.name == "illucetPlayer",
              let body = message.body as? [String: Any], body["id"] as? String == id else { return }
        if let code = body["error"] as? Int {
            fail(code == 101 || code == 150
                 ? "The creator only allows playback on YouTube."
                 : "YouTube couldn’t play this video here (error \(code)).")
            return
        }
        if body["ready"] as? Bool == true {
            timeout?.cancel()
            ready = true
        }
        if let available = body["rates"] as? [Double] {
            let supported = available.filter { WatchTimeline.rates.contains($0) }
            if !supported.isEmpty && rates != supported { rates = supported }
        }
        guard let state = body["state"] as? Int, let seconds = body["position"] as? Double,
              let length = body["duration"] as? Double, let rate = body["rate"] as? Double,
              seconds.isFinite, length.isFinite, seconds >= 0, length >= 0, rate.isFinite, rate > 0 else { return }
        playing = state == 1
        muted = body["muted"] as? Bool ?? false
        ended = state == 0 && hasPlayed
        let firstPlay = playing && !hasPlayed
        if playing { hasPlayed = true }
        duration = length
        if timeBeforeSeek.map({ Date.now.timeIntervalSince($0) > 0.65 }) ?? true {
            position = state == 0 ? length : seconds
        }
        receiveEmbeddedRate(rate, changed: body["rateChanged"] as? Bool == true, firstPlay: firstPlay)
    }

    /// The embedded player's own speed menu can change the rate without going
    /// through chooseSpeed. Polls and echoes of a hold must leave the session alone.
    func receiveEmbeddedRate(_ rate: Double, changed: Bool, firstPlay: Bool) {
        self.rate = rate
        if firstPlay, rate != preferredRate, rates.contains(preferredRate) { setRate(preferredRate) }
        guard !held, requestedRate == nil, hasPlayed, rates.contains(rate) else { return }
        preferredRate = rate
        if changed, !firstPlay, !ended, let library, rate != library.speed(short: short) {
            library.selectSpeed(rate, short: short)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        if navigationAction.targetFrame?.isMainFrame == false { return .allow }
        guard let url = navigationAction.request.url else { return .cancel }
        if url.absoluteString == "about:blank" { return .allow }
        if let origin = Self.origin(Bundle.main.bundleIdentifier),
           url == origin || url.absoluteString == origin.absoluteString + "/" { return .allow }
        if navigationAction.navigationType == .linkActivated, url.scheme == "https",
           let host = url.host?.lowercased(), host == "youtube.com" || host.hasSuffix(".youtube.com") {
            await UIApplication.shared.open(url)
        }
        return .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        fail("Playback stopped. Reopen the video to continue.")
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // Capture before WebKit and the embedded player's own gestures run.
        if !held { touchDownRate = requestedRate ?? rate }
        return true
    }

    @objc private func swipeDown() {
        if !held { minimizeRequest += 1 }
    }

    @objc private func press(_ recognizer: UILongPressGestureRecognizer) {
        let y = recognizer.location(in: recognizer.view).y
        switch recognizer.state {
        case .began:
            if short, let view = recognizer.view, y >= view.bounds.midY {
                shortDescriptionRequest &+= 1
            } else { startHolding(at: y) }
        case .changed: moveHold(to: y)
        case .ended: finishHolding(at: y)
        case .failed, .cancelled: hold(false)
        default: break
        }
    }

    func useSession(_ library: WatchLibrary, short: Bool) {
        self.library = library
        self.short = short
    }

    func chooseSpeed(_ speed: Double) {
        guard ready, rates.contains(speed) else { return }
        hold(false)
        speedNotice = nil
        library?.selectSpeed(speed, short: short)
        setRate(speed)
    }

    func startHolding(at y: CGFloat) {
        guard ready, !held, rates.contains(holdRate) else { return }
        clearNotice?.cancel()
        speedNotice = nil
        hold(true)
        if library?.canLockSpeed == true { drag = WatchSpeedDrag(y: y) }
    }

    func moveHold(to y: CGFloat) {
        guard held, let library, drag != nil else { return }
        let wasArmed = drag?.armed
        drag?.move(to: y)
        guard wasArmed != drag?.armed else { return }
        let locking = !library.speedLocked(short: short)
        speedNotice = drag?.armed == true && library.showLockNotice
            ? SpeedNotice(locking: locking, pending: true,
                          speed: locking ? holdRate : library.baseSpeed(short: short)) : nil
    }

    func finishHolding(at y: CGFloat) {
        guard held else { return }
        moveHold(to: y)
        guard drag?.armed == true, let library, library.canLockSpeed else { hold(false); return }
        let locking = !library.speedLocked(short: short)
        if locking { library.selectSpeed(preferredRate, short: short) }
        library.setSpeedLocked(locking, short: short)
        preferredRate = library.speed(short: short)
        hold(false)
        guard library.showLockNotice else { return }
        speedNotice = SpeedNotice(locking: locking, pending: false, speed: preferredRate)
        clearNotice = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1400)) } catch { return }
            self?.speedNotice = nil
        }
    }

    func hold(_ down: Bool) {
        guard ready, down != held else { return }
        if down { preferredRate = touchDownRate ?? rate }
        else { drag = nil; speedNotice = nil }
        touchDownRate = nil
        held = down
        setRate(down ? holdRate : preferredRate)
    }

    func setRate(_ speed: Double) {
        guard rates.contains(speed) else { return }
        if !held { preferredRate = speed }
        if let native {
            if !held { native.defaultRate = Float(speed) }
            if native.rate > 0 { native.rate = Float(speed) }
            rate = speed
            return
        }
        if preview { rate = speed; return }
        rateChange?.cancel()
        requestedRate = speed
        applyRate(speed)
        // Playback-rate changes are asynchronous. The iframe may still deliver
        // its own long-press event just after recognition or release.
        rateChange = Task { [weak self] in
            for delay in [200, 400, 600] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self, requestedRate == speed else { return }
                if rate != speed { applyRate(speed) }
            }
            self?.requestedRate = nil
        }
    }

    private func applyRate(_ speed: Double) {
        web?.evaluateJavaScript("player.setPlaybackRate(\(speed))")
    }

    func playPause() {
        guard ready else { return }
        if let native {
            if playing {
                native.pause()
            } else {
                if ended { seek(0) }
                native.playImmediately(atRate: Float(rate))
            }
            updateNativeState(native)
            return
        }
        if preview { playing.toggle(); hasPlayed = true; return }
        web?.evaluateJavaScript(playing ? "player.pauseVideo()" : "player.playVideo()")
    }

    func setMuted(_ enabled: Bool) {
        guard ready, muted != enabled else { return }
        if let native { native.isMuted = enabled; muted = native.isMuted; return }
        if preview { muted = enabled; return }
        web?.evaluateJavaScript(enabled ? "player.mute();sample()" : "player.unMute();sample()")
    }

    var manualCaptions: Bool? { captionPolicy.manual }

    func configureCaptions(preferred: Bool, atZero: Bool) {
        volumeObservation = nil
        captionPolicy.preferred = preferred
        guard atZero, captionPolicy.followsVolume else {
            captionVolumeChanged(toZero: false)
            return
        }
        let session = AVAudioSession.sharedInstance()
        captionVolumeChanged(toZero: session.outputVolume == 0)
        volumeObservation = session.publisher(for: \.outputVolume, options: [.initial, .new])
            .map { $0 == 0 }.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] zero in self?.captionVolumeChanged(toZero: zero) }
    }

    func captionVolumeChanged(toZero zero: Bool) {
        captionPolicy.volumeChanged(toZero: zero)
        applyCaptions()
    }

    func setCaptions(_ enabled: Bool) {
        volumeObservation = nil
        captionPolicy.choose(enabled)
        applyCaptions()
    }

    private func applyCaptions() {
        guard ready else { return }
        let enabled = captionPolicy.enabled
        if !enabled { previewText = nil }
        if let item = native?.currentItem, let group = legibleGroup {
            // AVPlayerItem.select is asynchronous. Reading currentMediaSelection
            // here would return the old track and invert the next tap.
            let choice = item.selectCaptions(enabled, in: group)
            captions = choice != nil
        } else if timedCaptions != nil || (preview && captions != nil) {
            captions = enabled
        }
    }

    func pause() {
        hold(false)
        if let native {
            // The periodic progress sample can lag a seek or a system resume.
            native.pause()
            updateNativeState(native)
        } else if playing { playPause() }
    }

    /// Resolve the first play only while the app is in front. Returning from
    /// the background never restarts a movie the listener paused.
    static func canStartPlayback() async -> Bool {
        while UIApplication.shared.applicationState == .background {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return false }
        }
        return !Task.isCancelled
    }

    /// A restart is an explicit request to play, including from a paused
    /// preview handoff. A normal scrub must retain the user's pause state.
    func restartFromBeginning() {
        guard ready, duration > 0 else { return }
        seek(0)
        if let native {
            native.play()
            updateNativeState(native)
        } else if preview {
            playing = true
            hasPlayed = true
        } else {
            web?.evaluateJavaScript("player.playVideo()")
        }
    }

    func seek(_ seconds: Double) {
        guard ready, seconds.isFinite, duration > 0 else { return }
        position = min(duration, max(0, seconds))
        timeBeforeSeek = .now
        if let native {
            ended = false
            native.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            return
        }
        web?.evaluateJavaScript("player.seekTo(\(position),true)")
    }

    /// Only full-length movies can use external playback or continue in the background.
    enum Presentation {
        case movie, short, preview

        func maximumSize(_ resolution: Int) -> CGSize {
            let edge = CGFloat(min(resolution, self == .preview ? 480 : 1080))
            let longEdge = ceil(edge * 16 / 9)
            return self == .short ? CGSize(width: edge, height: longEdge) : CGSize(width: longEdge, height: edge)
        }

        func configure(_ player: AVPlayer, source: WatchStream) {
            guard let item = player.currentItem else { return }
            if source.hls {
                // Auto must drop the preview limit, including during a handoff.
                // A manual cap uses the real variant dimensions, never a guessed aspect ratio.
                item.preferredMaximumResolution = self == .movie ? .zero : maximumSize(source.height)
            }
            player.isMuted = self == .preview
            player.allowsExternalPlayback = self == .movie
            if self != .movie {
                item.preferredForwardBufferDuration = 6
                player.audiovisualBackgroundPlaybackPolicy = .pauses
            }
        }
    }

    /// Try the original playlist or combined movie. Return control to the caller on failure.
    func detachPreview(matching source: WatchStream) -> AVPlayer? {
        guard let player = native, ready, hasPlayed, !ended, let item = player.currentItem,
              item.status == .readyToPlay, (item.asset as? AVURLAsset)?.url == source.url,
              let previewOutput else { return nil }
        player.pause()
        item.remove(previewOutput)
        self.previewOutput = nil
        item.preferredForwardBufferDuration = 0
        player.audiovisualBackgroundPlaybackPolicy = .automatic
        native = nil
        return player
    }

    func playNative(_ source: WatchStream, start: Double, speed: Double, hold: Double,
                    presentation: Presentation = .movie, preferCaptions: Bool = false,
                    captionsAtZero: Bool = false, prepared: AVPlayer? = nil,
                    retainShort: ((AVPlayer, Bool?) -> Bool)? = nil) async {
        guard source.valid, !Task.isCancelled else { return }
        do { try await MediaAvailability.waitUntilReady(MediaAvailability.date(timestamp: source.availableAt)) }
        catch { return }
        guard await Self.canStartPlayback() else { return }
        let player: AVPlayer
        if let prepared, let asset = prepared.currentItem?.asset as? AVURLAsset, asset.url == source.url {
            player = prepared
        } else {
            let sourceAsset = AVURLAsset(url: source.url, options: [AVURLAssetHTTPCookiesKey: [HTTPCookie]()])
            player = AVPlayer(playerItem: AVPlayerItem(asset: sourceAsset))
        }
        guard let item = player.currentItem, let asset = item.asset as? AVURLAsset else { return }
        player.defaultRate = Float(speed)
        player.actionAtItemEnd = .pause
        presentation.configure(player, source: source)
        configureCaptions(preferred: preferCaptions, atZero: captionsAtZero)
        if presentation == .preview {
            // Render HLS and sidecar captions with the same compact feed style.
            let output = AVPlayerItemLegibleOutput()
            output.suppressesPlayerRendering = true
            output.setDelegate(self, queue: .main)
            item.add(output)
            previewOutput = output
        }
        muted = player.isMuted
        preferredRate = speed
        rate = speed
        holdRate = hold
        native = player
        buffering = true
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        var endObserver: AnyCancellable?
        var captionTask: Task<Void, Never>?
        var audioTask: Task<Void, Never>?
        var variantsTask: Task<Void, Never>?
        defer {
            endObserver?.cancel()
            captionTask?.cancel()
            audioTask?.cancel()
            variantsTask?.cancel()
            volumeObservation = nil
            trackObservation = nil
            if let previewOutput { item.remove(previewOutput) }
            previewOutput = nil
            previewText = nil
            movieHeights = []
            movieSizes = [:]
            movieQuality = nil
            // A tap may already have transferred this AVPlayer to the movie.
            if native === player {
                player.pause()
                let retained = presentation == .short && Task.isCancelled && hasPlayed &&
                    retainShort?(player, manualCaptions) == true
                if !retained { player.replaceCurrentItem(with: nil) }
                native = nil
            }
            playing = false
            ready = false
            buffering = false
            held = false
            drag = nil
            speedNotice = nil
            legibleGroup = nil
            shortAudioGroup = nil
            shortAudioIndex = nil
            shortQuality = nil
            shortMaximum = nil
            timedCaptions = nil
            captions = nil
        }
        while item.status == .unknown, !Task.isCancelled, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(30))
        }
        guard await Self.canStartPlayback(), item.status == .readyToPlay,
              item.duration.seconds.isFinite, item.duration.seconds > 0 else { return }
        duration = item.duration.seconds
        ready = true
        let initialPosition = start > 0 && start < duration ? start : 0
        let current = player.currentTime().seconds
        if prepared == nil ? initialPosition > 0 : (!current.isFinite || abs(current - initialPosition) > 0.05) {
            seek(initialPosition)
        }
        endObserver = NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak player] _ in
                guard let self, let player, native === player else { return }
                playing = false
                position = duration
                ended = true
            }
        player.play()
        let playbackDeadline = ContinuousClock.now.advanced(by: .seconds(10))
        if presentation == .movie && source.hls {
            variantsTask = Task { [weak self] in
                guard let variants = try? await asset.load(.variants), !Task.isCancelled,
                      let self, native === player else { return }
                movieSizes = Self.movieSizes(variants.compactMap { $0.videoAttributes?.presentationSize })
                movieHeights = movieSizes.keys.sorted()
            }
        }
        if presentation == .short && source.hls {
            shortMaximum = source.height
            audioTask = Task { [weak self] in
                guard let group = try? await asset.loadMediaSelectionGroup(for: .audible),
                      !Task.isCancelled, let self, native === player, group.options.count > 1 else { return }
                shortAudioGroup = group
                shortAudioIndex = group.options.firstIndex { $0 == item.currentMediaSelection.selectedMediaOption(in: group) }
            }
        }
        captionTask = Task { [weak self] in
            let group = try? await asset.loadMediaSelectionGroup(for: .legible)
            guard !Task.isCancelled, let self, native === player else { return }
            if let group, !group.options.isEmpty {
                legibleGroup = group
                trackObservation = NotificationCenter.default.publisher(for: AVPlayerItem.mediaSelectionDidChangeNotification, object: item)
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] notification in
                        guard let self, let item = notification.object as? AVPlayerItem,
                              native?.currentItem === item, let group = legibleGroup else { return }
                        let selected = item.currentMediaSelection.selectedMediaOption(in: group) != nil
                        if selected != captions { captions = selected }
                    }
                applyCaptions()
            } else if let url = source.captionURL, let track = await WatchCaptions.load(url),
                      !Task.isCancelled, native === player {
                timedCaptions = track
                captions = captionPolicy.enabled
            }
        }
        var lastSample = player.currentTime().seconds
        while !Task.isCancelled, native === player, item.status == .readyToPlay, player.status != .failed {
            updateNativeState(player)
            if presentation == .preview {
                // Only count time advanced by playback, not a resume position or a scrub.
                let sample = player.currentTime().seconds
                let delta = sample - lastSample
                if player.timeControlStatus == .playing, delta > 0, delta < 1,
                   timeBeforeSeek.map({ Date.now.timeIntervalSince($0) > 0.45 }) ?? true {
                    previewSeconds += delta
                }
                lastSample = sample
            }
            if !hasPlayed, buffering, ContinuousClock.now > playbackDeadline { break }
            try? await Task.sleep(for: .milliseconds(hasPlayed ? 200 : 30))
        }
    }

    private func updateNativeState(_ player: AVPlayer) {
        let active = player.timeControlStatus == .playing
        let waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        if buffering != waiting { buffering = waiting }
        if playing != (active || waiting) { playing = active || waiting }
        if active && !hasPlayed { hasPlayed = true }
        let current = player.currentTime().seconds
        if !ended, current.isFinite, current >= 0, abs(position - current) > 0.04,
           timeBeforeSeek.map({ Date.now.timeIntervalSince($0) > 0.45 }) ?? true {
            position = min(current, duration)
        }
    }

    func resetForPlayerChange() {
        pause()
        if let web { detach(web) }
        error = nil
        ready = false
        playing = false
        ended = false
        hasPlayed = false
        rates = WatchTimeline.rates
    }

    func detach(_ view: WKWebView) {
        view.pauseAllMediaPlayback(completionHandler: nil)
        view.configuration.userContentController.removeScriptMessageHandler(forName: "illucetPlayer")
        view.navigationDelegate = nil
        view.stopLoading()
        if view === web {
            web = nil
            timeout?.cancel()
            rateChange?.cancel()
            requestedRate = nil
        }
    }

    private func fail(_ text: String) {
        timeout?.cancel()
        rateChange?.cancel()
        error = text
        ready = false
        playing = false
    }

    #if DEBUG
    func showFixture(duration: Double, start: Double, speed: Double, hold: Double,
                     muted: Bool = false, captions: Bool? = nil) {
        preview = true
        ready = true
        self.muted = muted
        self.captions = captions
        if let captions { configureCaptions(preferred: captions, atZero: false) }
        movieHeights = [360, 720, 1080]
        self.duration = duration
        position = start
        rate = speed
        holdRate = hold
        preferredRate = speed
    }
    #endif
}

extension YouTubePlayback: @preconcurrency AVPlayerItemLegibleOutputPushDelegate {
    func legibleOutput(_ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings strings: [NSAttributedString],
                       nativeSampleBuffers nativeSamples: [Any], forItemTime itemTime: CMTime) {
        guard previewOutput === output else { return }
        let text = strings.map(\.string).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        previewText = text.isEmpty ? nil : String(text.prefix(320))
    }
}

struct YouTubePlayer: UIViewRepresentable {
    let playback: YouTubePlayback
    let id: String
    let start: Double
    let speed: Double
    let hold: Double
    var captionsOn = false

    func makeCoordinator() -> YouTubePlayback { playback }
    func makeUIView(context: Context) -> WKWebView {
        playback.makeView(id: id, start: start, speed: speed, hold: hold, captionsOn: captionsOn)
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
    static func dismantleUIView(_ uiView: WKWebView, coordinator: YouTubePlayback) { coordinator.detach(uiView) }
}
