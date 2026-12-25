import AVKit
import SwiftUI

struct WatchMovieExpanded: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = nextValue() || value }
}

/// The movie fills the view. Layer controls are only installed for native playback.
struct MovieLayer: UIViewRepresentable {
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var movie: AVPlayerLayer { layer as! AVPlayerLayer }
        weak var session: WatchMovieSession?
    }

    let player: AVPlayer
    var session: WatchMovieSession?
    var showsBackdrop = false
    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.backgroundColor = showsBackdrop ? .clear : .black
        view.movie.videoGravity = .resizeAspect
        view.movie.player = player
        view.session = session
        session?.attach(view.movie)
        return view
    }
    func updateUIView(_ view: Surface, context: Context) {
        view.backgroundColor = showsBackdrop ? .clear : .black
        if view.movie.player !== player || view.session !== session {
            view.session?.detach(view.movie)
            view.movie.player = player
            view.session = session
            session?.attach(view.movie)
        }
    }
    static func dismantleUIView(_ view: Surface, coordinator: ()) {
        view.session?.detach(view.movie)
        view.movie.player = nil
    }
}

private struct WatchRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = true
        picker.tintColor = .white
        picker.activeTintColor = .systemTeal
        return picker
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

/// A pan that starts before the hold threshold belongs to paging or resizing.
/// Once a hold begins, its own movement tracks a lock until release or cancel.
struct WatchHoldForSpeed: UIGestureRecognizerRepresentable {
    let playback: YouTubePlayback
    var midpoint: CGFloat?
    var describe: (() -> Void)?

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let press = UILongPressGestureRecognizer()
        press.minimumPressDuration = 0.35
        press.allowableMovement = 18
        return press
    }

    func handleUIGestureRecognizerAction(_ press: UILongPressGestureRecognizer, context: Context) {
        let y = context.converter.localLocation.y
        switch press.state {
        case .began:
            if let midpoint, y >= midpoint { describe?() }
            else { playback.startHolding(at: y) }
        case .changed: playback.moveHold(to: y)
        case .ended: playback.finishHolding(at: y)
        case .cancelled, .failed: playback.hold(false)
        default: break
        }
    }
}

struct WatchSpeedFeedback: View {
    @ObservedObject var playback: YouTubePlayback
    var body: some View {
        Group {
            if let notice = playback.speedNotice {
                Label(notice.text, systemImage: notice.locking ? "lock.fill" : "lock.open.fill")
                    .accessibilityIdentifier("watch.speedLockNotice")
            } else if playback.held {
                Text(WatchTimeline.speedLabel(playback.rate)).accessibilityIdentifier("watch.heldSpeed")
            }
        }
        .font(.subheadline.monospacedDigit().bold()).foregroundStyle(.white)
        .padding(.horizontal, 13).padding(.vertical, 7)
        .background(.black.opacity(0.68), in: Capsule())
        .allowsHitTesting(false)
    }
}

/// A single simultaneous tap with two fingers is distinct from two separate
/// taps with one finger (the existing skip gesture).
struct WatchTwoFingerTap: UIGestureRecognizerRepresentable {
    let enabled: Bool
    let action: () -> Void

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        let gesture = UITapGestureRecognizer()
        gesture.numberOfTouchesRequired = 2
        gesture.cancelsTouchesInView = false
        gesture.isEnabled = enabled
        return gesture
    }

    func updateUIGestureRecognizer(_ gesture: UITapGestureRecognizer, context: Context) {
        if gesture.isEnabled != enabled { gesture.isEnabled = enabled }
    }

    func handleUIGestureRecognizerAction(_ gesture: UITapGestureRecognizer, context: Context) {
        if gesture.state == .ended { action() }
    }
}

