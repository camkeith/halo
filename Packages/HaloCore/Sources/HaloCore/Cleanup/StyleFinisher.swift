import Foundation

/// The last style step of a dictation (add-writing-styles-and-languages D4): lowercase sentence starts when the kind
/// asks for them, then the final period. Pure: it reads nothing, logs nothing and never changes, adds or removes a
/// word.
public enum StyleFinisher {
    /// Short words that end in a period and would lose their meaning without it. A name's initial ("Cameron K.") and
    /// anything with an inner period ("U.S.") are caught by the shape test instead.
    static let abbreviations: Set<String> = [
        "etc", "vs", "approx", "dr", "mr", "mrs", "ms", "prof", "inc", "ltd", "co", "jr", "sr", "st", "no", "fig",
        "ave", "dept", "est", "min", "max", "al",
    ]

    /// Finishes `text` for `style`.
    ///
    /// - Parameters:
    ///   - after: the text after the caret from the one context read, nil when none was read. A period is kept when
    ///     anything but whitespace follows on the caret's own line, because then the period is not at the end of what
    ///     the reader sees.
    ///   - protected: the `TermFold.key` of every glossary word, as `CasingPass` takes them: such a word keeps its
    ///     case.
    /// - Returns: the finished text and whether a final period was dropped, which the next dictation repairs (D4).
    public static func finish(
        _ text: String, style: WritingStyle, after: String? = nil, protected: Set<String> = []
    ) -> (text: String, droppedFinalPeriod: Bool) {
        var result = text
        if style.lowercase { result = CleanupRules.lowercaseSentenceStarts(result, protected: protected) }
        guard drops(result, finalPeriod: style.finalPeriod, after: after) else { return (result, false) }
        return (String(result.dropLast()), true)
    }

    /// Whether the single final "." of `text` comes off (D4).
    static func drops(_ text: String, finalPeriod: FinalPeriod, after: String?) -> Bool {
        guard finalPeriod != .keep, text.hasSuffix(".") else { return false }
        let body = text.dropLast()
        // Never an ellipsis, and never a period the text does not actually end on.
        guard body.last != ".", body.contains(where: \.isLetter) else { return false }
        guard !isAbbreviation(lastWord(of: body)) else { return false }
        if let after, !endsTheLine(after) { return false }
        if finalPeriod == .never { return true }
        // `longer`: only a one-sentence message on one line.
        return !body.contains(where: \.isNewline) && !body.contains { ".!?\u{2026}".contains($0) }
    }

    /// Nothing but whitespace follows the caret before the next line break, so the dictation really is at the end of
    /// its line. The email layout asks the same question about its sign-off.
    public static func endsTheLine(_ after: String) -> Bool {
        for character in after {
            if character.isNewline { return true }
            if !character.isWhitespace { return false }
        }
        return true
    }

    /// The last whitespace-separated word of `body`, without the surrounding punctuation the token stripper knows.
    static func lastWord(of body: Substring) -> String {
        let word = body.split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
        return CleanupToken.strip(word).core
    }

    /// A word whose period belongs to it: a known abbreviation, a single initial, or a word with an inner period.
    static func isAbbreviation(_ word: String) -> Bool {
        guard !word.isEmpty else { return false }
        if word.contains(".") { return true }
        let letters = word.filter(\.isLetter)
        if letters.count == 1, word.count == 1 { return true }
        return abbreviations.contains(word.lowercased())
    }
}
