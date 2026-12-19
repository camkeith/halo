import Foundation

/// One change a personalization pass made to a dictation, for the replacement log (add-personalization D10). Never
/// logged: it holds the user's words.
public struct Replacement: Sendable, Equatable {
    public enum Kind: String, Sendable, Codable, CaseIterable {
        case ctc, exact, alias, fuzzy, snippet
    }

    public enum Source: String, Sendable, Codable, CaseIterable {
        case dictionary, screen, learned, snippet
    }

    public enum Note: String, Sendable, Codable, CaseIterable {
        /// A snippet's `{clipboard}` had no text (add-personalization D14).
        case clipboardMissing
    }

    /// The words before the change (a trailing possessive is not part of either side).
    public let original: String
    /// The words after the change.
    public let replacement: String
    public let kind: Kind
    public let source: Source
    /// 1 for exact, alias, CTC and snippet changes; the fuzzy score otherwise.
    public let score: Double
    public let note: Note?

    public init(
        original: String, replacement: String, kind: Kind, source: Source, score: Double = 1, note: Note? = nil
    ) {
        self.original = original
        self.replacement = replacement
        self.kind = kind
        self.source = source
        self.score = score
        self.note = note
    }
}

/// The snap pass's output: the new text and one `Replacement` per change, in text order.
public struct SnapResult: Sendable, Equatable {
    public let text: String
    public let replacements: [Replacement]

    public init(text: String, replacements: [Replacement]) {
        self.text = text
        self.replacements = replacements
    }
}

/// The deterministic dictionary pass (add-personalization D5): exact, alias and fuzzy matches over spans of one to
/// three words, with the research's acceptance rules, greedy overlap resolution and the canonical spelling inserted.
public enum SnapPass {
    /// The lowest fuzzy score accepted for a dictionary entry.
    public static let dictionaryThreshold = 0.86
    /// The lowest fuzzy score accepted for a name read on screen.
    public static let screenThreshold = 0.75
    /// The lowest score each word of a multi-word fuzzy span needs against the term's word in the same place.
    static let wordMatchMinimum = 0.5

    public static func apply(_ text: String, glossary: Glossary, commonWords: CommonWords) -> SnapResult {
        guard !glossary.isEmpty else { return SnapResult(text: text, replacements: []) }
        let tokens = SnapTokenizer.tokens(text, mergingLetters: true)
        var found: [Candidate] = []
        for start in tokens.indices {
            for count in 1...3 {
                let end = start + count - 1
                guard end < tokens.count else { break }
                if count > 1 {
                    guard !tokens[end - 1].hasPossessive,
                        SnapTokenizer.joinable(text, tokens[end - 1], tokens[end])
                    else { break }
                }
                let span = Span(text: text, tokens: tokens, start: start, end: end)
                found += evaluate(span, glossary: glossary, commonWords: commonWords)
            }
        }
        return resolve(found, in: text)
    }

    /// The distinct written words of `text` whose common-word answers snap can ask for (spelled letter runs are never
    /// common, so they are left out). The app looks these up before snap 1 (add-personalization D5).
    public static func lookupWords(_ text: String) -> Set<String> {
        Set(
            SnapTokenizer.tokens(text, mergingLetters: true).filter { !$0.isLetterRun }.map { String(text[$0.base]) })
    }

    /// A fuzzy score: `max(ortho, 0.9 * phon)`, where `ortho` is the Levenshtein ratio of the folds and `phon` the
    /// Jaro-Winkler similarity of their Metaphone keys, counted only when `ortho >= 0.5`.
    public static func fuzzyScore(_ spanFold: String, _ termFold: String) -> Double {
        let ortho = StringSimilarity.levenshteinRatio(spanFold, termFold)
        guard ortho >= 0.5 else { return ortho }
        let phon = StringSimilarity.jaroWinkler(
            StringSimilarity.metaphone(spanFold), StringSimilarity.metaphone(termFold))
        return max(ortho, 0.9 * phon)
    }

    // MARK: Scoring

    private struct Span {
        let range: Range<String.Index>
        let text: String
        let fold: String
        let words: [String]
        let letterRuns: [Bool]
        let start: Int
        let end: Int
        let sentenceStart: Bool

        init(text full: String, tokens: [SnapToken], start: Int, end: Int) {
            range = tokens[start].range.lowerBound..<tokens[end].base.upperBound
            text = String(full[range])
            fold = TermFold.match(text)
            words = tokens[start...end].map { String(full[$0.base]) }
            letterRuns = tokens[start...end].map(\.isLetterRun)
            self.start = start
            self.end = end
            sentenceStart = SnapTokenizer.isSentenceStart(full, at: tokens[start].range.lowerBound)
        }

