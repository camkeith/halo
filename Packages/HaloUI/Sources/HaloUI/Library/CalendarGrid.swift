import Foundation

/// Calendar mode's grids (design.md D7): a week of seven days or a month of six rows of seven, starting on the
/// calendar's first weekday. Days are counted with the calendar, never in seconds, so a daylight-saving week still
/// has seven distinct days.
public struct CalendarGrid: Equatable, Sendable {
    public enum Period: Sendable, Equatable { case week, month }

    /// An arrow key in the grid.
    public enum Move: Sendable, Equatable { case left, right, up, down }

    /// A day cell lists at most this many items, then "+N more".
    public static let cellLimit = 3

    public let period: Period
    /// The visible week or month. Navigating sets the Lens range to it.
    public let interval: DateInterval
    public let days: [CalendarDay]
    public let calendar: Calendar

    /// The week that holds `date`.
    public static func week(containing date: Date, calendar: Calendar, items: [LibraryItem] = []) -> CalendarGrid {
        let interval = calendar.dateInterval(of: .weekOfYear, for: date)!
        return CalendarGrid(period: .week, interval: interval, start: interval.start, count: 7, calendar, items)
    }

    /// The month that holds `date`, as 42 days from the first weekday on or before the 1st.
    public static func month(containing date: Date, calendar: Calendar, items: [LibraryItem] = []) -> CalendarGrid {
        let interval = calendar.dateInterval(of: .month, for: date)!
        let lead = (calendar.component(.weekday, from: interval.start) - calendar.firstWeekday + 7) % 7
        let start = calendar.date(byAdding: .day, value: -lead, to: interval.start)!
        return CalendarGrid(period: .month, interval: interval, start: start, count: 42, calendar, items)
    }

    /// The period that holds `date`, of the same kind as this one.
    public func grid(containing date: Date, items: [LibraryItem] = []) -> CalendarGrid {
        switch period {
        case .week: Self.week(containing: date, calendar: calendar, items: items)
        case .month: Self.month(containing: date, calendar: calendar, items: items)
        }
    }

    /// The next or previous period (Previous Period, Next Period).
    public func shifted(by periods: Int, items: [LibraryItem] = []) -> CalendarGrid {
        let unit: Calendar.Component = period == .week ? .weekOfYear : .month
        return grid(containing: calendar.date(byAdding: unit, value: periods, to: interval.start)!, items: items)
    }

    /// Moves the focused day by one day (left, right) or one week (up, down). When the new day leaves the visible
    /// period, `interval` is the period that holds it, which the Lens range follows.
    public func move(_ move: Move, from day: Date) -> (focus: Date, interval: DateInterval) {
        let offset =
            switch move {
            case .left: -1
            case .right: 1
            case .up: -7
            case .down: 7
            }
        let focus = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: day))!
        if interval.start <= focus && focus < interval.end { return (focus, interval) }
        return (focus, grid(containing: focus).interval)
    }

    private init(
        period: Period, interval: DateInterval, start: Date, count: Int, _ calendar: Calendar, _ items: [LibraryItem]
    ) {
        self.period = period
        self.interval = interval
        self.calendar = calendar
        var byDay: [Date: [LibraryItem]] = [:]
        for item in items { byDay[calendar.startOfDay(for: item.createdAt), default: []].append(item) }
        days = (0..<count).map { offset in
            let day = calendar.date(byAdding: .day, value: offset, to: start)!
            let all = (byDay[day] ?? []).sorted { lhs, rhs in
                lhs.createdAt != rhs.createdAt ? lhs.createdAt < rhs.createdAt : lhs.id < rhs.id
            }
            return CalendarDay(
                date: day, dayNumber: calendar.component(.day, from: day),
                isInPeriod: interval.start <= day && day < interval.end,
                items: all.prefix(period == .week ? all.count : Self.cellLimit).map {
                    CalendarCellItem(
                        id: "\($0.kind.rawValue):\($0.id)", itemID: $0.id, kind: $0.kind,
                        time: LibraryFormat.time($0.createdAt, calendar: calendar), title: $0.displayTitle)
                },
                kindCounts: Dictionary(grouping: all, by: \.kind).mapValues(\.count),
                overflow: period == .week ? 0 : max(0, all.count - Self.cellLimit))
        }
    }
}

/// One item line in a day cell: the time in Martian Mono and the title or preview.
public struct CalendarCellItem: Equatable, Sendable, Identifiable {
    public let id: String
    public let itemID: String
    public let kind: ItemKind
    public let time: String
    public let title: String
}

/// One day cell. Days outside the month are drawn in ink-3.
public struct CalendarDay: Equatable, Sendable, Identifiable {
    public let date: Date
    public let dayNumber: Int
    public let isInPeriod: Bool
    /// At most three in a month cell; every item in a week column.
    public let items: [CalendarCellItem]
    /// Every item of the day by kind, for the cell's label.
    public let kindCounts: [ItemKind: Int]
    /// How many items "+N more" stands for.
    public let overflow: Int

    public var id: Date { date }

    /// "+2 more", or nil when every item is listed.
    public var overflowText: String? { overflow > 0 ? "+\(overflow) more" : nil }

    /// What choosing the day number or "+N more" does: Timeline with the Lens range set to the day.
    public func openAction(calendar: Calendar) -> CalendarOpen {
        CalendarOpen(mode: .timeline, range: calendar.dateInterval(of: .day, for: date)!)
    }
}

/// The result of opening a day from the calendar.
public struct CalendarOpen: Equatable, Sendable {
    public let mode: LibraryViewMode
    public let range: DateInterval
}
