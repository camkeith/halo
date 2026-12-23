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
    /// The day, week or month that the question names, when every date is searched because it may mean the next one.
    public var namedRange: DateInterval?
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
    /// The question read as if `namedRange` were certain.
    public var inNamedRange: AskQuery? {
        guard let namedRange else { return nil }
        var query = self
        query.range = namedRange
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
        unquoted = unquoted.replacing("&", with: " and ")
        unquoted = unquoted.replacing(/(?i)\b(who|when|where)['\u{2019}]s\b/) { "\($0.1) is" }
        // "Run me through Wednesday" asks for a summary, and does not end at Wednesday.
        unquoted = unquoted.replacingOccurrences(
            of: #"\b((bring|catch|get)\s+(me|us)\s+up(\s+to\s+(speed|date))?|fill\s+(me|us)\s+in"#
                + #"|(run|talk|take|walk)\s+(me|us)\s+through)\b"#, with: "summarize",
            options: [.regularExpression, .caseInsensitive])
        let snapshot = takeSnapshot(&unquoted, now: now, calendar: calendar)
        let months = monthNumbers(calendar)
        dropWeekdayBeforeDate(&unquoted, months: months)
        dropTimesOfDay(&unquoted, months: months)
        let time = readDates(unquoted, months: months, now: now, calendar: calendar)
        var words = tokens(unquoted)
        let includesEarlierVersions = takeHistoryCues(&words)
        var found = takeDates(&words, now: now, calendar: calendar).first
        if found == nil, let day = takeDay(unquoted, months: months, now: now, calendar: calendar) {
            var rest = tokens(day.rest)
            _ = takeHistoryCues(&rest)
            // The words of a longer time stay terms.
            if !day.date.isOpen { words = rest }
            found = day.date
        }
        let own = ownDates(time)
        let ownTime: Time = (time.words, own, time.rest)
        // Reading one day of a longer time, or one that the words beside it change, would hide the rest.
        // So would reading the last Friday for the next one.
        let isUncertain = isUncertain(ownTime, now: now, calendar: calendar)
        let named = found.flatMap { $0.isOpen || own.count > 1 || saysMore(ownTime) ? nil : $0.range }
        var range = isUncertain ? nil : named
        // A real range: "since Monday" is Monday until today, and "from March 8 to March 12" is one span (D12
        // follow-up). Only when every date belongs to the time, so a date in the topic stays a search term, and only
        // when the words say how far the time reaches; otherwise every date is still searched.
        if range == nil, !own.isEmpty, own.count == time.dates.count, !saysMore(ownTime),
            own.count > 1 || own[0].reach != .itself, !isUncertain,
            let whole = wholeTime(own, now: now, calendar: calendar)
        {
            range = whole
            words = topicWords(time)
        }
        var everyDate =
            range == nil
            && (found != nil || namesLongerTime(unquoted, months: months)
                || snapshot == nil && (!time.dates.isEmpty || namesUnreadTime(time.words)))
        if phrases.isEmpty, snapshot == nil, asksOnlyForATime(time, now: now, calendar: calendar) {
            words = []
            range =
                saysMore(time) || asksAhead(time, now: now)
                ? nil : wholeTime(time.dates, now: now, calendar: calendar)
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
        if range == nil { query.namedRange = named }
        // With neither words nor a day, the library search would read nothing.
        if let range {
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
        var name = Name.other
        var isLastWeek = false
        /// Where it stands in the words of the question.
        var place = 0..<0
        /// Whether the name can also mean the next such day.
        var isBare: Bool { name == .weekday || name == .withoutYear }
    }

    /// The words of a question, its dates in order, and the words without them.
    private typealias Time = (words: [String], dates: [FoundDate], rest: [String])

    /// What the same name can also mean: an earlier week, or another year.
    private enum Name { case weekday, withoutYear, withYear, other }

    /// The time a date names together with the words around it. `start` needs a second date.
    private enum Reach { case itself, start, onward, through, before, unclear }

    /// Earlier than anything a library holds.
    private static let beginning = Date(timeIntervalSince1970: 0)

    private static let onwardWords: Set<String> = ["later", "onward", "onwards", "forward", "going"]
    private static let throughWords: Set<String> = ["until", "till", "to", "through", "thru", "by", "au", "jusquau"]
    /// Words that only say how a date limits the time or that something was said, so they are nothing to search for.
    private static let limitWords: Set<String> = [
        "prior", "older", "newer", "earlier", "except", "forward", "recent", "starting", "going", "write", "wrote",
        "written", "record", "recorded", "way", "early", "late", "whole", "entire", "past", "far", "date", "present",
    ]

    /// The ordinary words of an open question about a time, as in "what was I working on yesterday". They are nothing
    /// to search for when no other word is left (`isOpen`).
    private static let openWords: Set<String> = [
        "accomplish", "accomplished", "achieve", "achieved", "actually", "ask", "asked", "asking", "busy", "came",
        "chat", "chatted", "come", "complete", "completed", "discuss", "discussed", "discussing", "feel", "feeling",
        "felt", "finish", "finished", "finishing", "focus", "focused", "focusing", "gone", "happen", "happened",
        "happening", "highlight", "highlights", "important", "interesting", "keep", "kept", "learn", "learned",
        "learning", "learnt", "leave", "left", "made", "main", "mainly", "make", "making", "meet", "met", "mind",
        "mostly", "new", "note", "noted", "overview", "plan", "planned", "planning", "plans", "progress", "really",
        "saying", "speak", "speaking", "spend", "spending", "spent", "spoke", "start", "started", "stuff", "talk",
        "talked", "talking", "think", "thinking", "thought", "thoughts", "time", "told", "tried", "try", "trying",
        "update", "updates", "went", "work", "worked", "working",
    ]
    /// Words that introduce a topic, so an open word right after one is searched for: "notes on work".
    private static let topicLeads: Set<String> = ["on", "for", "from", "regarding", "concerning"]
    private static let planWords: Set<String> = ["plan", "planned", "planning", "plans", "due"]
    private static let comingWords: Set<String> = ["must", "shall", "should", "will"]
    private static let pastWords: Set<String> = ["did", "was", "were", "had", "said", "since"]
    /// First in a question they ask about now or later: "is Jon free on Friday".
    private static let presentWords: Set<String> = ["am", "are", "can", "do", "does", "is"]
    private static let ownerWords: Set<String> = ["i", "im", "ive", "my", "our", "we", "weve"]
    private static let newsWords: Set<String> = [
        "happened", "happening", "highlights", "new", "overview", "update", "updates",
    ]
    private static let askingWords: Set<String> = ["any", "anything", "did", "what", "where", "which", "who"]
    /// "What can I ask" and "what do you think" are for Halo, not about the library.
    private static let adviceWords: Set<String> = ["can", "could", "should", "will", "would", "you", "your"]

    // MARK: - Words that change a time

    private static let timesOfDay: Set<String> = [
        "morning", "afternoon", "evening", "night", "noon", "midday", "midnight",
    ]
    private static let lengths: Set<String> = [
        "day", "days", "week", "weeks", "weekend", "weekends", "weekday", "weekdays", "fortnight", "month", "months",
        "quarter", "year", "years", "lendemain",
    ]
    private static let numberWords: Set<String> = [
        "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "few", "couple", "several", "half",
    ]
    private static let shortWeekdays: Set<String> = [
        "mon", "tue", "tues", "wed", "weds", "thu", "thur", "thurs", "fri", "sat", "sun",
    ]
    /// Words that change any date they stand beside: "apart from yesterday".
    private static let shiftingWords: Set<String> = [
        "not", "but", "except", "excluding", "apart", "aside", "besides", "without", "minus", "including", "ignoring",
        "instead", "neither", "nor", "as", "ago", "beyond", "side", "ending", "commencing", "counting", "depuis",
        "avant", "apr\u{E8}s", "d\u{E8}s", "sauf", "entre",
    ]
    /// Words that change a weekday or a calendar date: "every Monday". Beside "yesterday" they belong to the topic,
    /// as in "who did I get back to yesterday".
    private static let pickingWords: Set<String> = [
        "each", "every", "first", "last", "next", "other", "following", "back", "around", "near", "within",
        "outside",
    ]
    /// Words between a date and the word that changes it: "no later than Monday".
    private static let leadWords: Set<String> = boundWords.union(rangeFillers).union(wayWords).union([
        "from", "by", "to", "up", "for", "than", "later", "earlier", "older", "newer", "sooner", "le",
    ])
    /// What may join two dates to one time. Words such as "on" and "the" do not count.
    private static let joins: Set<[String]> = [
        ["and"], ["or"], ["to"], ["until"], ["till"], ["through"], ["thru"], ["up", "to"], ["up", "until"],
        ["up", "till"], ["and", "before"], ["but", "before"], ["and", "also"],
    ]

    /// The dates that are the question's own time. A calendar date in the topic does not count: "what did Jon say
    /// yesterday about the March 8 invoice".
    private static func ownDates(_ time: Time) -> [FoundDate] {
        let (words, dates) = (time.words, time.dates)
        func joins(_ first: FoundDate, _ second: FoundDate) -> Bool {
            words[first.place.upperBound..<second.place.lowerBound].allSatisfy {
                $0 != "about" && (!hasTerms([$0]) || $0 == "plus")
            }
        }
        var own: [FoundDate] = []
        for (index, date) in dates.enumerated() {
            let before = words[(own.last?.place.upperBound ?? 0)..<date.place.lowerBound]
            let isAlone =
                (index == 0 || !joins(dates[index - 1], date))
                && (index == dates.count - 1 || !joins(date, dates[index + 1]))
            if [.withYear, .withoutYear].contains(date.name), isAlone,
                !own.isEmpty && before.contains("about") || before.last == "the"
                    || !(before.last.map(leadWords.contains) ?? true)
            {
                continue
            }
            own.append(date)
        }
        return own
    }

    /// The words to search for beside a time that was read: all but its dates and the words right beside them that say
    /// how far it reaches ("older than", "going forward"). Elsewhere those words are the topic: "late since Monday".
    private static func topicWords(_ time: Time) -> [String] {
        var words = time.words
        for date in time.dates.reversed() { words.replaceSubrange(date.place, with: [namedDate]) }
        let filler = "(?: (?:\(rangeFillers.sorted().joined(separator: "|"))|past))*"
        let lead =
            #"\b(?:(?:(?:older|newer|earlier|later|sooner|recent) )?than|(?:prior|all the way|all the way up) to"#
            + #"|starting(?: from)?|since|after|before|until|till|to|through|thru|by|between|from|and|jusquau)"#
        return words.joined(separator: " ").replacingOccurrences(
            of: "(?:\(lead)\(filler) )?\\b\(namedDate)\\b(?: (?:so far|(?:going )?(?:forward|onwards?|on))\\b)?",
            with: " ",
            options: .regularExpression
        ).split(separator: " ").map(String.init)
    }

    /// Whether the time beside a topic may hold a day still to come, wherever that day stands in it. A weekday, and a
    /// date without its year, is read as the latest one, but what is due by Friday, meant for it or true from it on may
    /// have been noted before that Friday, or since.
    private static func isUncertain(_ time: Time, now: Date, calendar: Calendar) -> Bool {
        let (words, dates) = (time.words, time.dates)
        guard let first = dates.first, let last = dates.last else { return false }
        if asksAhead(time, now: now)
            || dates.contains(where: { $0.isBare && ["for", "due"].contains(words[..<$0.place.lowerBound].last) })
        {
            return true
        }
        func mayBeTheNext(_ date: FoundDate) -> Bool {
            switch date.name {
            case .weekday: return true
            case .withoutYear:
                // The last one or the next one, whichever is nearer.
                guard let next = calendar.date(byAdding: .year, value: 1, to: date.range.start) else { return true }
                return next.timeIntervalSince(now) < now.timeIntervalSince(date.range.start)
            case .withYear, .other: return false
            }
        }
        let isPast = words.contains(where: pastWords.contains)
        let before = words[..<last.place.lowerBound]
        // "This week" and "this month" are not over. "Today" ends now.
        func isUnfinished(_ date: FoundDate) -> Bool {
            words[date.place].first == "this" && ["week", "month"].contains(words[date.place].last)
        }
        if dates.count == 1, last.reach == .itself {
            // A lone day is read as it stands, unless the question may ask for what is ahead: "is Jon free on Friday",
            // "is it done by the call on Friday", "what is due this week". `namedRange` then keeps the day.
            let isAskedNow = !isPast && before.last != "from"
            return isUnfinished(last) && (asksForWhatIsToCome(words) || isAskedNow && asksInThePresent(words))
                || last.name == .weekday && isAskedNow && (asksInThePresent(words) || before.contains("by"))
        }
        // Nothing has happened since a day still to come, or is older or newer than it.
        if last.reach == .onward && isSince(before)
            || before.last == "than" && ["older", "newer", "recent"].contains(before.dropLast().last)
        {
            return false
        }
        if asksForWhatIsToCome(words) { return true }
        if dates.count > 1 {
            // "Friday or today": each of them can be the day. A span runs from one to the other.
            let isPair = first.reach == .itself && last.reach == .itself
            if isPair && mayBeTheNext(first)
                // "From December 5, 2026 to December 12, 2026".
                || dates.contains(where: { $0.range.end > tomorrow(now: now, calendar: calendar) })
                // "From Friday until the end of this week". "What did we say last week and this week" is there already.
                || last.reach != .before && (isPair ? dates : [last]).contains(where: isUnfinished)
                    && (!isPast || mayBeTheNext(first))
            {
                return true
            }
        }
        return mayBeTheNext(last)
    }

    /// Whether the question asks for what is still to do or to come, at a date that may be the next one of its name, or
    /// for what follows a time that is not over.
    private static func asksAhead(_ time: Time, now: Date) -> Bool {
        let words = time.words
        if let last = time.dates.last, last.reach == .onward, last.range.end > now {
            let (before, after) = (words[..<last.place.lowerBound], words[last.place.upperBound...])
            // Nothing was written after today. "What did Jon say after lunch today" is still today.
            if !isSince(before), !holdsEvent(before: before, after: after) || !words.contains(where: pastWords.contains)
            {
                return true
            }
        }
        return asksForADayToCome(time)
    }

    private static func asksForADayToCome(_ time: Time) -> Bool {
        time.dates.contains(where: \.isBare) && asksForWhatIsToCome(time.words)
    }

    private static func asksForWhatIsToCome(_ words: [String]) -> Bool {
        !words.contains(where: pastWords.contains)
            && (looksAhead(words) || words.contains(where: comingWords.contains)
                || zip(words, words.dropFirst()).contains { $0 == "left" && $1 == "to" })
    }

    /// "Does Jon come on Friday", "who does the gutter on Friday", "what time is the call on Friday". "Can you" and "do
    /// you" ask Halo.
    private static func asksInThePresent(_ words: [String]) -> Bool {
        let lead = words.starts(with: ["what", "time"]) ? 2 : ["when", "where", "who"].contains(words.first) ? 1 : 0
        let verb = words.dropFirst(lead)
        return verb.first.map(presentWords.contains) ?? false && verb.dropFirst().first != "you"
    }

    /// Whether "since" opens the time before a date: "since Monday", "since we met on Monday".
    private static func isSince(_ before: ArraySlice<String>) -> Bool {
        before.last { boundWords.contains($0) || $0 == "from" } == "since"
    }

    /// Whether an event, or a part of the day, stands beside the date that opens a time: "after lunch today", "after
    /// today's call".
    private static func holdsEvent(before: ArraySlice<String>, after: ArraySlice<String>) -> Bool {
        let bound = before.lastIndex(where: boundWords.contains) ?? before.endIndex
        let next = after.first ?? ""
        return !before[bound...].allSatisfy(leadWords.contains)
            || !(next.isEmpty || next == "on" || closingWords.contains(next) || onwardWords.contains(next))
    }

    /// What is still ahead may have been written on any day: "the plan for today", "what do I have to finish".
    private static func looksAhead(_ words: [String]) -> Bool {
        words.contains(where: planWords.contains)
            || zip(words, words.dropFirst()).contains { ["have", "need", "got"].contains($0) && $1 == "to" }
    }

    /// Whether words right beside the dates change the time that they name. The ways to do that never end, so Halo
    /// then looks at every date. Words further away belong to the topic.
    private static func saysMore(_ time: Time) -> Bool {
        let (words, dates) = (time.words, time.dates)
        guard let first = dates.first, let last = dates.last else { return true }
        // "From March 8 to March 12, 2024" may mean one year or two.
        if dates.contains(where: { $0.name == .withoutYear }), dates.contains(where: { $0.name == .withYear }) {
            return true
        }
        for (date, next) in zip(dates, dates.dropFirst()) {
            let between = words[date.place.upperBound..<next.place.lowerBound]
            if !joins.contains(between.filter { !rangeFillers.contains($0) && !wayWords.contains($0) }) { return true }
        }
        return changes(first, before: words[..<first.place.lowerBound], hasOn: words[first.place.lowerBound] == "on")
            || changesDate(after: words[last.place.upperBound...])
    }

    private static func changes(_ date: FoundDate, before: ArraySlice<String>, hasOn: Bool) -> Bool {
        guard let nearest = before.last else { return false }
        let rest = Array(before.reversed().drop(while: leadWords.contains))
        let word = rest.first ?? ""
        // "Beginning Monday", but "the beginning of last month" is read.
        if nearest == "beginning" || before.suffix(2) == ["beginning", "on"]
            || shiftingWords.contains(word) && before.suffix(2) != ["same", "as"]
        {
            return true
        }
        // "The last week" is not the calendar week before this one.
        if nearest == "the" && date.isLastWeek || before.suffix(2) == ["this", "time"] { return true }
        if date.name != .other, !hasOn, pickingWords.contains(word) { return true }
        // "On or before Monday", "Thanksgiving and yesterday".
        if ["and", "or", "et"].contains(word) { return rest.count > 1 }
        // Without a word between them, these belong to the topic: "how was my day yesterday".
        guard rest.count < before.count else { return false }
        if nearest == "to", !isRangeTo(before), ["everything", "anything", "say", "said"].contains(word) {
            return true
        }
        if word == "no" || shortWeekdays.contains(word) || word.wholeMatch(of: /\d{1,2}(st|nd|rd|th)?/) != nil {
            return true
        }
        // "The week of March 8", "since the day before yesterday". "The day before yesterday" is read as before it.
        return lengths.contains(word)
            && (date.name != .other || rest.contains { ["since", "from", "until", "till", "between"].contains($0) })
    }

    private static func changesDate(after words: ArraySlice<String>) -> Bool {
        if let ago = words.firstIndex(of: "ago"), !words[..<ago].contains("about") { return true }
        let articles: Set<String> = [
            "the", "a", "an", "all", "another", "most", "some", "of", "to", "up", "until", "till", "le",
        ]
        let isJoined = ["and", "or", "et"].contains(words.first)
        let joined = words.dropFirst(isJoined ? 1 : 0)
        let rest = joined.drop(while: articles.contains)
        let hasArticle = rest.count < joined.count
        let word = rest.first ?? ""
        let next = rest.dropFirst().first ?? ""
        let isNumber = word.wholeMatch(of: /\d{1,2}/) != nil
        if shiftingWords.contains(word) || word.wholeMatch(of: /\d{1,2}(st|nd|rd|th)/) != nil { return true }
        // "Before Monday evening": beside other dates it is already gone.
        if timesOfDay.contains(word), !isJoined { return true }
        // "From Monday to date".
        if hasArticle, words.first != "the", ["date", "present"].contains(word) { return true }
        // "Monday 12/7", "March 8 and 9", "last week or two", "yesterday and the day before".
        if isNumber, isJoined || words.first == "to" || next.wholeMatch(of: /\d{1,2}/) != nil { return true }
        if isJoined, numberWords.contains(word) || lengths.contains(word) || ["so", "one"].contains(word) {
            return true
        }
        if isNumber || numberWords.contains(word) || ["last", "this", "next", "previous", "following"].contains(word),
            lengths.contains(next) || numberWords.contains(next)
        {
            return true
        }
        // "The Monday before last", "Monday and the Monday before", "yesterday and all before".
        return ["before", "after"].contains(word) && (next.isEmpty || next == "last" || (isJoined && hasArticle))
    }

    /// "Last night", "two weeks ago", "the 10th", "12/1": a time that Halo does not read.
    private static func namesUnreadTime(_ words: [String]) -> Bool {
        let units = lengths.union(timesOfDay).union(["hour", "hours"])
        func isSmallNumber(_ word: String) -> Bool { word.wholeMatch(of: /\d{1,2}/) != nil }
        return words.contains { $0 == "ago" || $0.wholeMatch(of: /\d{1,2}(st|nd|rd|th)/) != nil }
            || zip(words, words.dropFirst()).contains { first, second in
                (isSmallNumber(first) || numberWords.contains(first)
                    || ["last", "past", "previous", "this"].contains(first)) && units.contains(second)
                    || isSmallNumber(first) && isSmallNumber(second) || (first, second) == ("the", "weekend")
            }
    }

    /// Whether the question names a time and has nothing to search for.
    private static func asksOnlyForATime(_ time: Time, now: Date, calendar: Calendar) -> Bool {
        // "Morning!" is a greeting.
        if time.words.count == 1, timesOfDay.contains(time.words[0]) { return false }
        // "About the weekend" is something to search for.
        if let about = time.rest.lastIndex(of: "about"), hasTerms(Array(time.rest[about...])) { return false }
        let timeWords = lengths.union(timesOfDay).union(numberWords).union(shortWeekdays).union(shiftingWords)
            .union(weekdays.keys.map { $0 + "s" })
            .union(["hour", "hours", "recently", "lately", "back", "around", "near", "within", "outside", "sept"])
        func isTime(_ word: String) -> Bool {
            timeWords.contains(word) || word.wholeMatch(of: /\d{1,2}(st|nd|rd|th|am|pm)?/) != nil
        }
        let isOpen = isOpen(time, now: now, calendar: calendar)
        let rest = time.rest.enumerated().filter { index, word in
            let leadsToIt = index > 0 && topicLeads.contains(time.rest[index - 1])
            return !limitWords.contains(word) && (!isOpen || leadsToIt || !openWords.contains(word))
        }.map(\.element)
        let namesTime = rest.contains { isTime($0) && !shiftingWords.contains($0) && !pickingWords.contains($0) }
        let asksForTheNewest = isOpen && time.rest.contains(where: openWords.contains)
        return !hasTerms(rest.filter { !isTime($0) }) && (!time.dates.isEmpty || namesTime || asksForTheNewest)
    }

    /// Whether the ordinary words of the question say nothing about what to find. Without a time, or with "lately",
    /// the newest of everything then answers it.
    private static func isOpen(_ time: Time, now: Date, calendar: Calendar) -> Bool {
        let (words, dates) = (time.words, time.dates)
        func hasPair(_ first: Set<String>, _ second: String) -> Bool {
            zip(words, words.dropFirst()).contains { first.contains($0) && $1 == second }
        }
        let looksAhead = looksAhead(words)
        guard dates.isEmpty else {
            let end = wholeTime(dates, now: now, calendar: calendar)?.end ?? .distantFuture
            // "What happened after today" has nothing to search for, and the newest of every date answer it.
            return !(looksAhead && end > now) && !asksForADayToCome(time)
                && !dates.contains { $0.name != .other && words[..<$0.place.lowerBound].last == "for" }
        }
        if words.contains("lately") || words.contains("recently") || hasPair(["these"], "days") { return true }
        return !looksAhead && !namesUnreadTime(words) && words.contains(where: askingWords.contains)
            && !words.contains(where: adviceWords.contains)
            && (words.contains(where: ownerWords.contains) || words.contains(where: newsWords.contains))
    }

    private static func reach(before: ArraySlice<String>, after: ArraySlice<String>) -> Reach {
        let after = after.drop { wayWords.contains($0) }
        let next = after.first ?? ""
        let other = after.dropFirst().first { $0 != "to" && $0 != "the" } ?? ""
        var following = Reach.itself
        if onwardWords.contains(next) || (next == "on" && before.last == "from") {
            following = .onward
        } else if next == "and" || next == "or" {
            if onwardWords.contains(other) || other == "after" || other == "since" { following = .onward }
            if other == "earlier" || other == "before" { following = .through }
        } else if throughWords.contains(next) || next == "up", isDate(other) {
            following = .start
        }
        // "Before yesterday" leaves the day out. "Before lunch yesterday", "before yesterday's call", "before yesterday
        // at noon" and "before the end of last week" end inside it, so it stays in.
        let fillers = before.reversed().prefix { rangeFillers.contains($0) || wayWords.contains($0) }
        let isAtItsStart =
            [[], ["the"], ["the", "beginning", "of"], ["the", "start", "of"]].contains(fillers.reversed())
            && (next.isEmpty || closingWords.contains(next))
        let upToIt = isAtItsStart ? Reach.before : .through
        let lead = before.filter { !rangeFillers.contains($0) && !wayWords.contains($0) }.suffix(2)
        let comparison = lead.count == 2 ? lead.first : nil
        switch lead.last {
        case "since", "after": return .onward
        case "from" where comparison == "starting": return .onward
        // "Since before last week" runs on to now, from a day that it does not name.
        case "before": return comparison == "since" ? .unclear : upToIt
        case "between": return .start
        case "not", "except": return .unclear
        case "to":
            guard isRangeTo(before) else { return following }
            return comparison == "prior" ? upToIt : .through
        case "than":
            if ["older", "earlier"].contains(comparison) { return upToIt }
            return ["later", "newer", "recent"].contains(comparison) ? .onward : .unclear
        case let word? where throughWords.contains(word): return .through
        default: break
        }
        guard following == .itself else { return following }
        let own = before.suffix(from: before.lastIndex(where: isDate).map { $0 + 1 } ?? before.startIndex)
        guard let bound = own.lastIndex(where: boundWords.contains) else { return .itself }
        // An event stands between the word and the day.
        switch own[bound] {
        case "before" where own[..<bound].last == "since": return .unclear
        case "before", "until", "till": return .through
        // "Since Jon is away on Friday" is a reason.
        case "since" where own[bound...].contains(where: presentWords.union(comingWords).contains): return .unclear
        default: return .onward
        }
    }

    /// Dates without a year count here, as the latest day, month or year of that name.
    private static func readDates(
        _ text: String, months: [String: Int], now: Date, calendar: Calendar
    ) -> Time {
        var rest = text
        for (pattern, with) in [
            (#"\s*[\u2013\u2014\u2192]\s*|\s+-\s+"#, " to "),
            (#"(?i)\b(\w+day)-(?=\w+day\b)"#, "$1 to "), (#"(?i)\b(and|until|till|to|through)\s+now\b"#, "$1 today"),
        ] {
            rest = rest.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
        }
        var named: [String: FoundDate] = [:]
        // From the end, so the positions before each date stay true.
        let found =
            (fullDates(rest, months: months, calendar: calendar).map { ($0.found, $0.day, Name.withYear) }
                + datesWithoutYear(rest, months: months, now: now, calendar: calendar))
        for (place, range, kind) in found.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) {
            let name = "\(namedDate)\(named.count)"
            named[name] = FoundDate(range: range, isOpen: false, name: kind)
            rest.replaceSubrange(place, with: " \(name) ")
        }
        // "March 8-10"
        rest = rest.replacingOccurrences(of: #"(\#(namedDate)\d+)\s*-"#, with: "$1 to ", options: .regularExpression)
        var words = tokens(rest)
        _ = takeHistoryCues(&words)
        let all = words
        let dates = takeDates(&words, named: named, now: now, calendar: calendar)
        return (all, dates, words)
    }

    private static let namedDate = "nameddate"

    /// The time the dates name together. Nil when the words do not say.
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
            case .start, .unclear: return nil
            }
        } else if dates.count == 2, first.reach == .itself, last.reach == .itself {
            // "Monday and Friday": from the earlier to the later, whatever their order.
            start = min(start, last.range.start)
            stop = max(first.range.end, stop)
        } else if dates.count == 2,
            (first.reach == .start && last.reach != .unclear && last.reach != .onward)
                || (first.reach == .onward && [.through, .before].contains(last.reach))
                || (first.reach == .itself && last.reach == .through)
        {
            if last.range.start <= start {
                // Each is its own most recent day. "Monday to Friday" is the last such span that is over, or ends
                // today. Other names do not say which earlier time is meant.
                guard first.name == .weekday, last.name == .weekday, last.reach != .before || first.reach == .start
                else { return nil }
                let today = calendar.component(.weekday, from: now)
                if calendar.component(.weekday, from: last.range.start) == today { stop = end }
                if stop <= first.range.end {
                    // The day may start late where the clocks skip midnight, so the start is found again.
                    start = calendar.date(byAdding: .day, value: -7, to: start).map(calendar.startOfDay) ?? start
                }
            }
            if last.reach == .before { stop = last.range.start }
        } else {
            return nil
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

    /// Words that open the time anywhere before its date: "since the meeting on March 8, 2026".
    private static let boundWords: Set<String> = ["since", "after", "before", "until", "till", "starting"]
    /// Words that, beside a date, name a time that starts or ends there instead of that date.
    private static let rangeWords: Set<String> = boundWords.union(onwardWords).union([
        "through", "thru", "between", "by", "than", "except", "not", "earlier", "au", "jusquau",
    ])
    /// Words that may stand between a range word and its date: "since the beginning of last month".
    private static let rangeFillers: Set<String> = [
        "the", "beginning", "start", "middle", "end", "of", "early", "late", "on", "in", "during",
    ]
    private static let wayWords: Set<String> = ["all", "the", "way", "right"]
    /// Words that may follow a date and say nothing about its day: "before yesterday about the roof". "When" is not one:
    /// "before yesterday when we met" ends inside the day.
    private static let closingWords: Set<String> = [
        "about", "and", "but", "by", "did", "for", "from", "how", "or", "regarding", "to", "what", "where", "which",
        "who", "why", "with",
    ]

    /// Whether a date between these words is one end of a longer time. "From" a date with no end is still that date.
    private static func isOpen(before: ArraySlice<String>, after: ArraySlice<String>) -> Bool {
        if before.contains(where: boundWords.contains) { return true }
        if let word = before.last(where: { !rangeFillers.contains($0) && !wayWords.contains($0) }),
            word == "to" ? isRangeTo(before) : rangeWords.contains(word)
        {
            return true
        }
        let after = after.drop { wayWords.contains($0) }
        guard let next = after.first else { return false }
        if onwardWords.contains(next) || ["until", "till", "through", "thru", "earlier", "jusquau"].contains(next)
            || (next == "on" && before.last == "from")
        {
            return true
        }
        // Other words need a date after them: "yesterday to Jon" and "yesterday after lunch" are still yesterday.
        guard let other = after.dropFirst().first(where: { $0 != "to" && $0 != "the" }) else { return false }
        if next == "and" || next == "or" { return rangeWords.contains(other) || isDate(other) }
        return ["to", "up", "au", "by", "before", "after", "since", "not", "except"].contains(next) && isDate(other)
    }

    /// Whether the last "to" leads to a date: "up to", "prior to", "Monday to". In "talk to" it belongs to the verb.
    private static func isRangeTo(_ words: ArraySlice<String>) -> Bool {
        guard let index = words.lastIndex(of: "to") else { return false }
        let lead = words[..<index].filter { !wayWords.contains($0) }
        if lead.last == "up" { return !["i", "you", "we", "they", "he", "she"].contains(lead.dropLast().last) }
        return lead.last == "prior" || lead.contains("from") || lead.contains(where: isDate)
    }

    private static func isDate(_ word: String) -> Bool {
        dateWords.contains(word) || ["now", "last", "this", "tomorrow"].contains(word) || word.first?.isNumber == true
            || word.hasPrefix(namedDate) || englishMonths[word] != nil
    }

    private static let englishMonths = monthNumbers(nil)

    /// Month names in English and in the calendar's language.
    private static func monthNumbers(_ calendar: Calendar?) -> [String: Int] {
        var months: [String: Int] = [:]
        for language in [Locale(identifier: "en_US"), calendar?.locale].compactMap(\.self) {
            var gregorian = Calendar(identifier: .gregorian)
            gregorian.locale = language
            for names in [gregorian.shortMonthSymbols, gregorian.monthSymbols] {
                for (index, name) in names.enumerated() where !name.isEmpty {
                    months[name.lowercased(with: language)] = index + 1
                }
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

    /// A time of day beside a date is not searched for: Halo reads the whole day. "Before Monday evening" and "before
    /// late yesterday" would lose the day that way, so there it stays.
    private static func dropTimesOfDay(_ text: inout String, months: [String: Int]) {
        let name = months.keys.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        let part = "(?:\(timesOfDay.sorted().joined(separator: "|")))"
        let day = "(?:today|yesterday|\(weekdays.keys.sorted().joined(separator: "|")))"
        let date = #"(?:\#(day)|\d{4}-\d|(?:\#(name)) \d|\d{1,2}\w{0,2} (?:\#(name)))"#
        for (pattern, with) in [
            (
                #"(?<!before |prior to |than )\b(\#(day)|(?:\#(name)) \d{1,2}(?:st|nd|rd|th)?(?:,? \d{4})?|\d{4}-\d{2}-\d{2}),? (?:(?:in the|at|around) )?(?:early |late )?\#(part)\b"#,
                "$1"
            ),
            (
                #"(?<!before |prior to |than )\b(?:(?:at|around|in the) \#(part) (?:on )?|(?:the )?(?:early |late )?\#(part) (?:of|on) )(?=\#(date))"#,
                ""
            ),
            (#"(?<!before |prior to |than )\b(?:early|late) (?=(?:on )?(?:last|this|\#(date)))"#, ""),
        ] {
            text = text.replacingOccurrences(
                of: pattern, with: with, options: [.regularExpression, .caseInsensitive])
        }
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

    /// "March 8", "8 March", and after a word such as "since" also "March", "March 2025" and "2025", each the latest
    /// of that name that has begun.
    private static func datesWithoutYear(
        _ text: String, months: [String: Int], now: Date, calendar: Calendar
    ) -> [(Range<String.Index>, DateInterval, Name)] {
        let name = months.keys.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        let ordinal = "(?:st|nd|rd|th)?"
        let cue = "(?:in|since|from|until|till|to|through|before|after|between|and|during|by|of|than)"
        let pattern =
            #"\b(?:(\#(name)) (\d{1,2})\#(ordinal)\b(?!,? \d{4})|(\d{1,2})\#(ordinal) (\#(name))\b(?!,? \d{4})"#
            + #"|(?<=\b\#(cue) )(?:(\#(name))(?: (\d{4}))?|((?:19|20)\d{2}))\b(?![ -]\d))"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
        let gregorian = Calendar.gregorian(matching: calendar)
        let thisYear = gregorian.component(.year, from: now)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            func part(_ group: Int) -> String? { Range(match.range(at: group), in: text).map { String(text[$0]) } }
            guard let found = Range(match.range, in: text) else { return nil }
            let month = (part(1) ?? part(4) ?? part(5)).flatMap { months[$0.lowercased(with: calendar.locale)] }
            let day = (part(2) ?? part(3)).flatMap(Int.init)
            let written = (part(6) ?? part(7)).flatMap(Int.init)
            let unit: Calendar.Component = day != nil ? .day : month != nil ? .month : .year
            // Eight years back reach the last February 29.
            for year in written.map({ [$0] }) ?? (0...8).map({ thisYear - $0 }) {
                let parts = DateComponents(year: year, month: month ?? 1, day: day ?? 1)
                guard parts.isValidDate(in: gregorian), let start = gregorian.date(from: parts), start <= now,
                    let range = gregorian.dateInterval(of: unit, for: start)
                else { continue }
                return (found, range, written == nil ? .withoutYear : .withYear)
            }
            return nil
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

    /// Removes every relative date phrase from `words` and returns them in order.
    /// `named` holds the dates already read, by the word that stands in their place.
    private static func takeDates(
        _ words: inout [String], named: [String: FoundDate] = [:], now: Date, calendar: Calendar
    ) -> [FoundDate] {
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
                let following = index + 2 < words.count ? words[index + 2] : nil
                range = following == "of" ? nil : lastWeek(now: now, calendar: calendar)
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
                if let date = named[word] { range = date.range }
            }
            if let range {
                // "This Friday" on a Friday or before it is not the Friday of the week before.
                let isAhead =
                    index > 0 && words[index - 1] == "this" && weekdays[word] != nil
                    && range.start < (calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? now)
                let open = isAhead || isOpen(before: words[..<index], after: words[(index + length)...])
                if open {
                    // The words that open it belong to the time, not to what to search for.
                    while let last = kept.last, rangeFillers.contains(last) { kept.removeLast() }
                }
                found.append(
                    FoundDate(
                        range: range, isOpen: open,
                        reach: isAhead
                            ? .unclear : reach(before: words[..<index], after: words[(index + length)...]),
                        // "Last Friday" is one certain day.
                        name: named[word]?.name
                            ?? (weekdays[words[index + length - 1]] != nil && word != "last" ? .weekday : .other),
                        isLastWeek: next == "week" && word == "last", place: index..<(index + length)))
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

    // MARK: - Stored text

    /// The main words of a sentence that Halo keeps, such as a memory, with the words that only say when ("Tuesday",
    /// "March", "2025", "10am") apart in `dates`. Nothing is dropped for being a date, so the caller decides what a date
    /// is worth, and the answer is the same on every day. "April" is a main word where it is a person.
    ///
    /// `parse` has another job: it reads a question, where a date is the time to search in and its words are nothing to
    /// search for. In stored text the date is often what tells the sentence from others ("I got sober on Tuesday"), so
    /// `parse` must not describe it.
    ///
    /// Texts and the search index are split at an apostrophe, so the words here are too: "O'Brien" is "brien", and "I've"
    /// and "haven't" are no main words. With `joinsApostrophes` they are "obrien", "ive" and "havent", as a text that was
    /// typed without the apostrophe has them. A quoted name of short or common words, such as "Al" or "The Who", is one
    /// main word.
    public static func mainTerms(
        _ text: String, calendar: Calendar, joinsApostrophes: Bool = false
    ) -> (words: [AskQuery.Term], dates: [AskQuery.Term]) {
        let names = dateNames(calendar)
        let times = dateWords.union(["tomorrow"]).union(timesOfDay).union(lengths).union(rangeFillers)
            .union(names.months.keys).union(names.weekdays.keys)
            .subtracting(MemoryQuestion.peopleNamedLikeMonths(text))
        func isDate(_ word: String, after last: String) -> Bool {
            times.contains(word) && (!wordsLikeWeekdays.contains(word) || weekdayLeads.contains(last))
                || last == "o" && word == "clock"
                || word.wholeMatch(of: /(19|20)\d\d|\d{1,2}(st|nd|rd|th)|\d{1,4}(am|pm)/) != nil
        }
        var terms: (words: [AskQuery.Term], dates: [AskQuery.Term]) = ([], [])
        var seen: Set<String> = []
        let words = joinsApostrophes ? tokens(text) : splitWords(text)
        for (last, word) in zip([""] + words, words) where hasTerms([word]) && seen.insert(word).inserted {
            let term = AskQuery.Term(text: word, prefix: word.count >= prefixLetters ? stem(word) : nil)
            if isDate(word, after: last) { terms.dates.append(term) } else { terms.words.append(term) }
        }
        var phrases: [String] = []
        _ = extractPhrases(text, into: &phrases)
        for phrase in phrases
        where !hasTerms(splitWords(phrase)) && phrase.contains(where: { $0.isLetter || $0.isNumber }) {
            terms.words.append(AskQuery.Term(text: phrase.lowercased(), isPhrase: true))
        }
        return terms
    }

    /// The names of months and weekdays, long and short, each with its number. Months are also in the calendar's language.
    public static func dateNames(_ calendar: Calendar) -> (months: [String: Int], weekdays: [String: Int]) {
        let short = weekdays.flatMap { name, day in
            shortWeekdays.filter { name.hasPrefix($0.prefix(3)) }.map { ($0, day) }
        }
        // The calendar only has "Sep".
        let months = monthNumbers(calendar).merging(["sept": 9]) { month, _ in month }
        return (months, weekdays.merging(short) { day, _ in day })
    }

    /// Short weekdays that are also words, so they are a day only right after a word such as "on": "I sat with Jon".
    public static let wordsLikeWeekdays: Set<String> = ["mon", "wed", "sat", "sun"]
    private static let weekdayLeads = boundWords.union(["on", "by", "last", "next", "this", "every"])

    /// The words split at each apostrophe, without contractions. What is left of "I've" or "we'll" is too short to count,
    /// and "haven't" would leave "haven", so such a word goes.
    private static func splitWords(_ text: String) -> [String] {
        let text = text.lowercased().replacing(/[\u{2018}\u{2019}\u{02BC}\u{FF07}]/, with: "'")
        return tokens(text.replacing(/\w+n't(?!\w)/, with: " ").replacing("'", with: " "))
            .filter { !joinedContractions.contains($0) }
    }

    /// Without those that are also a word, such as "well" and "were".
    private static let joinedContractions: Set<String> = [
        "aint", "arent", "cannot", "cant", "couldnt", "didnt", "doesnt", "dont", "hadnt", "hasnt", "havent", "hes",
        "isnt", "ive", "mustnt", "neednt", "shes", "shouldnt", "thats", "theres", "theyll", "theyre", "theyve", "til",
        "wasnt", "werent", "weve", "whats", "wont", "wouldnt", "youll", "youre", "youve",
    ]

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
        "into", "its", "itself", "just", "know", "last", "lately", "later", "let", "list", "many", "meetings",
        "mention",
        "mentioned",
        "more",
        "most", "much", "must", "myself", "need", "next", "not", "notes", "now", "off", "once", "one", "only", "onward",
        "onwards", "other",
        "our", "ours", "ourselves", "out", "over", "own", "please", "recap", "recently", "remind", "said", "same",
        "say",
        "says", "she", "should", "show", "since", "some", "something", "such", "summarise", "summarize", "summary",
        "tell",
        "than", "that", "the", "their", "theirs", "them", "themselves", "then", "there", "these", "they", "thing",
        "things", "this", "those", "through", "till", "too", "under", "until", "very", "want", "was", "were", "what",
        "when", "where", "which", "while", "who", "whom", "why", "will", "with", "would", "you", "your", "yours",
        "yourself", "yourselves",
    ]
}
