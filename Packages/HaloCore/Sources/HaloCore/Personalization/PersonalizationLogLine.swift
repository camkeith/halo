/// Every personalization log line, built from counts and codes only (add-personalization D18). Callers log the
/// returned string; no builder takes a term, alias, snippet, screen name, field text or replacement, or a length.
public enum PersonalizationLogLine {
    public enum BoostSkipReason: String, Sendable, CaseIterable {
        /// The vocabulary was not ready when the transcript was finished.
        case late
        /// The boosting model was not loaded.
        case notReady
        /// The dictation language is not English.
        case language
    }

    /// A store operation of the app's personalization that failed.
    public enum Operation: String, Sendable, CaseIterable {
        case rebuild, use, learn, undo, edit, style
    }

    /// The service built a boosting session.
    public static func boostReady(terms: Int, milliseconds: Int) -> String {
        "boost ready terms=\(terms) ms=\(milliseconds)"
    }

    /// The service rescored a transcript.
    public static func boostResult(replacements: Int, milliseconds: Int) -> String {
        "boost result replacements=\(replacements) ms=\(milliseconds)"
    }

    public static func boostSkipped(_ reason: BoostSkipReason) -> String {
        "boost skipped reason=\(reason.rawValue)"
    }

    /// The app rebuilt its glossary from the store.
    public static func rebuild(entries: Int, aliases: Int, milliseconds: Int) -> String {
        "personalization rebuild entries=\(entries) aliases=\(aliases) ms=\(milliseconds)"
    }

    public static func learned(pairs: Int) -> String {
        "personalization learned pairs=\(pairs)"
    }

    public static func imported(added: Int, skipped: Int) -> String {
        "personalization import added=\(added) skipped=\(skipped)"
    }

    /// How one take of "Teach Halo your words" ended (add-word-calibration D12).
    public enum CalibrationTake: String, Sendable, CaseIterable {
        case heard, silent, clipped, failed, interrupted, cancelled, checkedRight, checkedWrong
    }

    public static func calibrationTake(_ take: CalibrationTake, words: Int) -> String {
        "calibration take result=\(take.rawValue) words=\(words)"
    }

    /// A save: words asked for, spellings chosen, and how many of those are common words.
    public static func calibrationSaved(words: Int, spellings: Int, common: Int) -> String {
        "calibration saved words=\(words) spellings=\(spellings) common=\(common)"
    }

    /// Signs of writing style stored from one dictation (add-writing-styles-and-languages D12).
    public static func styleSigns(added: Int) -> String {
        "style signs added=\(added)"
    }

    /// The style in use for a kind changed because of a habit.
    public static func styleHabit(_ kind: WritingKind, _ sign: StyleSign) -> String {
        "style habit kind=\(kind.rawValue) trait=\(sign.trait.rawValue) value=\(sign.value.rawValue)"
    }

    /// `reason` is a code (a `StoreError` case name or `other`), never a message that could carry text.
    public static func failed(_ operation: Operation, reason: String) -> String {
        "personalization \(operation.rawValue) failed reason=\(reason)"
    }

    /// The personalization fields appended to the `dictation done` line.
    public static func doneFields(
        boosted: Int, ctcHits: Int, snapHits: Int, snippets: Int, snippetFallback: Bool, contextRead: Bool,
        learnRead: Bool
    ) -> String {
        "boosted=\(boosted) ctcHits=\(ctcHits) snapHits=\(snapHits) snippets=\(snippets)"
            + " snippetFallback=\(snippetFallback ? 1 : 0) axReads=\(contextRead ? 1 : 0) learnRead=\(learnRead ? 1 : 0)"
    }
}
