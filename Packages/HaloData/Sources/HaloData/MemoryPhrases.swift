import Foundation
import HaloCore

/// Finds memories' words in other text, as Forget compares them (add-agent-memory D6): one word after the other, whatever
/// their case, accents, width, marks and line breaks. Chinese, Japanese, Thai and Korean have no spaces or write endings
/// onto a word, so each of their letters is a word of its own here.
struct MemoryPhrases {
    /// By their first word, so one pass over a text looks for all of them.
    private var phrases: [String: [[String]]] = [:]

    init(_ words: [String]) {
        for words in words {
            let phrase = Self.tokens(words)
            if let first = phrase.first { phrases[first, default: []].append(phrase) }
        }
    }

    func isSaid(in text: String?) -> Bool {
        guard let text, !phrases.isEmpty else { return false }
        return isSaid(in: Self.tokens(text))
    }

    func isSaid(in tokens: [String]) -> Bool {
        tokens.indices.contains { start in
            phrases[tokens[start]]?.contains { tokens[start...].starts(with: $0) } == true
        }
    }

    static func tokens(_ text: String) -> [String] {
        let isPlain = text.utf8.allSatisfy { $0 < 0x80 }
        let folded =
            isPlain
            ? text.lowercased()
            : text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        var tokens: [String] = []
        var word = String.UnicodeScalarView()
        func end() {
            guard !word.isEmpty else { return }
            tokens.append(String(word))
            word.removeAll(keepingCapacity: true)
        }
        for scalar in folded.unicodeScalars {
            if isUnspaced(scalar) {
                end()
                tokens.append(String(scalar))
            } else if isInWord(scalar) {
                word.append(scalar)
            } else {
                end()
            }
        }
        end()
        return tokens
    }

    private static func isInWord(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.isASCII { return ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .nonspacingMark,
            .spacingMark, .decimalNumber, .letterNumber, .otherNumber:
            return true
        default: return false
        }
    }

    private static func isUnspaced(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0E01...0x0EDF, 0x1000...0x109F, 0x1780...0x17DD,  // Thai and Lao, Burmese, Khmer
            0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF,  // kana, Han
            0xAC00...0xD7A3:  // Korean
            true
        default: false
        }
    }
}
