import Foundation

/// A question turned into evidence search inputs (add-ask D8).
public struct AskQuery: Equatable, Sendable {
    /// One content word or quoted phrase. Search matches the exact text, or any word starting with `prefix`.
    public struct Term: Equatable, Sendable {
        public var text: String
        /// The stem searched as a prefix (`promis` for `promis*`); nil for words under 4 letters and for phrases.
        public var prefix: String?
        public var isPhrase: Bool

        public init(text: String, prefix: String? = nil, isPhrase: Bool = false) {
            self.text = text
            self.prefix = prefix
            self.isPhrase = isPhrase
        }
    }

    public enum Snapshot: Equatable, Sendable {
        case at(Date)
        case needsDate
    }

    /// Alternatives: an item matches when any term does, and BM25 ranks items with more and exact terms first.
    public var terms: [Term]
    /// The exact range a relative date named, nil when the question named none.
    public var range: DateInterval?
    /// SearchQuery's `after:` day (inclusive, `YYYY-MM-DD`) covering `range`.
    public var afterDay: String?
    /// SearchQuery's `before:` day (exclusive, `YYYY-MM-DD`) covering `range`.
    public var beforeDay: String?
    /// The question named a longer time that Halo does not read, so no date limits the search.
    public var searchesEveryDate = false
    public var includesEarlierVersions: Bool
    /// An As of request is independent of a window on when evidence was written or spoken.
    public var snapshot: Snapshot?

    public init(
        terms: [Term], range: DateInterval? = nil, afterDay: String? = nil, beforeDay: String? = nil,
        includesEarlierVersions: Bool = false, snapshot: Snapshot? = nil
    ) {
        self.terms = terms
        self.range = range
        self.afterDay = afterDay
        self.beforeDay = beforeDay
        self.includesEarlierVersions = includesEarlierVersions
        self.snapshot = snapshot
    }

    /// A date and no words: read the items in the range instead of searching (D8 step 3).
    public var dateOnly: Bool { range != nil && terms.isEmpty }
    public var withoutDates: AskQuery {
        var query = self
        query.range = nil
        query.afterDay = nil
        query.beforeDay = nil
        return query
    }
    /// Neither words nor a time restriction: nothing to search for.
    public var isEmpty: Bool { range == nil && snapshot == nil && terms.isEmpty }
}

/// Question to evidence search (D8): relative dates first, then content words with suffix stems as prefixes.
public enum AskQueryTerms {
    public static let minimumLetters = 3
    /// Words of at least this many letters are also searched as a prefix.
    public static let prefixLetters = 4
    /// Tried in order; the first that leaves a stem of at least 4 letters is stripped. A final `e` is included so
    /// "promise", "promised", "promises" and "promising" share `promis`.
    static let suffixes = ["ing", "ed", "es", "s", "e"]

