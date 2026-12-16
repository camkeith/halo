import Foundation

/// Calendar clock times use `Date.FormatStyle` for the Mac's locale and hour cycle. The calendar carries the
/// display zone and the locale.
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

    /// "2:00 to 3:00 PM", "11:30 AM to 1:00 PM", "14:00 to 15:00": full clocks with the day period once when both
    /// ends share it, for the event popover's Date row.
    public static func clockRange(_ start: Date, _ end: Date, calendar: Calendar) -> String {
        let from = clockWithDayPeriod(start, calendar: calendar)
        let to = clockWithDayPeriod(end, calendar: calendar)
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

/// The event popover's Date row (add-calendar-views, calendar-popovers "Date row"): the lines in the display zone in
/// the Mac's locale and hour cycle, then a floating note, or, with Time zone support on, the times in the event's own
/// zone when its clock differs. Pure; the app supplies an all-day event's day span from `CalendarTimeRules`.
public enum PopoverDateRow {
    public enum Kind: Equatable, Sendable {
        /// A timed event in `eventZone`; nil is a floating event.
        case timed(eventZone: TimeZone?)
        /// An all-day event covering `dayCount` days from `firstDay`.
        case allDay(firstDay: Date, dayCount: Int)
    }

    public static let floatingLine = "Floating: same time in every time zone"

    public static func lines(start: Date, end: Date, kind: Kind, showsEventZone: Bool, calendar: Calendar)
        -> [String]
    {
        switch kind {
        case .allDay(let firstDay, let dayCount):
            guard dayCount > 1, let last = calendar.date(byAdding: .day, value: dayCount - 1, to: firstDay) else {
                return [day(firstDay, calendar: calendar), "All day"]
            }
            return ["\(dayRange(firstDay, last, calendar: calendar)) · All day, \(dayCount) days"]
        case .timed(let eventZone):
            var lines = [day(start, calendar: calendar), times(start, end, calendar: calendar)]
            guard let eventZone else { return lines + [floatingLine] }
            if showsEventZone, eventZone.secondsFromGMT(for: start) != calendar.timeZone.secondsFromGMT(for: start) {
                var zoned = calendar
                zoned.timeZone = eventZone
                lines.append("\(times(start, end, calendar: zoned)) \(cityName(eventZone)) time")
            }
            return lines
        }
    }

    /// "2:00 to 3:00 PM", or "10:00 PM to Tuesday, December 8, 2026, 7:00 AM" across days.
    private static func times(_ start: Date, _ end: Date, calendar: Calendar) -> String {
        if calendar.isDate(start, inSameDayAs: end)
            || end == calendar.startOfDay(for: end) && end > start
                && calendar.isDate(start, inSameDayAs: end.addingTimeInterval(-1))
        {
            return CalendarTimeText.clockRange(start, end, calendar: calendar)
        }
        return CalendarTimeText.clockWithDayPeriod(start, calendar: calendar) + " to " + day(end, calendar: calendar)
            + ", " + CalendarTimeText.clockWithDayPeriod(end, calendar: calendar)
    }

    /// "Monday, December 7, 2026".
    private static func day(_ date: Date, calendar: Calendar) -> String {
        date.formatted(style(calendar).weekday(.wide).month(.wide).day().year())
    }

    /// "December 7 to 9, 2026", "December 30 to January 2, 2027", "December 30, 2026 to January 2, 2027".
    private static func dayRange(_ first: Date, _ last: Date, calendar: Calendar) -> String {
        let base = style(calendar)
        let sameYear = calendar.isDate(first, equalTo: last, toGranularity: .year)
        if sameYear, calendar.isDate(first, equalTo: last, toGranularity: .month) {
            return "\(first.formatted(base.month(.wide).day())) to \(last.formatted(base.day())), "
                + last.formatted(base.year())
        }
        if sameYear {
            return "\(first.formatted(base.month(.wide).day())) to \(last.formatted(base.month(.wide).day())), "
                + last.formatted(base.year())
        }
        return "\(first.formatted(base.month(.wide).day().year())) to \(last.formatted(base.month(.wide).day().year()))"
    }

    /// "London" from "Europe/London", "New York" from "America/New_York".
    private static func cityName(_ zone: TimeZone) -> String {
        (zone.identifier.split(separator: "/").last.map(String.init) ?? zone.identifier)
            .replacingOccurrences(of: "_", with: " ")
    }

    private static func style(_ calendar: Calendar) -> Date.FormatStyle {
        var style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
        style.locale = calendar.locale ?? .current
        return style
    }
}
