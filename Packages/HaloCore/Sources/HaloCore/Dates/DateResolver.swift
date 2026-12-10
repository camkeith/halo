import Foundation

/// A time of day: `hour` 0 to 23, `minute` 0 to 59 (add-date-picker D4).
public struct TimeOfDay: Hashable, Sendable {
    public let hour: Int
    public let minute: Int

    public init(hour: Int, minute: Int) {
        self.hour = hour
        self.minute = minute
    }
}

/// A resolved phrase. `hasDay` is false when the phrase named only a time ("3pm", "6", "noon"), so a caller
/// that already has a day keeps it; `hasTime` is false for a day phrase, whose `date` is the start of that day.
public struct ResolvedDate: Equatable, Sendable {
    public let date: Date
    public let hasDay: Bool
    public let hasTime: Bool

    public init(date: Date, hasDay: Bool, hasTime: Bool) {
        self.date = date
        self.hasDay = hasDay
        self.hasTime = hasTime
    }
}

extension Calendar {
    /// A Gregorian calendar with the given calendar's time zone, locale, first weekday and minimum days in the
    /// first week (add-date-picker D18): Halo's days, months and years are Gregorian on every Mac, while the
    /// week start and the hour cycle still follow the user.
    public static func gregorian(matching calendar: Calendar) -> Calendar {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.locale = calendar.locale
        gregorian.timeZone = calendar.timeZone
        gregorian.firstWeekday = calendar.firstWeekday
        gregorian.minimumDaysInFirstWeek = calendar.minimumDaysInFirstWeek
        return gregorian
    }
}

/// Reads a typed date, time or range against an injected `now` (add-date-picker D3, D4): English phrase words,
/// numeric dates in the locale's day and month order, Gregorian days, bare hours by the locale's hour cycle.
/// The whole input must be one phrase; anything else is nil, never a guess. No I/O and no logging.
/// Input over 256 UTF-8 bytes, including whitespace, is unreadable.
public struct DateResolver: Sendable {
    public enum Preference: Sendable {
        /// The next matching day or span (a due date, a meeting).
        case upcoming
        /// The last matching day or span (the library Lens, a recorded date).
        case recent
    }

    /// The Gregorian calendar every result is built in. An absent or empty locale uses `en_US`.
    public let calendar: Calendar
    private let twelveHour: Bool
    private let dayBeforeMonth: Bool

    public init(calendar: Calendar) {
        var gregorian = Calendar.gregorian(matching: calendar)
        let locale: Locale
        if let supplied = calendar.locale, !supplied.identifier.isEmpty {
            locale = supplied
        } else {
            locale = Locale(identifier: "en_US")
            gregorian.locale = locale
            gregorian.firstWeekday = calendar.firstWeekday
            gregorian.minimumDaysInFirstWeek = calendar.minimumDaysInFirstWeek
        }
        self.calendar = gregorian
        switch locale.hourCycle {
        case .oneToTwelve, .zeroToEleven: twelveHour = true
        default: twelveHour = false
        }
        // The `Md` skeleton gives the locale's numeric order: "M/d" in en_US, "dd/MM" in en_GB, "d.M." in de_DE.
        // Quoted literal text is dropped before looking for the fields.
        let skeleton = DateFormatter.dateFormat(fromTemplate: "Md", options: 0, locale: locale) ?? "M/d"
        let pattern = skeleton.split(separator: "'", omittingEmptySubsequences: false).enumerated()
            .filter { $0.offset % 2 == 0 }.map(\.element).joined()
        let day = pattern.firstIndex(of: "d") ?? pattern.endIndex
        let month = pattern.firstIndex(of: "M") ?? pattern.endIndex
        dayBeforeMonth = day < month
    }

    // MARK: Entry points

