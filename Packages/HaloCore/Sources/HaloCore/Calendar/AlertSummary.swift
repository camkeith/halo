import Foundation

/// The event popover's Alerts row (add-calendar-views D13 row 7): "10 minutes before", "1 day before at 9:00 AM",
/// several joined by commas. English words with the Mac's clock format, as `RecurrenceSummary` writes them. Pure.
public enum AlertSummary {
    /// The row's words, earliest alert first, or nil without an alert. `start` and `calendar` are the event's as drawn.
    public static func text(_ alerts: [CalendarAlert], start: Date, isAllDay: Bool, calendar: Calendar) -> String? {
        guard !alerts.isEmpty else { return nil }
        func time(_ alert: CalendarAlert) -> Date {
            switch alert {
            case .relative(let offset): start.addingTimeInterval(offset)
            case .absolute(let date): date
            case .unsupported: .distantFuture
            }
        }
        return alerts.sorted { time($0) < time($1) }
            .map { words($0, start: start, isAllDay: isAllDay, calendar: calendar) }
            .joined(separator: ", ")
    }

    private static func words(_ alert: CalendarAlert, start: Date, isAllDay: Bool, calendar: Calendar) -> String {
        switch alert {
        case .unsupported: "Opens a file (set in Calendar)"
        case .absolute(let date): "\(day(date, calendar: calendar)) at \(clock(date, calendar: calendar))"
        case .relative(let offset) where isAllDay: allDay(offset, start: start, calendar: calendar)
        case .relative(let offset): timed(offset)
        }
    }

    /// "At time of event", "10 minutes before", "90 minutes before", "2 hours before", "1 day before".
    private static func timed(_ offset: TimeInterval) -> String {
        let minutes = Int((abs(offset) / 60).rounded())
        guard minutes > 0 else { return "At time of event" }
        return amount(minutes) + (offset < 0 ? " before" : " after")
    }

    /// An all-day event starts at midnight, so its alert is a day and a clock time: "1 day before at 9:00 AM".
    private static func allDay(_ offset: TimeInterval, start: Date, calendar: Calendar) -> String {
        let date = start.addingTimeInterval(offset)
        let days =
            calendar.dateComponents(
                [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: start)
            ).day ?? 0
        let when =
            days == 0
            ? "On the day" : amount(abs(days) * minutesPerDay) + (days > 0 ? " before" : " after")
        return "\(when) at \(clock(date, calendar: calendar))"
    }

    private static let minutesPerDay = 1_440

    private static func amount(_ minutes: Int) -> String {
        for (length, unit) in [(7 * minutesPerDay, "week"), (minutesPerDay, "day"), (60, "hour")]
        where minutes % length == 0 {
            return count(minutes / length, unit)
        }
        return count(minutes, "minute")
    }

    private static func count(_ value: Int, _ unit: String) -> String { "\(value) \(unit)\(value == 1 ? "" : "s")" }

    private static func clock(_ date: Date, calendar: Calendar) -> String {
        let style = Date.FormatStyle(
            date: .omitted, time: .shortened, locale: calendar.locale ?? .current, calendar: calendar,
            timeZone: calendar.timeZone)
        return date.formatted(style).replacingOccurrences(of: "\u{202F}", with: " ")
    }

    private static func day(_ date: Date, calendar: Calendar) -> String {
        date.formatted(
            Date.FormatStyle(
                date: .long, time: .omitted, locale: calendar.locale ?? .current, calendar: calendar,
                timeZone: calendar.timeZone))
    }
}
