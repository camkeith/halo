import Foundation

/// One term of a dictation's boost vocabulary: ASCII folds only, because the CTC spotter has no other tokens
/// (add-personalization D6). The canonical spelling stays in the app; snap restores it.
public struct BoostTerm: Sendable, Equatable, Codable {
    public let text: String
    public let aliases: [String]

    public init(text: String, aliases: [String] = []) {
        self.text = text
        self.aliases = aliases
    }
}

/// Builds the per-dictation vocabulary the speech service boosts (add-personalization D6).
public enum BoostVocabulary {
    public static let maximumTerms = 50
    public static let maximumAliases = 8
    /// FluidAudio's `minTermLength`: shorter ASCII folds are not sent.
    public static let minimumLength = 3

    /// Empty unless the language is English and the glossary has at least one dictionary entry (not only screen
    /// names) that can be boosted. Order: screen names, then starred entries, then by last use (newest first), then
    /// the rest; at most `maximumTerms` terms with at most `maximumAliases` aliases each.
    public static func make(glossary: Glossary, language: DictationLanguage) -> [BoostTerm] {
        guard language == .en else { return [] }
        let boostable = glossary.entries.filter(isBoostable)
        guard boostable.contains(where: { $0.source == .dictionary }) else { return [] }
        let ordered = boostable.enumerated().sorted { lhs, rhs in
            let (a, b) = (lhs.element, rhs.element)
            if rank(a) != rank(b) { return rank(a) < rank(b) }
            if rank(a) > 0, a.lastUsed != b.lastUsed {
                return (a.lastUsed ?? .distantPast) > (b.lastUsed ?? .distantPast)
            }
            return lhs.offset < rhs.offset
        }
        return ordered.prefix(maximumTerms).map { _, entry in
            var aliases: [String] = []
            for alias in entry.aliases where !alias.fold.isEmpty {
                let folded = TermFold.ascii(alias.text)
                guard folded.count >= minimumLength, folded != entry.asciiFold, !aliases.contains(folded) else {
                    continue
                }
                aliases.append(folded)
                if aliases.count == maximumAliases { break }
            }
            return BoostTerm(text: entry.asciiFold, aliases: aliases)
        }
    }

    /// A Latin term whose ASCII fold is long enough.
    private static func isBoostable(_ entry: GlossaryEntry) -> Bool {
        !entry.matchFold.isEmpty && entry.asciiFold.count >= minimumLength
    }

    /// Screen names, then starred entries, then the rest.
    private static func rank(_ entry: GlossaryEntry) -> Int {
        entry.source == .screen ? 0 : entry.starred ? 1 : 2
    }
}
