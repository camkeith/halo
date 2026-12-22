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
            // A length only means something next to a time. "Lunch tomorrow for 30 min" names no time, so the
            // parser offers nothing rather than drop the words it cannot place.
            if minutes != nil && reading.isAllDay { return nil }
            let end = Self.end(of: reading, minutes: minutes, resolver: resolver)
            return QuickEvent(
                title: Self.title(of: text, before: range), start: reading.start, end: end,
                isAllDay: reading.isAllDay, phrases: [range] + (lengthPhrase.map { [$0] } ?? []))
        }
        return nil
    }

    // MARK: Private

    private struct Reading {
        var start: Date
        var end: Date?
        var isAllDay: Bool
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
        guard let resolved = resolver.resolve(phrase, now: now, preference: .upcoming) else { return nil }
        return Reading(start: resolved.date, end: nil, isAllDay: !resolved.hasTime)
    }

    /// "3 to 4:30", "6-7pm", "tomorrow 9am to 10am": the left side carries the day, the right side is a time on that
    /// same day. An end at or before the start is read as the afternoon, then as the next day.
    private static func range(_ phrase: String, now: Date, resolver: DateResolver) -> Reading? {
        for split in separatorRanges(in: phrase) {
            let left = String(phrase[phrase.startIndex..<split.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let right = String(phrase[split.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !left.isEmpty, !right.isEmpty,
                let start = resolver.resolve(left, now: now, preference: .upcoming), start.hasTime
            else { continue }
            let day = resolver.calendar.startOfDay(for: start.date)
            guard let time = resolver.resolveTime(right), var end = resolver.calendar.date(time, on: day) else {
                continue
            }
            if end <= start.date { end = end.addingTimeInterval(12 * 3600) }
            if end <= start.date { end = end.addingTimeInterval(12 * 3600) }
            guard end > start.date else { continue }
            return Reading(start: start.date, end: end, isAllDay: false)
        }
        return nil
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

    /// The title is everything before the phrase, without the punctuation that joined them.
    private static func title(of text: String, before range: Range<String.Index>) -> String {
        var title = String(text[text.startIndex..<range.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = title.last, last == "," || last == "@" || last == ";" {
            title.removeLast()
            title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return title
    }
}
