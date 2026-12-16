import Foundation
import HaloCore

/// The words of the shared date control (add-date-picker D9, D10, D12): one wording for the field, the popover's
/// preview and Apply's label. Day words are English in the locale's field order (`LibraryFormat.words`); times
/// follow the calendar's locale and hour cycle through `Date.FormatStyle` (CLOCK TIMES: never a fixed pattern).
/// `calendar` is the Mac's calendar; `timeZone` is the value's own zone, named only when it differs.
public enum DateEntryFormat {
    /// The field's VoiceOver hint.
    public static let fieldHint = "Opens a calendar."
    /// An empty optional field's default placeholder.
    public static let defaultPlaceholder = "Add Date"

    /// "Today", "Tomorrow", "Yesterday", else "Tue, Dec 9" (with the year when it is not `now`'s year); with a
    /// time ", 2:30 PM" in the Mac's hour cycle; then the zone's short name when it differs ("Today, 11:30 AM PST").
    public static func text(_ date: Date, hasTime: Bool, timeZone: TimeZone, calendar: Calendar, now: Date) -> String {
        compose(date, hasTime: hasTime, timeZone: timeZone, calendar: calendar, now: now, spellDay: false)
    }

    /// `text`, with the date spelled after a relative word: "Tomorrow, Tue, Dec 8, 6:00 PM".
    public static func previewText(_ date: Date, hasTime: Bool, timeZone: TimeZone, calendar: Calendar, now: Date)
        -> String
    {
        compose(date, hasTime: hasTime, timeZone: timeZone, calendar: calendar, now: now, spellDay: true)
    }

    /// The field's VoiceOver value: `text` with the zone spelled out after a comma ("Today, 2:30 PM, Pacific
    /// Standard Time"), or the placeholder when there is no value.
    public static func accessibilityValue(
        _ date: Date?, hasTime: Bool, timeZone: TimeZone, calendar: Calendar, now: Date,
        placeholder: String = defaultPlaceholder
    ) -> String {
        guard let date else { return placeholder }
        let words = dayAndTime(
            date, hasTime: hasTime, timeZone: timeZone, calendar: calendar, now: now, spellDay: false)
        guard hasTime, let zone = zoneName(timeZone, for: date, calendar: calendar, short: false) else { return words }
        return words + ", " + zone
    }

    /// The time alone in the Mac's hour cycle and the value's zone: "2:30 PM" on en_US, "14:30" on en_GB.
    public static func timeText(_ date: Date, timeZone: TimeZone, calendar: Calendar) -> String {
        var style = Date.FormatStyle().hour(.defaultDigits(amPM: .abbreviated)).minute(.twoDigits)
        style.locale = calendar.locale ?? .current
        style.calendar = Calendar(identifier: .gregorian)
        style.timeZone = timeZone
        // ICU puts a narrow no-break space before the day period; labels read a plain space (as `LibraryFormat.time`).
        return date.formatted(style).replacingOccurrences(of: "\u{202F}", with: " ")
    }

