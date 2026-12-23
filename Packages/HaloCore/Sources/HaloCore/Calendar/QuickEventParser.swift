import Foundation

/// What Halo read in a typed title (add-calendar-editing D19). The editor shows it under the title and applies it
/// only when the person accepts, so nothing is ever changed silently.
public struct QuickEvent: Equatable, Sendable {
    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    /// The parts of the typed text the parser read, for the editor's mark. Sorted, never overlapping.
    public var phrases: [Range<String.Index>]

    public init(title: String, start: Date, end: Date, isAllDay: Bool, phrases: [Range<String.Index>]) {
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.phrases = phrases
    }
}

/// Reads one date phrase and one time, range or length out of the end of a typed title (D19). The meaning comes from
/// `DateResolver`, which already knows Halo's day words, numeric date order and bare-hour rule: nothing is duplicated
/// here. English only, no model, no network.
///
/// Only a phrase at the end of the title is read, so "Sprint 4 to 5 review" keeps every word, and a phrase without a
/// letter, a colon or a slash is never a time, so "Room 12" and "Version 2.1" are titles.
public enum QuickEventParser {
    /// How many trailing words a phrase may take.
    public static let maximumPhraseWords = 6

    public static func parse(_ text: String, now: Date, resolver: DateResolver) -> QuickEvent? {
        guard DateResolver.isWithinPhraseByteLimit(text) else { return nil }
        let words = Self.words(in: text)
        guard !words.isEmpty else { return nil }
        var body = words
        var lengthPhrase: Range<String.Index>?
        var minutes: Int?
        if let length = Self.length(in: text, words: body) {
            minutes = length.minutes
            lengthPhrase = length.range
            body.removeLast(length.words)
        }
        guard !body.isEmpty else { return nil }
        let earliest = max(0, body.count - maximumPhraseWords)
        for first in earliest..<body.count {
            let range = body[first].lowerBound..<body[body.count - 1].upperBound
            let phrase = String(text[range])
            guard Self.carriesAMarker(phrase), let reading = Self.read(phrase, now: now, resolver: resolver) else {
                continue
            }
            // "Jan 5 to 6pm": the phrase would begin inside a date, which says only when the event ends.
            if first > 0, phrase.first?.isNumber == true,
                let day = Self.resolve(
                    String(text[body[first - 1].lowerBound..<body[first].upperBound]), now: now, resolver: resolver),
                !day.hasTime
            {
                return nil
            }
            // A length only means something next to a time. "Lunch tomorrow for 30 min" names no time, so the
            // parser offers nothing rather than drop the words it cannot place.
            if minutes != nil && reading.isAllDay { return nil }
            guard
                let title = Self.title(
                    of: text, before: range, isRange: reading.end != nil,
                    reads: { parse($0, now: now, resolver: resolver) != nil })
            else { return nil }
            let end = Self.end(of: reading, minutes: minutes, resolver: resolver)
            return QuickEvent(
                title: title, start: reading.start, end: end, isAllDay: reading.isAllDay,
                phrases: [range] + (lengthPhrase.map { [$0] } ?? []))
        }
        return nil
    }

    // MARK: Private

    private struct Reading {
        var start: Date
        var end: Date?
        var isAllDay: Bool

        var length: TimeInterval { end?.timeIntervalSince(start) ?? 0 }
    }

    private static func end(of reading: Reading, minutes: Int?, resolver: DateResolver) -> Date {
        if let end = reading.end { return end }
        if reading.isAllDay {
            return CalendarTimeRules.addingDays(1, to: reading.start, in: resolver.calendar) ?? reading.start
        }
        let length = minutes ?? CalendarWriteTimes.defaultMinutes
        return resolver.calendar.date(byAdding: .minute, value: length, to: reading.start)
            ?? reading.start.addingTimeInterval(Double(length) * 60)
    }

