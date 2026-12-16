import Foundation

/// The day and cluster overflow popover's list (add-calendar-views D16): every event of the day or cluster, all-day
/// and multi-day first, then timed in start order (a longer event first on a tie), with a header, a selected row and
/// an optional pushed row. Pure; the App draws it.
public struct OverflowPopoverState<Key: Hashable & Sendable>: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public var key: Key
        public var title: String
        public var start: Date
        public var end: Date
        public var isAllDay: Bool

        public init(key: Key, title: String, start: Date, end: Date, isAllDay: Bool) {
            self.key = key
            self.title = title
            self.start = start
            self.end = end
            self.isAllDay = isAllDay
        }
    }

    /// Rows visible before the list scrolls (D16).
    public static var visibleRowLimit: Int { 10 }
    /// The popover's width in the list and when a row is pushed, so it never widens (D12, review M2).
    public static var width: Double { 320 }

    public let rows: [Row]
    public let header: String
    /// The selected row; the first one when the popover opens (B1).
    public private(set) var selected: Key?
    /// The row whose content is pushed in place, if any.
    public private(set) var pushed: Key?

    /// A day's overflow: the header is the day ("Wednesday, December 9").
    public init(day: Date, rows: [Row], calendar: Foundation.Calendar) {
        self.init(rows: rows, header: Self.dayTitle(day, calendar: calendar))
    }

    /// A cluster's overflow: the header is the day and the cluster's span ("Wednesday, December 9 · 2:00 to 4:00 PM").
    public init(clusterOf rows: [Row], calendar: Foundation.Calendar) {
        let ordered = Self.order(rows)
        let start = ordered.map(\.start).min() ?? Date()
        let end = ordered.map(\.end).max() ?? start
        let header =
            "\(Self.dayTitle(start, calendar: calendar)) · \(CalendarTimeText.range(start, end, calendar: calendar))"
        self.init(rows: ordered, header: header)
    }

    private init(rows: [Row], header: String) {
        self.rows = Self.order(rows)
        self.header = header
        selected = self.rows.first?.key
    }

    /// All-day first (in start order), then timed by start, longer first on a tie.
    public static func order(_ rows: [Row]) -> [Row] {
        rows.sorted { lhs, rhs in
            if lhs.isAllDay != rhs.isAllDay { return lhs.isAllDay }
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.end > rhs.end
        }
    }

    /// True when the list scrolls (more than 10 rows).
    public var scrolls: Bool { rows.count > Self.visibleRowLimit }

    /// ↑ ↓ on the list: moves the selection, clamped; never leaves the popover.
    public mutating func move(_ step: Int) {
        guard !rows.isEmpty else { return }
        let index = selected.flatMap { key in rows.firstIndex { $0.key == key } } ?? 0
        selected = rows[min(max(index + step, 0), rows.count - 1)].key
    }

    /// Return or a click: pushes the row's content in place and selects it.
    public mutating func push(_ key: Key) {
        guard rows.contains(where: { $0.key == key }) else { return }
        selected = key
        pushed = key
    }

    /// ← or Esc on a pushed row: back to the list with the row still selected. False when nothing was pushed, so Esc
    /// closes the popover instead.
    @discardableResult public mutating func back() -> Bool {
        guard pushed != nil else { return false }
        pushed = nil
        return true
    }

    /// The header button opens Day view, except in Day view, where the user already is (D16).
    public static func showsOpenInDayView(inDayView: Bool) -> Bool { !inDayView }

    static func dayTitle(_ day: Date, calendar: Foundation.Calendar) -> String {
        var style = Date.FormatStyle.dateTime.weekday(.wide).month(.wide).day()
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        style.locale = calendar.locale ?? .current
        return day.formatted(style)
    }
}
