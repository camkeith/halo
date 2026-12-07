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

    /// Letters, digits and emoji.
    static func isKept(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
            || character.unicodeScalars.contains { $0.properties.isEmoji && $0.value > 0xFF }
    }
}
