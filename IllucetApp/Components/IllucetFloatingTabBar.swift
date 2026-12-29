import SwiftUI
import UIKit

extension EnvironmentValues {
    @Entry var illucetFloatingBarHeight: CGFloat = 0
}

protocol FloatingTab: Identifiable, Hashable, RawRepresentable where RawValue == String {
    associatedtype Glyph: View
    @MainActor @ViewBuilder func glyph(selected: Bool) -> Glyph
    var navigationHint: String { get }
    var displayName: String { get }
}

extension FloatingTab {
    var displayName: String { rawValue }
}

extension AppTab: FloatingTab {
    var displayName: String { self == .watch ? AppStartPage.watch.displayName : rawValue }

    var navigationHint: String {
        self == .watch ? "Opens Flow with its own navigation. Exit returns to Download." : ""
    }

    @ViewBuilder func glyph(selected: Bool) -> some View {
        if self == .watch {
            WatchLaunchIcon()
        } else {
            Image(systemName: systemImage)
        }
    }
}

private struct WatchLaunchIcon: View {
    @Environment(\.illucetPalette) private var theme

    var body: some View {
        ZStack {
            // Leave a real gap in the player outline so the arrow reads on
            // glass without painting a patch of the background over it.
            Path { frame in
                frame.move(to: CGPoint(x: 15, y: 3))
                frame.addLine(to: CGPoint(x: 5, y: 3))
                frame.addQuadCurve(to: CGPoint(x: 1, y: 7), control: CGPoint(x: 1, y: 3))
                frame.addLine(to: CGPoint(x: 1, y: 16))
                frame.addQuadCurve(to: CGPoint(x: 5, y: 20), control: CGPoint(x: 1, y: 20))
                frame.addLine(to: CGPoint(x: 20, y: 20))
                frame.addQuadCurve(to: CGPoint(x: 24, y: 16), control: CGPoint(x: 24, y: 20))
                frame.addLine(to: CGPoint(x: 24, y: 12))
            }.stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round))
            Image(systemName: "play.fill").font(.system(size: 8, weight: .bold))
                .position(x: 12, y: 11.5)
            Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .heavy))
                .foregroundStyle(theme.foregroundAccent)
                .position(x: 22.5, y: 4.5)
        }
        .frame(width: 28, height: 22)
        .flipsForRightToLeftLayoutDirection(true)
    }
}

/// The two edges suggest the previous and next clips. In the selected
/// state the triangle is a cutout, so it works over any glass or tint.
struct WatchShortsIcon: View {
    var selected = false
    var size: CGFloat = 28

    var body: some View {
        VStack(spacing: 2.45) {
            edge
            ZStack {
                let card = RoundedRectangle(cornerRadius: 4.7, style: .continuous)
                if selected { card.fill() }
                else { card.strokeBorder(lineWidth: 2.05) }
                Image(systemName: "play.fill").font(.system(size: 8.9, weight: .bold))
                    .offset(x: 0.6).blendMode(selected ? .destinationOut : .normal)
            }
            .frame(width: 19.4, height: 18.7).compositingGroup()
            edge
        }
        .fixedSize()
        .frame(width: 28, height: 28)
        .scaleEffect(size / 28)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var edge: some View {
        RoundedRectangle(cornerRadius: 1).fill(.foreground).frame(width: 13.8, height: 2.1)
    }
}

enum WatchTab: String, CaseIterable, FloatingTab {
    case home = "Home", shorts = "Shorts", profile = "You", exit = "Exit"
    var id: String { rawValue }
    var navigationHint: String { self == .exit ? "Returns to Download in Illucet." : "" }

    @MainActor @ViewBuilder func glyph(selected: Bool) -> some View {
        switch self {
        case .home: Image(systemName: "house").symbolVariant(selected ? .fill : .none)
        case .shorts: WatchShortsIcon(selected: selected)
        case .profile: Image(systemName: "person.crop.circle").symbolVariant(selected ? .fill : .none)
        case .exit: Image(systemName: "rectangle.portrait.and.arrow.right").symbolVariant(selected ? .fill : .none)
        }
    }