    public static func parse(_ question: String, now: Date, calendar: Calendar) -> AskQuery {
        var phrases: [String] = []
        var unquoted = extractPhrases(question, into: &phrases)
        let snapshot = takeSnapshot(&unquoted, now: now, calendar: calendar)
        let months = monthNumbers(calendar)
        dropWeekdayBeforeDate(&unquoted, months: months)
        var words = tokens(unquoted)
        let includesEarlierVersions = takeHistoryCues(&words)
        var found = takeDate(&words, now: now, calendar: calendar)
        if found == nil, let day = takeDay(unquoted, months: months, now: now, calendar: calendar) {
            var rest = tokens(day.rest)
            _ = takeHistoryCues(&rest)
            // The words of a longer time stay terms.
            if !day.date.isOpen { words = rest }
            found = day.date
        }
        // Reading one day of a longer time would hide the rest.
        var range = found.flatMap { $0.isOpen ? nil : $0.range }
        var everyDate = range == nil && (found?.isOpen == true || namesLongerTime(unquoted, months: months))
        if range == nil, phrases.isEmpty, snapshot == nil,
            let dates = takeOnlyDates(unquoted, months: months, now: now, calendar: calendar)
        {
            words = []
            range = wholeTime(dates, now: now, calendar: calendar)
            everyDate = range == nil
            // Nothing to search for and no time to read: the newest of everything.
            if everyDate { range = DateInterval(start: beginning, end: tomorrow(now: now, calendar: calendar)) }
        }
        var terms: [AskQuery.Term] = phrases.map { AskQuery.Term(text: $0, isPhrase: true) }
        for word in words where word.count >= minimumLetters && !stopWords.contains(word) {
            guard !terms.contains(where: { $0.text == word }) else { continue }
            terms.append(AskQuery.Term(text: word, prefix: word.count >= prefixLetters ? stem(word) : nil))
        }
        var query = AskQuery(
            terms: terms, range: range, includesEarlierVersions: includesEarlierVersions, snapshot: snapshot)
        query.searchesEveryDate = everyDate
        if let range, !everyDate {
            if range.start > beginning { query.afterDay = day(range.start, calendar) }
            var end = calendar.startOfDay(for: range.end)
            if end < range.end { end = calendar.date(byAdding: .day, value: 1, to: end) ?? range.end }
            query.beforeDay = day(end, calendar)
        }
        return query
    }

    private static func hasTerms(_ words: [String]) -> Bool {
        words.contains { $0.count >= minimumLetters && !stopWords.contains($0) }
    }

    /// Strips one of `-ing`, `-ed`, `-es`, `-s`, `-e` when at least 4 letters remain.
    public static func stem(_ word: String) -> String {
        for suffix in suffixes where word.hasSuffix(suffix) && word.count - suffix.count >= prefixLetters {
            return String(word.dropLast(suffix.count))
        }
        return word
    }

