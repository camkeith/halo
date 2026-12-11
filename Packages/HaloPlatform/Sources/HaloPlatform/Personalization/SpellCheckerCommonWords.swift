import AppKit
import HaloCore

/// The spell checker as `SpellCheckerCommonWords` uses it; tests pass fakes that count lookups.
public struct SpellLookup: Sendable {
    /// The languages that have a spell checker (`NSSpellChecker.availableLanguages`).
    public var languages: @MainActor () -> [String]
    /// Whether the word is correctly spelled in the language.
    public var isCorrect: @MainActor (_ word: String, _ language: String) -> Bool

    public init(
        languages: @escaping @MainActor () -> [String],
        isCorrect: @escaping @MainActor (_ word: String, _ language: String) -> Bool
    ) {
        self.languages = languages
        self.isCorrect = isCorrect
    }

    public static let live = SpellLookup(
        languages: { NSSpellChecker.shared.availableLanguages },
        isCorrect: { word, language in
            NSSpellChecker.shared.checkSpelling(
                of: word, startingAt: 0, language: language, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil
            ).location == NSNotFound
        })
}

/// The live common-word source (add-personalization D5): a word the spell checker knows is common. Main actor only,
/// because `NSSpellChecker` states no thread safety; the passes get the answers as a `CommonWords` value. Answers are
/// memoized per language for the app's run, and each call makes at most `lookupLimit` new lookups: words past the cap
/// stay unknown and so count as common, which only makes snap refuse more.
@MainActor public final class SpellCheckerCommonWords {
    public static let lookupLimit = 64

    private let lookup: SpellLookup
    /// Lowercased word to "is correctly spelled", per spell checker language.
    private var memo: [String: [String: Bool]] = [:]
    private var checkerLanguages: [DictationLanguage: String] = [:]

    public init(lookup: SpellLookup = .live) {
        self.lookup = lookup
    }

    /// The common-word answers for `words` in the language's spell checker (English when it has none).
    public func answers(for words: some Sequence<String>, language: DictationLanguage) -> CommonWords {
        let checker = checkerLanguage(for: language)
        var known = memo[checker] ?? [:]
        var notCommon = Set<String>()
        var lookups = 0
        for word in Set(words.map { $0.lowercased() }) where !word.isEmpty {
            let correct: Bool
            if let answer = known[word] {
                correct = answer
            } else if lookups < Self.lookupLimit {
                lookups += 1
                correct = lookup.isCorrect(word, checker)
                known[word] = correct
            } else {
                continue
            }
            if !correct { notCommon.insert(word) }
        }
        memo[checker] = known
        return CommonWords(notCommon: notCommon)
    }

    /// The spell checker's name for the language: exact, then a regional variant, then English.
    private func checkerLanguage(for language: DictationLanguage) -> String {
        if let resolved = checkerLanguages[language] { return resolved }
        let available = lookup.languages()
        func match(_ code: String) -> String? {
            available.first { $0 == code } ?? available.first { $0.hasPrefix(code + "_") || $0.hasPrefix(code + "-") }
        }
        let resolved = match(language.rawValue) ?? match("en") ?? "en"
        checkerLanguages[language] = resolved
        return resolved
    }
}
