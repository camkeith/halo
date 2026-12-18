/// What Halo may do with what it heard for one word (add-word-calibration D6).
public enum CalibrationVerdict: Sendable, Equatable {
    case right
    /// A mishearing to save unless the person turns it off.
    case spelling(String)
    /// Only everyday words: saved when the person turns it on.
    case common(String)
    /// A spelling of this word the person removed: saved when they turn it on again.
    case removed(String)
    /// Already a spelling of this word.
    case saved(String)
    /// The person undid this pair; never offered again.
    case undone(String)
    /// Another dictionary word, or one of its spellings.
    case otherWord(String, other: String)
    /// Letters snap cannot match, such as Cyrillic.
    case unreadable(String)
    /// The word without its symbols ("C" for "C++"), which spellings cannot tell apart.
    case symbols(String)
    /// More words than snap can match.
    case tooLong(String)
    case unclear
    case missing

    /// What was heard, for every verdict about a heard form.
    public var form: String? {
        switch self {
        case .spelling(let form), .common(let form), .removed(let form), .saved(let form), .undone(let form),
            .otherWord(let form, _), .unreadable(let form), .symbols(let form), .tooLong(let form):
            form
        case .right, .unclear, .missing: nil
        }
    }
}

/// The acceptance rules of "Teach Halo your words" (add-word-calibration D6).
public enum CalibrationRules {
    /// - Parameters:
    ///   - words: every word of the session; another one's spelling is never offered for `word`.
    ///   - commonWords: answers for `SnapPass.lookupWords` of the form. A word nobody looked up counts as common.
    ///   - removed: the folds of this word's spellings the person removed.
    public static func verdict(
        _ heard: HeardWord, word: String, words: [String], glossary: Glossary, commonWords: CommonWords,
        removed: Set<String> = []
    ) -> CalibrationVerdict {
        let form: String
        switch heard {
        case .right: return .right
        case .missing: return .missing
        case .unclear: return .unclear
        case .symbols(let text): return .symbols(text)
        case .tooLong(let text): return .tooLong(text)
        case .form(let text): form = text
        }
        let term = TermFold.key(word)
        let key = TermFold.key(form)
        if glossary.isTombstoned(spanFold: key, termFold: term) { return .undone(form) }
        if let other = other(key, term: term, words: words, glossary: glossary) {
            return .otherWord(form, other: other)
        }
        guard !TermFold.match(form).isEmpty else { return .unreadable(form) }
        func every(_ isKnown: (String) -> Bool) -> Bool {
            SnapTokenizer.tokens(form, mergingLetters: true).allSatisfy {
                !$0.isLetterRun && isKnown(String(form[$0.base]))
            }
        }
        // Snap ignores a learned spelling made only of common words, so that one still needs the person's decision.
        let saved = glossary.aliasMatches(forFold: key).contains {
            $0.entry.key == term && !(every(commonWords.isCommon) && $0.alias.source == .learned)
        }
        if saved { return .saved(form) }
        if every(commonWords.isEveryday) { return .common(form) }
        return removed.contains(key) ? .removed(form) : .spelling(form)
    }

    /// One word's takes as the rows to show: each distinct heard form once, in order; without one, right when any
    /// take was right, else unclear, else missing.
    public static func merged(_ takes: [CalibrationVerdict]) -> [CalibrationVerdict] {
        var keys = Set<String>()
        let forms = takes.filter { verdict in verdict.form.map { keys.insert(TermFold.key($0)).inserted } ?? false }
        if !forms.isEmpty { return forms }
        for plain in [CalibrationVerdict.right, .unclear] where takes.contains(plain) { return [plain] }
        return [.missing]
    }

    /// For each of the check's words, whether dictation's final text has it in its place, exactly as the dictionary
    /// spells it, alone or in a possessive (D10). The check claims nothing else.
    public static func checked(_ prompt: CalibrationPrompt, wrote text: String) -> [Bool] {
        zip(prompt.words, CalibrationAligner.places(prompt, in: text)).map { writes($0, in: $1) }
    }

    static func writes(_ word: String, in text: Substring) -> Bool {
        func isPartOfWord(_ character: Character?) -> Bool {
            character.map { $0.isLetter || $0.isNumber || isMark($0) } ?? false
        }
        guard !word.isEmpty else { return false }
        return text.ranges(of: word).contains { found in
            !isPartOfWord(text[..<found.lowerBound].last) && !isPartOfWord(text[found.upperBound...].first)
        }
    }

    /// The symbols that make one term another ("C", "C++", "C#"), in order. Punctuation is not among them.
    public static func marks(_ word: String) -> String { word.filter(isMark) }

    static func isMark(_ character: Character) -> Bool { "+#&@$%*/=_".contains(character) }

    private static func other(_ key: String, term: String, words: [String], glossary: Glossary) -> String? {
        if let word = words.first(where: { TermFold.key($0) == key && key != term }) { return word }
        let entries = glossary.entries(forFold: key) + glossary.aliasMatches(forFold: key).map(\.entry)
        return entries.first { $0.key != term && $0.source == .dictionary }?.canonical
    }
}

/// Whether a take's audio is fit to learn from (add-word-calibration D13). It keeps two numbers, never samples.
public struct TakeLevel: Sendable, Equatable {
    public enum Quality: Sendable, Equatable { case fit, silent, clipped }

    /// -50 dBFS, the level meter's gate.
    static let silentBelow: Float = 0.00316
    static let fullScale: Float = 0.99
    static let clippedShare = 0.001

    private var peak: Float = 0
    private var loud = 0
    private var total = 0

    public init() {}

    public mutating func add(_ samples: [Float]) {
        for sample in samples {
            let size = abs(sample)
            peak = max(peak, size)
            if size >= Self.fullScale { loud += 1 }
        }
        total += samples.count
    }

    public var quality: Quality {
        if peak < Self.silentBelow { return .silent }
        return Double(loud) >= Double(total) * Self.clippedShare && loud > 0 ? .clipped : .fit
    }
}
