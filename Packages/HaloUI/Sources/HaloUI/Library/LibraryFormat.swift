import Foundation
import HaloCore
import Synchronization

/// The library's date and time text (design.md D5). Times and numeric dates follow the calendar's locale and hour
/// cycle; words (weekdays, months in sentences) are English like the rest of Halo's copy, in the order the locale
/// puts them ("Friday, December 4" in en_US, "Friday 4 December" in en_GB). The calendar carries the time zone and
/// locale, so tests pin both.
public enum LibraryFormat {
    /// The start time in the Mac's hour cycle and the locale's own pattern (template `jmm`), never a padded 12-hour
    /// hour: "6:41 AM" and "3:42 PM" in en_US, "06:41" and "15:42" in en_GB.
    public static func time(_ date: Date, calendar: Calendar) -> String {
        clockTime(date, template: "jmm", calendar: calendar)
    }

    /// A time of day as the calendar's locale writes `template` (a `DateFormatter` template: "jmm", or "jmmss" with
    /// seconds). `j` takes the locale's hour cycle, the Mac's 24-hour setting included, so no pattern is hard-coded
    /// (owner rule: clock times follow the Mac).
    public static func clockTime(_ date: Date, template: String, calendar: Calendar) -> String {
        let locale = calendar.locale ?? .current
        // The hour cycle is in the key because the Mac's 24-hour switch can change it without changing the identifier.
        let key = [
            locale.identifier, String(describing: locale.hourCycle), "\(calendar.identifier)",
            calendar.timeZone.identifier, template,
        ].joined(separator: "|")
        let text = clockFormatters.withLock { cache in
            let formatter = cache[key] ?? DateFormatter()
            if cache[key] == nil {
                formatter.calendar = calendar
                formatter.locale = locale
                formatter.timeZone = calendar.timeZone
                formatter.setLocalizedDateFormatFromTemplate(template)
                cache[key] = formatter
            }
            return formatter.string(from: date)
        }
        // ICU puts a narrow no-break space before the day period; labels and Martian Mono read a plain space.
        return text.replacingOccurrences(of: "\u{202F}", with: " ")
    }

    /// Clock formatters by locale, hour cycle, calendar, time zone and template: a Timeline names a time per row, and
    /// making a formatter costs far more than using one.
    private static let clockFormatters = Mutex<[String: DateFormatter]>([:])

    /// A fixed-width localized numeric date: "12/04/2026" in en_US, "04/12/2026" in en_GB.
    public static func numericDate(_ date: Date, calendar: Calendar) -> String {
        var style = Date.FormatStyle().year(.defaultDigits).month(.twoDigits).day(.twoDigits)
        style.locale = calendar.locale ?? .current
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    /// A day header's date, short and worded: "Fri, Dec 4" in en_US, "Fri 4 Dec" in en_GB, with the year when it is
    /// not `now`'s year ("Fri, Dec 4, 2025").
    public static func headerDate(_ day: Date, calendar: Calendar, now: Date) -> String {
        let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: now)
        return words(day, sameYear ? "EEEdMMM" : "EEEdMMMy", calendar: calendar)
    }

