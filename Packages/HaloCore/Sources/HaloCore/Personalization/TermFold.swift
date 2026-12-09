import Foundation

/// Folding of dictionary terms for matching and uniqueness only (add-personalization D4). The text Halo inserts
/// always carries the canonical spelling, with its accents and casing.
public enum TermFold {
    /// The match fold: compatibility decomposition, combining marks stripped, lowercased, Latin letters (with
    /// `ß`, `æ`, `ø`, `ł`, `đ` and `þ` spelled out) and ASCII digits kept, everything else dropped, spaces and
    /// hyphens included. "Joaquín", "joaquin" and "Joa quin" all fold to `joaquin`. A text with a letter outside
    /// the Latin script has no match fold (empty): such a term is stored but never snapped or boosted.
    public static func match(_ text: String) -> String {
        var folded = ""
        for scalar in text.lowercased().decomposedStringWithCompatibilityMapping.unicodeScalars {
            if isMark(scalar) { continue }
            if let latin = latinLetter(scalar) {
                folded += latin
            } else if ("0"..."9").contains(scalar) {
                folded.unicodeScalars.append(scalar)
            } else if scalar.properties.isAlphabetic {
                return ""
            }
        }
        return folded
    }

    /// The uniqueness key: `match(text)` when every letter is Latin; otherwise the Unicode fold (NFKC, lowercased,
    /// combining marks stripped, only letters and digits kept). Empty only for a text with no letter or digit,
    /// which the store refuses.
    public static func key(_ text: String) -> String {
        let latin = match(text)
        if !latin.isEmpty { return latin }
        var folded = ""
        let composed = text.precomposedStringWithCompatibilityMapping.precomposedStringWithCanonicalMapping
        for scalar in composed.lowercased().unicodeScalars {
            if isMark(scalar) { continue }
            if scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                folded.unicodeScalars.append(scalar)
            }
        }
        return folded
    }

    /// The ASCII form for the boost vocabulary: the same decomposition and letter mappings as `match`, but keeping
    /// case, spaces, apostrophes and hyphens (the characters the CTC tokenizer has); other characters are dropped and
    /// runs of spaces collapse. "Joaquín Núñez" becomes "Joaquin Nunez".
    public static func ascii(_ text: String) -> String {
        var folded = ""
        for scalar in text.decomposedStringWithCompatibilityMapping.unicodeScalars {
            if isMark(scalar) { continue }
            if let latin = latinLetter(scalar) {
                folded += latin
            } else if let upper = latinLetter(Unicode.Scalar(scalar.properties.lowercaseMapping) ?? scalar),
                scalar.properties.isUppercase
            {
                folded += upper.uppercased()
            } else if ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar) || scalar == "'" || scalar == "-" {
                folded.unicodeScalars.append(scalar)
            } else if scalar == "\u{2019}" {
                folded += "'"
            } else if scalar.properties.isWhitespace {
                if !folded.isEmpty, folded.last != " " { folded += " " }
            }
        }
        while folded.last == " " { folded.removeLast() }
        return folded
    }

    /// Combining marks (nonspacing, spacing and enclosing) left by decomposition.
    static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: true
        default: false
        }
    }

    /// A lowercase Latin letter's spelling in `a` to `z`, or nil for any other scalar.
    private static func latinLetter(_ scalar: Unicode.Scalar) -> String? {
        if ("a"..."z").contains(scalar) { return String(scalar) }
        switch scalar {
        case "\u{DF}": return "ss"  // ß
        case "\u{E6}": return "ae"  // æ
        case "\u{F8}": return "o"  // ø
        case "\u{142}": return "l"  // ł
        case "\u{111}": return "d"  // đ
        case "\u{FE}": return "th"  // þ
        default: return nil
        }
    }
}