        /// Whether a word of the span is common; a run of spelled letters is never a word.
        func isCommon(_ index: Int, _ commonWords: CommonWords) -> Bool {
            !letterRuns[index] && commonWords.isCommon(words[index])
        }

        /// All lowercase and only common words ("sentry", "the sequel").
        func isLowercaseCommon(_ commonWords: CommonWords) -> Bool {
            !text.contains(where: \.isUppercase) && words.indices.allSatisfy { isCommon($0, commonWords) }
        }
    }

    private struct Candidate {
        let span: Span
        let entry: GlossaryEntry
        let kind: Replacement.Kind
        let source: Replacement.Source
        let score: Double
    }

    private static func evaluate(_ span: Span, glossary: Glossary, commonWords: CommonWords) -> [Candidate] {
        guard !span.fold.isEmpty else { return [] }
        var found: [Candidate] = []
        let lowercaseCommon = span.isLowercaseCommon(commonWords)

        for entry in glossary.entries(forFold: span.fold) {
            guard !glossary.isTombstoned(spanFold: span.fold, termFold: entry.key), !lowercaseCommon else { continue }
            if termWords(entry).allSatisfy(commonWords.isCommon),
                !span.text.contains(where: \.isUppercase) || span.sentenceStart
            {
                continue
            }
            found.append(Candidate(span: span, entry: entry, kind: .exact, source: source(entry), score: 1))
        }

        for (entry, alias) in glossary.aliasMatches(forFold: span.fold) {
            guard !glossary.isTombstoned(spanFold: span.fold, termFold: entry.key) else { continue }
            if alias.source == .learned, lowercaseCommon { continue }
            let source: Replacement.Source = alias.source == .learned ? .learned : source(entry)
            found.append(Candidate(span: span, entry: entry, kind: .alias, source: source, score: 1))
        }

        for entry in glossary.candidates(forFold: span.fold) where entry.matchFold != span.fold {
            guard !glossary.isTombstoned(spanFold: span.fold, termFold: entry.key) else { continue }
            let ratio = Double(span.fold.count) / Double(entry.matchFold.count)
            guard Glossary.lengthRatio.contains(ratio) else { continue }
            let score = fuzzyScore(span.fold, entry.matchFold)
            guard score >= (entry.source == .screen ? screenThreshold : dictionaryThreshold) else { continue }
            guard fuzzyWordsAllowed(span, entry, commonWords) else { continue }
            found.append(Candidate(span: span, entry: entry, kind: .fuzzy, source: source(entry), score: score))
        }
        return found
    }

    /// The fuzzy word rules: no common word on either side and no weekday, month or German noun heard ("Monday" stays
    /// with "Mundey" in the dictionary), the same number of words (no absorbed neighbour, no first name to full name),
    /// and for several words each one a name part that matches the term's word in place.
    private static func fuzzyWordsAllowed(_ span: Span, _ entry: GlossaryEntry, _ commonWords: CommonWords) -> Bool {
        let term = termWords(entry)
        guard span.words.count == term.count else { return false }
        guard span.words.indices.allSatisfy({ span.letterRuns[$0] || commonWords.isReplaceable(span.words[$0]) })
        else { return false }
        guard !term.contains(where: commonWords.isCommon) else { return false }
        guard term.count > 1 else { return true }
        for (spoken, written) in zip(span.words, term) {
            guard written.first?.isUppercase == true else { return false }
            guard fuzzyScore(TermFold.match(spoken), TermFold.match(written)) >= wordMatchMinimum else { return false }
        }
        return true
    }