    /// A day, a time, a day and a time in either order, or a relative time, read against `now`.
    /// A time-only phrase uses `timeOnlyDay` when supplied, rather than rolling to a nearby day.
    public func resolve(_ text: String, now: Date, preference: Preference, timeOnlyDay: Date? = nil) -> ResolvedDate? {
        var tokens = Self.tokens(text)
        if let first = tokens.first, first == .word("on") || first == .word("at") { tokens.removeFirst() }
        guard !tokens.isEmpty else { return nil }
        let today = calendar.startOfDay(for: now)
        if let spec = parseDay(tokens, today: today) {
            guard let day = start(of: spec, today: today, preference: preference) else { return nil }
            return ResolvedDate(date: day, hasDay: true, hasTime: false)
        }
        if let date = relativeTime(tokens, now: now) {
            return ResolvedDate(date: date, hasDay: true, hasTime: true)
        }
        if let time = parseTime(tokens) {
            if let timeOnlyDay {
                return at(time, on: timeOnlyDay).map { ResolvedDate(date: $0, hasDay: false, hasTime: true) }
            }
            return timeWithoutDay(time, now: now, today: today, preference: preference)
        }
        for split in 1..<tokens.count {
            // Consume at most one separator at the join. The two parsers must read everything else.
            let rightStart = Self.connectors.contains(tokens[split]) ? split + 1 : split
            guard rightStart < tokens.count else { continue }
            let left = Array(tokens[..<split])
            let right = Array(tokens[rightStart...])
            if let spec = parseDay(left, today: today), let time = parseTime(right) {
                return combine(spec, time, today: today, preference: preference)
            }
            if let time = parseTime(left), let spec = parseDay(right, today: today) {
                return combine(spec, time, today: today, preference: preference)
            }
        }
        return nil
    }

    /// A time of day alone, including a bare hour ("6" is 6:00 PM on a 12-hour Mac and 06:00 on a 24-hour one).
    public func resolveTime(_ text: String) -> TimeOfDay? {
        var tokens = Self.tokens(text, acceptsLocalizedDigits: true)
        if tokens.first == .word("at") { tokens.removeFirst() }
        return parseTime(tokens)
    }

    /// A day-aligned interval with an exclusive end and ordered ends, or nil.
    public func resolveRange(_ text: String, now: Date, preference: Preference) -> DateInterval? {
        let tokens = Self.tokens(text)
        guard !tokens.isEmpty else { return nil }
        let today = calendar.startOfDay(for: now)
        if let period = period(tokens, now: now, today: today) { return period }
        if let spec = parseDay(tokens, today: today) {
            return interval(of: spec, today: today, preference: preference)
        }
        var body = tokens
        if body.first == .word("from") { body.removeFirst() }
        for index in body.indices where Self.rangeSeparators.contains(body[index]) {
            let left = Array(body[..<index])
            let right = Array(body[(index + 1)...])
            if let span = span(left, right, today: today, preference: preference) { return span }
        }
        return nil
    }

    // MARK: Tokens

    enum Token: Hashable, Sendable {
        case word(String)
        case number(Int, digits: Int)
        case ordinal(Int, digits: Int, suffix: String)
        case symbol(Character)
    }

    private static let ordinalSuffixes: Set<String> = ["st", "nd", "rd", "th"]
    private static let maximumPhraseBytes = 256
    private static let connectors: Set<Token> = [.symbol(","), .symbol("@"), .word("at"), .word("on")]
    private static let rangeSeparators: Set<Token> = [
        .word("to"), .word("through"), .word("thru"), .symbol("-"), .symbol("\u{2013}"),
    ]

    /// Check a raw draft before trimming or tokenizing it. Whitespace counts toward the limit.
    public static func isWithinPhraseByteLimit(_ text: String) -> Bool {
        text.utf8.prefix(maximumPhraseBytes + 1).count <= maximumPhraseBytes
    }

    /// Keep ordinal suffixes and periods attached to their tokens so only the matching grammar consumes them.
    /// Preserve en dashes for range parsing without accepting them inside numeric dates.
    static func tokens(_ text: String, acceptsLocalizedDigits: Bool = false) -> [Token] {
        guard isWithinPhraseByteLimit(text) else { return [] }
        let characters = Array(text.lowercased())
        var tokens: [Token] = []
        var index = 0
        func isLetter(at position: Int) -> Bool { position < characters.count && characters[position].isLetter }
        func digit(at position: Int) -> Int? {
            guard position < characters.count else { return nil }
            let character = characters[position]
            if !character.isASCII {
                // Accept decimal glyphs without treating circled numbers or keycap emoji as digits.
                guard acceptsLocalizedDigits, character.unicodeScalars.count == 1,
                    character.unicodeScalars.first?.properties.numericType == .decimal
                else { return nil }
            }
            return character.wholeNumberValue
        }
        while index < characters.count {
            let character = characters[index]
            if character.isWhitespace {
                index += 1
            } else if digit(at: index) != nil {
                var value = 0
                var digits = 0
                while let next = digit(at: index) {
                    if digits < 9 { value = value * 10 + next }
                    digits += 1
                    index += 1
                }
                if index + 1 < characters.count, !isLetter(at: index + 2) {
                    let suffix = String(characters[index...(index + 1)])
                    if ordinalSuffixes.contains(suffix) {
                        tokens.append(.ordinal(value, digits: digits, suffix: suffix))
                        index += 2
                        continue
                    }
                }
                tokens.append(.number(value, digits: digits))
            } else if character.isLetter {
                var word = ""
                while isLetter(at: index) {
                    word.append(characters[index])
                    index += 1
                }
                if word == "a" || word == "p", index + 1 < characters.count, characters[index] == ".",
                    characters[index + 1] == "m", !isLetter(at: index + 2)
                {
                    word += ".m"
                    index += 2
                }
                if index < characters.count, characters[index] == "." {
                    word.append(".")
                    index += 1
                }
                tokens.append(.word(word))
            } else {
                tokens.append(.symbol(character))
                index += 1
            }
        }
        return tokens
    }

