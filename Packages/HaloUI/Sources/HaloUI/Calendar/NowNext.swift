import CoreGraphics
import Foundation

/// One of today's events as the now and next line reads it.
public struct NowNextEvent<Key: Hashable & Sendable>: Hashable, Sendable {
    public var key: Key
    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    /// The user turned on Record When It Starts for this occurrence (D8).
    public var isArmed: Bool

    public init(key: Key, title: String, start: Date, end: Date, isAllDay: Bool = false, isArmed: Bool = false) {
        self.key = key
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.isArmed = isArmed
    }
}

/// The header's now and next line (D3, D6, U5): "Now: Design review, 18 min left · Next: 1:1 with Sam at 3:30 PM",
/// "Next: 1:1 with Sam in 42 min", "Nothing else today", with "· Halo will record" when the next event is armed and
/// the router serves the Record intent. All-day events are not "now" or "next".
public struct NowNext<Key: Hashable & Sendable>: Equatable, Sendable {
    public enum Part: Equatable, Sendable {
        case text(String)
        /// An event name, drawn as a link-styled button that goes to it.
        case event(Key, String)
    }

    public let parts: [Part]
    public let current: Key?
    public let next: Key?

    /// An event is on now or still to come today. Home draws the line only then: "Nothing else today" alone is not
    /// something that is on (add-home-dashboard D4).
    public var namesAnEvent: Bool { current != nil || next != nil }

    /// The whole line, also its tooltip and VoiceOver text.
    public var text: String {
        parts.map {
            switch $0 {
            case .text(let text): text
            case .event(_, let title): title
            }
        }.joined()
    }

    /// `events` are the visible calendars' events around today; `recordServed` is whether the router serves the
    /// Record intent (D19).
    public init(events: [NowNextEvent<Key>], now: Date, calendar: Calendar, recordServed: Bool) {
        let timed = events.filter { !$0.isAllDay }
        let endOfToday = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        let running = timed.filter { $0.start <= now && now < $0.end }.min { lhs, rhs in
            lhs.start != rhs.start ? lhs.start > rhs.start : lhs.end < rhs.end
        }
        let upcoming = timed.filter { $0.start > now && $0.start < endOfToday }.min { $0.start < $1.start }
        var parts: [Part] = []
        if let running {
            let left = Int((running.end.timeIntervalSince(now) / 60).rounded(.up))
            parts += [.text("Now: "), .event(running.key, running.title), .text(", \(left) min left · ")]
        }
        if let upcoming {
            let minutes = Int((upcoming.start.timeIntervalSince(now) / 60).rounded(.up))
            let when =
                running == nil && minutes <= 60
                ? "in \(minutes) min" : "at \(CalendarTimeText.clockWithDayPeriod(upcoming.start, calendar: calendar))"
            parts += [.text("Next: "), .event(upcoming.key, upcoming.title), .text(" \(when)")]
            if upcoming.isArmed, recordServed { parts.append(.text(" · Halo will record")) }
        } else {
            parts.append(.text("Nothing else today"))
        }
        self.parts = parts
        current = running?.key
        next = upcoming?.key
    }
}

/// The grid's now line (D6, CD 2.5): 1 pt across today's column in ink-2 and across the other days in `rule`, a 7 pt
/// dot at today's leading edge and a Martian Mono time pill in the gutter on a `ground` knockout, drawn above the
/// blocks. Gold-ink only while Halo is live (listening, and recording once meetings exist); never gold at rest, never
/// red. Absent from a period without today.
public struct NowLine: Equatable, Sendable {
    public static var dotSize: CGFloat { 7 }
    public static var pillHeight: CGFloat { HaloTokens.Typography.monoMeta.lineHeight + 4 }

    /// Today's column index in the visible days.
    public let column: Int
    public let y: CGFloat
    public let pillText: String
    /// The time drawn on the line itself, minutes and day period kept: "2:18 PM".
    public let lineText: String
    public let accessibilityLabel: String
    /// Today's line, the dot and the pill text.
    public let ink: ColorToken
    public let otherDays: ColorToken
    public let knockout: ColorToken

    /// What today's rule and its time cover, from the top of the day: one point above the rule to the time's last line.
    public var mark: ClosedRange<CGFloat> {
        (y.rounded() - 1)...(y.rounded() + 2 + HaloTokens.Typography.monoMeta.lineHeight)
    }

    /// Every hour label whose frame intersects the pill, including a neighbor when the row is short.
    public let hiddenHours: Set<Int>

    public init?(
        now: Date, days: [Date], calendar: Calendar, rules: TimeGridRules, hourHeight: CGFloat, isLive: Bool
    ) {
        guard let column = days.firstIndex(where: { calendar.isDate($0, inSameDayAs: now) }),
            let minutes = rules.minuteSpan(now, now, days[column], calendar)
        else { return nil }
        self.column = column
        y = CGFloat(minutes.lowerBound) / 60 * hourHeight
        pillText = CalendarTimeText.clock(now, calendar: calendar)
        lineText = CalendarTimeText.clockWithDayPeriod(now, calendar: calendar)
        accessibilityLabel = "Now, \(lineText)"
        ink = isLive ? HaloTokens.Color.goldInk : HaloTokens.Color.ink2
        otherDays = HaloTokens.Color.rule
        knockout = HaloTokens.Color.ground
        let labelHeight = HaloTokens.Typography.monoMeta.lineHeight
        let pillTop = max(0, y - Self.pillHeight / 2)
        let pillBottom = pillTop + Self.pillHeight
        var covered: Set<Int> = []
        if hourHeight > 0 {
            for hour in TimeGutterView.labelHours {
                let top = TimeGutterView.labelTop(hour: hour, hourHeight: hourHeight)
                if pillTop < top + labelHeight && pillBottom > top { covered.insert(hour) }
            }
        }
        hiddenHours = covered
    }
}
