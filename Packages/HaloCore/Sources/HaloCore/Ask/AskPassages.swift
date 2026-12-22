import Foundation

/// A cut of an item's text around search matches. Ranges are UTF-16 offsets into the item's full text.
public struct AskPassageWindow: Equatable, Sendable {
    public var range: Range<Int>
    public var text: String
    public var matches: [Range<Int>]

    public init(range: Range<Int>, text: String, matches: [Range<Int>]) {
        self.range = range
        self.text = text
        self.matches = matches
    }
}

/// A paragraph chunk of an attachment's text. `range` is in UTF-16 offsets; `score` counts the distinct question
/// terms it contains.
public struct AskChunk: Equatable, Sendable {
    public var range: Range<Int>
    public var text: String
    public var score: Int

    public init(range: Range<Int>, text: String, score: Int) {
        self.range = range
        self.text = text
        self.score = score
    }
}

/// The days Halo searched for a question that named a time, for the evidence line.
public struct AskSearchedDates: Equatable, Sendable {
    /// The first and last day, both `YYYY-MM-DD` and both included. Nil is an open end, and two open ends are every
    /// date, when the question named a time that Halo does not read.
    public var first: String?
    public var last: String?
    /// Nothing from those days matched, so the search ran again without them.
    public var widened: Bool
    /// The time holds more than the passages that were read, the newest ones.
    public var newestOnly: Bool
    /// The matches from those days were weak, so closer ones from other dates are beside them.
    public var weak: Bool
    /// No word matched at any date, so the passages are the newest of those days, whatever they say.
    public var unmatched: Bool
    /// How many items the time holds, beside `newestOnly`. Nil when Halo cannot say yet.
    public var total: Int?

    public init(
        first: String?, last: String?, widened: Bool = false, newestOnly: Bool = false, weak: Bool = false,
        unmatched: Bool = false, total: Int? = nil
    ) {
        self.first = first
        self.last = last
        self.widened = widened
        self.newestOnly = newestOnly
        self.weak = weak
        self.unmatched = unmatched
        self.total = total
    }

    public init?(_ query: AskQuery, calendar: Calendar) {
        if query.searchesEveryDate {
            self.init(first: nil, last: nil)
            return
        }
        let calendar = Calendar.gregorian(matching: calendar)
        guard let range = query.range else { return nil }
        self.init(
            first: query.afterDay == nil ? nil : AskQueryTerms.day(range.start, calendar),
            last: AskQueryTerms.day(range.end.addingTimeInterval(-1), calendar))
    }

    /// "2026-03-08/2026-03-08", with nothing for an open end, then "/other" after the second search,
    /// "/weak" with closer ones from other dates, or "/unmatched" when no word matched. "/newest" says that there was
    /// more, and the number after it how many items: "2026-03-08/2026-03-08/newest/1140".
    public init?(stored: String) {
        let parts = stored.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return nil }
        self.init(first: parts[0].isEmpty ? nil : parts[0], last: parts[1].isEmpty ? nil : parts[1])
        var rest = parts.dropFirst(2)
        switch rest.first {
        case "other": widened = true
        case "weak": weak = true
        case "unmatched": unmatched = true
        default: break
        }
        if widened || weak || unmatched { rest = rest.dropFirst() }
        if !widened, !weak, rest.first == "newest" {
            newestOnly = true
            rest = rest.dropFirst()
            if let count = rest.first.flatMap({ Int($0) }), count > 0 {
                total = count
                rest = rest.dropFirst()
            }
        }
        guard rest.isEmpty else { return nil }
    }

    public var stored: String {
        var parts = [first ?? "", last ?? ""]
        if widened {
            parts.append("other")
        } else if weak {
            parts.append("weak")
        } else {
            if unmatched { parts.append("unmatched") }
            if newestOnly { parts += ["newest"] + (total.map { [String($0)] } ?? []) }
        }
        return parts.joined(separator: "/")
    }

    /// "from March 8, 2026", with the first and last day of a longer time, "up to March 8, 2026" or "at every date".
    public func label(calendar: Calendar, locale: Locale) -> String {
        let calendar = Calendar.gregorian(matching: calendar)
        guard let last, let end = Self.date(last, calendar) else { return "at every date" }
        guard let first, first != last, let start = Self.date(first, calendar) else {
            var style = Date.FormatStyle(date: .long, time: .omitted, calendar: calendar, timeZone: calendar.timeZone)
            style.locale = locale
            return (first == nil ? "up to " : "from ") + end.formatted(style)
        }
        let style = Date.IntervalFormatStyle(
            date: .long, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        return "from " + (start..<end).formatted(style)
    }

    private static func date(_ day: String, _ calendar: Calendar) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}