    // MARK: Words

    private static let months: [String: Int] = [
        "january": 1, "jan": 1, "february": 2, "feb": 2, "march": 3, "mar": 3, "april": 4, "apr": 4, "may": 5,
        "june": 6, "jun": 6, "july": 7, "jul": 7, "august": 8, "aug": 8, "september": 9, "sep": 9, "sept": 9,
        "october": 10, "oct": 10, "november": 11, "nov": 11, "december": 12, "dec": 12,
    ]
    private static let weekdays: [String: Int] = [
        "sunday": 1, "sun": 1, "monday": 2, "mon": 2, "tuesday": 3, "tue": 3, "tues": 3, "wednesday": 4, "wed": 4,
        "thursday": 5, "thu": 5, "thur": 5, "thurs": 5, "friday": 6, "fri": 6, "saturday": 7, "sat": 7,
    ]
    private static let countWords: [String: Int] = [
        "a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
        "nine": 9, "ten": 10, "eleven": 11, "twelve": 12,
    ]
    /// Day units as (component, multiplier): a week is seven calendar days.
    private static let dayUnits: [String: (Calendar.Component, Int)] = [
        "day": (.day, 1), "days": (.day, 1), "week": (.day, 7), "weeks": (.day, 7), "month": (.month, 1),
        "months": (.month, 1), "year": (.year, 1), "years": (.year, 1),
    ]
    private static let timeUnits: [String: Int] = [
        "minute": 60, "minutes": 60, "min": 60, "mins": 60, "hour": 3600, "hours": 3600, "hr": 3600, "hrs": 3600,
    ]
    private static let meridiems: [String: Bool] = [
        "am": false, "a": false, "a.m": false, "a.m.": false,
        "pm": true, "p": true, "p.m": true, "p.m.": true,
    ]

    private static func word(_ token: Token) -> String? {
        if case .word(let word) = token { return word }
        return nil
    }

    private static func month(_ token: Token) -> Int? {
        guard let name = word(token) else { return nil }
        return months[name.hasSuffix(".") ? String(name.dropLast()) : name]
    }

    private static func weekday(_ token: Token) -> Int? { word(token).flatMap { weekdays[$0] } }

    private static func count(_ token: Token) -> Int? {
        switch token {
        case .number(let value, let digits) where digits <= 4: value
        case .word(let word): countWords[word]
        default: nil
        }
    }

    private static func dayNumber(_ token: Token) -> Int? {
        switch token {
        case .number(let value, let digits) where digits <= 2:
            return value
        case .ordinal(let value, let digits, let suffix) where digits <= 2:
            let expected: String
            if (11...13).contains(value) {
                expected = "th"
            } else {
                expected =
                    switch value % 10 {
                    case 1: "st"
                    case 2: "nd"
                    case 3: "rd"
                    default: "th"
                    }
            }
            return suffix == expected ? value : nil
        default:
            return nil
        }
    }

    private static func fullYear(_ token: Token) -> Int? {
        if case .number(let value, let digits) = token, digits == 4 { return value }
        return nil
    }

    private static func periodUnit(_ token: Token) -> Calendar.Component? {
        switch word(token) {
        case "week": .weekOfYear
        case "month": .month
        case "year": .year
        default: nil
        }
    }

    // MARK: Day phrases

    private enum Shift {
        case this, next, last

        init?(_ token: Token) {
            switch DateResolver.word(token) {
            case "this": self = .this
            case "next": self = .next
            case "last": self = .last
            default: return nil
            }
        }

        var offset: Int {
            switch self {
            case .this: 0
            case .next: 1
            case .last: -1
            }
        }
    }

