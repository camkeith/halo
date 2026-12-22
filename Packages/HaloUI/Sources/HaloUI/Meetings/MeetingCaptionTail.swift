import Foundation
import HaloCore

/// The last words of each side for the live captions card (add-notch-meetings D13): confirmed words, then the tentative
/// ones a later update replaces. It holds words in memory only, at most `limit` characters a side, and only while the
/// card shows. Pure.
public struct MeetingCaptionTail: Sendable, Equatable {
    public struct Row: Sendable, Equatable, Identifiable {
        public var speaker: MeetingSpeaker
        public var text: String
        public var id: MeetingSpeaker { speaker }

        public init(speaker: MeetingSpeaker, text: String) {
            self.speaker = speaker
            self.text = text
        }
    }

    /// The most characters kept for one side.
    public static let limit = 200
    /// What stays of a side that passed `limit`. Well under it, so the card's lines break anew only now and then
    /// instead of at every word.
    static let kept = 120
    /// A side silent this long starts a new turn when it speaks again, and its row moves last. Measured between the
    /// words' own times: they arrive in blocks of 11 s, so the time between two arrivals says nothing about silence.
    static let turnGapMilliseconds = 3_000

    private struct Side: Sendable, Equatable {
        var confirmed = ""
        var tentative = ""
        /// When this turn began, and when its last words so far ended.
        var turnAt = 0
        var spokeUntil: Int?

        var text: String { MeetingCaptionTail.joined(confirmed, tentative) }

        mutating func speak(from start: Int, to end: Int) {
            if spokeUntil.map({ start - $0 >= MeetingCaptionTail.turnGapMilliseconds }) ?? true { turnAt = start }
            spokeUntil = end
        }
    }

    private var me = Side()
    private var others = Side()

    public init() {}

    /// One live update of one side, with times on the meeting's timeline. Its tentative words replace that side's
    /// earlier ones; they start after the stretch transcribed so far.
    public mutating func apply(_ update: LiveTranscriptUpdate, of speaker: MeetingSpeaker) {
        var side = speaker == .me ? me : others
        for segment in update.confirmed {
            let text = Self.flat(segment.text)
            guard !text.isEmpty else { continue }
            side.confirmed = Self.joined(side.confirmed, text)
            side.speak(from: segment.startMilliseconds, to: segment.endMilliseconds)
        }
        side.tentative = Self.tail(Self.flat(update.volatile), Self.limit)
        if !side.tentative.isEmpty {
            side.speak(from: update.transcribed.upperBound, to: update.transcribed.upperBound)
        }
        if side.confirmed.count + 1 + side.tentative.count > Self.limit {
            side.confirmed = Self.tail(side.confirmed, max(0, Self.kept - side.tentative.count))
        }
        if speaker == .me { me = side } else { others = side }
    }

    /// At most one row a side, the one whose turn began last at the end. While both talk over each other the order
    /// holds, so the rows never swap back and forth.
    public var rows: [Row] {
        let rows = [Row(speaker: .me, text: me.text), Row(speaker: .others, text: others.text)]
        return (me.turnAt <= others.turnAt ? rows : rows.reversed()).filter { !$0.text.isEmpty }
    }

    public mutating func clear() { self = MeetingCaptionTail() }

    /// One line, so a caption never brings its own line breaks to the card.
    private static func flat(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func joined(_ first: String, _ second: String) -> String {
        first.isEmpty || second.isEmpty ? first + second : "\(first) \(second)"
    }

    /// The end of `text`, at most `limit` characters, from the start of a word. A single longer word, or a language
    /// without spaces, is cut inside.
    private static func tail(_ text: String, _ limit: Int) -> String {
        guard text.count > limit else { return text }
        let end = text.suffix(limit)
        if end.first == " " || text.dropLast(limit).last == " " { return String(end.drop { $0 == " " }) }
        guard let space = end.firstIndex(of: " ") else { return String(end) }
        return String(end[end.index(after: space)...])
    }
}
