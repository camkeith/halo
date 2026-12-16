import Foundation

/// The comparison key for note titles, aliases, ghost nodes and property names
/// (add-notes-editor D2). Compare through this in Swift, never with SQLite `lower()`,
/// which folds ASCII only.
public enum TitleKey {
    /// NFC, case folded without a locale, whitespace runs collapsed to one space, trimmed.
    /// Diacritics stay significant: "Café" and "Cafe" are different keys.
    public static func make(_ text: String) -> String {
        let folded = text.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive], locale: nil)
            .precomposedStringWithCanonicalMapping
        return folded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
