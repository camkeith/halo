import Foundation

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
    /// A side silent this long starts a new turn when it speaks again, and its row moves last. Updates come about once
    /// a second a side, so a side that keeps talking never reaches it.
    static let turnGapMilliseconds = 3_000

    private struct Side: Sendable, Equatable {
        var confirmed = ""
        var tentative = ""
        var turnAt = 0
        var changedAt: Int?

        var text: String { MeetingCaptionTail.joined(confirmed, tentative) }
    }

    private var me = Side()
    private var others = Side()

    public init() {}

    /// One live update of one side, at `milliseconds` on the meeting's timeline. `volatile` replaces that side's
    /// earlier tentative words.
    public mutating func apply(speaker: MeetingSpeaker, confirmed: [String], volatile: String, at milliseconds: Int) {
        var side = speaker == .me ? me : others
        let before = side.text
        side.confirmed = confirmed.reduce(side.confirmed) { Self.joined($0, Self.flat($1)) }
        side.tentative = Self.tail(Self.flat(volatile), Self.limit)
        if side.confirmed.count + 1 + side.tentative.count > Self.limit {
            side.confirmed = Self.tail(side.confirmed, max(0, Self.kept - side.tentative.count))
        }
        let spoke = side.text != before && !side.text.isEmpty
        if spoke {
            if side.changedAt.map({ milliseconds - $0 >= Self.turnGapMilliseconds }) ?? true {
                side.turnAt = milliseconds
            }
            side.changedAt = milliseconds
        }
        if speaker == .me { me = side } else { others = side }
    }

    /// At most one row a side, the one whose turn began last at the end. While both talk over each other the order
    /// holds, so the rows never swap back and forth.
    public var rows: [Row] {
        let rows = [(MeetingSpeaker.me, me), (.others, others)].filter { !$0.1.text.isEmpty }
        return rows.sorted { $0.1.turnAt < $1.1.turnAt }.map { Row(speaker: $0.0, text: $0.1.text) }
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
