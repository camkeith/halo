import CoreGraphics
import Foundation

/// One event as a Month cell lists it.
public struct MonthItem<Key: Hashable & Sendable>: Hashable, Sendable {
    public var key: Key
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var title: String
    /// The start time as the pill shows it, in the Mac's hour cycle.
    public var time: String

    public init(key: Key, start: Date, end: Date, isAllDay: Bool = false, title: String, time: String) {
        self.key = key
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.title = title
        self.time = time
    }
}

/// One pill in a Month cell (CD 2.7): a timed event with its color dot, title (at most two lines, cut at a word) and
/// time, or a bar for an all-day or multi-day event.
public struct MonthPill<Key: Hashable & Sendable>: Equatable, Sendable {
    public var key: Key
    public var titleLines: [String]
    /// Nil for a bar, or when a word of the title would not fit beside the time.
    public var time: String?
    public var isBar: Bool
    public var continuesBefore: Bool
    public var continuesAfter: Bool
    public var height: CGFloat
}

/// One day cell.
public struct MonthDayCell<Key: Hashable & Sendable>: Equatable, Sendable {
    public var date: Date
    public var dayNumber: Int
    /// Days outside the month draw in ink-3.
    public var isInMonth: Bool
    public var isToday: Bool
    public var pills: [MonthPill<Key>]
    /// Every row the overflow popover lists, in the same order as the pills.
    public var orderedKeys: [Key]
    /// Events of the day with no room in the cell.
    public var hiddenCount: Int

    /// "+2 more" on the cell's last line, opening the day overflow popover (D16).
    public var moreLabel: String? { hiddenCount > 0 ? "+\(hiddenCount) more" : nil }
}

/// Month view (CD 2.7, D3): six rows of seven days from `CalendarGrid.month`, each cell listing its bars then its
/// timed events, as many as fit, then "+N more".
public struct MonthLayout<Key: Hashable & Sendable>: Equatable, Sendable {
    /// The day number row at the top of a cell: the 22 pt disc, 4 pt below the cell's top rule so the rule never
    /// cuts it.
    public static var dayHeaderHeight: CGFloat { 26 }
    public static var horizontalPadding: CGFloat { 4 }
    public static var bottomPadding: CGFloat { 4 }
    public static var pillSpacing: CGFloat { 1 }
    /// Vertical padding inside a pill, each side.
    public static var pillPadding: CGFloat { 1 }
    public static var dotWidth: CGFloat { 4 }
    /// A bar's color stripe, at its leading edge.
    public static var stripeWidth: CGFloat { 3 }

    public let interval: DateInterval
    /// Six rows of seven cells.
    public let rows: [[MonthDayCell<Key>]]

