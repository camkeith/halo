import CoreGraphics
import Foundation

/// One day in a Year view mini month.
public struct YearDay: Equatable, Sendable {
    public var date: Date
    public var dayNumber: Int
    public var isInMonth: Bool
    public var isToday: Bool
    /// The neutral shading step, 0 to 3, from the day's event count.
    public var shade: Int
}

/// One mini month: its English name and 42 days from `CalendarGrid.month`.
public struct YearMonth: Equatable, Sendable {
    public var month: Date
    public var title: String
    public var days: [YearDay]
}

/// Year view (CD 2.7): twelve mini months, 4 by 3, or 3 by 4 under 900 pt, each day shaded in four neutral steps by
/// how many events it has. Never a calendar color, never gold.
public struct YearLayout: Equatable, Sendable {
    /// Below this width the months stack 3 by 4.
    public static var narrowWidth: CGFloat { 900 }

    public let months: [YearMonth]
    public let columns: Int
    public var rows: Int { months.count / columns }

    /// `counts` holds events per day, keyed by the day's start in `calendar`.
    public init(year date: Date, counts: [Date: Int], calendar: Calendar, today: Date, width: CGFloat) {
        let year = calendar.dateInterval(of: .year, for: date)?.start ?? date
        months = (0..<12).compactMap { offset in
            guard let month = calendar.date(byAdding: .month, value: offset, to: year) else { return nil }
            let grid = CalendarGrid.month(containing: month, calendar: calendar)
            return YearMonth(
                month: month, title: LibraryFormat.words(month, "LLLL", calendar: calendar),
                days: grid.days.map { day in
                    YearDay(
                        date: day.date, dayNumber: day.dayNumber, isInMonth: day.isInPeriod,
                        isToday: day.isInPeriod && calendar.isDate(day.date, inSameDayAs: today),
                        shade: day.isInPeriod ? Self.shade(forCount: counts[day.date] ?? 0) : 0)
                })
        }
        columns = width < Self.narrowWidth ? 3 : 4
    }

    /// No events, one or two, three or four, five or more.
    public static func shade(forCount count: Int) -> Int {
        switch count {
        case ..<1: 0
        case 1...2: 1
        case 3...4: 2
        default: 3
        }
    }

    /// The stone token for a step, darker (light) or lighter (dark) than `ground` at each step.
    public static func shadeToken(_ step: Int) -> ColorToken {
        switch step {
        case ..<1: HaloTokens.Color.ground
        case 1: HaloTokens.Color.sunken
        case 2: HaloTokens.Color.rule
        default: HaloTokens.Color.sidebarSelection
        }
    }
}
