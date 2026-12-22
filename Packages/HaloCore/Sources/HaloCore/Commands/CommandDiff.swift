/// The marked differences between the selected text and a finished change of it (add-voice-commands D7). Invoke off
/// the main actor.
public enum CommandDiff {
    public struct Run: Equatable, Sendable {
        public enum Kind: Sendable { case unchanged, removed, inserted }
        public let kind: Kind
        public let text: String

        public init(kind: Kind, text: String) {
            self.kind = kind
            self.text = text
        }
    }

    public enum Presentation: Equatable, Sendable {
        case inline([Run])
        case sideBySide(original: String, proposed: String)
    }

    // Bounds on the work, not on what a command may read.
    private static let maximumBytesPerSide = 32_768
    private static let maximumCells = 250_000

    private struct Token {
        let id: Int
        let text: Substring
    }

    public static func make(original: String, proposed: String) -> Presentation {
        let fallback = Presentation.sideBySide(original: original, proposed: proposed)
        guard original.utf8.count <= maximumBytesPerSide, proposed.utf8.count <= maximumBytesPerSide else {
            return fallback
        }
        var vocabulary: [[UInt8]: Int] = [:]
        let before = tokenize(original, vocabulary: &vocabulary)
        let after = tokenize(proposed, vocabulary: &vocabulary)
        var start = 0
        while start < min(before.count, after.count), before[start].id == after[start].id { start += 1 }
        var ends = (before.count, after.count)
        while ends.0 > start, ends.1 > start, before[ends.0 - 1].id == after[ends.1 - 1].id {
            ends = (ends.0 - 1, ends.1 - 1)
        }
        let rows = ends.0 - start + 1
        let columns = ends.1 - start + 1
        guard rows <= maximumCells / columns else { return fallback }
        var lengths = [Int](repeating: 0, count: rows * columns)
        for row in (0..<(rows - 1)).reversed() {
            for column in (0..<(columns - 1)).reversed() {
                let cell = row * columns + column
                lengths[cell] =
                    before[start + row].id == after[start + column].id
                    ? 1 + lengths[cell + columns + 1]
                    : max(lengths[cell + columns], lengths[cell + 1])
            }
        }

        var runs: [Run] = []
        var kind: Run.Kind = .unchanged
        var text = ""
        func append(_ nextKind: Run.Kind, _ nextText: Substring) {
            if kind != nextKind {
                if !text.isEmpty { runs.append(Run(kind: kind, text: text)) }
                kind = nextKind
                text = ""
            }
            text.append(contentsOf: nextText)
        }
        for token in before[..<start] { append(.unchanged, token.text) }
        var i = start
        var j = start
        while i < ends.0 || j < ends.1 {
            let cell = (i - start) * columns + j - start
            if i < ends.0, j < ends.1, before[i].id == after[j].id {
                append(.unchanged, before[i].text)
                i += 1
                j += 1
            } else if i < ends.0, j == ends.1 || lengths[cell + columns] >= lengths[cell + 1] {
                append(.removed, before[i].text)
                i += 1
            } else {
                append(.inserted, after[j].text)
                j += 1
            }
        }
        for token in before[ends.0...] { append(.unchanged, token.text) }
        if !text.isEmpty { runs.append(Run(kind: kind, text: text)) }
        return .inline(runs)
    }

    // Keep whitespace as tokens and compare UTF-8 bytes, not canonical String equality.
    private static func tokenize(_ text: String, vocabulary: inout [[UInt8]: Int]) -> [Token] {
        guard let first = text.first else { return [] }
        var result: [Token] = []
        func append(_ range: Range<String.Index>) {
            let slice = text[range]
            let bytes = Array(slice.utf8)
            let id = vocabulary[bytes] ?? vocabulary.count
            vocabulary[bytes] = id
            result.append(Token(id: id, text: slice))
        }
        var start = text.startIndex
        var whitespace = first.isWhitespace
        for index in text.indices where text[index].isWhitespace != whitespace {
            append(start..<index)
            start = index
            whitespace.toggle()
        }
        append(start..<text.endIndex)
        return result
    }
}
