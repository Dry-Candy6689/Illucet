import SwiftUI

extension AppAccentColor {
    var watchColor: Color { Color(red: red, green: green, blue: blue) }
}

/// Static posters use the same baseline as a playing preview. Keep even a
/// couple of seconds on a very long recording visible at thumbnail size.
struct WatchSavedProgress: View {
    let seconds: Double?
    let duration: Double?
    let color: Color

    var body: some View {
        if let seconds, let duration, seconds.isFinite, seconds > 0, duration.isFinite, duration > 0 {
            GeometryReader { bounds in
                let width = bounds.size.width
                Color.white.opacity(0.45).overlay(alignment: .leading) {
                    color.frame(width: min(width, max(2, width * (seconds / duration))))
                }
            }
            .frame(height: 3)
            .environment(\.layoutDirection, .leftToRight)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

extension WatchRecord {
    var positionLabel: String {
        guard let duration = video.duration, duration > 0, seconds > 0 else { return "" }
        return "\(WatchTimeline.timeLabel(seconds)) of \(WatchTimeline.timeLabel(duration))"
    }
}

/// Drawing is shared across the two players, the feed and settings. Each host
/// owns the gesture area so changing the visible thumb never changes hit testing.
struct WatchSeekTrack: View {
    let style: WatchSeekStyle
    let position: Double
    let duration: Double
    var bufferedUntil: Double = 0
    var compact = false
    var dragging = false
    var chapterStarts: [Double] = []
    var marks: [WatchSegment] = []
    var bottomAligned = false

    var body: some View {
        GeometryReader { frame in
            let width = max(1, frame.size.width)
            let length = duration.isFinite && duration > 0 ? duration : 1
            let x = width * min(1, max(0, position / length))
            let thickness = max(2, compact ? style.thickness * 0.5 : style.thickness) + (dragging ? 2 : 0)
            // Keep the full dot inside the video even at the first and last
            // frame. The progress line, chapter marks and hit area stay full width.
            let diameter = min(width, style.diameter > 0 ? style.diameter + (dragging ? 4 : 0) : 0)
            let thumbLeading = min(width - diameter, max(0, x - diameter / 2))
            let middle = bottomAligned ? frame.size.height - thickness / 2 : frame.size.height / 2
            ZStack(alignment: .leading) {
                // A flexible rectangle in a ZStack otherwise grows to match
                // the dot or the tallest category marker.
                Rectangle().fill(Color(white: 0.62).opacity(compact ? 0.82 : 0.38))
                    .frame(width: width, height: thickness)
                if bufferedUntil.isFinite, bufferedUntil > position {
                    Rectangle().fill(.white.opacity(0.53))
                        .frame(width: width * min(1, bufferedUntil / length), height: thickness)
                }
                Rectangle().fill(style.color.watchColor).frame(width: x, height: thickness)
                if style.chapters {
                    ForEach(chapterStarts, id: \.self) { start in
                        if start > 0 && start < length {
                            Rectangle().fill(Color(uiColor: .systemBackground))
                                .frame(width: 2, height: thickness).offset(x: width * start / length - 1)
                        }
                    }
                }
                ForEach(marks) { segment in
                    let start = width * segment.start / length
                    let span = max(3, width * (segment.end - segment.start) / length)
                    let highlight = segment.category == .highlight
                    Rectangle().fill(segment.rule.color.watchColor)
                        .frame(width: span, height: thickness + (highlight ? 8 : 2))
                        .offset(x: min(start, max(0, width - span)))
                }
                if diameter > 0 {
                    Circle().fill(style.color.watchColor)
                        .frame(width: diameter, height: diameter)
                        .offset(x: thumbLeading)
                }
            }
            .frame(width: width, height: thickness, alignment: .leading)
            .position(x: width / 2, y: middle)
            .environment(\.layoutDirection, .leftToRight)
        }
    }
}
