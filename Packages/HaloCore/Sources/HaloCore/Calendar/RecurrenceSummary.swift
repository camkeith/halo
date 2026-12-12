import Foundation

/// An event's repeat rule as the popover's Repeat row needs it (D13 row 5). `custom` is a rule the summary cannot
/// say in one line: more than one EventKit rule, or parts it does not describe.
public enum CalendarRecurrence: Hashable, Sendable {
    case rule(RecurrenceRuleValue)
    case custom
}

/// One recurrence rule copied from EventKit's `EKRecurrenceRule` as plain values.
public struct RecurrenceRuleValue: Hashable, Sendable {
    public enum Frequency: Sendable {
        case daily, weekly, monthly, yearly
    }

    /// A day of the week, 1 Sunday to 7 Saturday, with its week in the month or year (0 means every week).
    public struct Day: Hashable, Sendable {
        public var weekday: Int
        public var week: Int

        public init(_ weekday: Int, week: Int = 0) {
            self.weekday = weekday
            self.week = week
        }
    }

    public enum End: Hashable, Sendable {
        case date(Date)
        case count(Int)
    }

    public var frequency: Frequency
    public var interval: Int
    public var days: [Day]
    public var daysOfMonth: [Int]
    public var monthsOfYear: [Int]
    public var setPositions: [Int]
    public var end: End?

    public init(
        _ frequency: Frequency, interval: Int = 1, days: [Day] = [], daysOfMonth: [Int] = [], monthsOfYear: [Int] = [],
        setPositions: [Int] = [], end: End? = nil
    ) {
        self.frequency = frequency
        self.interval = interval
        self.days = days
        self.daysOfMonth = daysOfMonth
        self.monthsOfYear = monthsOfYear
        self.setPositions = setPositions
        self.end = end
    }
}

/// The one-line repeat summary: "Every week on Tuesday", "Every 2 weeks on Monday and Thursday", "Every month on the
/// last weekday", with ", until March 3, 2027" or ", 10 times". Halo's interface is English, so the words are English
/// while the end date and list style follow the Mac's region (`de_DE` reads "until 3. March 2027").
public enum RecurrenceSummary {
    public static let custom = "Custom"

    public static func text(_ recurrence: CalendarRecurrence, locale: Locale, timeZone: TimeZone) -> String {
        guard case .rule(let rule) = recurrence, rule.interval >= 1 else { return custom }
        let english = Locale(languageCode: .english, languageRegion: locale.region)
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = english
        calendar.timeZone = timeZone
        guard let base = pattern(rule, calendar: calendar, locale: english) else { return custom }
        switch rule.end {
        case nil:
            return base
        case .date(let date):
            let style = Date.FormatStyle(
                date: .long, time: .omitted, locale: english, calendar: calendar, timeZone: timeZone)
            return "\(base), until \(date.formatted(style))"
        case .count(let count):
            guard count >= 1 else { return custom }
            return "\(base), \(count == 1 ? "once" : "\(count) times")"
        }
    }

    private static let weekdays: Set<Int> = [2, 3, 4, 5, 6]
    private static let weekend: Set<Int> = [1, 7]

