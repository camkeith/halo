import Foundation

/// The rules a short title must pass before Halo shows it (add-notes-ai D14). A title holds only the item's own
/// words: every word in it stands in the item, except a few that only connect the others. Nothing here reads the
/// model's confidence, and nothing here is logged: the caller logs the problem's code and never the title.
///
/// The counts are two to seven words and at most 48 characters. A script that writes without spaces (Chinese,
/// Japanese, Thai) is held to the 48 characters only, because its words cannot be counted by splitting.
public enum ItemTitleCheck {
    /// Why a title was refused. These raw values are the codes the log line carries.
    public enum Problem: String, Hashable, Sendable, CaseIterable {
        /// Nothing but space, or nothing left after cleaning.
        case empty
        case tooFewWords
        case tooManyWords
        case tooLong
        case multipleLines
        /// A heading, list, emphasis or link mark: a title is plain prose.
        case markdown
        /// An invisible mark that reorders the letters around it.
        case hiddenCharacter
        case quoted
        case trailingPunctuation
        /// One of the titles that say nothing about the item.
        case generic
        /// Every word in it carries no meaning ("Team meeting discussion").
        case noContentWord
        /// A word, name or number that the item does not hold.
        case notInSource
        /// A sentence of the item holds every content word, and says the opposite.
        case opposed
    }

    public static let minimumWords = 2
    public static let maximumWords = 7
    public static let maximumCharacters = 48

    /// Titles that tell one item from another not at all.
    static let genericTitles: Set<String> = [
        "meeting notes", "summary", "untitled", "conversation", "dictation",
    ]

    /// Marks that make a title read as Markdown rather than prose.
    private static let markdownMarks: Set<Character> = ["#", "*", "`", "[", "]", "|", "~"]
    /// Words a title may hold though the item does not: they join the others and change nothing about them. A name can
    /// be as short or as common as a word like these ("Jo", "Will", "May"), so any other word must have been said.
    static let connecting: Set<String> = [
        "a", "about", "an", "and", "are", "as", "at", "because", "by", "do", "for", "from", "get", "getting", "going",
        "how", "in", "into", "is", "it", "its", "my", "of", "on", "or", "our", "s", "that", "the", "these", "this",
        "those", "to", "what", "when", "where", "which", "who", "why", "with", "yet", "your",
    ]

    private static let quoteMarks: Set<Character> = ["\"", "\u{201C}", "\u{201D}", "\u{00AB}", "\u{00BB}"]

    /// What the model wrote, as it would be stored: one leading label, wrapping quotes, surrounding space and one
    /// trailing stop taken off. A model habitually wraps a title in quotes or ends it with a full stop; neither
    /// changes a word, so both are taken off instead of refusing the title.
    public static func clean(_ title: String) -> String {
        var text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        for label in ["Title:", "title:", "TITLE:"] where text.hasPrefix(label) {
            text = String(text.dropFirst(label.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        while let first = text.first, let last = text.last, text.count > 1,
            (quoteMarks.contains(first) && quoteMarks.contains(last))
                || (first == "\u{2018}" && last == "\u{2019}") || (first == "'" && last == "'")
        {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        while let last = text.last, last == "." || last == "\u{3002}" {
            text = String(text.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    /// Nil when the title may be shown. Pass the output of `clean`; a line break inside it still refuses the title,
    /// because two lines are two sentences and not a title.
    public static func check(_ title: String, source: String) -> Problem? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return .empty }
        guard !title.contains(where: \.isNewline) else { return .multipleLines }
        guard !title.contains(where: markdownMarks.contains), !opensAList(title) else { return .markdown }
        guard !title.unicodeScalars.contains(where: \.properties.isBidiControl) else { return .hiddenCharacter }
        guard !title.contains(where: quoteMarks.contains) else { return .quoted }
        guard let last = title.last, !".!?;:,\u{3002}".contains(last) else { return .trailingPunctuation }
        guard title.count <= maximumCharacters else { return .tooLong }
        if let problem = countWords(title) { return problem }
        guard !genericTitles.contains(MeetingSummaryWords.plain(title).trimmingCharacters(in: .punctuationCharacters))
        else { return .generic }
        let content = MeetingSummaryWords.content(title)
        guard !content.isEmpty else { return .noContentWord }
        let said = Set(words(source))
        // A capitalized word inside the title is a name, whatever else it could be.
        let free = connecting.subtracting(MeetingSummaryWords.names(title))
        guard words(title, except: free).allSatisfy(said.contains) else { return .notInSource }
        guard agreesWithItsSentences(title, content: content, source: source) else { return .opposed }
        return nil
    }

    /// The words of a text as the check compares them: by their root, and numbers as digits.
    private static func words(_ text: String, except free: Set<String> = []) -> [String] {
        MeetingSummaryWords.withNumbers(MeetingSummaryWords.tokens(text)).filter { !free.contains($0) }
            .map { $0.allSatisfy(\.isNumber) ? $0 : MeetingSummaryWords.root($0) }
    }

    /// "- Call", "+ Call", "1. Call": the marks of a list item. The other Markdown marks are refused anywhere.
    private static func opensAList(_ title: String) -> Bool {
        title.prefixMatch(of: /(?:[-+\u{2022}]|\d{1,3}[.)])\s/) != nil
    }

    /// Two to seven words, except in a script that writes without spaces: there a title is one run of characters, so
    /// only the 48 characters apply.
    private static func countWords(_ title: String) -> Problem? {
        let words = title.split(whereSeparator: \.isWhitespace)
        if words.count < minimumWords, unspaced(title) { return nil }
        if words.count < minimumWords { return .tooFewWords }
        if words.count > maximumWords { return .tooManyWords }
        return nil
    }

    /// The title's letters are mostly from a script that writes without spaces.
    private static func unspaced(_ title: String) -> Bool {
        let letters = title.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard !letters.isEmpty else { return false }
        let unspaced = letters.filter {
            switch $0.value {
            case 0x0E00...0x0E7F, 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF: true
            default: false
            }
        }
        return unspaced.count * 2 > letters.count
    }

    /// A title whose content words all stand in one sentence of the item must agree with that sentence about whether
    /// the thing is to be done: "Order the blue tiles" is wrong for "we should not order the blue tiles". People change
    /// their minds as they speak, so it must agree with every such sentence.
    private static func agreesWithItsSentences(_ title: String, content: Set<String>, source: String) -> Bool {
        let opposed = isOpposed(title)
        var agrees = true
        source.enumerateSubstrings(in: source.startIndex..., options: .bySentences) { part, _, _, stop in
            guard let part, content.isSubset(of: MeetingSummaryWords.content(part)), isOpposed(part) != opposed
            else { return }
            agrees = false
            stop = true
        }
        return agrees
    }

    /// The shared list has no bare "no", which denies a thing ("no dentist appointment") but also answers ("No, Friday
    /// is bad", "no I need to") and limits ("no later than Friday", "no rush").
    private static func isOpposed(_ text: String) -> Bool {
        MeetingSummaryWords.isOpposed(text)
            || MeetingSummaryWords.plain(text).contains(
                /\bno (?!(?:doubt|hurry|i|it|later|less|matter|problem|rush|that|the|this|wait|we|worries|you)\b)\p{L}/)
    }
}