struct WatchVideoSurface<Prompt: View>: View {
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var actions: WatchActions
    @EnvironmentObject private var movie: WatchMovieSession
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var playback: YouTubePlayback
    var video: WatchVideo
    let fixture: Bool
    let chapters: [ExtractedChapter]
    let markers: [WatchSegment]
    @Binding var fullScreen: Bool
    @Binding var minimized: Bool
    @Binding var scrubbing: Double?
    @Binding var autoplay: Bool
    let followsList: Bool
    let previous: (() -> Void)?
    let advance: (() -> Void)?
    let close: () -> Void
    let queue: () -> Void
    let options: () -> Void
    let next: WatchVideo?
    let moreVideos: () -> Void
    let contents: () -> Void
    let seek: (Double) -> Void
    @ViewBuilder let prompt: () -> Prompt
    @AppStorage("watch.pip") private var pictureInPicture = true
    @AppStorage("watch.fullScreenTitle") private var showTitle = true
    @AppStorage("watch.fullScreenMoreVideos") private var showMoreVideos = true
    @AppStorage("watch.minimalControls") private var minimal = false
    @AppStorage("watch.twoFingerPause") private var twoFinger = false
    @State private var autoplayNotice: Bool?
    @State private var visible = true
    @State private var timer = 0
    @State private var pressStarted = false
    @State private var lastTap: (time: ContinuousClock.Instant, point: CGPoint)?

    private var style: WatchSeekStyle { library.playback.seek }
    private var elapsed: Double { scrubbing ?? playback.position }
    private var duration: Double { playback.duration }
    private var jump: Int { library.playback.jump }
    private var showsControls: Bool { !minimized && (visible || voiceOver) && !playback.held && scrubbing == nil }
    private var canFade: Bool { showsControls && playback.playing && !playback.buffering && !voiceOver }
    private var chapter: ExtractedChapter? { chapters.last { $0.startTimeSeconds <= elapsed } }
    private var animation: Animation? { reduceMotion ? nil : .easeOut(duration: 0.10) }
    private var simple: Bool { fullScreen && minimal && playback.ready }
    private var bottomInset: CGFloat { fullScreen && !simple ? 64 : 0 }

    var body: some View {
        GeometryReader { bounds in
            let width = fullScreen ? min(bounds.size.width, bounds.size.height * 16 / 9) : bounds.size.width
            ZStack {
                Color.black
                if let player = playback.native {
                    MovieLayer(player: player, session: movie)
                        .accessibilityHidden(true)
                }
                if !playback.ready || fixture {
                    WatchArtwork(video: video, fixture: fixture)
                    if !playback.ready { Color.black.opacity(0.28) }
                }
                if minimized {
                    compactControls
                } else {
                    gestures(width: bounds.size.width)
                }
                if showsControls {
                    shade.allowsHitTesting(false)
                    chrome.frame(width: width)
                    if let enabled = autoplayNotice, fullScreen, !simple {
                        Text(enabled ? "Autoplay is on" : "Autoplay is off")
                            .font(.subheadline.weight(.medium)).shadow(color: .black, radius: 3)
                            .padding(.top, bounds.size.height * 0.25)
                            .frame(maxHeight: .infinity, alignment: .top)
                            .accessibilityIdentifier("watch.autoplayNotice")
                            .allowsHitTesting(false)
                    }
                }
                if !minimized && !playback.held && scrubbing == nil {
                    WatchCaptionLine(playback: playback, large: fullScreen)
                        .frame(width: width)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, showsControls && !simple ? 54 + bottomInset : 16)
                }
                if !playback.ready || playback.buffering {
                    ProgressView().controlSize(.large).tint(.white).allowsHitTesting(false)
                }
                if !minimized && (playback.held || playback.speedNotice != nil) {
                    WatchSpeedFeedback(playback: playback)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .padding(.top, playback.held || !showsControls ? 14 : 44)
                } else if scrubbing != nil {
                    Text(WatchTimeline.timeLabel(elapsed))
                        .font(.subheadline.monospacedDigit().bold())
                        .padding(.horizontal, 13).padding(.vertical, 6)
                        .background(.black.opacity(0.68), in: Capsule())
                        .frame(maxHeight: .infinity, alignment: .top).padding(.top, 14)
                        .allowsHitTesting(false)
                } else if !minimized && !simple {
                    prompt().frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.trailing, 12)
                        .frame(width: width).frame(maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, showsControls ? 57 + bottomInset : 15)
                }
                if duration > 0, playback.ready, !minimized, !simple, !fullScreen || showsControls || scrubbing != nil {
                    timeline(width: width)
                        .frame(width: width).padding(.bottom, bottomInset).frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
            .frame(width: bounds.size.width, height: bounds.size.height)
            .foregroundStyle(.white).tint(.white).buttonStyle(.plain)
            .environment(\.colorScheme, .dark)
            .animation(animation, value: showsControls)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("watch.surface")
        }
        // A downward swipe over the landscape title belongs to the movie.
        // Give the system its usual priority again as soon as we leave it.
        .preference(key: WatchMovieExpanded.self, value: fullScreen && !minimized)
        .onChange(of: playback.playing) { _, playing in if !playing { reveal() } }
        .onChange(of: fullScreen) { _, _ in autoplayNotice = nil; reveal() }
        .task(id: autoplayNotice) {
            guard autoplayNotice != nil else { return }
            do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
            withAnimation(animation) { autoplayNotice = nil }
        }
        .onChange(of: minimized) { _, compact in
            if compact { playback.hold(false); pressStarted = false }
            else { reveal() }
        }
        .onChange(of: playback.held) { _, held in if !held { restartTimer() } }
        .onChange(of: canFade) { _, _ in restartTimer() }
        .task(id: timer) {
            guard canFade else { return }
            do { try await Task.sleep(for: .milliseconds(2500)) } catch { return }
            if canFade { visible = false }
        }
        .onDisappear { playback.hold(false) }
    }

