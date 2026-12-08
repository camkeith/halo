import Foundation

/// The calendar's time rules (CD 2.2 rules a to g, add-calendar-views D4), shared by the grid's layout and the
/// popover's date line. Every function takes the display `Calendar` (its time zone is the display zone) and never
/// reads or sets `NSTimeZone.default`. Rules (c, the move half) and (f) are write rules and belong to
/// add-calendar-editing.
public enum CalendarTimeRules {
    /// Minutes in a day column: 24 rows whatever the day's length (rule a).
    public static let minutesPerDay = 24 * 60

    /// (a) The wall-clock minute of `date` in the display zone (hour times 60 plus minutes and seconds), never
    /// seconds since midnight, so events after a DST change sit at their clock time.
    public static func wallClockMinute(of date: Date, in calendar: Calendar) -> Double {
        let parts = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
        let seconds = Double(parts.second ?? 0) + Double(parts.nanosecond ?? 0) / 1e9
        return Double((parts.hour ?? 0) * 60 + (parts.minute ?? 0)) + seconds / 60
    }

    /// (a) The vertical span, in wall-clock minutes from 0 to 1,440, that `start` to `end` covers in the day column of
    /// `day`, or nil when it does not touch that day. A part before the day starts at 0 and a part after it ends at
    /// 1,440, so an event across midnight splits across its days. On a 23-hour day the skipped hour is an empty row; on
    /// a 25-hour day the repeated hour's events overlap in one row, and an event whose end's clock time goes back draws
    /// its length from its start.
    public static func minuteSpan(start: Date, end: Date, onDay day: Date, in calendar: Calendar)
        -> ClosedRange<Double>?
    {
        let dayStart = calendar.startOfDay(for: day)
        guard let nextDay = calendar.date(byAdding: .day, value: 1, to: dayStart) else { return nil }
        let end = max(start, end)
        let touches = start == end ? (start >= dayStart && start < nextDay) : (start < nextDay && end > dayStart)
        guard touches else { return nil }
        let top = start <= dayStart ? 0 : wallClockMinute(of: start, in: calendar)
        var bottom = end >= nextDay ? Double(minutesPerDay) : wallClockMinute(of: end, in: calendar)
        if bottom < top {
            // The end's clock time went back across a fall-back change: draw the length from the start instead.
            bottom = min(Double(minutesPerDay), top + end.timeIntervalSince(start) / 60)
        }
        return top...bottom
    }

    /// (b) The moment `hour`:`minute` on `day`'s date in the display zone. A time a spring-forward change skips
    /// resolves forward with `.nextTimePreservingSmallerComponents` (2:30 AM is 3:30 AM); a fall-back time that occurs
    /// twice takes the first.
    public static func resolve(hour: Int, minute: Int, onDay day: Date, in calendar: Calendar) -> Date? {
        let dayStart = calendar.startOfDay(for: day)
        if hour == 0, minute == 0 { return dayStart }
        return calendar.nextDate(
            after: dayStart, matching: DateComponents(hour: hour, minute: minute, second: 0),
            matchingPolicy: .nextTimePreservingSmallerComponents, repeatedTimePolicy: .first, direction: .forward)
    }

    /// (c) `days` calendar days from `date` in the display zone, keeping the clock time across a DST change (never
    /// 86,400 s steps).
    public static func addingDays(_ days: Int, to date: Date, in calendar: Calendar) -> Date? {
        calendar.date(byAdding: .day, value: days, to: date)
    }

    /// (d) The moment that shows `date`'s wall clock from `sourceZone` in `displayZone`: how a floating or all-day
    /// event, which EventKit returns in the default time zone of the fetch, sits at the same wall time in every
    /// display zone.
    public static func wallClockDate(_ date: Date, from sourceZone: TimeZone, to displayZone: TimeZone) -> Date? {
        guard sourceZone != displayZone else { return date }
        var source = Calendar(identifier: .gregorian)
        source.timeZone = sourceZone
        var display = Calendar(identifier: .gregorian)
        display.timeZone = displayZone
        let parts = source.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard let day = display.date(from: DateComponents(year: parts.year, month: parts.month, day: parts.day)),
            let moment = resolve(hour: parts.hour ?? 0, minute: parts.minute ?? 0, onDay: day, in: display)
        else { return nil }
        return moment.addingTimeInterval(Double(parts.second ?? 0))
    }

    /// (d) Where an occurrence's `date` draws in the display zone: by wall clock for a floating (`eventZone` nil) or
    /// all-day event, as the absolute moment otherwise. `fetchZone` is the default time zone the fetch ran in.
    public static func displayDate(
        _ date: Date, eventZone: TimeZone?, isAllDay: Bool, fetchZone: TimeZone, displayZone: TimeZone
    ) -> Date {
        guard isAllDay || eventZone == nil else { return date }
        return wallClockDate(date, from: fetchZone, to: displayZone) ?? date
    }

    /// The calendar days an all-day event covers: the first day's start and the number of days.
    public struct AllDaySpan: Hashable, Sendable {
        public var firstDay: Date
        public var dayCount: Int
    }

    /// (e) The day span of an all-day event from the calendar days of `start` and of `end` minus one second, so an end
    /// at 11:59:59 PM of the last day and an end at the midnight after it give the same span.
    public static func allDaySpan(start: Date, end: Date, in calendar: Calendar) -> AllDaySpan {
        let firstDay = calendar.startOfDay(for: start)
        let lastDay = calendar.startOfDay(for: max(start, end.addingTimeInterval(-1)))
        let days = calendar.dateComponents([.day], from: firstDay, to: lastDay).day ?? 0
        return AllDaySpan(firstDay: firstDay, dayCount: max(1, days + 1))
    }

    /// (g) The fetch interval for a shown `period`, widened by one calendar day on each side so floating and all-day
    /// events near its edges are never missed in another display zone.
    public static func fetchInterval(for period: DateInterval, in calendar: Calendar) -> DateInterval {
        let start = addingDays(-1, to: period.start, in: calendar) ?? period.start
        let end = addingDays(1, to: period.end, in: calendar) ?? period.end
        return DateInterval(start: start, end: max(start, end))
    }
}
