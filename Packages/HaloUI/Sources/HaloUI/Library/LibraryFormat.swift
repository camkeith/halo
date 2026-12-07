import Foundation

/// The library's date and time text (design.md D5). Times and numeric dates follow the calendar's locale and hour
/// cycle; words (weekdays, months in sentences) are English like the rest of Halo's copy. The calendar carries the
/// time zone and locale, so tests pin both.
public enum LibraryFormat {
    /// The start time in the user's hour cycle: "3:42 PM" in en_US, "15:42" in en_GB.
    public static func time(_ date: Date, calendar: Calendar) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.locale = calendar.locale ?? .current
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        // ICU puts a narrow no-break space before the day period; labels and Martian Mono read a plain space.
        return date.formatted(style).replacingOccurrences(of: "\u{202F}", with: " ")
    }

    /// A fixed-width localized numeric date: "12/04/2026" in en_US, "04/12/2026" in en_GB.
    public static func numericDate(_ date: Date, calendar: Calendar) -> String {
        var style = Date.FormatStyle().year(.defaultDigits).month(.twoDigits).day(.twoDigits)
        style.locale = calendar.locale ?? .current
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    /// A short English day for a time gutter that spans days: "3 Dec".
    public static func shortDay(_ date: Date, calendar: Calendar) -> String {
        english(date, "d MMM", calendar: calendar)
    }

    /// "Friday", "Friday, 4 December" or "Friday 4 December" in English, in the calendar's time zone.
    static func english(_ date: Date, _ pattern: String, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }

    /// A Timeline day header: "Today", "Yesterday", otherwise the weekday ("Friday").
    public static func dayHeader(_ day: Date, calendar: Calendar, now: Date) -> String {
        let today = calendar.startOfDay(for: now)
        let start = calendar.startOfDay(for: day)
        if start == today { return "Today" }
        if start == calendar.date(byAdding: .day, value: -1, to: today) { return "Yesterday" }
        return english(start, "EEEE", calendar: calendar)
    }

    /// The day as a sentence names it: "Friday, 4 December", with the year when it is not `now`'s year.
    public static func dayPhrase(_ day: Date, calendar: Calendar, now: Date) -> String {
        let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: now)
        return english(day, sameYear ? "EEEE, d MMMM" : "EEEE, d MMMM yyyy", calendar: calendar)
    }

    /// The day as a VoiceOver label names it: "Friday 4 December".
    public static func dayLabel(_ day: Date, calendar: Calendar) -> String {
        english(day, "EEEE d MMMM", calendar: calendar)
    }

    /// A range as a sentence names it, after "Nothing" or "No matches ... ": "on Friday, 4 December",
    /// "from 1 to 7 December", "from 30 November to 6 December" or "from 30 December 2026 to 2 January 2027".
    public static func rangePhrase(_ range: DateInterval, calendar: Calendar, now: Date) -> String {
        let first = calendar.startOfDay(for: range.start)
        let last = calendar.startOfDay(for: max(range.start, range.end.addingTimeInterval(-1)))
        if first == last { return "on " + dayPhrase(first, calendar: calendar, now: now) }
        let firstYear = calendar.component(.year, from: first)
        let lastYear = calendar.component(.year, from: last)
        let nowYear = calendar.component(.year, from: now)
        if firstYear != lastYear {
            return "from \(english(first, "d MMMM yyyy", calendar: calendar)) to "
                + english(last, "d MMMM yyyy", calendar: calendar)
        }
        let year = lastYear == nowYear ? "" : " yyyy"
        if calendar.component(.month, from: first) == calendar.component(.month, from: last) {
            return "from \(english(first, "d", calendar: calendar)) to "
                + english(last, "d MMMM" + year, calendar: calendar)
        }
        return "from \(english(first, "d MMMM", calendar: calendar)) to "
            + english(last, "d MMMM" + year, calendar: calendar)
    }

    /// A range relative to now when it is one of the range menu's presets ("today", "this week", "this month"),
    /// otherwise `rangePhrase`.
    public static func relativeRangePhrase(_ range: DateInterval, calendar: Calendar, now: Date) -> String {
        for option in [LensRangeOption.today, .thisWeek, .thisMonth] {
            if option.interval(now: now, calendar: calendar) == range { return option.title.lowercased() }
        }
        return rangePhrase(range, calendar: calendar, now: now)
    }
}
