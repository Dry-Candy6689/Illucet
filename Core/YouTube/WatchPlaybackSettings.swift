import Foundation

enum WatchSegmentMode: String, Codable, CaseIterable, Sendable {
    case off = "Off", mark = "Mark", ask = "Ask", skip = "Skip"
}

struct WatchSegmentRule: Codable, Equatable, Sendable {
    var mode: WatchSegmentMode
    var color: AppAccentColor

    static func standard(_ category: SponsorBlockCategory) -> Self {
        let rgb: Int = switch category {
        case .sponsor: 0x00D400
        case .selfPromotion: 0xFFD92E
        case .interaction: 0xCE44FF
        case .highlight: 0xFF639D
        case .intro: 0x00D9E8
        case .outro: 0x626BFF
        case .preview: 0x149EFF
        case .hook: 0xFF923E
        case .filler: 0x9864E8
        }
        return .init(mode: category == .sponsor ? .skip : .mark,
                     color: .init(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                                  blue: Double(rgb & 255) / 255))
    }
}

extension SponsorBlockCategory {
    var watchTitle: String {
        switch self {
        case .sponsor: "Sponsor"
        case .selfPromotion: "Self-promotion"
        case .interaction: "Interaction reminder"
        case .highlight: "Highlight"
        case .intro: "Intro"
        case .outro: "Outro"
        case .preview: "Preview or recap"
        case .hook: "Hook or greeting"
        case .filler: "Filler or jokes"
        }
    }

    var watchModes: [WatchSegmentMode] { self == .highlight ? [.off, .mark] : WatchSegmentMode.allCases }
}

/// Only Skip is eligible for file edits, and only with the separate Watch download opt-in.
struct WatchSponsorSettings: Codable, Equatable, Sendable {
    var enabled = false
    private var rules: [String: WatchSegmentRule] = [:]

    subscript(_ category: SponsorBlockCategory) -> WatchSegmentRule {
        get {
            var rule = rules[category.rawValue] ?? .standard(category)
            if !rule.color.isValid { rule.color = WatchSegmentRule.standard(category).color }
            if !category.watchModes.contains(rule.mode) { rule.mode = .mark }
            return rule
        }
        set { rules[category.rawValue] = newValue }
    }

    var categories: Set<SponsorBlockCategory> {
        enabled ? Set(SponsorBlockCategory.allCases.filter { self[$0].mode != .off }) : []
    }

    mutating func resetRules() { rules = [:] }
}

struct WatchSeekStyle: Codable, Equatable, Sendable {
    var color = AppAccentColor(red: 1, green: 0, blue: 0.22)
    var diameter = 12.0
    var thickness = 4.0
    var chapters = true
}

enum WatchShortEnd: String, Codable, CaseIterable, Sendable {
    case stop = "Stop", replay = "Replay", next = "Play next"
}

struct WatchPlaybackSettings: Codable, Equatable, Sendable {
    static let jumpIntervals = [5, 10, 15, 30]
    var videoSpeed = 1.0
    var shortSpeed = 1.0
    var holdSpeed = 2.0
    var jump = 10
    var shortEnd = WatchShortEnd.stop
    var seek = WatchSeekStyle()
    var sponsors = WatchSponsorSettings()

    static func restore(from store: UserDefaults, key: String) -> Self {
        var value: Self
        if let data = store.data(forKey: key), let saved = try? JSONDecoder().decode(Self.self, from: data) {
            value = saved
        } else {
            value = Self()
            // Earlier builds shared a single speed between the two players.
            if let speed = store.object(forKey: "watch.speed") as? Double {
                value.videoSpeed = speed
                value.shortSpeed = speed
            }
            value.holdSpeed = store.object(forKey: "watch.holdSpeed") as? Double ?? 2
            value.sponsors.enabled = store.bool(forKey: "watch.sponsor")
        }
        if !WatchTimeline.rates.contains(value.videoSpeed) { value.videoSpeed = 1 }
        if !WatchTimeline.rates.contains(value.shortSpeed) { value.shortSpeed = 1 }
        if !WatchTimeline.rates.contains(value.holdSpeed) { value.holdSpeed = 2 }
        if !jumpIntervals.contains(value.jump) { value.jump = 10 }
        if !value.seek.color.isValid { value.seek.color = WatchSeekStyle().color }
        if !(0...24).contains(value.seek.diameter) { value.seek.diameter = 12 }
        if !(2...8).contains(value.seek.thickness) { value.seek.thickness = 4 }
        return value
    }

}

/// Player changes last for one launch. Keep the base selection independent
/// of a held speed so an unlock can restore it even on the next clip.
struct WatchSessionSpeed: Equatable {
    var selected: Double?
    var locked = false
}

/// Measure deliberate travel after hold recognition. A reversal cancels
/// even a long drag, without requiring a trip all the way back to the start.
struct WatchSpeedDrag {
    private var anchor: CGFloat
    private(set) var armed = false

    init(y: CGFloat) { anchor = y }

    mutating func move(to y: CGFloat) {
        guard y.isFinite else { return }
        if armed {
            anchor = max(anchor, y)
            if anchor - y >= 22 { armed = false; anchor = y }
        } else {
            anchor = min(anchor, y)
            if y - anchor >= 40 { armed = true; anchor = y }
        }
    }
}

/// A marker can represent a range or an instantaneous highlight. Only a
/// validated range with an explicit Skip rule is eligible for automatic seeking.
struct WatchSegment: Identifiable, Equatable, Sendable {
    let id: String
    let category: SponsorBlockCategory
    let start: Double
    let end: Double
    let rule: WatchSegmentRule

    func contains(_ time: Double) -> Bool { time >= start && time < end }
}

extension WatchTimeline {
    static func markers(_ segments: [SponsorBlockSegment], duration: Double,
                        settings: WatchSponsorSettings) -> [WatchSegment] {
        guard settings.enabled, duration.isFinite, duration > 0 else { return [] }
        return segments.compactMap { segment -> WatchSegment? in
            let rule = settings[segment.category]
            let start = segment.startSeconds, end = segment.endSeconds
            guard rule.mode != .off, start.isFinite, end.isFinite, start >= 0, start < duration,
                  end <= duration + SponsorBlockTiming.maximumEndBoundaryDifferenceSeconds,
                  segment.submittedVideoDuration > 0,
                  abs(segment.submittedVideoDuration - duration) <= max(1, duration * 0.005) else { return nil }
            if segment.category == .highlight {
                guard segment.serverAction == .pointOfInterest && end == start else { return nil }
            } else {
                guard segment.serverAction == .skip, end > start else { return nil }
            }
            return WatchSegment(id: segment.segmentID, category: segment.category, start: start,
                                end: min(duration, end), rule: rule)
        }.sorted { lhs, rhs in
            lhs.start == rhs.start ? lhs.end > rhs.end : lhs.start < rhs.start
        }
    }

    /// Chain overlapping automatic skips only. A marker or a prompt cannot
    /// extend a skip into the following section.
    static func automaticSkip(at time: Double, in markers: [WatchSegment]) -> WatchSegment? {
        guard time.isFinite, time >= 0 else { return nil }
        var first: WatchSegment?
        var target = time
        for mark in markers where mark.rule.mode == .skip {
            if mark.start > target { break }
            guard mark.end > target else { continue }
            if first == nil { first = mark }
            target = mark.end
        }
        guard let first else { return nil }
        return .init(id: first.id, category: first.category, start: first.start, end: target, rule: first.rule)
    }
}