    public init(
        month: Date, items: [MonthItem<Key>], calendar: Calendar, rules: TimeGridRules, today: Date, cellSize: CGSize,
        measure: some EventBlockTextMeasuring
    ) {
        let grid = CalendarGrid.month(containing: month, calendar: calendar)
        interval = grid.interval
        let cells = grid.days.map { day in
            Self.cell(
                day, items: items, calendar: calendar, rules: rules, today: today, size: cellSize, measure: measure)
        }
        rows = stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<min($0 + 7, cells.count)]) }
    }

    private static func covers(
        _ item: MonthItem<Key>, _ day: Date, calendar: Calendar, rules: TimeGridRules
    ) -> Bool {
        guard item.isAllDay else { return rules.minuteSpan(item.start, item.end, day, calendar) != nil }
        let span = rules.allDaySpan(item.start, item.end, calendar)
        let first = calendar.startOfDay(for: span.firstDay)
        guard let last = calendar.date(byAdding: .day, value: span.dayCount - 1, to: first) else { return false }
        let day = calendar.startOfDay(for: day)
        return day >= first && day <= last
    }

    private struct Entry {
        var index: Int
        var isBar: Bool
        var before: Bool
        var after: Bool
    }

    private static func cell(
        _ day: CalendarDay, items: [MonthItem<Key>], calendar: Calendar, rules: TimeGridRules, today: Date,
        size: CGSize, measure: some EventBlockTextMeasuring
    ) -> MonthDayCell<Key> {
        let previous = calendar.date(byAdding: .day, value: -1, to: day.date) ?? day.date
        let next = calendar.date(byAdding: .day, value: 1, to: day.date) ?? day.date
        var entries: [Entry] = []
        for (index, item) in items.enumerated() where covers(item, day.date, calendar: calendar, rules: rules) {
            let before = covers(item, previous, calendar: calendar, rules: rules)
            let after = covers(item, next, calendar: calendar, rules: rules)
            entries.append(Entry(index: index, isBar: item.isAllDay || before || after, before: before, after: after))
        }
        entries.sort { lhs, rhs in
            if lhs.isBar != rhs.isBar { return lhs.isBar }
            let left = items[lhs.index]
            let right = items[rhs.index]
            if left.start != right.start { return left.start < right.start }
            if left.end != right.end { return left.end > right.end }
            return lhs.index < rhs.index
        }

        let titleHeight = measure.lineHeight(of: .title)
        let textWidth = size.width - 2 * horizontalPadding
        let pills = entries.map { entry -> MonthPill<Key> in
            let item = items[entry.index]
            var time: String? = nil
            // What `MonthPillView` leaves the title: padding on each side, then the stripe or the dot and its gap.
            var titleWidth =
                textWidth - 2 * horizontalPadding - (entry.isBar ? stripeWidth : dotWidth + horizontalPadding)
            if !entry.isBar {
                let timeWidth = measure.width(of: item.time, role: .time) + horizontalPadding
                // The time gives way before a word of the title would break (NO TRUNCATION).
                let longestWord =
                    item.title.split(whereSeparator: \.isWhitespace)
                    .map { measure.width(of: String($0), role: .title) }.max() ?? 0
                if titleWidth - timeWidth >= longestWord {
                    time = item.time
                    titleWidth -= timeWidth
                }
            }
            let lines = Self.twoLines(item.title, width: max(1, titleWidth), measure: measure)
            return MonthPill(
                key: item.key, titleLines: lines, time: time, isBar: entry.isBar, continuesBefore: entry.before,
                continuesAfter: entry.after, height: CGFloat(lines.count) * titleHeight + 2 * pillPadding)
        }

        // Every pill when they all fit; otherwise as many as fit above the "+N more" line.
        let available = size.height - dayHeaderHeight - bottomPadding
        let total = pills.reduce(0) { $0 + $1.height } + CGFloat(max(0, pills.count - 1)) * pillSpacing
        var shown = pills.count
        if total > available {
            var used: CGFloat = 0
            shown = 0
            for pill in pills {
                let next = used + (shown == 0 ? 0 : pillSpacing) + pill.height
                guard next + pillSpacing + titleHeight <= available else { break }
                used = next
                shown += 1
            }
        }
        return MonthDayCell(
            date: day.date, dayNumber: day.dayNumber, isInMonth: day.isInPeriod,
            isToday: calendar.isDate(day.date, inSameDayAs: today), pills: Array(pills.prefix(shown)),
            orderedKeys: entries.map { items[$0.index].key }, hiddenCount: pills.count - shown)
    }

    /// A title over at most two lines, wrapped and cut at word boundaries (D28). A word wider than the line is cut
    /// once, with an ellipsis, and is not continued on the next line.
    static func twoLines(_ title: String, width: CGFloat, measure: some EventBlockTextMeasuring) -> [String] {
        let wrapped = EventBlockText.wrap(title, width: width, role: .title, measure: measure)
        func fitted(_ range: Range<String.Index>) -> String {
            EventBlockText.fitting(range, in: title, width: width, role: .title, measure: measure)
        }
        guard wrapped.count > 2 else { return wrapped.map(fitted) }
        let rest = title[wrapped[1].lowerBound...]
        let word = rest.prefix { !$0.isWhitespace } + EventBlockText.ellipsis
        if measure.width(of: String(word), role: .title) > width, title[..<rest.startIndex].last?.isWhitespace == true {
            // The second line has no room for a whole word and the ellipsis, so the first line carries the cut.
            return [EventBlockText.cut(title[...], width: width, role: .title, measure: measure)]
        }
        return [
            fitted(wrapped[0]),
            EventBlockText.cut(rest, width: width, role: .title, measure: measure),
        ]
    }
}