    /// A day phrase before its year or week is chosen: a fixed day, or a month, month and day, or weekday whose
    /// year or week depends on the preference (or, in a span, on the other end).
    private indirect enum DaySpec {
        case fixed(Date)
        case monthDay(month: Int, day: Int, year: Int?)
        case month(Int, year: Int?, shift: Shift?)
        case weekday(Int)
        case checked(weekday: Int, DaySpec)

        var isFloating: Bool {
            switch self {
            case .monthDay(_, _, let year): year == nil
            case .weekday: true
            default: false
            }
        }
    }

    private func parseDay(_ tokens: [Token], today: Date) -> DaySpec? {
        if tokens.count == 1, let word = Self.word(tokens[0]) {
            switch word {
            case "today": return .fixed(today)
            case "tomorrow", "tmrw": return adding(days: 1, to: today).map(DaySpec.fixed)
            case "yesterday": return adding(days: -1, to: today).map(DaySpec.fixed)
            default: break
            }
            if let weekday = Self.weekdays[word] { return .weekday(weekday) }
            if let month = Self.month(tokens[0]) { return .month(month, year: nil, shift: nil) }
            return nil
        }
        if tokens.count == 2, let shift = Shift(tokens[0]) {
            if let weekday = Self.weekday(tokens[1]) { return day(weekday, shift, today: today).map(DaySpec.fixed) }
            guard shift != .this else { return nil }
            if let month = Self.month(tokens[1]) { return .month(month, year: nil, shift: shift) }
            if let unit = Self.periodUnit(tokens[1]) {
                return periodInterval(unit, offset: shift.offset, today: today).map { .fixed($0.start) }
            }
            return nil
        }
        if tokens.count == 2, let month = Self.month(tokens[0]), let year = Self.fullYear(tokens[1]) {
            return .month(month, year: year, shift: nil)
        }
        if let day = relativeDays(tokens, today: today) { return .fixed(day) }
        if let date = namedDate(tokens) ?? numericDate(tokens) { return date }
        // A weekday before a full date ("Wednesday, December 9, 2026") must name that date's weekday.
        if tokens.count >= 3, let weekday = Self.weekday(tokens[0]) {
            let rest = Array(tokens[(tokens[1] == .symbol(",") ? 2 : 1)...])
            if let inner = namedDate(rest) ?? numericDate(rest) { return .checked(weekday: weekday, inner) }
        }
        return nil
    }

    /// `in N days|weeks|months|years` and `N days|weeks|months|years ago`, counted with the calendar.
    private func relativeDays(_ tokens: [Token], today: Date) -> Date? {
        guard tokens.count == 3 else { return nil }
        let (count, unit, sign): (Int?, String?, Int)
        if tokens[0] == .word("in") {
            (count, unit, sign) = (Self.count(tokens[1]), Self.word(tokens[2]), 1)
        } else if tokens[2] == .word("ago") {
            (count, unit, sign) = (Self.count(tokens[0]), Self.word(tokens[1]), -1)
        } else {
            return nil
        }
        guard let count, let unit, let (component, multiplier) = Self.dayUnits[unit] else { return nil }
        return calendar.date(byAdding: component, value: sign * count * multiplier, to: today)
            .map { calendar.startOfDay(for: $0) }
    }

    /// `Dec 9`, `December 9th`, `9 Dec`, `Dec 9, 2027`, `9 Dec 2027`.
    private func namedDate(_ tokens: [Token]) -> DaySpec? {
        var body = tokens
        var year: Int?
        if body.count >= 3, let last = body.last, let full = Self.fullYear(last) {
            year = full
            body.removeLast()
            if body.last == .symbol(",") { body.removeLast() }
        }
        guard body.count == 2 else { return nil }
        if let month = Self.month(body[0]), let day = Self.dayNumber(body[1]) {
            return .monthDay(month: month, day: day, year: year)
        }
        if let day = Self.dayNumber(body[0]), let month = Self.month(body[1]) {
            return .monthDay(month: month, day: day, year: year)
        }
        return nil
    }