    private static func termWords(_ entry: GlossaryEntry) -> [String] {
        entry.canonical.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func source(_ entry: GlossaryEntry) -> Replacement.Source {
        entry.source == .screen ? .screen : .dictionary
    }

    // MARK: Overlaps and output

    /// Greedy: higher score first, then the longer span, then dictionary over screen; one change per span. An exact
    /// match already spelled canonically keeps its span but makes no change.
    private static func resolve(_ found: [Candidate], in text: String) -> SnapResult {
        let ordered = found.enumerated().sorted { lhs, rhs in
            let (a, b) = (lhs.element, rhs.element)
            if a.score != b.score { return a.score > b.score }
            let (aLength, bLength) = (a.span.end - a.span.start, b.span.end - b.span.start)
            if aLength != bLength { return aLength > bLength }
            if a.entry.source != b.entry.source { return a.entry.source == .dictionary }
            return lhs.offset < rhs.offset
        }
        var taken = Set<Int>()
        var chosen: [Candidate] = []
        for (_, candidate) in ordered {
            let tokens = Set(candidate.span.start...candidate.span.end)
            guard taken.isDisjoint(with: tokens) else { continue }
            taken.formUnion(tokens)
            if candidate.span.text != candidate.entry.canonical { chosen.append(candidate) }
        }
        guard !chosen.isEmpty else { return SnapResult(text: text, replacements: []) }
        chosen.sort { $0.span.start < $1.span.start }
        var output = ""
        var cursor = text.startIndex
        var log: [Replacement] = []
        for candidate in chosen {
            output += text[cursor..<candidate.span.range.lowerBound]
            output += candidate.entry.canonical
            cursor = candidate.span.range.upperBound
            log.append(
                Replacement(
                    original: candidate.span.text, replacement: candidate.entry.canonical, kind: candidate.kind,
                    source: candidate.source, score: candidate.score))
        }
        output += text[cursor...]
        return SnapResult(text: output, replacements: log)
    }
}

/// A word of a dictation for the personalization passes: a maximal run of letters, digits, apostrophes and inner
/// hyphens, or (when merging) a run of two or more single letters separated by spaces ("T R P C").
struct SnapToken {
    /// The whole token.
    let range: Range<String.Index>
    /// The token without a trailing possessive `'s` or `’s`.
    let base: Range<String.Index>
    let isLetterRun: Bool

    var hasPossessive: Bool { base != range }
}

enum SnapTokenizer {
    static func tokens(_ text: String, mergingLetters: Bool) -> [SnapToken] {
        var raw: [SnapToken] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard isWordCharacter(text[index]) else {
                index = text.index(after: index)
                continue
            }
            var start = index
            var end = index
            while end < text.endIndex {
                let character = text[end]
                if isWordCharacter(character) {
                    end = text.index(after: end)
                } else if character == "-", end > start, isLetterOrDigit(text[text.index(before: end)]),
                    text.index(after: end) < text.endIndex, isLetterOrDigit(text[text.index(after: end)])
                {
                    end = text.index(after: end)
                } else {
                    break
                }
            }
            index = end
            while start < end, isApostrophe(text[start]) { start = text.index(after: start) }
            while end > start, isApostrophe(text[text.index(before: end)]) { end = text.index(before: end) }
            guard start < end else { continue }
            raw.append(SnapToken(range: start..<end, base: possessiveBase(text, start..<end), isLetterRun: false))
        }
        guard mergingLetters else { return raw }

        var merged: [SnapToken] = []
        var position = 0
        while position < raw.count {
            var last = position
            while isSingleLetter(text, raw[last]), last + 1 < raw.count, isSingleLetter(text, raw[last + 1]),
                text[raw[last].range.upperBound..<raw[last + 1].range.lowerBound].allSatisfy({ $0 == " " })
            {
                last += 1
            }
            if last > position {
                let range = raw[position].range.lowerBound..<raw[last].range.upperBound
                merged.append(SnapToken(range: range, base: range, isLetterRun: true))
            } else {
                merged.append(raw[position])
            }
            position = last + 1
        }
        return merged
    }

    /// Whether two neighbouring tokens are joined only by spaces or hyphens.
    static func joinable(_ text: String, _ left: SnapToken, _ right: SnapToken) -> Bool {
        let gap = text[left.range.upperBound..<right.range.lowerBound]
        return !gap.isEmpty && gap.allSatisfy { $0 == " " || $0 == "-" }
    }

    /// Whether `index` starts a sentence: only whitespace and opening quotes or brackets lie between it and the
    /// text's start or a `.`, `!`, `?`, `…` or line break.
    static func isSentenceStart(_ text: String, at index: String.Index) -> Bool {
        var position = index
        while position > text.startIndex {
            position = text.index(before: position)
            let character = text[position]
            if character.isNewline || ".!?\u{2026}".contains(character) { return true }
            if character.isWhitespace || "\"'([{\u{201C}\u{2018}".contains(character) { continue }
            return false
        }
        return true
    }

    static func isApostrophe(_ character: Character) -> Bool {
        character == "'" || character == "\u{2019}"
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        isLetterOrDigit(character) || isApostrophe(character)
    }

    private static func isLetterOrDigit(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }

    private static func isSingleLetter(_ text: String, _ token: SnapToken) -> Bool {
        text[token.range].count == 1 && text[token.range].first?.isLetter == true
    }

    private static func possessiveBase(_ text: String, _ range: Range<String.Index>) -> Range<String.Index> {
        let token = text[range]
        guard token.count > 2, token.last == "s" || token.last == "S" else { return range }
        let apostrophe = text.index(range.upperBound, offsetBy: -2)
        guard isApostrophe(text[apostrophe]) else { return range }
        return range.lowerBound..<apostrophe
    }
}