    /// A phrase without a letter, a colon or a slash is a number in a title, never a time.
    private static func carriesAMarker(_ phrase: String) -> Bool {
        phrase.contains { $0.isLetter || $0 == ":" || $0 == "/" }
    }

    private static func read(_ phrase: String, now: Date, resolver: DateResolver) -> Reading? {
        if let range = Self.range(phrase, now: now, resolver: resolver) { return range }
        guard let resolved = Self.resolve(phrase, now: now, resolver: resolver) else { return nil }
        return Reading(start: resolved.date, end: nil, isAllDay: !resolved.hasTime)
    }

    /// The resolver's reading, except for a month alone, which it takes as the first of that month. Here a month alone
    /// names no day: "Lunch with May" is a title.
    private static func resolve(_ text: String, now: Date, resolver: DateResolver) -> ResolvedDate? {
        guard let resolved = resolver.resolve(text, now: now, preference: .upcoming) else { return nil }
        var words = text.split(separator: " ")
        words.insert("1", at: min(1, words.count))
        let first = resolver.resolve(words.joined(separator: " "), now: now, preference: .upcoming)
        return first == resolved ? nil : resolved
    }

    /// A range with its day before it, "tomorrow 9am to 10am", or after it, "9-10am tomorrow". Before a day, numbers
    /// count as times only when the last one names a time: "Read chapters 3-4 tomorrow" is a title and a day.
    private static func range(_ phrase: String, now: Date, resolver: DateResolver) -> Reading? {
        if let reading = times(phrase, now: now, resolver: resolver) { return reading }
        guard !separatorRanges(in: phrase).isEmpty else { return nil }
        let words = Self.words(in: phrase)
        for (last, first) in zip(words, words.dropFirst()) where carriesAMarker(String(phrase[last])) {
            let day = String(phrase[first.lowerBound...])
            guard let resolved = Self.resolve(day, now: now, resolver: resolver), !resolved.hasTime else { continue }
            let times = phrase[..<last.upperBound].trimmingCharacters(in: CharacterSet(charactersIn: ","))
            return Self.times("\(day) \(times)", now: now, resolver: resolver)
        }
        return nil
    }

