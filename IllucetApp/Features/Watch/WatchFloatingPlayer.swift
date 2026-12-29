import SwiftUI

/// Store the position as fractions of the available travel. Rotation, keyboard
/// and tab bar changes keep the whole mini player inside the usable rectangle.
struct WatchFloatingLayout {
    let screen: CGSize
    let compact: CGSize
    let minimum: CGPoint
    let travel: CGSize
    let initialAnchor: CGPoint

    init(screen: CGSize, bottomInset: CGFloat, scale: CGFloat = 1, embedded: Bool = false) {
        self.screen = screen
        let height = max(0, screen.height)
        let base = min(340, max(196, screen.width * 0.55))
        // Leave the embedded player a 200 by 200 viewport under its toolbar.
        let controls: CGFloat = embedded ? 44 : 0
        let width = max(0, min(max(embedded ? 200 : 144, base * scale), screen.width, (height - controls) * 16 / 9))
        let videoHeight = max(embedded ? 200 : 0, width * 9 / 16)
        compact = CGSize(width: width, height: min(height, videoHeight + controls))
        minimum = CGPoint(x: width / 2, y: compact.height / 2)
        travel = CGSize(width: max(0, screen.width - width), height: max(0, height - compact.height))
        // Start clear of the bar, but never reserve that space during a drag.
        initialAnchor = CGPoint(x: max(0, 1 - 8 / max(1, travel.width)),
                                y: max(0, 1 - (bottomInset + 8) / max(1, travel.height)))
    }

    func center(at anchor: CGPoint, translation: CGSize) -> CGPoint {
        CGPoint(x: minimum.x + min(travel.width, max(0, travel.width * anchor.x + translation.width)),
                y: minimum.y + min(travel.height, max(0, travel.height * anchor.y + translation.height)))
    }

    func moved(from anchor: CGPoint, translation: CGSize) -> CGPoint {
        let point = center(at: anchor, translation: translation)
        return CGPoint(x: travel.width > 0 ? (point.x - minimum.x) / travel.width : anchor.x,
                       y: travel.height > 0 ? (point.y - minimum.y) / travel.height : anchor.y)
    }
}

struct WatchEmbeddedMovie: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// Only the picture recognizes this drag. Move the whole page at first,
/// then fade its details to reveal the feed beneath the floating picture.
struct WatchMoviePull: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }

    static func detailsOpacity(_ travel: CGFloat) -> Double {
        1 - min(1, max(0, (travel - 24) / 64))
    }
}

extension EnvironmentValues {
    @Entry var movieDetailsOpacity: Double = 1
    @Entry var movieControlInsets = EdgeInsets()
}

/// Keep the same player, AVPlayerLayer, position and queue while resizing.
struct WatchFloatingPlayer<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let minimized: Bool
    let bottomInset: CGFloat
    @ViewBuilder let content: () -> Content
    @State private var anchor: CGPoint?
    @GestureState private var translation = CGSize.zero
    @State private var scale: CGFloat = 1
    @State private var embedded = false
    @State private var cinema = false
    @State private var pull: CGFloat = 0
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        GeometryReader { geometry in
            let layout = WatchFloatingLayout(screen: geometry.size, bottomInset: bottomInset, scale: scale * pinch, embedded: embedded)
            // A cover display can reserve a column on just one side.
            // Let the picture reach both edges, keeping controls inside.
            let edges = cinema && !minimized && !embedded ? geometry.safeAreaInsets : EdgeInsets()
            let size = minimized ? layout.compact : layout.screen
            let point = minimized ? layout.center(at: anchor ?? layout.initialAnchor, translation: translation)
                                  : CGPoint(x: size.width / 2, y: size.height / 2)
            let distance = minimized || reduceMotion ? 0 : min(pull, max(0, geometry.size.height - layout.compact.height - 8))
            let opacity = WatchMoviePull.detailsOpacity(distance)
            content()
                .environment(\.movieDetailsOpacity, opacity)
                .environment(\.movieControlInsets, edges)
                .frame(width: size.width + edges.leading + edges.trailing,
                       height: size.height + edges.top + edges.bottom)
                .clipShape(.rect(cornerRadius: minimized ? 15 : 0))
                .overlay {
                    if minimized {
                        RoundedRectangle(cornerRadius: 15).strokeBorder(.white.opacity(0.19), lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                }
                .shadow(color: .black.opacity(minimized ? 0.4 : 0), radius: 11, y: 5)
                .simultaneousGesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                    .updating($translation) { value, state, _ in state = value.translation }
                    .onEnded { value in
                        let start = anchor ?? layout.initialAnchor
                        anchor = layout.moved(from: start, translation: value.translation)
                        guard !reduceMotion else { return }
                        let glide = CGSize(width: (value.predictedEndTranslation.width - value.translation.width) * 0.22,
                                           height: (value.predictedEndTranslation.height - value.translation.height) * 0.22)
                        withAnimation(.smooth(duration: 0.23)) {
                            anchor = layout.moved(from: anchor ?? start, translation: glide)
                        }
                    }, isEnabled: minimized)
                .simultaneousGesture(MagnifyGesture()
                    .updating($pinch) { value, state, _ in state = value.magnification }
                    .onEnded { value in
                        let base = WatchFloatingLayout(screen: geometry.size, bottomInset: bottomInset).compact.width
                        let limit = max(1, min(geometry.size.width, geometry.size.height * 16 / 9) / max(1, base))
                        scale = min(limit, max(144 / max(144, base), scale * value.magnification))
                    }, isEnabled: minimized)
                .scaleEffect(1 - min(0.36, distance * 0.001), anchor: .topTrailing)
                .offset(y: distance)
                .padding(EdgeInsets(top: -edges.top, leading: -edges.leading,
                                    bottom: -edges.bottom, trailing: -edges.trailing))
                .position(point)
                .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: minimized)
                .onChange(of: minimized) { _, compact in
                    if !compact { anchor = nil }
                }
        }
        .onPreferenceChange(WatchMovieExpanded.self) { cinema = $0 }
        .onPreferenceChange(WatchEmbeddedMovie.self) { embedded = $0 }
        .onPreferenceChange(WatchMoviePull.self) { travel in
            if travel == 0 && pull > 0 && !minimized && !reduceMotion {
                withAnimation(.easeOut(duration: 0.16)) { pull = 0 }
            } else { pull = travel }
        }
        .background {
            if !minimized {
                Color(uiColor: .systemBackground).opacity(WatchMoviePull.detailsOpacity(pull)).ignoresSafeArea()
            }
        }
    }
}
