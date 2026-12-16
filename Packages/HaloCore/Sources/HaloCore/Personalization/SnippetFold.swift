import Foundation

/// The snippet trigger key (add-personalization D14): NFKC, Unicode lowercase, combining marks stripped, every script
/// and emoji kept, punctuation dropped except apostrophes inside a word, whitespace collapsed to one space. Two
/// triggers with one key are one snippet; a trigger whose key is empty is refused.
public enum SnippetFold {
    public static func key(_ text: String) -> String {
        let characters = Array(
            text.precomposedStringWithCompatibilityMapping.precomposedStringWithCanonicalMapping.lowercased())
        var key = ""
        for (index, character) in characters.enumerated() {
            if character.isWhitespace {
                if !key.isEmpty, key.last != " " { key += " " }
            } else if SnapTokenizer.isApostrophe(character) {
                let inner =
                    index > 0 && index + 1 < characters.count && isKept(characters[index - 1])
                    && isKept(characters[index + 1])
                if inner { key += "'" }
            } else if isKept(character) {
                for scalar in character.unicodeScalars where !TermFold.isMark(scalar) {
                    key.unicodeScalars.append(scalar)
                }
            }
        }
        while key.last == " " { key.removeLast() }
        return key
    }

    /// The trigger starts with a character the key drops, or ends with one other than sentence punctuation, as typed
    /// Text Replacements shortcuts do (";email", "@thanks", "addr;", "C++"). Speech carries no such punctuation, so
    /// the key alone would match the bare word in ordinary sentences.
    public static func hasEdgePunctuation(_ trigger: String) -> Bool {
        let trimmed = trigger.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, let last = trimmed.last else { return false }
        return key(String(first)).isEmpty || (key(String(last)).isEmpty && !sentenceEnds.contains(last))
    }

    /// Punctuation a written phrase may end with ("My address!"), which `hasEdgePunctuation` allows.
    public static let sentenceEnds: Set<Character> = [".", "!", "?", ","]

    /// An expansion as the store keeps it: line breaks become `\n`, and every other control character (C0 apart from
    /// tab, DEL and C1) is removed, so an imported or edited expansion cannot carry a terminal control sequence.
    public static func cleanExpansion(_ text: String) -> String {
        let unified = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var cleaned = String.UnicodeScalarView()
        for scalar in unified.unicodeScalars where scalar == "\n" || scalar == "\t" || !isControl(scalar) {
            cleaned.append(scalar)
        }
        return String(cleaned)
    }

    /// C0, DEL and C1 control characters.
    public static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value)
    }

    /// Letters, digits and emoji.
    static func isKept(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
            || character.unicodeScalars.contains { $0.properties.isEmoji && $0.value > 0xFF }
    }
}
