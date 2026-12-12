import Foundation

/// Which date `DateDefaults.recordedDate` chose, so the caller can say it in its UI.
public enum RecordedDateSource: Hashable, Sendable {
    case recording, file
}

/// The values a new date field starts with (add-date-picker D5). Pure functions of their inputs; every one works
/// in the Gregorian calendar derived from the calendar it is given (D18).
public enum DateDefaults {
    /// The latest boundary at or before `date`, by the date's local minute (so +5:45 zones round on their own
    /// clock and a repeated fall-back hour stays in its own occurrence). Only positive divisors of 60 are
    /// supported; other minute intervals use the five-minute default.
    public static func roundedDown(_ date: Date, toMinutes minutes: Int = 5, calendar: Calendar) -> Date {
        let interval = minutes > 0 && 60.isMultiple(of: minutes) ? minutes : 5
        let gregorian = Calendar.gregorian(matching: calendar)
        let parts = gregorian.dateComponents([.minute, .second, .nanosecond], from: date)
        let extra = Double((parts.minute ?? 0) % interval * 60 + (parts.second ?? 0))
        return date.addingTimeInterval(-extra - Double(parts.nanosecond ?? 0) / 1_000_000_000)
    }

    /// The linked calendar event's start when there is one, else `now` rounded down to 5 minutes.
    public static func meetingStart(now: Date, linkedEventStart: Date?, calendar: Calendar) -> Date {
        linkedEventStart ?? roundedDown(now, calendar: calendar)
    }

    /// The recording's own creation date, else the file's creation date, else nil.
    public static func recordedDate(recordingCreated: Date?, fileCreated: Date?) -> (
        date: Date, source: RecordedDateSource
    )? {
        if let recordingCreated { return (recordingCreated, .recording) }
        if let fileCreated { return (fileCreated, .file) }
        return nil
    }

    /// Empty (nil) until a phrase resolves with the upcoming preference.
    public static func dueDate(phrase: String?, now: Date, resolver: DateResolver) -> ResolvedDate? {
        guard let phrase else { return nil }
        return resolver.resolve(phrase, now: now, preference: .upcoming)
    }

    /// 9:00 AM local on the due day; when that is not after `now`, the first 5-minute boundary at least
    /// 5 minutes after `now`, so a reminder is never in the past.
    public static func reminder(dueDay: Date, now: Date, calendar: Calendar) -> Date {
        let gregorian = Calendar.gregorian(matching: calendar)
        let morning = gregorian.date(TimeOfDay(hour: 9, minute: 0), on: gregorian.startOfDay(for: dueDay))
        if let morning, morning > now { return morning }
        let soonest = now.addingTimeInterval(5 * 60)
        let boundary = roundedDown(soonest, calendar: calendar)
        return boundary == soonest ? boundary : boundary.addingTimeInterval(5 * 60)
    }

    /// The current range when there is one, else the last 7 days (today and the six days before).
    public static func rangeOpening(current: DateInterval?, now: Date, calendar: Calendar) -> DateInterval? {
        current ?? DateRangePreset.last7Days.interval(now: now, calendar: calendar)
    }
}