    /// 2:30 in the afternoon in the Mac's hour cycle, for the time field's error: "2:30 PM" or "14:30".
    public static func timeExample(calendar: Calendar) -> String {
        let utc = TimeZone(identifier: "UTC")!
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = utc
        let example = gregorian.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: 14, minute: 30))!
        return timeText(example, timeZone: utc, calendar: calendar)
    }

    /// A range's days and count: "Dec 1 to 7 · 7 days".
    public static func rangeText(_ range: DateInterval, calendar: Calendar, now: Date) -> String {
        let count = dayCount(range, calendar: calendar)
        return rangeWords(range, calendar: calendar, now: now) + " · \(count) " + (count == 1 ? "day" : "days")
    }

    /// A range's days in short words, in the locale's order: "Dec 1 to 7", "Nov 28 to Dec 3", "Dec 30, 2026 to
    /// Jan 2, 2027" (en_US); "1 to 7 Dec", "28 Nov to 3 Dec" (en_GB); one day reads "Dec 7". The year is added
    /// when the range does not end in `now`'s year.
    public static func rangeWords(_ range: DateInterval, calendar: Calendar, now: Date) -> String {
        let calendar = Calendar.gregorian(matching: calendar)
        let first = calendar.startOfDay(for: range.start)
        let last = calendar.lastCivilDay(of: range)
        let firstYear = calendar.component(.year, from: first)
        let lastYear = calendar.component(.year, from: last)
        let year = lastYear == calendar.component(.year, from: now) ? "" : "y"
        if first == last { return LibraryFormat.words(first, "dMMM" + year, calendar: calendar) }
        if firstYear != lastYear {
            return LibraryFormat.words(first, "dMMMy", calendar: calendar) + " to "
                + LibraryFormat.words(last, "dMMMy", calendar: calendar)
        }
        let sameMonth = calendar.component(.month, from: first) == calendar.component(.month, from: last)
        if sameMonth, LibraryFormat.monthFirst(calendar) {
            let day = LibraryFormat.english(last, "d", calendar: calendar)
            let end = year.isEmpty ? day : day + ", " + LibraryFormat.english(last, "yyyy", calendar: calendar)
            return LibraryFormat.words(first, "dMMM", calendar: calendar) + " to " + end
        }
        let start =
            sameMonth
            ? LibraryFormat.english(first, "d", calendar: calendar)
            : LibraryFormat.words(first, "dMMM", calendar: calendar)
        return start + " to " + LibraryFormat.words(last, "dMMM" + year, calendar: calendar)
    }

    /// Calendar days touched by a half-open range (a daylight saving day is still one day).
    public static func dayCount(_ range: DateInterval, calendar: Calendar) -> Int {
        let calendar = Calendar.gregorian(matching: calendar)
        let first = calendar.startOfDay(for: range.start)
        let last = calendar.lastCivilDay(of: range)
        var neutral = calendar
        neutral.timeZone = TimeZone(secondsFromGMT: 0)!
        // Count civil dates without inheriting a missing midnight's wall time.
        let fields: Set<Calendar.Component> = [.era, .year, .month, .day]
        guard let firstDate = neutral.date(from: calendar.dateComponents(fields, from: first)),
            let lastDate = neutral.date(from: calendar.dateComponents(fields, from: last))
        else { return 1 }
        return (neutral.dateComponents([.day], from: firstDate, to: lastDate).day ?? 0) + 1
    }

    // MARK: Parts

    private static func compose(
        _ date: Date, hasTime: Bool, timeZone: TimeZone, calendar: Calendar, now: Date, spellDay: Bool
    ) -> String {
        let words = dayAndTime(
            date, hasTime: hasTime, timeZone: timeZone, calendar: calendar, now: now, spellDay: spellDay)
        guard hasTime, let zone = zoneName(timeZone, for: date, calendar: calendar, short: true) else { return words }
        return words + " " + zone
    }

    private static func dayAndTime(
        _ date: Date, hasTime: Bool, timeZone: TimeZone, calendar: Calendar, now: Date, spellDay: Bool
    ) -> String {
        var local = Calendar.gregorian(matching: calendar)
        local.timeZone = timeZone
        let header = LibraryFormat.headerDate(date, calendar: local, now: now)
        var day = header
        if let relative = relativeWord(date, calendar: local, now: now) {
            day = spellDay ? relative + ", " + header : relative
        }
        guard hasTime else { return day }
        return day + ", " + timeText(date, timeZone: timeZone, calendar: calendar)
    }

    private static func relativeWord(_ date: Date, calendar: Calendar, now: Date) -> String? {
        let day = calendar.startOfDay(for: date)
        guard let today = calendar.dateInterval(of: .day, for: now) else { return nil }
        if day == today.start { return "Today" }
        if day == today.end { return "Tomorrow" }
        if let interval = calendar.dateInterval(of: .day, for: day), interval.end == today.start {
            return "Yesterday"
        }
        return nil
    }

    /// The zone's name on the value's own date when it differs from the Mac's: short ("PST", "PDT", "GMT-8" on
    /// en_GB) or spelled out ("Pacific Daylight Time").
    static func zoneName(_ zone: TimeZone, for date: Date, calendar: Calendar, short: Bool) -> String? {
        guard zone != calendar.timeZone else { return nil }
        let daylight = zone.isDaylightSavingTime(for: date)
        let style: NSTimeZone.NameStyle =
            short ? (daylight ? .shortDaylightSaving : .shortStandard) : (daylight ? .daylightSaving : .standard)
        return zone.localizedName(for: style, locale: calendar.locale ?? .current) ?? zone.identifier
    }
}

extension Calendar {
    /// The last civil day touched by a half-open interval, without rounding off fractional seconds.
    func lastCivilDay(of range: DateInterval) -> Date {
        let firstDay = startOfDay(for: range.start)
        let endDay = startOfDay(for: range.end)
        guard endDay > firstDay, range.end == endDay,
            let previous = date(byAdding: .day, value: -1, to: endDay)
        else { return endDay }
        return startOfDay(for: previous)
    }
}
