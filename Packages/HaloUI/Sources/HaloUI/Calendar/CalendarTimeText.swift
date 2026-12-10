import Foundation

/// Calendar clock times in the Mac's locale and hour cycle (CLOCK TIMES: `Date.FormatStyle`, never "HH:mm"). The
/// calendar carries the display zone and the locale.
public enum CalendarTimeText {
    /// "3:30 PM" in en_US, "15:30" in en_GB. An exact hour drops the zero minutes: "3 PM", "15".
    public static func time(_ date: Date, calendar: Calendar) -> String {
        omittingZeroMinutes(clockWithDayPeriod(date, calendar: calendar))
    }

    /// A full clock for Now and Next: "2:00 PM", "2:18 PM", "14:00".
    public static func clockWithDayPeriod(_ date: Date, calendar: Calendar) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.locale = calendar.locale ?? .current
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        // ICU puts a narrow no-break space before the day period; Martian Mono reads a plain space.
        return date.formatted(style).replacingOccurrences(of: "\u{202F}", with: " ")
    }

    /// The gutter clock without a day period, minutes kept: "2:00", "2:18", "14:18". Never a bare hour.
    public static func clock(_ date: Date, calendar: Calendar) -> String {
        let text = clockWithDayPeriod(date, calendar: calendar)
        return String(text.dropLast(suffix(text).count))
    }

    /// "2 to 3 PM", "11 AM to 1 PM", "14 to 15": the day period once when both ends share it.
    public static func range(_ start: Date, _ end: Date, calendar: Calendar) -> String {
        let from = time(start, calendar: calendar)
        let to = time(end, calendar: calendar)
        let fromPeriod = suffix(from)
        if !fromPeriod.isEmpty, fromPeriod == suffix(to) {
            return String(from.dropLast(fromPeriod.count)) + " to " + to
        }
        return from + " to " + to
    }

    /// Drop ":00" when the minutes are zero. "3:05" and "14:18" stay.
    private static func omittingZeroMinutes(_ text: String) -> String {
        guard let range = text.range(of: ":00") else { return text }
        let after = text[range.upperBound...]
        if after.first?.isNumber == true { return text }
        var out = text
        out.removeSubrange(range)
        return out
    }

    /// The text after the last digit, such as " PM".
    private static func suffix(_ text: String) -> String {
        guard let last = text.lastIndex(where: \.isNumber) else { return "" }
        return String(text[text.index(after: last)...])
    }
}
