import Foundation

/// Pinned calendars and dates for the date suites: every test passes its own `now` and calendar, never the
/// real clock, time zone or locale (add-date-picker tasks, conventions).
enum DateFixture {
    static func calendar(
        _ timeZone: String = "America/New_York", locale: String = "en_US", firstWeekday: Int = 1,
        identifier: Calendar.Identifier = .gregorian
    ) -> Calendar {
        var calendar = Calendar(identifier: identifier)
        calendar.locale = Locale(identifier: locale)
        calendar.timeZone = TimeZone(identifier: timeZone)!
        calendar.firstWeekday = firstWeekday
        return calendar
    }

    /// A Gregorian wall-clock time in `timeZone`.
    static func date(
        _ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0,
        in timeZone: String = "America/New_York"
    ) -> Date {
        calendar(timeZone).date(
            from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    /// An instant in UTC, for daylight saving cases.
    static func utc(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    /// Monday, December 7, 2026, 6:44:31 PM in New York.
    static let now = date(2026, 12, 7, 18, 44, 31)

    static func interval(_ start: Date, _ end: Date) -> DateInterval { DateInterval(start: start, end: end) }
}
