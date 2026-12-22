import Foundation

/// Puts an email's greeting and sign-off on their own lines (add-writing-styles-and-languages D5). It runs after both
/// cleanup routes, because the rules route, which every email over 40 words takes, does no layout and the model's
/// layout of a shorter one was never measured.
///
/// It adds line breaks and at most one comma after the greeting and the sign-off, drops the period after a signed
/// name, and starts the body as the style starts a sentence. It never changes, adds or removes a word, it keeps a line
/// break that is already there, and it returns its input whenever it is not certain. English only: the phrases were
/// checked for English alone.
public enum EmailLayout {
    /// One word of the text with its place in it.
    struct Word {
        var core: String
        var lead: String
        var trail: String
        var start: String.Index
        var end: String.Index

        var lower: String { core.lowercased() }

        /// A capitalized word of letters, hyphens and apostrophes that opens no sentence of its own: a name. A day or
        /// a month names nobody.
        var isName: Bool {
            lead.isEmpty && core.first?.isUppercase == true
                && core.allSatisfy { $0.isLetter || $0 == "-" || $0 == "'" || $0 == "\u{2019}" }
                && !EmailLayout.isCommon(lower) && !EmailLayout.groups.contains(lower)
                && !EmailLayout.calendar.contains(lower)
        }

        var isGroup: Bool { lead.isEmpty && EmailLayout.groups.contains(lower) }
        var isTitle: Bool { lead.isEmpty && EmailLayout.titles.contains(lower) && core.first?.isUppercase == true }
        /// The word joins two names.
        var connects: Bool { ["and", "&"].contains(core) }
        var endsSentence: Bool { trail.contains { ".!?\u{2026}".contains($0) } }

        /// A capitalized common word ("I", "Can", "The"): where a body starts when the engine wrote no comma.
        var startsBody: Bool {
            lead.isEmpty && core.first?.isUppercase == true && EmailLayout.isCommon(lower)
        }
    }