    /// Lowercased words with possessives and apostrophes removed.
    static func tokens(_ text: String) -> [String] {
        let normalized = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        return normalized.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "'") }).compactMap { raw in
            var word = String(raw).trimmingCharacters(in: CharacterSet(charactersIn: "'"))
            if word.hasSuffix("'s") { word.removeLast(2) }
            word.removeAll { $0 == "'" }
            return word.isEmpty ? nil : word
        }
    }

    private static func extractPhrases(_ text: String, into phrases: inout [String]) -> String {
        var rest = ""
        var phrase: String?
        for character in text {
            if character == "\"" || character == "\u{201C}" || character == "\u{201D}" {
                if let open = phrase {
                    let trimmed = open.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty, !phrases.contains(trimmed) { phrases.append(trimmed) }
                    phrase = nil
                    rest.append(" ")
                } else {
                    phrase = ""
                }
            } else if phrase != nil {
                phrase?.append(character)
            } else {
                rest.append(character)
            }
        }
        if let open = phrase { rest.append(open) }
        return rest
    }

    // MARK: - Retained versions

    private static func takeSnapshot(_ text: inout String, now: Date, calendar: Calendar) -> AskQuery.Snapshot? {
        guard let marker = text.range(of: #"(?i)\bas\s+of\b"#, options: .regularExpression) else { return nil }
        let prefix = String(text[..<marker.lowerBound])
        let suffix = text[marker.upperBound...]
        let resolver = DateResolver(calendar: calendar)

        // Try the whole suffix first, then a comma-delimited date before the rest of a question.
        let limit = suffix.index(suffix.startIndex, offsetBy: 256, limitedBy: suffix.endIndex) ?? suffix.endIndex
        let ends =
            (limit == suffix.endIndex ? [limit] : [])
            + suffix[..<limit].indices.reversed().filter {
                suffix[$0] == ","
            }
        for boundary in ends {
            let phrase = suffix[..<boundary].trimmingCharacters(
                in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "?!."))
            )
            guard let date = snapshotDate(phrase, now: now, resolver: resolver) else { continue }
            text = prefix
            if boundary != suffix.endIndex { text += " " + suffix[suffix.index(after: boundary)...] }
            return .at(date)
        }
        return .needsDate
    }

    private static func snapshotDate(_ phrase: String, now: Date, resolver: DateResolver) -> Date? {
        if phrase.lowercased() == "now" { return now }
        let timestamp = #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,3})?(Z|[+-]\d{2}:\d{2})$"#
        if phrase.range(of: timestamp, options: .regularExpression) != nil {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.isLenient = false
            formatter.dateFormat =
                phrase.contains(".") ? "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX" : "yyyy-MM-dd'T'HH:mm:ssXXXXX"
            guard let date = formatter.date(from: phrase) else { return nil }
            let milliseconds = (date.timeIntervalSinceReferenceDate * 1_000).rounded()
            return Date(timeIntervalSinceReferenceDate: milliseconds / 1_000)
        }
        let resolution = resolver.resolve(phrase, now: now, preference: .recent)
        if let resolution, resolution.hasDay, resolution.hasTime { return resolution.date }

        // A named day or period without a clock time means its end, or now if it is still in progress.
        guard let range = resolver.resolveRange(phrase, now: now, preference: .recent) else { return nil }
        let lastInstant = range.end.addingTimeInterval(-0.001)
        return now >= range.start ? min(now, lastInstant) : lastInstant
    }

    private static let historyCues = [
        ["include", "earlier", "versions"],
        ["earlier", "versions"], ["earlier", "version"],
        ["previous", "versions"], ["previous", "version"],
        ["original", "wording"], ["what", "changed"],
    ]

    /// Treat explicit history wording as a selector. Quoted phrases have already been removed.
    private static func takeHistoryCues(_ words: inout [String]) -> Bool {
        var remaining = words[...]
        var kept: [String] = []
        var found = false
        while let word = remaining.first {
            if let cue = historyCues.first(where: { remaining.starts(with: $0) }) {
                found = true
                remaining = remaining.dropFirst(cue.count)
            } else {
                kept.append(word)
                remaining = remaining.dropFirst()
            }
        }
        words = kept
        return found
    }

    // MARK: - Relative dates

    private static let weekdays = [
        "sunday": 1, "monday": 2, "tuesday": 3, "wednesday": 4, "thursday": 5, "friday": 6, "saturday": 7,
    ]

    /// Words that name a date on their own, so they are never search terms.
    static let dateWords: Set<String> = Set(weekdays.keys).union(["today", "tonight", "yesterday"])

    /// A date phrase's own day, week or month, and whether the words around it make the time longer than that.
    private struct FoundDate {
        var range: DateInterval
        var isOpen: Bool
        var reach = Reach.itself
        var isWeekday = false
    }

    /// The time a date names together with the words around it.
    private enum Reach { case itself, onward, through, before, unclear }

    /// Earlier than anything a library holds.
    private static let beginning = Date(timeIntervalSince1970: 0)

    private static let onwardWords: Set<String> = ["later", "onward", "onwards", "forward", "after", "since"]
    private static let throughWords: Set<String> = ["until", "till", "to", "through", "thru", "by", "au", "up"]
    private static let nowWords: Set<String> = ["now", "today"]
    /// Words that only say how a date limits the time, so they are nothing to search for.
    private static let limitWords: Set<String> = ["prior", "older", "newer", "earlier", "except", "forward", "recent"]

    private static func reach(before: ArraySlice<String>, after: ArraySlice<String>) -> Reach {
        let lead = before.filter { !rangeFillers.contains($0) }.suffix(2)
        let comparison = lead.count == 2 ? lead.first : nil
        switch lead.last {
        case "since", "after": return .onward
        case "before": return .before
        case "to" where comparison == "prior": return .before
        case "than":
            if ["older", "earlier"].contains(comparison) { return .before }
            return ["later", "newer", "recent"].contains(comparison) ? .onward : .unclear
        case let word? where throughWords.contains(word): return .through
        case "not", "except": return .unclear
        default: break
        }
        let next = after.first ?? ""
        let rest = after.dropFirst().drop { $0 == "to" }
        if onwardWords.contains(next) || (next == "on" && before.last == "from") { return .onward }
        if next == "and" || next == "or", let other = rest.first {
            if onwardWords.contains(other) || nowWords.contains(other) { return .onward }
            if other == "earlier" || other == "before" { return .through }
        }
        if throughWords.contains(next), let end = rest.first, nowWords.contains(end) { return .onward }
        return lead.last == "between" || (lead.last == "from" && throughWords.contains(next)) ? .unclear : .itself
    }

    /// The dates of a question that asks for nothing else, in order, or nil when it has words to search for.
    private static func takeOnlyDates(
        _ text: String, months: [String: Int], now: Date, calendar: Calendar
    ) -> [FoundDate]? {
        var rest = text
        var dates: [FoundDate] = []
        // From the end, so the text before each date is still there to read.
        for (found, range) in fullDates(text, months: months, calendar: calendar).reversed() {
            let after = text[found.upperBound...]
            let reach =
                startsWithDash(after)
                ? .unclear
                : reach(before: tokens(String(text[..<found.lowerBound]))[...], after: tokens(String(after))[...])
            dates.insert(FoundDate(range: range, isOpen: reach != .itself, reach: reach), at: 0)
            rest.replaceSubrange(found, with: " ")
        }
        let full = dates.count
        var words = tokens(rest)
        _ = takeHistoryCues(&words)
        dates += takeDates(&words, now: now, calendar: calendar)
        guard !hasTerms(words.filter { !limitWords.contains($0) }) else { return nil }
        // "The March 8, 2026 invoice": a full date that no word introduces is not a time to read.
        guard dates.count > 1 || (dates.first.map { full == 0 || $0.isOpen } ?? false)
        else { return nil }
        return dates
    }

    /// The time from the first date to the last one, or from or up to the only one. Nil when the words do not say.
    private static func wholeTime(_ dates: [FoundDate], now: Date, calendar: Calendar) -> DateInterval? {
        let end = tomorrow(now: now, calendar: calendar)
        guard let first = dates.first, let last = dates.last else { return nil }
        var start = first.range.start
        var stop = last.range.end
        if dates.count == 1 {
            switch first.reach {
            case .itself: break
            case .onward: stop = end
            case .through: start = beginning
            case .before: (start, stop) = (beginning, first.range.start)
            case .unclear: return nil
            }
        } else if last.range.start >= start {
            if last.reach == .before { stop = last.range.start }
        } else if first.isWeekday, last.isWeekday {
            // Each is its own most recent day. "Monday to Friday" is the last such span that is over, or ends today.
            if calendar.component(.weekday, from: last.range.start) == calendar.component(.weekday, from: now) {
                stop = end
            } else {
                start = calendar.date(byAdding: .day, value: -7, to: start).map(calendar.startOfDay(for:)) ?? start
            }
        } else {
            (start, stop) = (last.range.start, first.range.end)
        }
        stop = min(stop, end)
        return start < stop ? DateInterval(start: start, end: stop) : nil
    }

    /// Whether the question names a time with two ends or an open one, also when Halo does not read its dates.
    private static func namesLongerTime(_ text: String, months: [String: Int]) -> Bool {
        let words = tokens(text)
        return words.indices.contains { index in
            let length: Int
            if dateWords.contains(words[index]) || words[index].wholeMatch(of: /\d{4}/) != nil {
                length = 1
            } else if months[words[index]] != nil {
                length = words[(index + 1)...].prefix(2).prefix { $0.first?.isNumber == true }.count + 1
            } else if words[index] == "last", index + 1 < words.count, ["week", "month"].contains(words[index + 1]) {
                length = 2
            } else {
                return false
            }
            return isOpen(before: words[..<index], after: words[(index + length)...])
        }
    }

    /// Words that, beside a date, name a time that starts or ends there instead of that date.
    private static let rangeWords: Set<String> = [
        "since", "until", "till", "to", "through", "thru", "before", "after", "between", "by", "than", "except", "not",
        "onward", "onwards", "forward", "later", "earlier", "up", "au", "jusquau",
    ]
    /// Words that may stand between a range word and its date: "since the beginning of last month".
    private static let rangeFillers: Set<String> = [
        "the", "beginning", "start", "middle", "end", "of", "early", "late", "on", "in", "during",
    ]

    /// Whether a date between these words is one end of a longer time. "From" a date with no end is still that date.
    private static func isOpen(before: ArraySlice<String>, after: ArraySlice<String>) -> Bool {
        let cue = before.last
        if let word = before.last(where: { !rangeFillers.contains($0) }), rangeWords.contains(word) { return true }
        guard let next = after.first else { return false }
        if rangeWords.contains(next) || (next == "on" && cue == "from") { return true }
        guard next == "and" || next == "or", let other = after.dropFirst().first else { return false }
        return rangeWords.contains(other) || dateWords.contains(other) || other == "last" || other == "this"
            || other.first?.isNumber == true
            || monthNumbers(nil)[other] != nil
    }

    /// Month names in English and in the calendar's language.
    private static func monthNumbers(_ calendar: Calendar?) -> [String: Int] {
        var months: [String: Int] = [:]
        for language in [Locale(identifier: "en_US"), calendar?.locale].compactMap(\.self) {
            var gregorian = Calendar(identifier: .gregorian)
            gregorian.locale = language
            for (index, name) in gregorian.monthSymbols.enumerated() where !name.isEmpty {
                months[name.lowercased(with: language)] = index + 1
            }
        }
        return months
    }

    /// "Friday, March 6" is March 6, not last Friday.
    private static func dropWeekdayBeforeDate(_ text: inout String, months: [String: Int]) {
        let name = months.keys.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        text = text.replacingOccurrences(
            of:
                #"\b(?:\#(weekdays.keys.joined(separator: "|"))),?\s+(?=(?:\#(name)) \d|\d{1,2}\w{0,2} (?:\#(name))\b|\d{4}-\d)"#,
            with: "", options: [.regularExpression, .caseInsensitive])
    }

    /// Every full date in `text` and its day: `2026-03-08`, `March 8, 2026` or `8 March 2026`, with month names in
    /// English or the calendar's language.
    private static func fullDates(
        _ text: String, months: [String: Int], calendar: Calendar
    ) -> [(found: Range<String.Index>, day: DateInterval)] {
        let name = months.keys.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        let ordinal = "(?:st|nd|rd|th)?"
        let date =
            #"\b(?:(\d{4})-(\d{2})-(\d{2})|(\#(name)) (\d{1,2})\#(ordinal),? (\d{4})|(\d{1,2})\#(ordinal) (\#(name)) (\d{4}))\b(?!-\d)"#
        guard let regex = try? NSRegularExpression(pattern: date, options: .caseInsensitive) else { return [] }
        let gregorian = Calendar.gregorian(matching: calendar)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            func part(_ group: Int) -> String? { Range(match.range(at: group), in: text).map { String(text[$0]) } }
            let name = (part(4) ?? part(8)).flatMap { months[$0.lowercased(with: calendar.locale)] }
            guard let found = Range(match.range, in: text),
                let year = (part(1) ?? part(6) ?? part(9)).flatMap(Int.init),
                let month = name ?? part(2).flatMap(Int.init),
                let day = (part(3) ?? part(5) ?? part(7)).flatMap(Int.init)
            else { return nil }
            let parts = DateComponents(year: year, month: month, day: day)
            guard parts.isValidDate(in: gregorian), let start = gregorian.date(from: parts),
                let range = gregorian.dateInterval(of: .day, for: start)
            else { return nil }
            return (found, range)
        }
    }

    private static func startsWithDash(_ text: Substring) -> Bool {
        text.range(of: #"^\s*[-\u2013\u2014\u2192]"#, options: .regularExpression) != nil
    }

    /// The one full date after "on", "during" or "from" (French "le"), and the text without it. Two dates, a date
    /// without a year and a future day name no single day to search, so their words stay terms.
    private static func takeDay(
        _ text: String, months: [String: Int], now: Date, calendar: Calendar
    ) -> (date: FoundDate, rest: String)? {
        let dates = fullDates(text, months: months, calendar: calendar)
        guard dates.count == 1, let (found, range) = dates.first, range.start <= now,
            let cue = text[..<found.lowerBound].range(
                of: #"\b(?:on|during|from|le)\s+$"#, options: [.regularExpression, .caseInsensitive])
        else { return nil }
        let after = text[found.upperBound...]
        let open =
            startsWithDash(after)
            || isOpen(before: tokens(String(text[..<found.lowerBound]))[...], after: tokens(String(after))[...])
        return (
            FoundDate(range: range, isOpen: open),
            text.replacingCharacters(in: cue.lowerBound..<found.upperBound, with: " ")
        )
    }

    /// Removes every relative date phrase from `words` and returns the first one. Two of them name no single time.
    private static func takeDate(_ words: inout [String], now: Date, calendar: Calendar) -> FoundDate? {
        let dates = takeDates(&words, now: now, calendar: calendar)
        return dates.first.map { FoundDate(range: $0.range, isOpen: $0.isOpen || dates.count > 1) }
    }

    private static func takeDates(_ words: inout [String], now: Date, calendar: Calendar) -> [FoundDate] {
        var found: [FoundDate] = []
        var kept: [String] = []
        var index = 0
        while index < words.count {
            let word = words[index]
            let next = index + 1 < words.count ? words[index + 1] : nil
            var range: DateInterval?
            var length = 1
            switch word {
            case "today", "tonight":
                range = days(back: 0, now: now, calendar: calendar)
            case "yesterday":
                range = days(back: 1, now: now, calendar: calendar)
            case "this" where next != nil:
                length = 2
                range = this(next ?? "", now: now, calendar: calendar)
            case "last" where next == "week":
                length = 2
                range = lastWeek(now: now, calendar: calendar)
            case "last" where next == "month":
                length = 2
                let following = index + 2 < words.count ? words[index + 2] : nil
                range = following == "of" ? nil : lastMonth(after: words[..<index], now: now, calendar: calendar)
            case "on", "last":
                if let next, let weekday = weekdays[next] {
                    length = 2
                    range = mostRecent(weekday: weekday, now: now, calendar: calendar)
                }
            default:
                if let weekday = weekdays[word] { range = mostRecent(weekday: weekday, now: now, calendar: calendar) }
            }
            if let range {
                let open = isOpen(before: words[..<index], after: words[(index + length)...])
                if open {
                    // The words that open it belong to the time, not to what to search for.
                    while let last = kept.last, rangeFillers.contains(last) { kept.removeLast() }
                }
                found.append(
                    FoundDate(
                        range: range, isOpen: open,
                        reach: reach(before: words[..<index], after: words[(index + length)...]),
                        isWeekday: weekdays[words[index + length - 1]] != nil))
                index += length
            } else {
                kept.append(word)
                index += 1
            }
        }
        words = kept
        return found
    }

    private static func this(_ word: String, now: Date, calendar: Calendar) -> DateInterval? {
        let today = calendar.startOfDay(for: now)
        switch word {
        case "morning":
            return calendar.date(bySettingHour: 12, minute: 0, second: 0, of: today).map {
                DateInterval(start: today, end: $0)
            }
        case "afternoon":
            guard let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: today),
                let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: today)
            else { return nil }
            return DateInterval(start: noon, end: evening)
        case "week":
            guard let start = calendar.dateInterval(of: .weekOfYear, for: now)?.start else { return nil }
            return DateInterval(start: start, end: tomorrow(now: now, calendar: calendar))
        case "month":
            guard let start = calendar.dateInterval(of: .month, for: now)?.start else { return nil }
            return DateInterval(start: start, end: tomorrow(now: now, calendar: calendar))
        default:
            return nil
        }
    }

    /// "Last month" is the calendar month before this one, and "in the last month" runs up to today. The last month
    /// of something else ("first and last month", "our last month") names no range to search.
    private static func lastMonth(after words: ArraySlice<String>, now: Date, calendar: Calendar) -> DateInterval? {
        switch words.last {
        case "the":
            guard ["in", "over", "during", "within"].contains(words.dropLast().last ?? ""),
                let start = calendar.date(byAdding: .month, value: -1, to: now)
            else { return nil }
            return DateInterval(
                start: calendar.startOfDay(for: start), end: tomorrow(now: now, calendar: calendar))
        case "and", "every", "my", "our", "your", "his", "her", "their", "its":
            return nil
        default:
            return calendar.dateInterval(of: .month, for: now).flatMap {
                calendar.dateInterval(of: .month, for: $0.start.addingTimeInterval(-1))
            }
        }
    }

    private static func lastWeek(now: Date, calendar: Calendar) -> DateInterval? {
        guard let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now)?.start,
            // From inside the week: its first midnight may be one the clocks skip.
            let start = calendar.dateInterval(of: .weekOfYear, for: thisWeek.addingTimeInterval(-1))?.start
        else { return nil }
        return DateInterval(start: start, end: thisWeek)
    }

    /// The most recent day with `weekday` (1 is Sunday), today excluded.
    private static func mostRecent(weekday: Int, now: Date, calendar: Calendar) -> DateInterval? {
        let today = calendar.component(.weekday, from: now)
        var back = (today - weekday + 7) % 7
        if back == 0 { back = 7 }
        return days(back: back, now: now, calendar: calendar)
    }

    /// The whole day `back` days before today.
    private static func days(back: Int, now: Date, calendar: Calendar) -> DateInterval? {
        let today = calendar.startOfDay(for: now)
        // Adding a day to a skipped midnight would carry its shifted hour into the following day.
        return calendar.date(byAdding: .day, value: -back, to: today).flatMap {
            calendar.dateInterval(of: .day, for: $0)
        }
    }

    private static func tomorrow(now: Date, calendar: Calendar) -> Date {
        calendar.dateInterval(of: .day, for: now)?.end ?? now
    }

    static func day(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    // MARK: - Stop words

    /// Function words, question words and the words that only say what to do or where to look.
    static let stopWords: Set<String> = [
        "about", "above", "after", "again", "against", "all", "also", "and", "any", "anything", "are", "around",
        "because", "been", "before", "being", "below", "between", "both", "but", "can", "chats", "could", "day",
        "days", "dictate", "dictated", "dictation", "dictations", "did", "does", "doing", "done", "down", "during",
        "each", "earlier", "else", "even", "ever", "every", "everything", "few", "find", "first", "for", "from",
        "further", "get",
        "give",
        "got", "had", "has", "have", "having", "her", "here", "hers", "herself", "him", "himself", "his", "how",
        "into", "its", "itself", "just", "know", "last", "later", "let", "list", "many", "meetings", "mention",
        "mentioned",
        "more",
        "most", "much", "must", "myself", "need", "next", "not", "notes", "now", "off", "once", "one", "only", "onward",
        "onwards", "other",
        "our", "ours", "ourselves", "out", "over", "own", "please", "recap", "remind", "said", "same", "say",
        "says", "she", "should", "show", "since", "some", "something", "such", "summarise", "summarize", "summary",
        "tell",
        "than", "that", "the", "their", "theirs", "them", "themselves", "then", "there", "these", "they", "thing",
        "things", "this", "those", "through", "till", "too", "under", "until", "very", "want", "was", "were", "what",
        "when", "where", "which", "while", "who", "whom", "why", "will", "with", "would", "you", "your", "yours",
        "yourself", "yourselves",
    ]
}
