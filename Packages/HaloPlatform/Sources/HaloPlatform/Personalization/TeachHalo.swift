import AppKit
import HaloCore

/// What Teach Halo found (add-personalization D13). The app writes the store and shows the notice.
public enum TeachOutcome: Sendable, Equatable {
    /// Add the term as a word.
    case added(String)
    /// Add the term with the last dictation's miss as a learned alias.
    case aliased(String, alias: String)
    /// Clipboard text: ask before adding it.
    case confirm(String)
    /// A readable app with nothing selected.
    case needsSelection
    /// An app Halo cannot read, and nothing usable on the clipboard.
    case needsCopy
    /// Not a word or a name of up to three words.
    case tooLong
}

/// Teach Halo the selected word (D13): one user-initiated read of the focused element's selection in an app Halo
/// can read, else one read of the clipboard's plain text, which is only ever offered for confirmation.
@MainActor public enum TeachHalo {
    public static let maximumLength = 60
    public static let maximumWords = 3
    /// The lowest Jaro-Winkler similarity of the Metaphone keys for an alias whose spelling is far from the term's
    /// ("Shivon" for "Siobhan", whose fuzzy score is 0.29); the first letters must also agree.
    public static let phoneticMinimum = 0.7

    /// The shortcut or the status menu item. `readable` is true when the frontmost app is trusted for Halo and
    /// typing into it is allowed.
    public static func run(
        app: FrontmostApp?, readable: Bool, accessibility: any AccessibilityClient, pasteboard: PasteboardReading,
        lastText: String?, spelling: SpellCheckerCommonWords, language: DictationLanguage
    ) async -> TeachOutcome {
        if readable, let app {
            switch await accessibility.focusedTarget(pid: app.pid) {
            case .focused(let element):
                guard !element.isSecure, let selection = await accessibility.selectedText(token: element.token),
                    !selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { return .needsSelection }
                return accept(text: selection, lastText: lastText, spelling: spelling, language: language)
            case .noFocusedElement, .unreadable:
                return .needsSelection
            case .apiDisabled:
                break
            }
        }
        guard let text = pasteboard.read().string,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return .needsCopy }
        return validated(text).map(TeachOutcome.confirm) ?? .tooLong
    }

    /// A selection handed over by the Add to Halo Dictionary Service, or clipboard text the user confirmed: no AX or
    /// clipboard read.
    public static func accept(
        text: String, lastText: String?, spelling: SpellCheckerCommonWords, language: DictationLanguage
    ) -> TeachOutcome {
        guard let term = validated(text) else { return .tooLong }
        guard let lastText else { return .added(term) }
        let words = SnapPass.lookupWords(lastText).union(SnapPass.lookupWords(term))
        let answers = spelling.answers(for: words, language: language)
        return alias(for: term, in: lastText, commonWords: answers).map { .aliased(term, alias: $0) } ?? .added(term)
    }

    /// The trimmed text when it is 1 to 60 characters and at most three words, not only digits, with a letter or a
    /// digit.
    public static func validated(_ text: String) -> String? {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = term.split(whereSeparator: \.isWhitespace)
        guard (1...maximumLength).contains(term.count), words.count <= maximumWords,
            !term.allSatisfy({ $0.isNumber || $0.isWhitespace }), !TermFold.key(term).isEmpty
        else { return nil }
        return words.joined(separator: " ")
    }

    /// The span of the last dictation that most likely was a miss for `term`: as many words as the term, none of them
    /// common, not already the term, and either accepted by snap's fuzzy score at the screen threshold or sounding
    /// alike (same first letter, Metaphone keys at least `phoneticMinimum` alike).
    static func alias(for term: String, in lastText: String, commonWords: CommonWords) -> String? {
        let termFold = TermFold.match(term)
        guard !termFold.isEmpty else { return nil }
        let count = term.split(whereSeparator: \.isWhitespace).count
        let tokens = lastText.split { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "\u{2019}" || $0 == "-") }
            .map(String.init)
        guard tokens.count >= count else { return nil }
        let termKey = StringSimilarity.metaphone(termFold)
        var best: (span: String, score: Double)?
        for start in 0...(tokens.count - count) {
            let words = Array(tokens[start..<(start + count)])
            let span = words.joined(separator: " ")
            let fold = TermFold.match(span)
            guard !fold.isEmpty, TermFold.key(span) != TermFold.key(term),
                !words.contains(where: commonWords.isCommon)
            else { continue }
            let fuzzy = SnapPass.fuzzyScore(fold, termFold)
            let phonetic =
                fold.first == termFold.first
                ? StringSimilarity.jaroWinkler(StringSimilarity.metaphone(fold), termKey) : 0
            guard fuzzy >= SnapPass.screenThreshold || phonetic >= phoneticMinimum else { continue }
            let score = max(fuzzy, phonetic)
            if score > best?.score ?? 0 { best = (span, score) }
        }
        return best?.span
    }
}
