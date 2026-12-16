import Foundation

/// The range presets shared by the picker's range chips, the library Lens and the resolver's range phrases
/// (add-date-picker D5). Day-aligned with an exclusive end, in the Gregorian calendar of D18.
public enum DateRangePreset: CaseIterable, Hashable, Sendable {
    case today, thisWeek, last7Days, thisMonth, last30Days

    public var title: String {
        switch self {
        case .today: "Today"
        case .thisWeek: "This week"
        case .last7Days: "Last 7 days"
        case .thisMonth: "This month"
        case .last30Days: "Last 30 days"
        }
    }

    public func interval(now: Date, calendar: Calendar) -> DateInterval? {
        let gregorian = Calendar.gregorian(matching: calendar)
        switch self {
        case .today: return gregorian.dateInterval(of: .day, for: now)
        case .thisWeek: return gregorian.dateInterval(of: .weekOfYear, for: now)
        case .thisMonth: return gregorian.dateInterval(of: .month, for: now)
        case .last7Days, .last30Days:
            guard let today = gregorian.dateInterval(of: .day, for: now),
                let start = gregorian.adding(days: self == .last7Days ? -6 : -29, to: today.start)
            else { return nil }
            return DateInterval(start: start, end: today.end)
        }
    }
}

/// The single-day presets of the picker's chips (add-date-picker D5, D10).
public enum DatePreset: CaseIterable, Hashable, Sendable {
    case today, tomorrow, nextMonday, inAWeek

    public var title: String {
        switch self {
        case .today: "Today"
        case .tomorrow: "Tomorrow"
        case .nextMonday: "Next Monday"
        case .inAWeek: "In a week"
        }
    }

    /// The start of the preset's day. Next Monday is the first Monday after today (a week later on a Monday).
    public func day(now: Date, calendar: Calendar) -> Date? {
        let gregorian = Calendar.gregorian(matching: calendar)
        let today = gregorian.startOfDay(for: now)
        switch self {
        case .today: return today
        case .tomorrow: return gregorian.adding(days: 1, to: today)
        case .nextMonday: return gregorian.nearest(weekday: 2, from: today, forward: true, strictly: true)
        case .inAWeek: return gregorian.adding(days: 7, to: today)
        }
    }
}