    private func reveal() { visible = true; restartTimer() }
    private func restartTimer() { timer &+= 1 }

    private var compactControls: some View {
        ZStack {
            Color.clear.contentShape(Rectangle()).onTapGesture { minimized = false }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Expand \(video.title)").accessibilityAddTraits(.isButton)
                .accessibilityAction { minimized = false }
                .accessibilityIdentifier("watch.mini")
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    compactButton("Close video", symbol: "xmark", id: "watch.miniClose", action: close)
                }
                Spacer(minLength: 0)
                if playback.ready {
                    HStack(spacing: 0) {
                        compactButton(playback.playing ? "Pause" : "Play", symbol: playback.playing ? "pause.fill" : "play.fill",
                                      id: "watch.miniPlay", action: playback.playPause)
                        Spacer(minLength: 0)
                    }
                }
                if duration > 0 {
                    GeometryReader { bounds in
                        style.color.watchColor.frame(width: bounds.size.width * min(1, elapsed / duration))
                    }.frame(height: 2).allowsHitTesting(false)
                }
            }
        }
    }

    private func compactButton(_ title: String, symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
                .frame(width: 31, height: 31).background(.black.opacity(0.56), in: Circle())
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.accessibilityLabel(title).accessibilityIdentifier(id)
    }

    private func gestures(width: CGFloat) -> some View {
        let state = !playback.ready ? "Loading video" : playback.playing ? "Video playing" : "Video paused"
        let step = fullScreen ? "Leave full screen" : pictureInPicture ? "Minimize video" : "Close video"
        return Color.clear.contentShape(Rectangle())
            .onTapGesture { point in
                guard playback.ready else { return }
                // Act on the first tap immediately. A nearby second tap seeks
                // without waiting for the system double-tap timeout.
                let now = ContinuousClock.now
                if let prior = lastTap, now - prior.time < .milliseconds(330),
                   hypot(prior.point.x - point.x, prior.point.y - point.y) < 50,
                   (prior.point.x < width / 2) == (point.x < width / 2) {
                    lastTap = nil
                    seek(elapsed + (point.x < width / 2 ? -Double(jump) : Double(jump)))
                    reveal()
                } else {
                    lastTap = (now, point)
                    visible.toggle()
                    restartTimer()
                }
            }
            .gesture(WatchTwoFingerTap(enabled: twoFinger && playback.ready) {
                playback.playPause()
                reveal()
            })
            .gesture(WatchHoldForSpeed(playback: playback))
            .simultaneousGesture(DragGesture(minimumDistance: 16, coordinateSpace: .global)
                .onChanged { _ in if playback.held { pressStarted = true } }
                .onEnded { value in
                    defer { pressStarted = false }
                    let movement = value.translation
                    guard !pressStarted, !playback.held, scrubbing == nil,
                          abs(movement.height) > 54, abs(movement.height) > abs(movement.width) * 1.3 else { return }
                    if movement.height < 0 {
                        if !fullScreen { fullScreen = true }
                    } else { stepDown() }
                })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(state)
            .accessibilityValue(WatchTimeline.speedLabel(playback.rate))
            .accessibilityIdentifier("watch.videoSurface")
            .accessibilityAction { playback.playPause(); reveal() }
            .accessibilityAction(named: step) { stepDown() }
            .accessibilityAction(.escape) { stepDown() }
    }

    private func stepDown() {
        if fullScreen { fullScreen = false; return }
        if pictureInPicture { minimized = true } else { close() }
    }

    private var shade: some View {
        LinearGradient(stops: [
            .init(color: .black.opacity(0.56), location: 0), .init(color: .black.opacity(0.17), location: 0.44),
            .init(color: .black.opacity(0.18), location: 0.6), .init(color: .black.opacity(0.55), location: 1)
        ], startPoint: .top, endPoint: .bottom)
    }

    private var chrome: some View {
        ZStack {
            if !simple {
                VStack(spacing: 0) {
                    topBar
                    Spacer(minLength: 0)
                    if playback.ready {
                        timeBar
                        if fullScreen { fullScreenActions }
                    }
                }
            }
            if playback.ready && !playback.buffering {
                HStack(spacing: 38) {
                    control("Previous video", "backward.end.fill", id: "watch.backward", circle: 40) {
                        previous?()
                    }.disabled(previous == nil).opacity(previous == nil ? 0.43 : 1)
                    control(playback.playing ? "Pause" : "Play", playback.playing ? "pause.fill" : "play.fill",
                            id: "watch.playPause", circle: 58) {
                        playback.playPause()
                    }
                    control("Next video", "forward.end.fill", id: "watch.forward", circle: 40) {
                        advance?()
                    }.disabled(advance == nil).opacity(advance == nil ? 0.43 : 1)
                }
            }
        }
        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
    }

    private var topBar: some View {
        HStack(spacing: 0) {
            if fullScreen && playback.ready {
                if showTitle {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(video.title).font(.headline).lineLimit(1)
                            .accessibilityIdentifier("watch.movieTitle")
                        Text(video.byline).font(.subheadline).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                    }.padding(.leading, 4)
                        .allowsHitTesting(false)
                }
                Spacer(minLength: 8)
                Button {
                    autoplay.toggle()
                    autoplayNotice = autoplay
                    restartTimer()
                } label: {
                    Capsule().fill(.white.opacity(0.30)).frame(width: 42, height: 24)
                        .background(.black.opacity(0.22), in: Capsule())
                        .overlay {
                            Image(systemName: autoplay ? "play.fill" : "pause.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(autoplay ? Color.black : .white)
                                .frame(width: 21, height: 21)
                                .background(autoplay ? Color.white : .white.opacity(0.13), in: Circle())
                                .offset(x: autoplay ? 9 : -9)
                                .animation(animation, value: autoplay)
                        }.frame(width: 50, height: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("watch.autoplayQueue")
                .accessibilityLabel(followsList ? "Autoplay queue and playlists" : "Autoplay suggested videos")
                .accessibilityValue(autoplay ? "On" : "Off")
            } else {
                control(fullScreen ? "Leave full screen" : pictureInPicture ? "Minimize video" : "Close video",
                        "chevron.down", id: "watch.close", stepDown)
                Spacer(minLength: 0)
                Button(action: queue) { WatchGlyph.queue.sized(22).frame(width: 44, height: 44) }
                    .accessibilityIdentifier("watch.playerQueue").accessibilityLabel("Play queue")
                    .accessibilityValue("\(library.queue.count)")
            }
            if playback.native != nil { WatchRoutePicker().frame(width: 44, height: 44) }
            Button {
                playback.setCaptions(playback.captions != true)
                restartTimer()
            } label: {
                (playback.captions == true ? WatchGlyph.captioned : .captions).sized(23)
                    .opacity(playback.captions == nil ? 0.55 : 1)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .disabled(playback.captions == nil)
            .accessibilityLabel("Captions").accessibilityIdentifier("watch.captions")
            .accessibilityValue(playback.captions.map { $0 ? "On" : "Off" } ?? "Unavailable")
            control("Player settings", "gearshape", id: "watch.options", options)
                .accessibilityValue(WatchTimeline.speedLabel(playback.rate))
        }
        .padding(.top, 5).padding(.horizontal, fullScreen ? 0 : 7)
    }

    private var timeBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                Text(WatchTimeline.timeLabel(elapsed)).accessibilityIdentifier("watch.elapsed")
                Text("/ \(WatchTimeline.timeLabel(duration))")
            }.font(.footnote.monospacedDigit().weight(.medium))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.black.opacity(0.3), in: Capsule()).fixedSize()
            if !chapters.isEmpty || !markers.isEmpty {
                Button(action: contents) {
                    HStack(spacing: 4) {
                        Text(chapter?.title ?? (chapters.isEmpty ? "Segments" : "Chapters")).lineLimit(1)
                        Image(systemName: "chevron.right").font(.caption2.bold())
                    }.font(.footnote.weight(.semibold)).frame(minHeight: 44)
                }.accessibilityIdentifier("watch.chapters")
            }
            Spacer(minLength: 0)
            control(fullScreen ? "Exit full screen" : "Full screen",
                    fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                    id: "watch.fullScreen", circle: fullScreen ? 36 : 0) {
                fullScreen.toggle()
            }
        }
        .padding(.leading, fullScreen ? 0 : 12).padding(.trailing, fullScreen ? 0 : 6).padding(.bottom, 10)
    }

    private var fullScreenActions: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                WatchRatingButton(video: video, iconSize: 22)
                WatchRatingButton(video: video, rating: .dislike, iconSize: 22)
                Button { actions.sheet = .discussion(video) } label: {
                    WatchGlyph.comment.sized(21).frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("Comments").accessibilityIdentifier("watch.fullScreenComments")
                WatchSaveButton(video: video, iconSize: 22)
                if let url = video.url {
                    ShareLink(item: url) { WatchGlyph.share.sized(23).frame(width: 44, height: 44).contentShape(Rectangle()) }
                        .accessibilityLabel("Share video").accessibilityIdentifier("watch.share")
                }
                WatchMoreButton(video: video, iconSize: 21)
            }
            .padding(.horizontal, 4).background(.black.opacity(0.38), in: Capsule())
            Spacer(minLength: 0)
            if showMoreVideos, let next {
                Button(action: moreVideos) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            Text("More videos").font(.subheadline.weight(.semibold)).fixedSize()
                            WatchArtwork(video: next, fixture: fixture)
                                .frame(width: 53, height: 29).clipShape(.rect(cornerRadius: 5))
                        }.padding(.horizontal, 12)
                        Image(systemName: "rectangle.stack").frame(width: 44)
                    }
                    .frame(height: 44).background(.black.opacity(0.38), in: Capsule())
                }.accessibilityLabel("More videos").accessibilityIdentifier("watch.moreVideos")
            }
        }
        .padding(.top, 12).padding(.bottom, 8)
    }

    private func control(_ label: String, _ symbol: String, id: String, circle: CGFloat = 0,
                         _ action: @escaping () -> Void) -> some View {
        Button {
            action()
            restartTimer()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: circle > 44 ? 26 : 19, weight: .semibold))
                .frame(width: circle == 0 ? 40 : circle, height: circle == 0 ? 40 : circle)
                .background(.black.opacity(circle == 0 ? 0 : 0.45), in: Circle())
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }.accessibilityLabel(label).accessibilityIdentifier(id)
    }

    private func timeline(width: CGFloat) -> some View {
        WatchSeekTrack(style: style, position: elapsed, duration: duration, dragging: scrubbing != nil,
                       chapterStarts: chapters.map(\.startTimeSeconds), marks: markers, bottomAligned: true)
            .frame(height: 20).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    scrubbing = min(1, max(0, value.location.x / max(1, width))) * duration
                }
                .onEnded { _ in
                    if let target = scrubbing { seek(target) }
                    scrubbing = nil
                    reveal()
                })
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("watch.timeline")
            .accessibilityLabel("Video position")
            .accessibilityValue("\(WatchTimeline.timeLabel(elapsed)) of \(WatchTimeline.timeLabel(duration))")
            .accessibilityAdjustableAction { direction in
                seek(elapsed + Double(jump) * (direction == .increment ? 1 : -1))
                reveal()
            }
    }
}
