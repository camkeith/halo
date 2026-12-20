import Foundation

/// A saved trigger phrase and the text Halo types for it (add-personalization D14).
public struct Snippet: Sendable, Equatable {
    public let trigger: String
    public let expansion: String
    /// `SnippetFold.key(trigger)`.
    public let key: String

    public init(trigger: String, expansion: String) {
        self.trigger = trigger
        self.expansion = expansion
        self.key = SnippetFold.key(trigger)
    }
}

/// The user's snippets indexed by trigger key. A snippet with an empty key never matches; of two with one key, the
/// first is kept.
public struct SnippetSet: Sendable {
    public let snippets: [Snippet]
    private let byKey: [String: Snippet]
    /// Triggers matched word by word, with their word counts.
    private let spacedWordCounts: Set<Int>
    /// Triggers written only in scripts without spaces between words, longest first.
    private let unspaced: [Snippet]

    public static let empty = SnippetSet([])

    public init(_ snippets: [Snippet]) {
        var byKey: [String: Snippet] = [:]
        var kept: [Snippet] = []
        for snippet in snippets where !snippet.key.isEmpty && byKey[snippet.key] == nil {
            byKey[snippet.key] = snippet
            kept.append(snippet)
        }
        self.snippets = kept
        self.byKey = byKey
        unspaced = kept.filter { SnippetScript.isUnspaced($0.key) }.sorted { $0.key.count > $1.key.count }
        spacedWordCounts = Set(
            kept.filter { !SnippetScript.isUnspaced($0.key) }.map { $0.key.split(separator: " ").count })
    }

    public var isEmpty: Bool { snippets.isEmpty }

    public func snippet(forKey key: String) -> Snippet? { byKey[key] }

    fileprivate var spacedLengths: [Int] { spacedWordCounts.sorted(by: >) }
    fileprivate var unspacedSnippets: [Snippet] { unspaced }
}

/// The values an expansion's variables take for one dictation.
public struct SnippetVariables: Sendable {
    public let date: Date
    /// The clipboard's plain text, or nil when the clipboard policy skipped the read or the item is concealed or
    /// transient.
    public let clipboard: String?
    public let locale: Locale
    public let timeZone: TimeZone

    public init(date: Date, clipboard: String?, locale: Locale = .current, timeZone: TimeZone = .current) {
        self.date = date
        self.clipboard = clipboard
        self.locale = locale
        self.timeZone = timeZone
    }
}

/// A trigger found in a text.
public struct SnippetMatch: Sendable, Equatable {
    /// The snippet's trigger key.
    public let key: String
    /// The trigger's words in the text, without surrounding punctuation.
    public let range: Range<String.Index>
    /// The trigger is the whole text apart from punctuation and whitespace.
    public let coversText: Bool
}

/// Finds triggers and expands them (add-personalization D14). Expansions never pass through cleanup, snap or casing.
public enum SnippetExpander {
    /// The triggers in `text`, in text order: whole words equal by `SnippetFold.key`, never touching a letter or
    /// digit; a trigger in a script without spaces may sit inside a sentence of that script at a script change. The
    /// longest trigger wins and matches do not overlap.
    public static func detect(_ text: String, snippets: SnippetSet) -> [SnippetMatch] {
        guard !snippets.isEmpty else { return [] }
        var found = spacedMatches(text, snippets) + unspacedMatches(text, snippets)
        found.sort { lhs, rhs in
            if lhs.key.count != rhs.key.count { return lhs.key.count > rhs.key.count }
            return lhs.range.lowerBound < rhs.range.lowerBound
        }
        var chosen: [(key: String, range: Range<String.Index>)] = []
        for match in found where !chosen.contains(where: { $0.range.overlaps(match.range) }) {
            chosen.append(match)
        }
        chosen.sort { $0.range.lowerBound < $1.range.lowerBound }
        return chosen.map { match in
            let outside = text[..<match.range.lowerBound] + text[match.range.upperBound...]
            let covers = chosen.count == 1 && !outside.contains(where: { $0.isLetter || $0.isNumber })
            return SnippetMatch(key: match.key, range: match.range, coversText: covers)
        }
    }

