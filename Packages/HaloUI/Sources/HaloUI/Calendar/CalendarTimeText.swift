import Foundation

/// Calendar clock times in the Mac's locale and hour cycle (CLOCK TIMES: `Date.FormatStyle`, never "HH:mm"). The
/// calendar carries the display zone and the locale.
public enum CalendarTimeText {
    /// "3:30 PM" in en_US, "15:30" in en_GB.
    public static func time(_ date: Date, calendar: Calendar) -> String {
        format(date, Date.FormatStyle(date: .omitted, time: .shortened), calendar: calendar)
    }

    /// The now pill's clock without a day period: "2:18" in en_US, "14:18" in en_GB.
    public static func clock(_ date: Date, calendar: Calendar) -> String {
        let text = time(date, calendar: calendar)
        return String(text.dropLast(suffix(text).count))
    }

    /// "2:00 to 3:00 PM", "11:00 AM to 1:00 PM", "14:00 to 15:00": the day period once when both ends share it.
    public static func range(_ start: Date, _ end: Date, calendar: Calendar) -> String {
        let from = time(start, calendar: calendar)
        let to = time(end, calendar: calendar)
        let fromPeriod = suffix(from)
        if !fromPeriod.isEmpty, fromPeriod == suffix(to) {
            return String(from.dropLast(fromPeriod.count)) + " to " + to
        }
        return from + " to " + to
    }

    /// The text after the last digit, such as " PM".
    private static func suffix(_ text: String) -> String {
        guard let last = text.lastIndex(where: \.isNumber) else { return "" }
        return String(text[text.index(after: last)...])
    }

    private static func format(_ date: Date, _ style: Date.FormatStyle, calendar: Calendar) -> String {
        var style = style
        style.locale = calendar.locale ?? .current
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        // ICU puts a narrow no-break space before the day period; labels and Martian Mono read a plain space.
        return date.formatted(style).replacingOccurrences(of: "\u{202F}", with: " ")
    }
}
