import Foundation

/// Citation anchors in a reply (add-ask D8, report 14 section 8.1). `[n]` and `[n, m]` become anchors only when n
/// names a passage shown in this turn; any other bracketed number stays text. Anchors are renumbered by first use,
/// so the reader sees 1, 2, 3 in reading order and the source cards match.
public struct AskCitations: Equatable, Sendable {
    public enum Run: Equatable, Sendable {
        case text(String)
        /// `number` is the shown number; `passage` is the passage's number in the prompt.
        case anchor(number: Int, passage: Int)
    }

    /// The cited passages in first-use order; the shown number of `cited[i]` is i + 1.
    public let cited: [Int]
    public let runs: [Run]

    public init(_ text: String, passages: Set<Int>) {
        var cited: [Int] = []
        for case .group(let numbers, _) in Self.scan(text) {
            for number in numbers where passages.contains(number) && !cited.contains(number) {
                cited.append(number)
            }
        }
        self.cited = cited
        runs = Self.runs(text, cited: cited)
    }

    /// The runs of any part of the same reply (a Markdown block), numbered like the whole reply.
    public func runs(for fragment: String) -> [Run] {
        Self.runs(fragment, cited: cited)
    }

    private static func runs(_ text: String, cited: [Int]) -> [Run] {
        var runs: [Run] = []
        func add(_ value: String) {
            guard !value.isEmpty else { return }
            if case .text(let previous) = runs.last {
                runs[runs.count - 1] = .text(previous + value)
            } else {
                runs.append(.text(value))
            }
        }
        for piece in scan(text) {
            switch piece {
            case .text(let value):
                add(value)
            case .group(let numbers, let raw):
                var anchors: [Run] = []
                var invalid: [Int] = []
                var seen = Set<Int>()
                for number in numbers where seen.insert(number).inserted {
                    if let index = cited.firstIndex(of: number) {
                        anchors.append(.anchor(number: index + 1, passage: number))
                    } else {
                        invalid.append(number)
                    }
                }
                if anchors.isEmpty {
                    add(raw)
                    continue
                }
                runs += anchors
                if !invalid.isEmpty { add("[" + invalid.map(String.init).joined(separator: ", ") + "]") }
            }
        }
        return runs
    }

    private enum Piece {
        case text(String)
        case group([Int], raw: String)
    }

    /// Splits text into plain text and bracketed number groups, leaving code spans as text.
    private static func scan(_ text: String) -> [Piece] {
        let characters = Array(text)
        var pieces: [Piece] = []
        var plain = ""
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "`" {
                var run = 0
                while index + run < characters.count, characters[index + run] == "`" { run += 1 }
                if let close = closingTicks(characters, from: index + run, count: run) {
                    plain += String(characters[index..<(close + run)])
                    index = close + run
                } else {
                    plain += String(characters[index..<(index + run)])
                    index += run
                }
                continue
            }
            if character == "[", let (numbers, end) = group(characters, from: index) {
                if !plain.isEmpty { pieces.append(.text(plain)) }
                plain = ""
                pieces.append(.group(numbers, raw: String(characters[index...end])))
                index = end + 1
                continue
            }
            plain.append(character)
            index += 1
        }
        if !plain.isEmpty { pieces.append(.text(plain)) }
        return pieces
    }

    private static func closingTicks(_ characters: [Character], from start: Int, count: Int) -> Int? {
        var index = start
        while index < characters.count {
            if characters[index] == "`" {
                var run = 0
                while index + run < characters.count, characters[index + run] == "`" { run += 1 }
                if run == count { return index }
                index += run
            } else {
                index += 1
            }
        }
        return nil
    }

    /// `[1]`, `[1, 2]`, `[1,2,3]` starting at `start`: the numbers and the index of `]`.
    private static func group(_ characters: [Character], from start: Int) -> ([Int], Int)? {
        var index = start + 1
        var numbers: [Int] = []
        var digits = ""
        var ended = false
        while index < characters.count, index - start <= 40 {
            let character = characters[index]
            if character.isASCII, character.isNumber {
                if ended { return nil }
                digits.append(character)
            } else if character == "," || character == "]" {
                guard let number = Int(digits), number > 0 else { return nil }
                numbers.append(number)
                digits = ""
                ended = false
                if character == "]" { return (numbers, index) }
            } else if character == " " {
                ended = !digits.isEmpty
            } else {
                return nil
            }
            index += 1
        }
        return nil
    }
}