    /// Greeting phrases, lowercased.
    static let greetings: [[String]] = [
        ["good", "morning"], ["good", "afternoon"], ["good", "evening"],
        ["hi"], ["hello"], ["hey"], ["dear"],
    ]
    /// Whom a greeting may name besides people, lowercased. "Thanks, everyone" thanks them; it signs nothing.
    static let groups: Set<String> = [
        "all", "team", "everyone", "everybody", "folks", "there", "both", "friends", "colleagues",
    ]
    /// Days and months, lowercased, which always have a capital. The months that are also first names are apart.
    static let calendar: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "january", "february", "march",
        "july", "september", "october", "november", "december",
    ]
    static let monthNames: Set<String> = ["april", "may", "june", "august"]
    /// Titles whose period belongs to them.
    static let titles: Set<String> = ["dr", "mr", "mrs", "ms", "prof", "professor"]
    /// Sign-off phrases, lowercased, the longer ones first so "Best wishes" is not read as "Best" and a name.
    static let signOffs: [[String]] = [
        ["kind", "regards"], ["best", "regards"], ["best", "wishes"], ["best"], ["thanks"], ["regards"],
        ["sincerely"], ["cheers"],
    ]
    /// Sign-offs that stand without a signed name. "Thanks" and "Best" are left out: "Thanks." and "Best practices
    /// are the point." belong to the body (D5).
    static let standaloneSignOffs: Set<String> = [
        "kind regards", "best regards", "best wishes", "regards", "sincerely", "cheers",
    ]
    /// How many words may follow a greeting phrase, and how many names a signature has.
    static let greetingLimit = 4
    static let signatureLimit = 3

    /// A word that often starts an English sentence and is never a name, as the casing pass knows them, and "I".
    static func isCommon(_ lower: String) -> Bool {
        let word = lower.replacingOccurrences(of: "\u{2019}", with: "'")
        return word == "i" || word.hasPrefix("i'") || CasingPass.english.contains(word)
    }

    /// Lays out `text` for an email.
    ///
    /// - Parameters:
    ///   - caretBefore: the text before the caret from the one context read, nil when none was read. A greeting is
    ///     laid out only at the start of a field.
    ///   - caretAfter: the text after the caret. A sign-off is laid out only when nothing but whitespace follows on
    ///     the caret's line.
    ///   - lowercase: the style starts sentences in lowercase, so the body does too; otherwise it starts with a
    ///     capital.
    ///   - protected: the `TermFold.key` of every glossary word, which keeps its case.
    public static func apply(
        _ text: String, language: DictationLanguage, caretBefore: String? = nil, caretAfter: String? = nil,
        lowercase: Bool = false, protected: Set<String> = []
    ) -> String {
        guard language == .en, !text.isEmpty else { return text }
        let words = split(text)
        guard words.count >= 2 else { return text }
        let greeting = (caretBefore?.allSatisfy(\.isWhitespace) ?? true) ? greeting(in: words, of: text) : nil
        let signOff =
            (caretAfter.map(StyleFinisher.endsTheLine) ?? true)
            ? signOff(
                in: words, of: text, after: greeting?.lastWord ?? -1,
                greeted: greeting?.names ?? greetedNames(in: words)) : nil
        // The body must keep at least one word of its own.
        let bodyStart = greeting.map { $0.lastWord + 1 } ?? 0
        let bodyEnd = signOff.map { $0.firstWord - 1 } ?? words.count - 1
        guard greeting != nil || signOff != nil, bodyStart <= bodyEnd else { return text }

        var result = String(text[..<words[0].start])
        var body = String(text[words[bodyStart].start..<words[bodyEnd].end])
        if let greeting {
            let last = words[greeting.lastWord]
            let gap = String(text[last.end..<words[bodyStart].start])
            if gap.contains(where: \.isNewline) {
                result = String(text[..<words[bodyStart].start])
            } else {
                result = String(text[..<last.end])
                if greeting.needsComma { result = String(result.dropLast(last.trail.count)) + "," }
                result += "\n\n"
                if !lowercase { body = capitalized(body) }
            }
            if lowercase { body = CleanupRules.lowercaseSentenceStarts(body, protected: protected) }
        }
        result += body
        if let signOff {
            let first = words[signOff.firstWord]
            result += separator(text[words[bodyEnd].end..<first.start], otherwise: "\n\n")
            let phraseEnd = words[signOff.lastPhraseWord]
            // The phrase without its own mark, then the comma a signed name needs.
            result += text[first.start..<phraseEnd.end].dropLast(phraseEnd.trail.count)
            if signOff.lastPhraseWord < words.count - 1 {
                let name = words[signOff.lastPhraseWord + 1]
                result += "," + separator(text[phraseEnd.end..<name.start], otherwise: "\n")
                let last = words[words.count - 1]
                result += text[name.start..<last.end].dropLast(last.trail.count)
            }
        }
        return result + text[words[words.count - 1].end...]
    }

    /// The `TermFold.key` of each signed name at the end of an English email. A name on its own line starts no sentence,
    /// so lowercase sentence starts leave it alone.
    public static func signedNames(in text: String, language: DictationLanguage) -> Set<String> {
        guard language == .en else { return [] }
        let words = split(text)
        guard let signOff = signOff(in: words, of: text, after: -1, greeted: []) else { return [] }
        return Set(words[(signOff.lastPhraseWord + 1)...].map { TermFold.key($0.core) })
    }

    /// The whitespace that is there when it already breaks the line, else `otherwise`.
    private static func separator(_ gap: Substring, otherwise: String) -> String {
        gap.contains(where: \.isNewline) ? String(gap) : otherwise
    }

    /// The body with a capital at its first word, unless that word has a case of its own ("iPhone", a web address).
    private static func capitalized(_ body: String) -> String {
        CasingPass.firstLetter(body, before: "", language: .en, style: .standard)
    }

    // MARK: Greeting

    struct Greeting {
        /// The index of the last word of the greeting.
        var lastWord: Int
        /// The names it greets, lowercased, so a sign-off does not read one of them as a signature.
        var names: [String]
        /// The greeting has a period or no mark at all, so Halo writes its comma.
        var needsComma: Bool
    }

    /// The greeting at the very start of `words`, or nil when the start is body text or Halo cannot tell where the
    /// greeting ends. A name followed by a lowercase word ("Hi Jon can you") is such a case: nothing says whether the
    /// next word is part of the name.
    static func greeting(in words: [Word], of text: String) -> Greeting? {
        guard let phrase = match(greetings, in: words, at: 0) else { return nil }
        // "Hi, Jon, the deck": the engine also writes a comma after the greeting word, and the name that follows still
        // belongs to the greeting. "Hi, Slack is down" looks the same up to there, so then only the name's own mark or
        // a line break ends the greeting.
        let commaFirst = words[phrase - 1].trail == ","
        var names: [String] = []
        for index in (phrase - 1)..<min(phrase + greetingLimit, words.count - 1) {
            let word = words[index]
            let next = words[index + 1]
            let inPhrase = index < phrase
            if !inPhrase {
                let connects = !names.isEmpty && word.connects
                guard word.isName || word.isGroup || word.isTitle || connects else { return nil }
                if connects {
                    guard word.trail.isEmpty else { return nil }
                    continue
                }
                names.append(word.lower)
                // "Dear Dr. Smith": the title's period ends nothing.
                if word.isTitle, word.trail.isEmpty || word.trail == "." { continue }
                // A single letter with a period is an initial, and more of the name may follow.
                if word.core.count == 1, word.trail == "." { return nil }
            }
            let newLine = breaksLine(after: index, in: words, of: text)
            switch word.trail {
            case ",":
                if inPhrase, !newLine, next.isName || next.isGroup, !namesWriter(at: index + 1, in: words) { continue }
                if !inPhrase, !newLine, listGoesOn(after: index, commaFirst: commaFirst, in: words, of: text) {
                    return nil
                }
                return Greeting(lastWord: index, names: names, needsComma: false)
            case ".", "!":
                // "Good morning. Jon and Cameron, the deck": nothing says whether they still belong to the greeting.
                if inPhrase, !newLine, endOfNames(from: index + 1, in: words, of: text) != nil { return nil }
                return Greeting(lastWord: index, names: names, needsComma: word.trail == ".")
            case "":
                // "Hi May I ask" and "Hi Will I see you" may be a question as well as a name.
                let asks = !inPhrase && next.lower == "i" && ["may", "will"].contains(word.lower)
                if newLine || (!commaFirst && next.startsBody && !next.isGroup && !asks) {
                    return Greeting(lastWord: index, names: names, needsComma: true)
                }
            default: return nil
            }
        }
        return nil
    }

    /// Whether the name at `index`, which has a comma, may be one of a list whose end Halo cannot see: the people
    /// greeted ("Hi Jon, Cameron, the deck") or, after "Hi,", what the sentence is about ("Hi, Slack, Zoom and Teams
    /// are down").
    private static func listGoesOn(after index: Int, commaFirst: Bool, in words: [Word], of text: String) -> Bool {
        let joined = words[index + 1].connects
        let start = index + (joined ? 2 : 1)
        guard start < words.count else { return false }
        if commaFirst, monthNames.contains(words[index].lower), calendar.contains(words[start].lower) { return true }
        if commaFirst || joined { return words[start].isName && !namesWriter(at: start, in: words) }
        return endOfNames(from: start, in: words, of: text) == ","
    }

    /// What ends the run of names, titles and groups at `start`: its mark, "\n" for a line break or the end of the
    /// text, or "" for a capitalized common word that starts the body. Nil when there is no name, or when the sentence
    /// goes on after it ("Jon and Cameron sent it", "Jon and I").
    private static func endOfNames(from start: Int, in words: [Word], of text: String) -> String? {
        for index in start..<words.count {
            let word = words[index]
            guard word.isName || word.isGroup || word.isTitle || (index > start && word.connects) else { return nil }
            let titled = word.isTitle && word.trail == "."
            if !word.trail.isEmpty, !titled { return word.trail }
            if index == words.count - 1 || breaksLine(after: index, in: words, of: text) { return "\n" }
            let next = words[index + 1]
            // "I" has a capital wherever it stands, so it does not show that a sentence starts.
            if next.startsBody, CasingPass.english.contains(next.lower) { return "" }
        }
        return nil
    }

    /// Whether the names at `start` are the writer's own ("Cameron here.").
    private static func namesWriter(at start: Int, in words: [Word]) -> Bool {
        let rest = words[start...].drop { $0.isName && $0.trail.isEmpty }
        guard rest.startIndex > start, let word = rest.first else { return false }
        return word.lower == "here" && !word.trail.isEmpty
    }

    private static func breaksLine(after index: Int, in words: [Word], of text: String) -> Bool {
        text[words[index].end..<words[index + 1].start].contains(where: \.isNewline)
    }

    /// The names right after a greeting phrase whose end Halo cannot see ("Hi Jon can you"): it is still Jon whom the
    /// email greets, so "Thanks, Jon." is no signature.
    static func greetedNames(in words: [Word]) -> [String] {
        guard let phrase = match(greetings, in: words, at: 0), !namesWriter(at: phrase, in: words) else { return [] }
        return words[phrase...].prefix(greetingLimit).prefix { $0.isName || $0.connects }.map(\.lower)
    }

    // MARK: Sign-off

    struct SignOff {
        /// The index of the first word of the sign-off.
        var firstWord: Int
        /// The index of the phrase's last word; the signed names follow it to the end of the text.
        var lastPhraseWord: Int
    }

    /// The sign-off at the very end of `words`, or nil when the end is body text. `after` is the greeting's last word,
    /// so a one-line text is not read as both.
    static func signOff(in words: [Word], of text: String, after: Int, greeted: [String]) -> SignOff? {
        for start in max(after + 1, words.count - signatureLimit - 2)..<words.count {
            guard start > 0, words[start].lead.isEmpty, let phrase = match(signOffs, in: words, at: start) else {
                continue
            }
            // It follows a finished sentence or stands on a line of its own.
            guard
                words[start - 1].endsSentence
                    || text[words[start - 1].end..<words[start].start].contains(where: \.isNewline)
            else { continue }
            let mark = words[phrase - 1].trail
            let names = words[phrase...]
            if names.isEmpty {
                let name = words[start..<phrase].map(\.lower).joined(separator: " ")
                guard standaloneSignOffs.contains(name), mark.isEmpty || mark == "." else { continue }
                return SignOff(firstWord: start, lastPhraseWord: phrase - 1)
            }
            guard mark.isEmpty || mark == ",", names.count <= signatureLimit, names.allSatisfy(\.isName),
                names.dropLast().allSatisfy({ $0.trail.isEmpty }),
                names.last?.trail.isEmpty == true || names.last?.trail == "."
            else { continue }
            // "Thanks, Jon." in an email that greets Jon is the body thanking Jon, not a signature.
            guard !names.contains(where: { greeted.contains($0.lower) }) else { continue }
            return SignOff(firstWord: start, lastPhraseWord: phrase - 1)
        }
        return nil
    }

    // MARK: Words

    /// `text` as whitespace-separated words with their places; punctuation stays with its word.
    static func split(_ text: String) -> [Word] {
        text.split(whereSeparator: \.isWhitespace).map { piece in
            let parts = CleanupToken.strip(String(piece))
            return Word(
                core: parts.core, lead: parts.lead, trail: parts.trail, start: piece.startIndex, end: piece.endIndex)
        }
    }

    /// The index just past a phrase of `phrases` that starts at `index`, or nil. A phrase word may not carry
    /// punctuation of its own, apart from the last one.
    static func match(_ phrases: [[String]], in words: [Word], at index: Int) -> Int? {
        for phrase in phrases where index + phrase.count <= words.count {
            let piece = words[index..<(index + phrase.count)]
            guard piece.map(\.lower) == phrase, piece.dropLast().allSatisfy({ $0.trail.isEmpty }),
                piece.allSatisfy(\.lead.isEmpty)
            else { continue }
            return index + phrase.count
        }
        return nil
    }
}
