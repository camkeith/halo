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
        var words = tokens(unquoted)
        let includesEarlierVersions = takeHistoryCues(&words)
        let range = takeDate(&words, now: now, calendar: calendar)
        var terms: [AskQuery.Term] = phrases.map { AskQuery.Term(text: $0, isPhrase: true) }
        for word in words where word.count >= minimumLetters && !stopWords.contains(word) {
            guard !terms.contains(where: { $0.text == word }) else { continue }
            terms.append(AskQuery.Term(text: word, prefix: word.count >= prefixLetters ? stem(word) : nil))
        }
        var query = AskQuery(
            terms: terms, range: range, includesEarlierVersions: includesEarlierVersions, snapshot: snapshot)
        if let range {
            query.afterDay = day(range.start, calendar)
            var end = calendar.startOfDay(for: range.end)
            if end < range.end { end = calendar.date(byAdding: .day, value: 1, to: end) ?? range.end }
            query.beforeDay = day(end, calendar)
        }
        return query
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

    /// Removes every relative date phrase from `words` and returns the first one's range.
    private static func takeDate(_ words: inout [String], now: Date, calendar: Calendar) -> DateInterval? {
        var found: DateInterval?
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
            case "on", "last":
                if let next, let weekday = weekdays[next] {
                    length = 2
                    range = mostRecent(weekday: weekday, now: now, calendar: calendar)
                }
            default:
                if let weekday = weekdays[word] { range = mostRecent(weekday: weekday, now: now, calendar: calendar) }
            }
            if let range {
                if found == nil { found = range }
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

    private static func lastWeek(now: Date, calendar: Calendar) -> DateInterval? {
        guard let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now)?.start,
            let start = calendar.date(byAdding: .weekOfYear, value: -1, to: thisWeek)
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
        guard let start = calendar.date(byAdding: .day, value: -back, to: today),
            let end = calendar.date(byAdding: .day, value: 1, to: start)
        else { return nil }
        return DateInterval(start: start, end: end)
    }

    private static func tomorrow(now: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: 1, to: today) ?? now
    }

    private static func day(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    // MARK: - Stop words

    /// Function words, question words and the words that only say what to do or where to look.
    static let stopWords: Set<String> = [
        "about", "above", "after", "again", "against", "all", "also", "and", "any", "anything", "are", "around",
        "because", "been", "before", "being", "below", "between", "both", "but", "can", "chats", "could", "day",
        "days", "dictate", "dictated", "dictation", "dictations", "did", "does", "doing", "done", "down", "during",
        "each", "else", "even", "ever", "every", "everything", "few", "find", "first", "for", "from", "further", "get",
        "give",
        "got", "had", "has", "have", "having", "her", "here", "hers", "herself", "him", "himself", "his", "how",
        "into", "its", "itself", "just", "know", "last", "let", "list", "many", "meetings", "mention", "mentioned",
        "more",
        "most", "much", "must", "myself", "need", "next", "not", "notes", "now", "off", "once", "one", "only", "other",
        "our", "ours", "ourselves", "out", "over", "own", "please", "recap", "remind", "said", "same", "say",
        "says", "she", "should", "show", "some", "something", "such", "summarise", "summarize", "summary", "tell",
        "than", "that", "the", "their", "theirs", "them", "themselves", "then", "there", "these", "they", "thing",
        "things", "this", "those", "through", "too", "under", "until", "very", "want", "was", "were", "what",
        "when", "where", "which", "while", "who", "whom", "why", "will", "with", "would", "you", "your", "yours",
        "yourself", "yourselves",
    ]
}