    /// `M/d`, `M/d/yy`, `M/d/yyyy` in the locale's order with `/`, `.` or `-` (one separator throughout, and a
    /// trailing period after `.` as in de_DE's `9.12.`), and ISO `yyyy-MM-dd`.
    private func numericDate(_ tokens: [Token]) -> DaySpec? {
        guard tokens.count >= 3, case .symbol(let separator) = tokens[1], "/.-".contains(separator) else {
            return nil
        }
        var body = tokens
        if separator == ".", body.count % 2 == 0, body.last == .symbol(".") { body.removeLast() }
        guard body.count == 3 || body.count == 5 else { return nil }
        var numbers: [(value: Int, digits: Int)] = []
        for (index, token) in body.enumerated() {
            if index % 2 == 1 {
                guard token == .symbol(separator) else { return nil }
            } else {
                guard case .number(let value, let digits) = token else { return nil }
                numbers.append((value, digits))
            }
        }
        if numbers[0].digits == 4 {
            guard separator == "-", numbers.count == 3, numbers[1].digits == 2, numbers[2].digits == 2 else {
                return nil
            }
            return .monthDay(month: numbers[1].value, day: numbers[2].value, year: numbers[0].value)
        }
        guard numbers[0].digits <= 2, numbers[1].digits <= 2 else { return nil }
        let (month, day) =
            dayBeforeMonth ? (numbers[1].value, numbers[0].value) : (numbers[0].value, numbers[1].value)
        var year: Int?
        if numbers.count == 3 {
            switch numbers[2].digits {
            case 2: year = 2000 + numbers[2].value
            case 4: year = numbers[2].value
            default: return nil
            }
        }
        return .monthDay(month: month, day: day, year: year)
    }

    // MARK: Choosing days

    private func start(of spec: DaySpec, today: Date, preference: Preference) -> Date? {
        switch spec {
        case .fixed(let day):
            return day
        case .monthDay(let month, let day, let year):
            if let year { return self.day(year: year, month: month, day: day) }
            return monthDay(month: month, day: day, from: today, forward: preference == .upcoming)
        case .month(let month, let year, let shift):
            return monthInterval(month, year: year, shift: shift, today: today, preference: preference)?.start
        case .weekday(let weekday):
            return self.day(weekday, from: today, forward: preference == .upcoming, strictly: false)
        case .checked(let weekday, let inner):
            guard let day = start(of: inner, today: today, preference: preference),
                calendar.component(.weekday, from: day) == weekday
            else { return nil }
            return day
        }
    }

    /// `this`, `next` or `last` weekday: in the current week, the first after today, the first before today.
    private func day(_ weekday: Int, _ shift: Shift, today: Date) -> Date? {
        switch shift {
        case .this:
            guard let weekStart = calendar.dateInterval(of: .weekOfYear, for: today)?.start else { return nil }
            return adding(days: (weekday - calendar.firstWeekday + 7) % 7, to: weekStart)
        case .next: return day(weekday, from: today, forward: true, strictly: true)
        case .last: return day(weekday, from: today, forward: false, strictly: true)
        }
    }

    private func day(_ weekday: Int, from reference: Date, forward: Bool, strictly: Bool) -> Date? {
        calendar.nearest(weekday: weekday, from: reference, forward: forward, strictly: strictly)
    }

    /// The nearest valid month and day on or after (or on or before) `reference`, looking up to eight years
    /// away so February 29 finds its leap year; nil for a day no year has ("Feb 30").
    private func monthDay(month: Int, day: Int, from reference: Date, forward: Bool) -> Date? {
        let year = calendar.component(.year, from: reference)
        for offset in 0...8 {
            guard let date = self.day(year: forward ? year + offset : year - offset, month: month, day: day) else {
                continue
            }
            if forward ? date >= reference : date <= reference { return date }
        }
        return nil
    }

    /// A month alone takes the year whose month ends on or after today (upcoming) or starts on or before today
    /// (recent); `next` and `last` skip the current month.
    private func monthInterval(_ month: Int, year: Int?, shift: Shift?, today: Date, preference: Preference)
        -> DateInterval?
    {
        let currentYear = calendar.component(.year, from: today)
        let currentMonth = calendar.component(.month, from: today)
        let chosen: Int
        if let year {
            chosen = year
        } else {
            switch (shift, preference) {
            case (.next, _): chosen = month > currentMonth ? currentYear : currentYear + 1
            case (.last, _): chosen = month < currentMonth ? currentYear : currentYear - 1
            case (_, .upcoming): chosen = month >= currentMonth ? currentYear : currentYear + 1
            case (_, .recent): chosen = month <= currentMonth ? currentYear : currentYear - 1
            }
        }
        guard let start = day(year: chosen, month: month, day: 1) else { return nil }
        return calendar.dateInterval(of: .month, for: start)
    }

    // MARK: Ranges

    private func interval(of spec: DaySpec, today: Date, preference: Preference) -> DateInterval? {
        if case .month(let month, let year, let shift) = spec {
            return monthInterval(month, year: year, shift: shift, today: today, preference: preference)
        }
        return start(of: spec, today: today, preference: preference).flatMap(wholeDay)
    }