    static func navigation(showShorts: Bool) -> [Self] {
        allCases.filter { showShorts || $0 != .shorts }
    }
}

/// Each bar uses one set of dimensions for layout, the moving selection and
/// finger hit areas. Only the main workspace has a wider center destination.
struct FloatingTabMetrics<Tab: Equatable> {
    let spacing: CGFloat = 3
    let width: CGFloat
    let inset: CGFloat
    let sideWidth: CGFloat
    let middleWidth: CGFloat
    private let physicalTabs: [Tab]
    private let hasCenter: Bool
    private let wide: Tab?

    init(width: CGFloat, rightToLeft: Bool, tabs: [Tab], primary: Tab? = nil) {
        self.width = max(0, width)
        // Flow occupies the two leading slots. Use the same slots for hit
        // testing in both directions, while rendering one accessible button.
        let expands = primary != nil && tabs.count == 4 && tabs[1] == primary
        wide = expands ? tabs.first : nil
        let slots = expands ? [tabs[0]] + tabs : tabs
        physicalTabs = rightToLeft ? slots.reversed() : slots
        hasCenter = primary != nil && slots.count % 2 == 1 && slots[slots.count / 2] == primary
        let count = CGFloat(max(1, slots.count))
        let usable = max(0, width - spacing * (count - 1))
        let scale: CGFloat = hasCenter ? min(1, max(0, (usable - 44 * count) / 26)) : 0
        inset = 4 * scale
        sideWidth = (usable - 26 * scale) / count
        middleWidth = sideWidth + 18 * scale
    }

    func isLauncher(_ tab: Tab) -> Bool { tab == wide }

    func itemWidth(_ tab: Tab) -> CGFloat {
        if tab == wide { return 2 * sideWidth + spacing }
        if hasCenter && tab == physicalTabs[physicalTabs.count / 2] { return middleWidth }
        return sideWidth
    }

    func center(of tab: Tab) -> CGFloat {
        guard let index = physicalTabs.firstIndex(of: tab) else { return width / 2 }
        if tab == wide { return index == 0 ? itemWidth(tab) / 2 : width - itemWidth(tab) / 2 }
        if hasCenter && index == physicalTabs.count / 2 { return width / 2 }
        let shift = index > physicalTabs.count / 2 ? middleWidth - sideWidth + 2 * inset : 0
        return sideWidth / 2 + CGFloat(index) * (sideWidth + spacing) + shift
    }

    func highlightWidth(at x: CGFloat) -> CGFloat {
        guard hasCenter else { return sideWidth }
        if let wide {
            let offset = center(of: wide) - width / 2
            if abs(offset) > 0, (x - width / 2) * offset >= 0 {
                let fraction = min(1, (x - width / 2) / offset)
                return middleWidth + fraction * (itemWidth(wide) - middleWidth)
            }
        }
        let distance = (middleWidth + sideWidth) / 2 + inset + spacing
        let fraction = max(0, 1 - abs(x - width / 2) / distance)
        return sideWidth + fraction * (middleWidth - sideWidth)
    }

    func tab(at location: CGPoint) -> Tab? {
        // A press originating on the bar can finish in the home indicator inset.
        guard width > 0, !physicalTabs.isEmpty, location.y >= -24,
              location.x >= -24, location.x <= width + 24 else { return nil }
        if !hasCenter {
            let index = Int((location.x + spacing / 2) / (sideWidth + spacing))
            return physicalTabs[min(max(0, index), physicalTabs.count - 1)]
        }
        let edge = width / 2 - (middleWidth + inset + spacing) / 2
        if location.x >= edge, location.x <= width - edge { return physicalTabs[physicalTabs.count / 2] }
        let sideIndex = max(0, Int((min(location.x, width - location.x) + spacing / 2) / (sideWidth + spacing)))
        let index = min(physicalTabs.count / 2 - 1, sideIndex)
        return physicalTabs[location.x < edge ? index : physicalTabs.count - 1 - index]
    }
}

struct IllucetFloatingTabBar<Tab: FloatingTab>: View {
    let items: [Tab]
    let selected: Tab
    var prominent: Tab?
    var badge: QueueTabBadge?
    var profileTab: Tab?
    var picture: WatchProfilePicture?
    var iconsOnly = false
    var identifier = "navigation"
    let select: (Tab) -> Void
    @Environment(\.illucetPalette) private var theme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var isPressing = false
    @State private var previewX: CGFloat?
    @State private var pressOrigin = CGPoint.zero
    @State private var acquisitionStartedAt: TimeInterval = 0
    @State private var maximumTravel: CGFloat = 0
    private let acquisitionDuration: TimeInterval = 0.18
    private var itemHeight: CGFloat { iconsOnly ? 51 : 62 }
    private var radius: CGFloat { iconsOnly ? 34 : 27 }
    private var reducesMotion: Bool { systemReduceMotion }
    private var selectionAnimation: Animation? {
        systemReduceMotion
            ? nil : .spring(duration: 0.10, bounce: 0.15)
    }

