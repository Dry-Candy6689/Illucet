import SwiftUI

/// Store the position as fractions of the available travel. Rotation, keyboard
/// and tab bar changes keep the whole mini player inside the usable rectangle.
struct WatchFloatingLayout {
    let screen: CGSize
    let compact: CGSize
    let minimum: CGPoint
    let travel: CGSize
    let initialAnchor: CGPoint

    init(screen: CGSize, bottomInset: CGFloat) {
        self.screen = screen
        let height = max(0, screen.height)
        let width = max(0, min(340, max(196, screen.width * 0.55), screen.width, height * 16 / 9))
        compact = CGSize(width: width, height: width * 9 / 16)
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

/// Keep the same player, AVPlayerLayer, position and queue while resizing.
struct WatchFloatingPlayer<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let minimized: Bool
    let bottomInset: CGFloat
    @ViewBuilder let content: () -> Content
    @State private var anchor: CGPoint?
    @GestureState private var translation = CGSize.zero

    var body: some View {
        GeometryReader { geometry in
            let layout = WatchFloatingLayout(screen: geometry.size, bottomInset: bottomInset)
            let size = minimized ? layout.compact : layout.screen
            let point = minimized ? layout.center(at: anchor ?? layout.initialAnchor, translation: translation)
                                  : CGPoint(x: size.width / 2, y: size.height / 2)
            content()
                .frame(width: size.width, height: size.height)
                .clipShape(.rect(cornerRadius: minimized ? 15 : 0))
                .overlay {
                    if minimized {
                        RoundedRectangle(cornerRadius: 15).strokeBorder(.white.opacity(0.19), lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                }
                .shadow(color: .black.opacity(minimized ? 0.4 : 0), radius: 11, y: 5)
                .simultaneousGesture(DragGesture(minimumDistance: 6, coordinateSpace: .global)
                    .updating($translation) { value, state, _ in state = value.translation }
                    .onEnded { value in anchor = layout.moved(from: anchor ?? layout.initialAnchor, translation: value.translation) },
                    isEnabled: minimized)
                .position(point)
                .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: minimized)
                .onChange(of: minimized) { _, compact in
                    if !compact { anchor = nil }
                }
        }
        .background { if !minimized { Color(uiColor: .systemBackground).ignoresSafeArea() } }
    }
}