    private func wholeDay(_ day: Date) -> DateInterval? { calendar.dateInterval(of: .day, for: day) }

    private func days(_ first: Date, _ second: Date) -> DateInterval? {
        guard let end = wholeDay(max(first, second))?.end else { return nil }
        return DateInterval(start: min(first, second), end: end)
    }

    private func periodInterval(_ unit: Calendar.Component, offset: Int, today: Date) -> DateInterval? {
        guard let shifted = calendar.date(byAdding: unit, value: offset, to: today) else { return nil }
        return calendar.dateInterval(of: unit, for: shifted)
    }

    /// `this|last|next week|month|year` and `last|past N days|weeks|months` (N days counts today).
    private func period(_ tokens: [Token], now: Date, today: Date) -> DateInterval? {
        if tokens.count == 2, let shift = Shift(tokens[0]), let unit = Self.periodUnit(tokens[1]) {
            switch (shift, unit) {
            case (.this, .weekOfYear): return DateRangePreset.thisWeek.interval(now: now, calendar: calendar)
            case (.this, .month): return DateRangePreset.thisMonth.interval(now: now, calendar: calendar)
            default: return periodInterval(unit, offset: shift.offset, today: today)
            }
        }
        guard tokens.count == 3, tokens[0] == .word("last") || tokens[0] == .word("past"),
            let count = Self.count(tokens[1]), count >= 1, let unit = Self.word(tokens[2])
        else { return nil }
        switch (unit, count) {
        case ("day", 7), ("days", 7): return DateRangePreset.last7Days.interval(now: now, calendar: calendar)
        case ("day", 30), ("days", 30): return DateRangePreset.last30Days.interval(now: now, calendar: calendar)
        default: break
        }
        guard let end = wholeDay(today)?.end else { return nil }
        let start: Date?
        switch unit {
        case "day", "days": start = adding(days: 1 - count, to: today)
        case "week", "weeks": start = adding(days: 1 - 7 * count, to: today)
        case "month", "months":
            start = calendar.date(byAdding: .month, value: -count, to: today).map { calendar.startOfDay(for: $0) }
        default: return nil
        }
        return start.map { DateInterval(start: $0, end: end) }
    }

    /// `X to Y` and its forms. A span whose ends name no year or week takes one by the preference; a floating
    /// end next to a fixed one is the nearest such day toward it.
    private func span(_ left: [Token], _ right: [Token], today: Date, preference: Preference) -> DateInterval? {
        var first = parseDay(left, today: today)
        var second = parseDay(right, today: today)
        // `Dec 1 to 7` and `1 to 7 Dec`: the bare end takes the other end's month and year.
        if let spec = first, case .monthDay(let month, _, let year) = spec, right.count == 1, case .none = second,
            let day = Self.dayNumber(right[0])
        {
            second = .monthDay(month: month, day: day, year: year)
        }
        if let spec = second, case .monthDay(let month, _, let year) = spec, left.count == 1, case .none = first,
            let day = Self.dayNumber(left[0])
        {
            first = .monthDay(month: month, day: day, year: year)
        }
        guard let first, let second else { return nil }
        switch (first, second) {
        case (.month(let firstMonth, nil, nil), .month(let lastMonth, nil, nil)):
            return wholeMonthSpan(firstMonth, lastMonth, today: today, preference: preference)
        case (.monthDay(let month1, let day1, let year1), .monthDay(let month2, let day2, let year2)):
            return monthDaySpan(
                (month1, day1, year1), (month2, day2, year2), today: today, preference: preference)
        case (.weekday(let weekday1), .weekday(let weekday2)):
            return weekdaySpan(weekday1, weekday2, today: today, preference: preference)
        default:
            break
        }
        let firstInterval: DateInterval?
        let secondInterval: DateInterval?
        switch (first.isFloating, second.isFloating) {
        case (true, false):
            secondInterval = interval(of: second, today: today, preference: preference)
            firstInterval = secondInterval.flatMap { floating(first, from: $0.start, forward: false) }.flatMap(wholeDay)
        case (false, true):
            firstInterval = interval(of: first, today: today, preference: preference)
            secondInterval = firstInterval.flatMap { floating(second, from: $0.start, forward: true) }.flatMap(wholeDay)
        default:
            firstInterval = interval(of: first, today: today, preference: preference)
            secondInterval = interval(of: second, today: today, preference: preference)
        }
        guard let firstInterval, let secondInterval else { return nil }
        return DateInterval(
            start: min(firstInterval.start, secondInterval.start), end: max(firstInterval.end, secondInterval.end))
    }