    private var highlightAnimation: Animation? {
        systemReduceMotion
            ? nil : .timingCurve(0.1, 1.35, 0.2, 1, duration: 0.15)
    }

    var body: some View {
        GeometryReader { geometry in
            tabs(FloatingTabMetrics(width: geometry.size.width, rightToLeft: layoutDirection == .rightToLeft,
                                    tabs: items, primary: prominent))
        }
        .frame(height: itemHeight)
        .padding(6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(.primary.opacity(0.08), lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.12), radius: 14, y: 5)
        .padding(.horizontal, 18).padding(.bottom, 5)
        .environment(\.symbolVariants, .none)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(identifier).floatingBar")
    }

    private func tabs(_ metrics: FloatingTabMetrics<Tab>) -> some View {
        let previewTab = previewX.flatMap { metrics.tab(at: CGPoint(x: $0, y: 0)) } ?? selected
        let x = previewX ?? metrics.center(of: selected)
        let width = metrics.highlightWidth(at: x)
        return HStack(spacing: metrics.spacing) {
            ForEach(items) { tab in
                let primary = tab == prominent
                let launcher = metrics.isLauncher(tab)
                let layout = launcher ? AnyLayout(HStackLayout(spacing: 7)) : AnyLayout(VStackLayout(spacing: primary ? 3 : 5))
                layout {
                    Group {
                        if tab == profileTab, let picture {
                            picture
                                .overlay(Circle().stroke(previewTab == tab ? theme.foregroundAccent : .clear, lineWidth: 1.5))
                        } else {
                            tab.glyph(selected: iconsOnly && previewTab == tab)
                        }
                    }
                        .font(.system(size: iconsOnly ? 23 : primary ? 22 : 20, weight: iconsOnly ? .medium : .semibold))
                        .scaleEffect(previewTab == tab ? (isPressing && !reducesMotion ? 1.16 : 1.05) : 1)
                        .animation(selectionAnimation, value: previewTab)
                        .overlay(alignment: .topTrailing) {
                            if tab == prominent, let badge {
                                queueBadge(badge)
                                    .offset(x: 12, y: -8).accessibilityHidden(true)
                            }
                        }
                    if !iconsOnly {
                        brandedText(tab.displayName)
                            .font(launcher ? .headline.bold() : primary ? .caption.bold() : .caption2.weight(.semibold))
                            .lineLimit(1).minimumScaleFactor(0.7).dynamicTypeSize(...DynamicTypeSize.xLarge)
                    }
                }
                .frame(width: metrics.itemWidth(tab), height: itemHeight)
                .background {
                    if launcher && previewTab != tab {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(theme.foregroundAccent.opacity(0.085))
                    }
                }
                .background {
                    if primary {
                        let rim = RoundedRectangle(cornerRadius: 20, style: .continuous)
                        rim.fill(theme.foregroundAccent.opacity(0.045))
                            .overlay {
                                rim.strokeBorder(
                                    LinearGradient(colors: [theme.foregroundAccent.opacity(0.55),
                                                            theme.foregroundAccent.opacity(0.22)],
                                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                                    lineWidth: 1
                                )
                            }
                            .allowsHitTesting(false)
                    }
                }
                .padding(.horizontal, primary ? metrics.inset : 0)
                .foregroundStyle(previewTab == tab ? theme.foregroundAccent : (iconsOnly || launcher) ? Color.primary : .secondary)
                .contentShape(Rectangle())
                .onTapGesture { select(tab) }
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { select(tab) }
                .accessibilityLabel(tab.displayName)
                .accessibilityHint(tab.navigationHint)
                .accessibilityValue(tab == prominent ? badge?.accessibilityLabel ?? "" : "")
                .accessibilityAddTraits(selected == tab ? .isSelected : [])
                .accessibilityIdentifier("\(identifier).\(tab.rawValue.lowercased())")
            }
        }
        .background {
            // One persistent highlight moves independently of the page and buttons.
            RoundedRectangle(cornerRadius: iconsOnly ? itemHeight / 2 : 20, style: .continuous)
                .fill(theme.accent.opacity(0.13))
                .overlay(RoundedRectangle(cornerRadius: iconsOnly ? itemHeight / 2 : 20).stroke(theme.outline.opacity(0.4)))
                .frame(width: width, height: itemHeight)
                .position(x: min(max(x, width / 2), metrics.width - width / 2), y: itemHeight / 2)
                .environment(\.layoutDirection, .leftToRight)
                .animation(isPressing ? nil : highlightAnimation, value: selected)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .gesture(TabBarPressGesture { state, location in
            switch state {
            case .began:
                isPressing = true
                pressOrigin = location
                maximumTravel = 0
                acquisitionStartedAt = ProcessInfo.processInfo.systemUptime
                withAnimation(reducesMotion ? nil : .easeOut(duration: acquisitionDuration)) {
                    previewX = metrics.center(of: metrics.tab(at: location) ?? selected)
                }
            case .changed:
                maximumTravel = max(maximumTravel, hypot(location.x - pressOrigin.x, location.y - pressOrigin.y))
                guard maximumTravel >= 3, metrics.tab(at: location) != nil else { return }
                let remaining = acquisitionDuration - (ProcessInfo.processInfo.systemUptime - acquisitionStartedAt)
                if !reducesMotion, remaining > 0 {
                    // Retarget the current glide instead of snapping if the finger
                    // moves before acquisition finishes. Its deadline stays fixed.
                    withAnimation(.easeOut(duration: remaining)) { previewX = location.x }
                } else {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { previewX = location.x }
                }
            case .ended:
                maximumTravel = max(maximumTravel, hypot(location.x - pressOrigin.x, location.y - pressOrigin.y))
                if let target = metrics.tab(at: location), maximumTravel < 8 || target != selected {
                    select(target)
                }
                finishPreview()
            case .cancelled, .failed:
                finishPreview()
            default:
                break
            }
        })
    }

    @ViewBuilder
    private func queueBadge(_ badge: QueueTabBadge) -> some View {
        if badge == .completed {
            QueueCompletionDot()
        } else {
            Image(systemName: badge.systemImage)
                .font(.system(size: 10, weight: .heavy))
                .foregroundStyle(theme.badgeText)
                .frame(width: 18, height: 18)
                .background(theme.foregroundAccent, in: Circle())
                .overlay(Circle().stroke(theme.raisedCard, lineWidth: 1.5))
        }
    }

    private func finishPreview() {
        isPressing = false
        withAnimation(reducesMotion ? nil : .easeOut(duration: 0.11)) { previewX = nil }
    }
}

/// An explicit short press avoids waiting for SwiftUI drag recognition at rest.
/// SwiftUI still owns the tab labels, accessibility actions and highlight rendering.
private struct TabBarPressGesture: UIGestureRecognizerRepresentable {
    var action: (UIGestureRecognizer.State, CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0.035
        recognizer.allowableMovement = .greatestFiniteMagnitude
        recognizer.cancelsTouchesInView = true
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        action(recognizer.state, context.converter.localLocation)
    }
}

struct QueueCompletionDot: View {
    @Environment(\.illucetPalette) private var theme

    var body: some View {
        Circle().fill(theme.foregroundAccent)
            .frame(width: 10, height: 10)
            .overlay(Circle().stroke(theme.raisedCard, lineWidth: 2))
            .accessibilityHidden(true)
    }
}