/// Passages for the prompt (add-ask D8): windows around matches in library items, ranked chunks of attachments and
/// the evidence line.
public enum AskPassages {
    public static let windowsPerItem = 2
    public static let windowLimit = 600
    public static let chunkLimit = 1_200
    public static let noWordsLine = "No words to search for in that question."

    /// Where the terms occur in `text`: whole words equal to a term or starting with its prefix, and phrases
    /// anywhere, ignoring case. Sorted, in UTF-16 offsets.
    public static func matches(in text: String, terms: [AskQuery.Term]) -> [Range<Int>] {
        let string = text as NSString
        var found: [Range<Int>] = []
        for term in terms where term.isPhrase {
            var search = NSRange(location: 0, length: string.length)
            while search.length > 0 {
                let hit = string.range(of: term.text, options: [.caseInsensitive], range: search)
                if hit.location == NSNotFound { break }
                found.append(hit.location..<NSMaxRange(hit))
                search = NSRange(location: NSMaxRange(hit), length: string.length - NSMaxRange(hit))
            }
        }
        let words = terms.filter { !$0.isPhrase }
        if !words.isEmpty {
            string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: .byWords) {
                word, range, _, _ in
                guard let word else { return }
                let folded = AskQueryTerms.tokens(word).joined()
                if words.contains(where: { $0.text == folded || ($0.prefix.map(folded.hasPrefix) ?? false) }) {
                    found.append(range.location..<NSMaxRange(range))
                }
            }
        }
        return found.sorted { $0.lowerBound < $1.lowerBound }
    }

    /// At most two windows of at most 600 UTF-16 units around the matches, grown by whole sentences. A sentence
    /// longer than the limit is cut around its match at word boundaries.
    public static func windows(text: String, matches: [Range<Int>]) -> [AskPassageWindow] {
        let string = text as NSString
        guard string.length > 0, !matches.isEmpty else { return [] }
        let sentences = sentenceRanges(string)
        var windows: [Range<Int>] = []
        for match in matches.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if windows.count == windowsPerItem { break }
            if windows.contains(where: { $0.contains(match.lowerBound) }) { continue }
            let window = window(around: match, sentences: sentences, string: string)
            if windows.contains(where: { $0.overlaps(window) }) { continue }
            windows.append(window)
        }
        return windows.sorted { $0.lowerBound < $1.lowerBound }.map { range in
            AskPassageWindow(
                range: range, text: string.substring(with: NSRange(location: range.lowerBound, length: range.count)),
                matches: matches.filter { range.contains($0.lowerBound) })
        }
    }

    /// The whole text as consecutive windows of at most `windowLimit` units, cut between sentences and, inside a
    /// longer sentence, between words. Blank stretches are left out.
    public static func split(_ text: String) -> [Range<Int>] {
        let string = text as NSString
        guard string.length > 0 else { return [] }
        var windows: [Range<Int>] = []
        func add(_ range: Range<Int>) {
            let kept = trimmed(range, string: string)
            if !kept.isEmpty { windows.append(kept) }
        }
        var open: Range<Int>?
        for sentence in sentenceRanges(string) {
            if let window = open, sentence.upperBound - window.lowerBound <= windowLimit {
                open = window.lowerBound..<sentence.upperBound
                continue
            }
            if let window = open { add(window) }
            var rest = sentence
            while rest.count > windowLimit {
                var end = rest.lowerBound + windowLimit
                while end > rest.lowerBound, !isSpace(string, end) { end -= 1 }
                if end == rest.lowerBound {
                    // One unbroken run: cut it without splitting a character.
                    end = string.rangeOfComposedCharacterSequence(at: rest.lowerBound + windowLimit).location
                    if end <= rest.lowerBound { end = rest.upperBound }
                }
                add(rest.lowerBound..<end)
                rest = end..<rest.upperBound
            }
            open = rest
        }
        if let window = open { add(window) }
        return windows
    }

    /// Paragraph chunks of at most 1,200 UTF-16 units, the best by term overlap first, filling at most
    /// `budgetCharacters`; returned in document order.
    public static func rankChunks(text: String, terms: [AskQuery.Term], budgetCharacters: Int) -> [AskChunk] {
        let string = text as NSString
        let chunks = paragraphChunks(string).map { range -> AskChunk in
            let chunkText = string.substring(with: NSRange(location: range.lowerBound, length: range.count))
            let score = terms.filter { !matches(in: chunkText, terms: [$0]).isEmpty }.count
            return AskChunk(range: range, text: chunkText, score: score)
        }
        let ranked = chunks.enumerated().sorted { ($0.element.score, -$0.offset) > ($1.element.score, -$1.offset) }
        var used = 0
        var chosen: [AskChunk] = []
        for (_, chunk) in ranked where used + chunk.range.count <= budgetCharacters {
            chosen.append(chunk)
            used += chunk.range.count
        }
        return chosen.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// "Looked in your dictations · 14 passages in 6 dictations", or "Nothing in your dictations matched.". Both name
    /// the days Halo read from the question, and whether it had to look at other dates.
    public static func evidenceLine(
        kinds: [AskScope.Kind], passages: Int, items: Int, dates: AskSearchedDates? = nil,
        calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent
    ) -> String {
        let ordered = AskScope.Kind.displayOrder.filter(kinds.contains)
        let place = AskScope.phrase(kinds: ordered)
        let label = dates?.label(calendar: calendar, locale: locale)
        let dated = label.map { "\(place) \($0)" } ?? place
        guard passages > 0 else {
            if let label, dates?.widened == true {
                return "Nothing in \(place) matched, \(label) or at any other date."
            }
            return "Nothing in \(dated) matched."
        }
        func noun(_ count: Int) -> String {
            guard ordered.count == 1 else { return count == 1 ? "item" : "items" }
            return count == 1 ? String(ordered[0].noun.dropLast()) : ordered[0].noun
        }
        let looked =
            dates?.widened == true
            ? "Nothing in \(dated) matched. Looked at other dates"
            : dates?.weak == true
                ? "Only weak matches in \(dated). Included other dates"
                : dates?.unmatched == true
                    ? "Nothing in \(place) matched, \(label ?? "") or at any other date. Showing the newest from that time"
                    : "Looked in \(dated)"
        let found = "\(passages) \(passages == 1 ? "passage" : "passages") in \(items)"
        guard dates?.newestOnly == true else { return "\(looked) · \(found) \(noun(items))" }
        // "The newest 12 passages in 12 of 1,140 dictations". A count that is not larger would contradict the line.
        guard let total = dates?.total, total > items else {
            return "\(looked) · the newest \(found) \(noun(items)), not everything"
        }
        return "\(looked) · the newest \(found) of \(total.formatted(.number.locale(locale))) \(noun(total))"
    }

    // MARK: - Cutting

    private static func sentenceRanges(_ string: NSString) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        string.enumerateSubstrings(
            in: NSRange(location: 0, length: string.length), options: [.bySentences, .substringNotRequired]
        ) { _, range, _, _ in
            ranges.append(range.location..<NSMaxRange(range))
        }
        return ranges.isEmpty ? [0..<string.length] : ranges
    }

    private static func window(around match: Range<Int>, sentences: [Range<Int>], string: NSString) -> Range<Int> {
        guard let index = sentences.firstIndex(where: { $0.contains(match.lowerBound) }) else {
            return cut(0..<string.length, around: match, limit: windowLimit, string: string)
        }
        var window = sentences[index]
        if window.count > windowLimit { return cut(window, around: match, limit: windowLimit, string: string) }
        var before = index - 1
        var after = index + 1
        var grew = true
        while grew {
            grew = false
            if after < sentences.count, sentences[after].upperBound - window.lowerBound <= windowLimit {
                window = window.lowerBound..<sentences[after].upperBound
                after += 1
                grew = true
            }
            if before >= 0, window.upperBound - sentences[before].lowerBound <= windowLimit {
                window = sentences[before].lowerBound..<window.upperBound
                before -= 1
                grew = true
            }
        }
        return trimmed(window, string: string)
    }

    /// `limit` units of `range` centred on `match`, moved inward to word boundaries.
    private static func cut(_ range: Range<Int>, around match: Range<Int>, limit: Int, string: NSString)
        -> Range<Int>
    {
        guard range.count > limit else { return trimmed(range, string: string) }
        var start = max(range.lowerBound, match.lowerBound - limit / 2)
        let end = min(range.upperBound, start + limit)
        start = max(range.lowerBound, end - limit)
        var lower = start
        var upper = end
        if lower > range.lowerBound {
            while lower < match.lowerBound, !isSpace(string, lower - 1) { lower += 1 }
        }
        if upper < range.upperBound {
            while upper > match.upperBound, !isSpace(string, upper) { upper -= 1 }
        }
        return trimmed(lower..<upper, string: string)
    }

    private static func isSpace(_ string: NSString, _ index: Int) -> Bool {
        guard index >= 0, index < string.length, let scalar = Unicode.Scalar(string.character(at: index)) else {
            return false
        }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }

    private static func trimmed(_ range: Range<Int>, string: NSString) -> Range<Int> {
        var lower = range.lowerBound
        var upper = range.upperBound
        while lower < upper, isSpace(string, lower) { lower += 1 }
        while upper > lower, isSpace(string, upper - 1) { upper -= 1 }
        return lower..<upper
    }

    /// Blank-line paragraphs, neighbours merged up to the limit, long ones split by sentence and then by length.
    private static func paragraphChunks(_ string: NSString) -> [Range<Int>] {
        var paragraphs: [Range<Int>] = []
        var start = 0
        var index = 0
        let length = string.length
        while index < length {
            if string.character(at: index) == 10 {
                var probe = index + 1
                while probe < length, isSpace(string, probe), string.character(at: probe) != 10 { probe += 1 }
                if probe < length, string.character(at: probe) == 10 {
                    paragraphs.append(start..<index)
                    start = probe + 1
                    index = probe + 1
                    continue
                }
            }
            index += 1
        }
        paragraphs.append(start..<length)
        let pieces = paragraphs.map { trimmed($0, string: string) }.filter { !$0.isEmpty }.flatMap { piece in
            piece.count <= chunkLimit ? [piece] : split(piece, string: string)
        }
        var chunks: [Range<Int>] = []
        for piece in pieces {
            if let last = chunks.last, piece.upperBound - last.lowerBound <= chunkLimit {
                chunks[chunks.count - 1] = last.lowerBound..<piece.upperBound
            } else {
                chunks.append(piece)
            }
        }
        return chunks
    }

    private static func split(_ range: Range<Int>, string: NSString) -> [Range<Int>] {
        let sentences = sentenceRanges(string).compactMap { sentence -> Range<Int>? in
            let clamped = sentence.clamped(to: range)
            return clamped.isEmpty ? nil : clamped
        }
        var pieces: [Range<Int>] = []
        for sentence in sentences {
            var rest = sentence
            while rest.count > chunkLimit {
                let head = cut(rest, around: rest.lowerBound..<rest.lowerBound, limit: chunkLimit, string: string)
                let end = head.isEmpty ? rest.lowerBound + chunkLimit : head.upperBound
                pieces.append(trimmed(rest.lowerBound..<end, string: string))
                rest = end..<rest.upperBound
            }
            if !trimmed(rest, string: string).isEmpty { pieces.append(trimmed(rest, string: string)) }
        }
        var merged: [Range<Int>] = []
        for piece in pieces where !piece.isEmpty {
            if let last = merged.last, piece.upperBound - last.lowerBound <= chunkLimit {
                merged[merged.count - 1] = last.lowerBound..<piece.upperBound
            } else {
                merged.append(piece)
            }
        }
        return merged
    }
}
