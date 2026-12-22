import Foundation

/// The last style step of a dictation (add-writing-styles-and-languages D4): lowercase sentence starts when the kind
/// asks for them, then the final period. Pure: it reads nothing, logs nothing and never changes, adds or removes a
/// word.
public enum StyleFinisher {
    /// Short words that end in a period and would lose their meaning without it. Ordinary words that are also
    /// abbreviations ("no", "max", "co") are left out: at the end of a message they are the word. A name's initial
    /// ("Cameron K.") and letters with periods between them ("U.S.", "p.m.") are caught by their shape instead.
    static let abbreviations: Set<String> = [
        "etc", "vs", "approx", "dr", "mr", "mrs", "ms", "prof", "inc", "ltd", "jr", "sr", "dept",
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
        let words = body.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !endsOnAbbreviation(words[...]) else { return false }
        if let after, !endsTheLine(after) { return false }
        // A list whose items end in periods keeps the last one, so its items stay alike.
        let lines = body.split(whereSeparator: \.isNewline).suffix(2)
        if lines.count == 2, lines.allSatisfy(isListItem), lines.first?.last == "." { return false }
        if finalPeriod == .never { return true }
        // `longer`: only a one-sentence message on one line.
        return !body.contains(where: \.isNewline)
            && !words.indices.dropLast().contains { endsSentence(words[$0], after: words[..<$0]) }
    }

    /// A line that starts with a bullet or a number, as the cleanup model writes lists.
    private static func isListItem(_ line: Substring) -> Bool {
        guard let marker = line.split(whereSeparator: \.isWhitespace).first else { return false }
        return ["-", "*", "\u{2022}"].contains(marker)
            || (marker.count > 1 && marker.last == "." && marker.dropLast().allSatisfy(\.isNumber))
    }

    /// Whether a word inside the text ends a sentence: it carries a mark that ends one, and that mark is not an
    /// abbreviation's own period ("Dr. Smith").
    static func endsSentence(_ word: String, after previous: ArraySlice<String>) -> Bool {
        let trail = CleanupToken.strip(word).trail
        guard trail.contains(where: { ".!?\u{2026}".contains($0) }) else { return false }
        return trail != "." || !endsOnAbbreviation(previous + [String(word.dropLast())])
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

    /// Whether the period after the last of `words` belongs to that word: a known abbreviation, letters with periods
    /// between them, or a name's initial. "I" and a letter after a lowercase word ("plan B") are words.
    static func endsOnAbbreviation(_ words: ArraySlice<String>) -> Bool {
        guard let last = words.last else { return false }
        let core = CleanupToken.strip(last).core
        if abbreviations.contains(core.lowercased()) { return true }
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count > 1 { return parts.allSatisfy { $0.count == 1 && $0.first?.isLetter == true } }
        guard core.count == 1, core != "I", core.first?.isUppercase == true, let previous = words.dropLast().last
        else { return false }
        return CleanupToken.strip(previous).core.first?.isUppercase == true
    }
}