    /// "3 to 4:30", "6-7pm", "tomorrow 9am to 10am": the left side carries the day, the right side is a time on that
    /// same day. An "am" or "pm" on the right alone counts for the start too, unless the other half of the day is
    /// nearer to the end: "6-7am" starts at 6 AM and "11-1pm" at 11 AM. After a day alone, a dash joins the day and
    /// one time: "Jan 5 - 2pm".
    private static func times(_ phrase: String, now: Date, resolver: DateResolver) -> Reading? {
        for split in separatorRanges(in: phrase) {
            let left = String(phrase[phrase.startIndex..<split.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let right = String(phrase[split.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !left.isEmpty, let time = resolver.resolveTime(right) else { continue }
            // Before "am" is tried below: "Jan 5am" is January 1.
            if let day = Self.resolve(left, now: now, resolver: resolver), !day.hasTime {
                guard separatorCharacters.contains(phrase[split.lowerBound]), carriesAMarker(right) else { return nil }
                return resolver.calendar.date(time, on: resolver.calendar.startOfDay(for: day.date))
                    .map { Reading(start: $0, end: nil, isAllDay: false) }
            }
            func reading(_ start: String) -> Reading? {
                guard let start = Self.resolve(start, now: now, resolver: resolver), start.hasTime,
                    let end = Self.end(
                        at: time, isExact: namesHalfOfDay(right), after: start.date, calendar: resolver.calendar)
                else { return nil }
                return Reading(start: start.date, end: end, isAllDay: false)
            }
            let halves = namesHalfOfDay(right) ? ["am", "pm"].compactMap { reading(left + $0) } : []
            let nearest = halves.min { $0.length < $1.length }
            if let reading = nearest ?? reading(left) { return reading }
        }
        return nil
    }

    /// The first `time` after `start`. One that names no half of the day may be 12 hours later.
    private static func end(at time: TimeOfDay, isExact: Bool, after start: Date, calendar: Calendar) -> Date? {
        let day = calendar.startOfDay(for: start)
        guard let end = calendar.date(time, on: day) else { return nil }
        if end > start { return end }
        if !isExact {
            let later = end.addingTimeInterval(12 * 3600)
            if later > start { return later }
        }
        return CalendarTimeRules.addingDays(1, to: day, in: calendar).flatMap { calendar.date(time, on: $0) }
    }

    /// Whether a time ends in "am" or "pm", in any of `DateResolver`'s spellings.
    private static func namesHalfOfDay(_ time: String) -> Bool {
        ["a", "am", "p", "pm"].contains(time.lowercased().filter(\.isLetter))
    }

    private static let separatorWords: Set<String> = ["to", "until", "till", "through", "thru"]
    private static let separatorCharacters: Set<Character> = ["-", "\u{2013}", "\u{2014}"]

    /// Every place a range could split, earliest first: a separator word on its own, or a dash.
    private static func separatorRanges(in phrase: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        for word in words(in: phrase)
        where separatorWords.contains(phrase[word].lowercased()) {
            ranges.append(word)
        }
        for index in phrase.indices where separatorCharacters.contains(phrase[index]) {
            ranges.append(index..<phrase.index(after: index))
        }
        return ranges.sorted { $0.lowerBound < $1.lowerBound }
    }

    /// "for 30 min", "for 1 hour", "for 90 minutes" at the very end.
    private static func length(in text: String, words: [Range<String.Index>]) -> (
        minutes: Int, words: Int, range: Range<String.Index>
    )? {
        guard words.count >= 3 else { return nil }
        let unit = text[words[words.count - 1]].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard let factor = lengthUnits[unit], let count = Int(text[words[words.count - 2]]), count > 0, count <= 1440,
            text[words[words.count - 3]].lowercased() == "for"
        else { return nil }
        let range = words[words.count - 3].lowerBound..<words[words.count - 1].upperBound
        return (count * factor, 3, range)
    }

    private static let lengthUnits: [String: Int] = [
        "m": 1, "min": 1, "mins": 1, "minute": 1, "minutes": 1,
        "h": 60, "hr": 60, "hrs": 60, "hour": 60, "hours": 60,
    ]

    /// The words of `text` as ranges, split on whitespace.
    private static func words(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var start: String.Index?
        for index in text.indices {
            if text[index].isWhitespace {
                if let begin = start { ranges.append(begin..<index) }
                start = nil
            } else if start == nil {
                start = index
            }
        }
        if let begin = start { ranges.append(begin..<text.endIndex) }
        return ranges
    }

    /// Words that need the date after them, so taking it away would change what the title says.
    private static let openWords: Set<String> = separatorWords.union([
        "for", "by", "before", "after", "since", "from", "between", "and", "or", "of", "every", "each",
    ])

    /// The title is everything before the phrase, without what joined them. Nil when it still needs the phrase, as in
    /// "Prep for Monday" or "Trip Dec 20 to Dec 24": then the parser offers nothing. `reads`: whether a shorter title
    /// ends in a date of its own, which makes the dash after it a range and not a joiner.
    private static func title(
        of text: String, before range: Range<String.Index>, isRange: Bool, reads: (String) -> Bool
    ) -> String? {
        var title = String(text[text.startIndex..<range.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        func removeEnd(_ count: Int) {
            title = String(title.dropLast(count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        while let last = title.last, last == "," || last == "@" || last == ";" { removeEnd(1) }
        if let last = title.last, separatorCharacters.contains(last) {
            removeEnd(1)
            if reads(title) { return nil }
        }
        let last = title.split(whereSeparator: \.isWhitespace).last?.lowercased() ?? ""
        if isRange, last == "from" {
            removeEnd(last.count)
            return title
        }
        return openWords.contains(last) ? nil : title
    }
}