    private static func pattern(_ rule: RecurrenceRuleValue, calendar: Calendar, locale: Locale) -> String? {
        let every = { (unit: String) in rule.interval == 1 ? "Every \(unit)" : "Every \(rule.interval) \(unit)s" }
        let weekdaySet = Set(rule.days.map(\.weekday))
        switch rule.frequency {
        case .daily, .weekly:
            guard rule.daysOfMonth.isEmpty, rule.monthsOfYear.isEmpty, rule.setPositions.isEmpty,
                rule.days.allSatisfy({ $0.week == 0 })
            else { return nil }
            let unit = rule.frequency == .daily ? "day" : "week"
            if rule.days.isEmpty { return every(unit) }
            if rule.interval == 1, weekdaySet == weekdays { return "Every weekday" }
            if rule.interval == 1, weekdaySet.count == 7 { return "Every day" }
            guard rule.frequency == .weekly, let names = dayNames(weekdaySet, calendar: calendar, locale: locale)
            else { return nil }
            return "\(every(unit)) on \(names)"
        case .monthly:
            guard rule.monthsOfYear.isEmpty, let on = dayPhrase(rule, calendar: calendar, locale: locale) else {
                return nil
            }
            return on.isEmpty ? every("month") : "\(every("month")) on \(on)"
        case .yearly:
            guard rule.daysOfMonth.isEmpty else { return nil }
            let months = rule.monthsOfYear.sorted()
            guard months.allSatisfy({ (1...12).contains($0) }) else { return nil }
            let monthNames = months.map { calendar.standaloneMonthSymbols[$0 - 1] }
                .formatted(.list(type: .and).locale(locale))
            if rule.days.isEmpty {
                guard rule.setPositions.isEmpty else { return nil }
                return months.isEmpty ? every("year") : "\(every("year")) in \(monthNames)"
            }
            guard !months.isEmpty, let on = dayPhrase(rule, calendar: calendar, locale: locale), !on.isEmpty else {
                return nil
            }
            return "\(every("year")) on \(on) of \(monthNames)"
        }
    }

    /// "the 15th", "the last day", "the second Tuesday", "the last weekday"; empty when the rule names no day.
    private static func dayPhrase(_ rule: RecurrenceRuleValue, calendar: Calendar, locale: Locale) -> String? {
        let weekdaySet = Set(rule.days.map(\.weekday))
        if !rule.daysOfMonth.isEmpty {
            guard rule.days.isEmpty, rule.setPositions.isEmpty else { return nil }
            var ordinals: [String] = []
            // Days in order, the last day after them.
            for day in rule.daysOfMonth.sorted(by: { ($0 < 0 ? 100 : $0) < ($1 < 0 ? 100 : $1) }) {
                if day == -1 {
                    ordinals.append("last day")
                } else if (1...31).contains(day), let ordinal = ordinal(day) {
                    ordinals.append(ordinal)
                } else {
                    return nil
                }
            }
            return "the \(ordinals.formatted(.list(type: .and).locale(locale)))"
        }
        if rule.days.isEmpty { return rule.setPositions.isEmpty ? "" : nil }
        let position: Int
        if !rule.setPositions.isEmpty {
            guard rule.setPositions.count == 1, rule.days.allSatisfy({ $0.week == 0 }) else { return nil }
            position = rule.setPositions[0]
        } else {
            let weeks = Set(rule.days.map(\.week))
            guard weeks.count == 1, let week = weeks.first, week != 0 else { return nil }
            position = week
        }
        guard let place = positionWord(position) else { return nil }
        let unit: String
        if weekdaySet.count == 7 {
            unit = "day"
        } else if weekdaySet == weekdays {
            unit = "weekday"
        } else if weekdaySet == weekend {
            unit = "weekend day"
        } else if rule.setPositions.isEmpty || weekdaySet.count == 1,
            let names = dayNames(weekdaySet, calendar: calendar, locale: locale)
        {
            unit = names
        } else {
            return nil
        }
        return "the \(place) \(unit)"
    }

    /// Weekday names in the region's week order, joined as a list.
    private static func dayNames(_ weekdays: Set<Int>, calendar: Calendar, locale: Locale) -> String? {
        guard !weekdays.isEmpty, weekdays.allSatisfy({ (1...7).contains($0) }) else { return nil }
        let first = calendar.firstWeekday
        let ordered = weekdays.sorted { ($0 - first + 7) % 7 < ($1 - first + 7) % 7 }
        return ordered.map { calendar.standaloneWeekdaySymbols[$0 - 1] }.formatted(.list(type: .and).locale(locale))
    }

    private static func positionWord(_ position: Int) -> String? {
        switch position {
        case 1: "first"
        case 2: "second"
        case 3: "third"
        case 4: "fourth"
        case 5: "fifth"
        case -1: "last"
        case -2: "second to last"
        default: nil
        }
    }

    private static func ordinal(_ number: Int) -> String? {
        let formatter = NumberFormatter()
        formatter.numberStyle = .ordinal
        formatter.locale = Locale(identifier: "en")
        return formatter.string(from: NSNumber(value: number))
    }
}
