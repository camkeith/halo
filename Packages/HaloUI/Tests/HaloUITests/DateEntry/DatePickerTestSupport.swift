import Foundation

/// Pinned calendars and instants for the date picker suites: every test passes its own `now` and calendar, never
/// the real clock, time zone or locale (add-date-picker tasks, conventions).
enum PickerFixture {
    static func calendar(_ zone: String = "America/New_York", locale: String = "en_US", firstWeekday: Int = 1)
        -> Calendar
    {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        calendar.locale = Locale(identifier: locale)
        calendar.firstWeekday = firstWeekday
        return calendar
    }

    /// A Gregorian wall-clock time in `zone`.
    static func date(
        _ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0,
        in zone: String = "America/New_York"
    ) -> Date {
        calendar(zone).date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    static func utc(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    /// Monday, December 7, 2026, 6:44 PM in New York (the fixtures' now).
    static let now = date(2026, 12, 7, 18, 44)

    static let newYork = TimeZone(identifier: "America/New_York")!
    static let losAngeles = TimeZone(identifier: "America/Los_Angeles")!

    /// The day-aligned range from `first` to `last`, inclusive, in New York.
    static func days(_ first: (Int, Int, Int), _ last: (Int, Int, Int)) -> DateInterval {
        let end = calendar().date(byAdding: .day, value: 1, to: date(last.0, last.1, last.2))!
        return DateInterval(start: date(first.0, first.1, first.2), end: end)
    }

    /// Monotonic instants for the editor, independent of the fixture's civil clock.
    static let editStart = ContinuousClock.now
    static func at(_ seconds: Double) -> ContinuousClock.Instant {
        editStart.advanced(by: .milliseconds(Int64((seconds * 1_000).rounded())))
    }
}