    private func floating(_ spec: DaySpec, from reference: Date, forward: Bool) -> Date? {
        switch spec {
        case .monthDay(let month, let day, nil): monthDay(month: month, day: day, from: reference, forward: forward)
        case .weekday(let weekday): day(weekday, from: reference, forward: forward, strictly: false)
        default: nil
        }
    }

    /// Choose the year of the entire span, including the whole last month.
    private func wholeMonthSpan(_ first: Int, _ last: Int, today: Date, preference: Preference) -> DateInterval? {
        let year = calendar.component(.year, from: today)
        for offset in preference == .upcoming ? [-1, 0, 1] : [0, -1] {
            let startYear = year + offset
            let endYear = last < first ? startYear + 1 : startYear
            guard let start = day(year: startYear, month: first, day: 1),
                let lastMonth = day(year: endYear, month: last, day: 1),
                let end = calendar.dateInterval(of: .month, for: lastMonth)?.end
            else { continue }
            if preference == .upcoming ? end > today : start <= today {
                return DateInterval(start: start, end: end)
            }
        }
        return nil
    }

    private typealias MonthDay = (month: Int, day: Int, year: Int?)

    private func monthDaySpan(_ first: MonthDay, _ second: MonthDay, today: Date, preference: Preference)
        -> DateInterval?
    {
        // An end month before the start month runs into the next year ("Dec 28 to Jan 3").
        let wraps = second.month < first.month
        switch (first.year, second.year) {
        case (let year1?, let year2?):
            guard let start = day(year: year1, month: first.month, day: first.day),
                let end = day(year: year2, month: second.month, day: second.day)
            else { return nil }
            return days(start, end)
        case (let year1?, nil):
            return monthDaySpan(
                first, (second.month, second.day, wraps ? year1 + 1 : year1), today: today,
                preference: preference)
        case (nil, let year2?):
            return monthDaySpan(
                (first.month, first.day, wraps ? year2 - 1 : year2), second, today: today,
                preference: preference)
        case (nil, nil):
            let year = calendar.component(.year, from: today)
            let years = preference == .upcoming ? Array((year - 1)...(year + 8)) : Array((year - 8)...(year + 1))
            for candidate in preference == .upcoming ? years : years.reversed() {
                guard let start = day(year: candidate, month: first.month, day: first.day),
                    let end = day(year: wraps ? candidate + 1 : candidate, month: second.month, day: second.day)
                else { continue }
                guard let span = days(start, end) else { return nil }
                if preference == .upcoming ? span.end > today : span.start <= today { return span }
            }
            return nil
        }
    }

    /// `Mon-Fri`: the first such span ending on or after today (upcoming), or the last starting on or before
    /// today (recent).
    private func weekdaySpan(_ first: Int, _ second: Int, today: Date, preference: Preference) -> DateInterval? {
        let length = (second - first + 7) % 7
        guard let latestStart = day(first, from: today, forward: false, strictly: false) else { return nil }
        for weeks in preference == .upcoming ? [-1, 0, 1] : [1, 0, -1] {
            guard let start = adding(days: 7 * weeks, to: latestStart),
                let end = adding(days: length, to: start)
            else { return nil }
            if preference == .upcoming ? end >= today : start <= today { return days(start, end) }
        }
        return nil
    }

    // MARK: Times