    /// `text` with every trigger replaced by its expansion, and one `snippet` replacement per expansion. A trigger
    /// that is the whole text replaces the whole text, punctuation included. `clipboard` is where the clipboard's words
    /// ended up, in UTF-16 units (add-agent-memory D4).
    public static func expand(
        _ text: String, snippets: SnippetSet, variables: SnippetVariables
    ) -> (text: String, log: [Replacement], clipboard: [Range<Int>]) {
        let matches = detect(text, snippets: snippets)
        guard !matches.isEmpty else { return (text, [], []) }
        var output = ""
        var clipboard: [Range<Int>] = []
        var cursor = text.startIndex
        var log: [Replacement] = []
        for match in matches {
            guard let snippet = snippets.snippet(forKey: match.key) else { continue }
            let rendered = render(snippet.expansion, variables: variables)
            if match.coversText {
                output = ""
                cursor = text.endIndex
            } else {
                output += text[cursor..<match.range.lowerBound]
                cursor = match.range.upperBound
            }
            let start = output.utf16.count
            clipboard += rendered.clipboard.map { $0.lowerBound + start..<$0.upperBound + start }
            output += rendered.text
            log.append(
                Replacement(
                    original: String(text[match.range]), replacement: rendered.text, kind: .snippet,
                    source: .snippet, note: rendered.clipboardMissing ? .clipboardMissing : nil))
        }
        output += text[cursor...]
        return (output, log, clipboard)
    }

    /// Whether an expansion of these matches reads the clipboard.
    public static func usesClipboard(_ matches: [SnippetMatch], snippets: SnippetSet) -> Bool {
        matches.contains { match in
            snippets.snippet(forKey: match.key).map { pieces($0.expansion).contains(.clipboard) } ?? false
        }
    }

    /// An expansion with its variables filled in: `{date}` in the medium date style, `{time}` in the short time
    /// style, `{clipboard}` with the clipboard text (nothing when it is nil, which `clipboardMissing` reports);
    /// `{{` and `}}` write braces and any other `{name}` stays as written.
    public static func render(_ expansion: String, variables: SnippetVariables) -> (
        text: String, clipboardMissing: Bool, clipboard: [Range<Int>]
    ) {
        var text = ""
        var clipboard: [Range<Int>] = []
        var missing = false
        for piece in pieces(expansion) {
            switch piece {
            case .literal(let literal): text += literal
            case .date: text += format(variables, date: .medium, time: .none)
            case .time: text += format(variables, date: .none, time: .short)
            case .clipboard:
                guard let words = variables.clipboard else {
                    missing = true
                    continue
                }
                let start = text.utf16.count
                text += words
                clipboard.append(start..<text.utf16.count)
            }
        }
        return (text, missing, clipboard)
    }

    // MARK: Matching

    private static func spacedMatches(_ text: String, _ snippets: SnippetSet) -> [(
        key: String, range: Range<String.Index>
    )] {
        let lengths = snippets.spacedLengths
        guard !lengths.isEmpty else { return [] }
        let words = spacedWords(text)
        var found: [(key: String, range: Range<String.Index>)] = []
        for start in words.indices {
            for count in lengths where start + count <= words.count {
                let slice = words[start..<(start + count)]
                guard !slice.contains(where: { $0.key.isEmpty }) else { continue }
                let key = slice.map(\.key).joined(separator: " ")
                guard snippets.snippet(forKey: key) != nil else { continue }
                found.append((key, slice.first!.range.lowerBound..<slice.last!.range.upperBound))
            }
        }
        return found
    }

