import Foundation

/// The write half of the calendar's time rules (add-calendar-editing D15; `CalendarTimeRules` holds the read half).
/// Grid values are in the display zone, so a floating or all-day event must be turned back into the fetch zone's wall
/// clock before it is saved or it moves by the zone difference. This is the one place that does it.
public enum CalendarWriteTimes {
    /// A new timed event's length (D16: no setting; the editor shows it).
    public static let defaultMinutes = 60
    /// The shortest event a drag can make (D15).
    public static let snapMinutes = 15

    /// An all-day event's stored `endDate` is the midnight after its last day, the convention the shipped reader
    /// round-trips: `CalendarTimeRules.allDaySpan` takes that or 11:59:59 PM of the last day, and reads the start of
    /// the last day as one day short for a multi-day event. Probe answer 1.1 (a) says what EventKit normalizes a
    /// saved value to; nothing else in the code depends on the convention.
    public static let allDayEndIsExclusiveMidnight = true

    /// Where a new event goes when the person gave a moment rather than a slot: the next half hour, 60 minutes long.
    /// A time the day's clock change skips resolves forward, as rule (b) does.
    public static func newEvent(at date: Date, calendar: Calendar) -> DateInterval {
        let start = nextHalfHour(after: date, calendar: calendar)
        let end =
            calendar.date(byAdding: .minute, value: defaultMinutes, to: start)
            ?? start.addingTimeInterval(Double(defaultMinutes) * 60)
        return DateInterval(start: start, end: max(start, end))
    }

    /// The next half hour at or after `date`: `date` itself when it sits exactly on one.
    public static func nextHalfHour(after date: Date, calendar: Calendar) -> Date {
        let parts = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
        let hour = parts.hour ?? 0
        let minute = parts.minute ?? 0
        let onBoundary = minute % 30 == 0 && (parts.second ?? 0) == 0 && (parts.nanosecond ?? 0) == 0
        let minutes = onBoundary ? hour * 60 + minute : ((hour * 60 + minute) / 30 + 1) * 30
        let day = calendar.startOfDay(for: date)
        guard minutes < CalendarTimeRules.minutesPerDay else {
            return CalendarTimeRules.addingDays(1, to: day, in: calendar) ?? day
        }
        return CalendarTimeRules.resolve(hour: minutes / 60, minute: minutes % 60, onDay: day, in: calendar) ?? date
    }

    /// The dates to store for `draft` (D15). A zoned timed event keeps its instant; a floating or all-day one keeps
    /// its wall clock, read in `displayZone` and written in `fetchZone` (the default time zone the write runs in).
    public static func storedDates(for draft: CalendarEventDraft, displayZone: TimeZone, fetchZone: TimeZone)
        -> (start: Date, end: Date)
    {
        guard draft.isAllDay || draft.timeZone == nil else { return (draft.start, max(draft.start, draft.end)) }
        let start = CalendarTimeRules.wallClockDate(draft.start, from: displayZone, to: fetchZone) ?? draft.start
        let end = CalendarTimeRules.wallClockDate(draft.end, from: displayZone, to: fetchZone) ?? draft.end
        guard draft.isAllDay else { return (start, max(start, end)) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = fetchZone
        return allDay(from: start, to: max(start, end), in: calendar)
    }

    /// The stored dates of an all-day event whose drawn span runs from `start` to the exclusive `end` the grid uses:
    /// midnight on the first day to midnight after the last, snapped to whole days in `calendar`'s zone.
    public static func allDay(from start: Date, to end: Date, in calendar: Calendar) -> (start: Date, end: Date) {
        let span = CalendarTimeRules.allDaySpan(start: start, end: end, in: calendar)
        let days = allDayEndIsExclusiveMidnight ? span.dayCount : span.dayCount - 1
        let last = CalendarTimeRules.addingDays(days, to: span.firstDay, in: calendar)
        return (span.firstDay, last ?? span.firstDay)
    }

    /// The last second of `day`: where a repeat ends whose last day is `day`. EventKit repeats an event up to and
    /// including that moment, so the start of the day would leave the day itself out.
    public static func lastMoment(of day: Date, in calendar: Calendar) -> Date {
        calendar.dateInterval(of: .day, for: day)?.end.addingTimeInterval(-1) ?? day
    }

    /// `recurrence` with its end date at the same wall clock in another zone, for a floating or all-day event, so its
    /// last day stays the day that was picked.
    public static func movingEnd(of recurrence: CalendarRecurrence?, from sourceZone: TimeZone, to zone: TimeZone)
        -> CalendarRecurrence?
    {
        guard case .rule(var rule)? = recurrence, case .date(let date)? = rule.end,
            let moved = CalendarTimeRules.wallClockDate(date, from: sourceZone, to: zone)
        else { return recurrence }
        rule.end = .date(moved)
        return .rule(rule)
    }

    /// An absolute alert moves with the event's start (D7 step 6). A relative one needs nothing, and an alert Halo
    /// cannot describe is never touched.
    public static func shifting(_ alerts: [CalendarAlert], by seconds: TimeInterval) -> [CalendarAlert] {
        guard seconds != 0 else { return alerts }
        return alerts.map { alert in
            guard case .absolute(let date) = alert else { return alert }
            return .absolute(date.addingTimeInterval(seconds))
        }
    }
}
