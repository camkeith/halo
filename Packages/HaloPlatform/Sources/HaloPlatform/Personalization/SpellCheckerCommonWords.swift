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
/// because `NSSpellChecker` states no thread safety; the passes get the answers as a `CommonWords` value. A word it does
/// not know in lowercase is asked again as written and with a capital, for "Monday" and "Kunde". Answers are memoized
/// per language for the app's run, and each call looks up at most `lookupLimit` new words: words past the cap stay
/// unknown and so count as common, which only makes snap refuse more.
@MainActor public final class SpellCheckerCommonWords {
    public static let lookupLimit = 64

    private let lookup: SpellLookup
    /// A form as it was asked to "is correctly spelled", per spell checker language.
    private var memo: [String: [String: Bool]] = [:]
    private var checkerLanguages: [DictationLanguage: String] = [:]
    private var calendarNames: [DictationLanguage: Set<String>] = [:]

    public init(lookup: SpellLookup = .live) {
        self.lookup = lookup
    }

    /// The common-word answers for `words` in the language's spell checker (English when it has none).
    public func answers(for words: some Sequence<String>, language: DictationLanguage) -> CommonWords {
        let checker = checkerLanguage(for: language)
        var known = memo[checker] ?? [:]
        var notCommon = Set<String>()
        var capitalized = Set<String>()
        var lookups = 0
        func isCorrect(_ form: String) -> Bool {
            if let answer = known[form] { return answer }
            let answer = lookup.isCorrect(form, checker)
            known[form] = answer
            return answer
        }
        for word in Set(words) where !word.isEmpty {
            let lower = word.lowercased()
            let forms = [lower, lower.prefix(1).uppercased() + lower.dropFirst(), word]
            // A word known in lowercase needs no other answer.
            if known[lower] != true, !forms.allSatisfy({ known[$0] != nil }) {
                guard lookups < Self.lookupLimit else { continue }
                lookups += 1
            }
            guard !isCorrect(lower) else { continue }
            notCommon.insert(lower)
            if forms.dropFirst().contains(where: isCorrect) { capitalized.insert(lower) }
        }
        memo[checker] = known
        // German writes every noun with a capital, so there a known capitalized word is an ordinary word.
        let kept = notCommon.intersection(calendarNames(for: language))
            .union(language == .de && hasChecker(for: .de) ? capitalized : [])
        return CommonWords(notCommon: notCommon, capitalized: capitalized, kept: kept)
    }

    /// The system's full weekday and month names in the language, lowercased, also as they are written in a date
    /// ("stycznia").
    private func calendarNames(for language: DictationLanguage) -> Set<String> {
        if let names = calendarNames[language] { return names }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: language.rawValue)
        let names = Set(
            (calendar.weekdaySymbols + calendar.standaloneWeekdaySymbols + calendar.monthSymbols
                + calendar.standaloneMonthSymbols).map { $0.lowercased() })
        calendarNames[language] = names
        return names
    }

    /// Whether the language has a spell checker of its own, so that its answers are about the language.
    public func hasChecker(for language: DictationLanguage) -> Bool {
        checkerLanguage(for: language).hasPrefix(language.rawValue)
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
