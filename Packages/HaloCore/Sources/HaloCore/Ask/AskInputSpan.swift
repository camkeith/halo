import Foundation

/// Where a part of an Ask message came from (add-agent-memory D4). A part without a span is of unknown origin, and
/// counts as not the owner's words.
public struct AskInputSpan: Codable, Hashable, Sendable {
    public enum Origin: String, Codable, Sendable {
        case typed, dictated, outside
    }

    /// In UTF-16 units of the message.
    public var range: Range<Int>
    public var origin: Origin
    /// For dictated text, the dictation's library id.
    public var dictationID: String?

    public init(_ range: Range<Int>, _ origin: Origin, dictationID: String? = nil) {
        self.range = range
        self.origin = origin
        self.dictationID = dictationID
    }

    fileprivate func moved(to range: Range<Int>) -> AskInputSpan {
        AskInputSpan(range, origin, dictationID: dictationID)
    }

    fileprivate func isSameOrigin(as other: AskInputSpan) -> Bool {
        origin == other.origin && dictationID == other.dictationID
    }
}

/// Text in a composer with where its parts came from. Text that arrives alone has no marks.
public struct AskInput: Hashable, Sendable {
    public var text: String
    public var origins: [AskInputSpan]

    public init(_ text: String, origins: [AskInputSpan] = []) {
        self.text = text
        self.origins = origins
    }
}

extension AskInput: ExpressibleByStringLiteral {
    public init(stringLiteral text: String) { self.init(text) }
}

/// Marks beside a text, in order and without overlaps. Nothing here raises the trust of a part.
extension [AskInputSpan] {
    /// The marks after `count` units took the place of `range`. `new` marks the new part, from its own start. A mark
    /// that is cut in two keeps both ends.
    public func replacing(_ range: Range<Int>, count: Int, with new: [AskInputSpan] = []) -> [AskInputSpan] {
        let shift = count - range.count
        let before = compactMap { span in
            span.range.lowerBound < range.lowerBound
                ? span.moved(to: span.range.lowerBound..<Swift.min(span.range.upperBound, range.lowerBound)) : nil
        }
        let after = compactMap { span in
            span.range.upperBound > range.upperBound
                ? span.moved(
                    to: Swift.max(span.range.lowerBound, range.upperBound) + shift..<span.range.upperBound + shift)
                : nil
        }
        return (before + new.shifted(by: range.lowerBound) + after).joined()
    }

    public func shifted(by count: Int) -> [AskInputSpan] {
        map { $0.moved(to: $0.range.lowerBound + count..<$0.range.upperBound + count) }
    }

    /// The marks of one part, from its start.
    public func part(_ range: Range<Int>) -> [AskInputSpan] {
        map { $0.moved(to: $0.range.clamped(to: range)) }.filter { !$0.range.isEmpty }.shifted(by: -range.lowerBound)
    }

    /// The lowest mark of a part, over `count` units that replace it. None when any of it has no mark.
    public func lowest(in range: Range<Int>, count: Int) -> [AskInputSpan] {
        let parts = part(range)
        guard count > 0, !parts.isEmpty, parts.reduce(0, { $0 + $1.range.count }) == range.count else { return [] }
        let lowest =
            parts.first { $0.origin == .outside } ?? parts.first { $0.origin == .dictated } ?? parts[0]
        return [lowest.moved(to: 0..<count)]
    }

    /// Whether typed or dictated marks cover all of a part, so every word in it is the owner's own.
    public func areOwn(in range: Range<Int>) -> Bool {
        let own = filter { $0.origin != .outside }.reduce(0) { $0 + $1.range.clamped(to: range).count }
        return !range.isEmpty && own == range.count
    }

    /// The lower of two marks for the same text, part by part.
    public func lowered(by other: [AskInputSpan]) -> [AskInputSpan] {
        flatMap { mine in
            other.compactMap { theirs in
                let range = mine.range.clamped(to: theirs.range)
                guard !range.isEmpty else { return nil }
                return (mine.origin == .outside ? mine : theirs.origin == .outside ? theirs : mine).moved(to: range)
            }
        }.joined()
    }

    /// The marks after an editor that reports only the whole text changed it: the start and the end that stayed keep
    /// theirs, and what is between them has none.
    public func carried(from old: String, to new: String) -> [AskInputSpan] {
        let (old, new) = ([UInt16](old.utf16), [UInt16](new.utf16))
        let shorter = Swift.min(old.count, new.count)
        let start = (0..<shorter).first { old[$0] != new[$0] } ?? shorter
        let end = (0..<shorter - start).first { old[old.count - 1 - $0] != new[new.count - 1 - $0] } ?? shorter - start
        return replacing(start..<old.count - end, count: new.count - end - start)
    }

    private func joined() -> [AskInputSpan] {
        reduce(into: []) { spans, span in
            if let last = spans.last, last.range.upperBound == span.range.lowerBound, last.isSameOrigin(as: span) {
                spans[spans.count - 1].range = last.range.lowerBound..<span.range.upperBound
            } else if !span.range.isEmpty {
                spans.append(span)
            }
        }
    }
}