    /// A row's day in a list ordered by something other than time: "Dec 3" in en_US, "3 Dec" in en_GB, with the year
    /// when it is not `now`'s year ("Nov 27, 2025").
    public static func rowDate(_ day: Date, calendar: Calendar, now: Date) -> String {
        let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: now)
        return words(day, sameYear ? "dMMM" : "dMMMy", calendar: calendar)
    }

    /// English words in the field order the calendar's locale gives `template` (a `DateFormatter` template such as
    /// "EEEEdMMMM").
    static func words(_ date: Date, _ template: String, calendar: Calendar) -> String {
        english(date, pattern(template, calendar: calendar), calendar: calendar)
    }

    private static func pattern(_ template: String, calendar: Calendar) -> String {
        let locale = calendar.locale ?? .current
        let key = "\(locale.identifier)|\(template)"
        if let hit = patterns.withLock({ $0[key] }) { return hit }
        let made = DateFormatter.dateFormat(fromTemplate: template, options: 0, locale: locale) ?? template
        patterns.withLock { $0[key] = made }
        return made
    }

    /// Patterns by locale and template, and English formatters by calendar, time zone and pattern: making either
    /// costs far more than using one, and a Timeline build names hundreds of days (improve-timeline K5).
    private static let patterns = Mutex<[String: String]>([:])
    private static let formatters = Mutex<[String: DateFormatter]>([:])

    /// True when the locale writes the month before the day ("December 4").
    static func monthFirst(_ calendar: Calendar) -> Bool {
        let format = pattern("dMMMM", calendar: calendar)
        guard let month = format.firstIndex(of: "M"), let day = format.firstIndex(of: "d") else { return false }
        return month < day
    }

    /// `pattern` as an exact `DateFormatter` pattern, in English, in the calendar's time zone.
    static func english(_ date: Date, _ pattern: String, calendar: Calendar) -> String {
        let key = "\(calendar.identifier)|\(calendar.timeZone.identifier)|\(pattern)"
        return formatters.withLock { formatters in
            if let formatter = formatters[key] { return formatter.string(from: date) }
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = calendar.timeZone
            formatter.dateFormat = pattern
            formatters[key] = formatter
            return formatter.string(from: date)
        }
    }

    /// A Timeline day header: "Today", "Yesterday", otherwise the weekday ("Friday").
    public static func dayHeader(_ day: Date, calendar: Calendar, now: Date) -> String {
        let today = calendar.startOfDay(for: now)
        let start = calendar.startOfDay(for: day)
        if start == today { return "Today" }
        if calendar.dateInterval(of: .day, for: start)?.end == today { return "Yesterday" }
        return english(start, "EEEE", calendar: calendar)
    }

    /// The day as a sentence names it: "Friday, December 4" (en_US) or "Friday 4 December" (en_GB), with the year
    /// when it is not `now`'s year.
    public static func dayPhrase(_ day: Date, calendar: Calendar, now: Date) -> String {
        let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: now)
        return words(day, sameYear ? "EEEEdMMMM" : "EEEEdMMMMyyyy", calendar: calendar)
    }

    /// The day as a VoiceOver label names it: "Friday, December 4" (en_US) or "Friday 4 December" (en_GB).
    public static func dayLabel(_ day: Date, calendar: Calendar) -> String {
        words(day, "EEEEdMMMM", calendar: calendar)
    }

    /// A range as a sentence names it, after "Nothing" or "No matches ... ", in the locale's order: "on Friday,
    /// December 4", "from December 1 to 7", "from November 30 to December 6" or "from December 30, 2026 to
    /// January 2, 2027" in en_US; "from 1 to 7 December" and "from 30 November to 6 December" in en_GB.
    public static func rangePhrase(_ range: DateInterval, calendar: Calendar, now: Date) -> String {
        let first = calendar.startOfDay(for: range.start)
        let last = calendar.lastCivilDay(of: range)
        if first == last { return "on " + dayPhrase(first, calendar: calendar, now: now) }
        let firstYear = calendar.component(.year, from: first)
        let lastYear = calendar.component(.year, from: last)
        let nowYear = calendar.component(.year, from: now)
        if firstYear != lastYear {
            return "from \(words(first, "dMMMMyyyy", calendar: calendar)) to "
                + words(last, "dMMMMyyyy", calendar: calendar)
        }
        let year = lastYear == nowYear ? "" : "yyyy"
        if calendar.component(.month, from: first) == calendar.component(.month, from: last) {
            if monthFirst(calendar) {
                let day = english(last, "d", calendar: calendar)
                let end = year.isEmpty ? day : day + ", " + english(last, "yyyy", calendar: calendar)
                return "from \(words(first, "dMMMM", calendar: calendar)) to " + end
            }
            return "from \(english(first, "d", calendar: calendar)) to "
                + words(last, "dMMMM" + year, calendar: calendar)
        }
        return "from \(words(first, "dMMMM", calendar: calendar)) to "
            + words(last, "dMMMM" + year, calendar: calendar)
    }

    /// A range in running text, preferring the chosen Lens preset when several describe the same days.
    public static func relativeRangePhrase(
        _ range: DateInterval, calendar: Calendar, now: Date, preset: DateRangePreset? = nil
    ) -> String {
        guard let named = preset ?? LensRangeOption.option(for: range, now: now, calendar: calendar).preset else {
            return rangePhrase(range, calendar: calendar, now: now)
        }
        let title = named.title.lowercased()
        return named == .last7Days || named == .last30Days ? "in the " + title : title
    }
}