    /// Whitespace-separated chunks with their keys, each range trimmed to its first and last letter, digit or emoji.
    private static func spacedWords(_ text: String) -> [(key: String, range: Range<String.Index>)] {
        var words: [(key: String, range: Range<String.Index>)] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard !text[index].isWhitespace else {
                index = text.index(after: index)
                continue
            }
            var end = index
            while end < text.endIndex, !text[end].isWhitespace { end = text.index(after: end) }
            let chunk = text[index..<end]
            if let first = chunk.firstIndex(where: SnippetFold.isKept),
                let last = chunk.lastIndex(where: SnippetFold.isKept)
            {
                words.append((SnippetFold.key(String(chunk)), first..<text.index(after: last)))
            } else {
                words.append(("", index..<end))
            }
            index = end
        }
        return words
    }

    private static func unspacedMatches(
        _ text: String, _ snippets: SnippetSet
    ) -> [(key: String, range: Range<String.Index>)] {
        var found: [(key: String, range: Range<String.Index>)] = []
        for snippet in snippets.unspacedSnippets {
            var from = text.startIndex
            while let range = text.range(
                of: snippet.key, options: [.caseInsensitive, .widthInsensitive], range: from..<text.endIndex)
            {
                if isBoundary(text, before: range.lowerBound, inside: text[range].first),
                    isBoundary(text, after: range.upperBound, inside: text[range].last)
                {
                    found.append((snippet.key, range))
                }
                from = text.index(after: range.lowerBound)
            }
        }
        return found
    }

    /// A script change, punctuation, whitespace or the text's edge; never a digit or a letter of the same script.
    private static func isBoundary(_ text: String, before index: String.Index, inside: Character?) -> Bool {
        guard index > text.startIndex else { return true }
        return separates(text[text.index(before: index)], inside)
    }

    private static func isBoundary(_ text: String, after index: String.Index, inside: Character?) -> Bool {
        guard index < text.endIndex else { return true }
        return separates(text[index], inside)
    }

    private static func separates(_ neighbour: Character, _ inside: Character?) -> Bool {
        if neighbour.isNumber { return false }
        guard neighbour.isLetter, let inside else { return true }
        return SnippetScript.of(neighbour) != SnippetScript.of(inside)
    }

    // MARK: Variables

    private enum Piece: Equatable {
        case literal(String)
        case date, time, clipboard
    }

    private static func pieces(_ expansion: String) -> [Piece] {
        let characters = Array(expansion)
        var pieces: [Piece] = []
        var literal = ""
        var index = 0
        while index < characters.count {
            let character = characters[index]
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            if character == "{" || character == "}", next == character {
                literal.append(character)
                index += 2
                continue
            }
            if character == "{", let close = characters[(index + 1)...].firstIndex(of: "}") {
                let variable: Piece? =
                    switch String(characters[(index + 1)..<close]) {
                    case "date": .date
                    case "time": .time
                    case "clipboard": .clipboard
                    default: nil
                    }
                if let variable {
                    if !literal.isEmpty { pieces.append(.literal(literal)) }
                    literal = ""
                    pieces.append(variable)
                    index = close + 1
                    continue
                }
            }
            literal.append(character)
            index += 1
        }
        if !literal.isEmpty { pieces.append(.literal(literal)) }
        return pieces
    }

    private static func format(
        _ variables: SnippetVariables, date: DateFormatter.Style, time: DateFormatter.Style
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = variables.locale
        formatter.timeZone = variables.timeZone
        formatter.dateStyle = date
        formatter.timeStyle = time
        return formatter.string(from: variables.date)
    }
}

/// The scripts written without spaces between words, where a trigger may sit inside a sentence.
enum SnippetScript: Equatable {
    case han, hiragana, katakana, thai, other

    static func of(_ character: Character) -> SnippetScript {
        guard let scalar = character.unicodeScalars.first else { return .other }
        switch scalar.value {
        case 0x3005, 0x3007, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F: return .han
        case 0x3040...0x309F: return .hiragana
        case 0x30A0...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: return .katakana
        case 0x0E00...0x0E7F: return .thai
        default: return .other
        }
    }

    /// A key written only in those scripts.
    static func isUnspaced(_ key: String) -> Bool {
        !key.isEmpty && key.allSatisfy { of($0) != .other }
    }
}