    /// `3pm`, `3 pm`, `3p`, `3:30pm`, `3:30 p.m.`, `330pm`, `15:30`, `noon`, `midnight` and bare hours.
    private func parseTime(_ tokens: [Token]) -> TimeOfDay? {
        if tokens == [.word("noon")] { return TimeOfDay(hour: 12, minute: 0) }
        if tokens == [.word("midnight")] { return TimeOfDay(hour: 0, minute: 0) }
        var body = tokens
        var afternoon: Bool?
        if let last = body.last, let word = Self.word(last), let meridiem = Self.meridiems[word] {
            afternoon = meridiem
            body.removeLast()
        }
        let hour: Int
        let minute: Int
        let padded: Bool
        switch body.count {
        case 1:
            guard case .number(let value, let digits) = body[0] else { return nil }
            if digits <= 2 {
                (hour, minute, padded) = (value, 0, digits == 2 && value < 10)
            } else if digits <= 4, afternoon != nil {
                (hour, minute, padded) = (value / 100, value % 100, false)
            } else {
                return nil
            }
        case 3:
            guard case .number(let hours, let hourDigits) = body[0], hourDigits <= 2, body[1] == .symbol(":"),
                case .number(let minutes, 2) = body[2]
            else { return nil }
            (hour, minute, padded) = (hours, minutes, hourDigits == 2 && hours < 10)
        default:
            return nil
        }
        guard (0...59).contains(minute) else { return nil }
        if let afternoon {
            guard (1...12).contains(hour) else { return nil }
            return TimeOfDay(hour: hour % 12 + (afternoon ? 12 : 0), minute: minute)
        }
        guard (0...23).contains(hour) else { return nil }
        // Bare hours on a 12-hour Mac (U10): 7 to 11 morning, 12 noon, 1 to 6 afternoon and evening; a
        // zero-padded hour ("07:30"), 0 and 13 to 23 are read as 24-hour times. A 24-hour Mac reads them literally.
        if twelveHour, !padded, (1...6).contains(hour) { return TimeOfDay(hour: hour + 12, minute: minute) }
        return TimeOfDay(hour: hour, minute: minute)
    }

    /// `in N minutes|hours` and `N minutes|hours ago`: real time from `now`, seconds dropped.
    private func relativeTime(_ tokens: [Token], now: Date) -> Date? {
        guard tokens.count == 3 else { return nil }
        let (count, unit, sign): (Int?, String?, Double)
        if tokens[0] == .word("in") {
            (count, unit, sign) = (Self.count(tokens[1]), Self.word(tokens[2]), 1)
        } else if tokens[2] == .word("ago") {
            (count, unit, sign) = (Self.count(tokens[0]), Self.word(tokens[1]), -1)
        } else {
            return nil
        }
        guard let count, let unit, let seconds = Self.timeUnits[unit] else { return nil }
        let date = now.addingTimeInterval(sign * Double(count * seconds))
        return calendar.dateInterval(of: .minute, for: date)?.start ?? date
    }

    private func timeWithoutDay(_ time: TimeOfDay, now: Date, today: Date, preference: Preference) -> ResolvedDate? {
        guard let todayAt = at(time, on: today) else { return nil }
        let date: Date?
        switch preference {
        case .upcoming: date = todayAt > now ? todayAt : adding(days: 1, to: today).flatMap { at(time, on: $0) }
        case .recent: date = todayAt <= now ? todayAt : adding(days: -1, to: today).flatMap { at(time, on: $0) }
        }
        return date.map { ResolvedDate(date: $0, hasDay: false, hasTime: true) }
    }

    private func combine(_ spec: DaySpec, _ time: TimeOfDay, today: Date, preference: Preference) -> ResolvedDate? {
        guard let day = start(of: spec, today: today, preference: preference), let date = at(time, on: day) else {
            return nil
        }
        return ResolvedDate(date: date, hasDay: true, hasTime: true)
    }

    // MARK: Calendar arithmetic

    private func at(_ time: TimeOfDay, on day: Date) -> Date? { calendar.date(time, on: day) }

    private func adding(days: Int, to day: Date) -> Date? { calendar.adding(days: days, to: day) }

    /// The start of a valid Gregorian day, or nil for one that does not exist ("Feb 30").
    private func day(year: Int, month: Int, day: Int) -> Date? {
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else { return nil }
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        guard back.year == year, back.month == month, back.day == day else { return nil }
        return date
    }
}

extension Calendar {
    /// The time on a day, built from components: a time in the spring gap moves forward by the gap, a repeated
    /// time is its first occurrence (add-date-picker D4 "Daylight saving").
    public func date(_ time: TimeOfDay, on day: Date) -> Date? {
        var components = dateComponents([.year, .month, .day], from: day)
        components.hour = time.hour
        components.minute = time.minute
        return date(from: components)
    }

    /// A day can start after midnight; don't carry that hour over to the destination day.
    func adding(days: Int, to day: Date) -> Date? {
        date(byAdding: .day, value: days, to: day).map { startOfDay(for: $0) }
    }

    /// The nearest such weekday on or after (or on or before) `reference`; `strictly` skips `reference` itself.
    func nearest(weekday: Int, from reference: Date, forward: Bool, strictly: Bool) -> Date? {
        let current = component(.weekday, from: reference)
        var distance = forward ? (weekday - current + 7) % 7 : (current - weekday + 7) % 7
        if strictly, distance == 0 { distance = 7 }
        return adding(days: forward ? distance : -distance, to: reference)
    }
}
