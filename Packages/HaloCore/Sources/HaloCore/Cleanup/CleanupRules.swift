import Foundation

/// The deterministic rule pass and the three small passes beside it (add-dictation-cleanup D3). Pure and fast; it runs
/// in the app before the model, as the model's fallback, and alone on the rules route.
public enum CleanupRules {
    /// D3 steps 1 to 6, each limited to the language's rule set: protected spans, filled pauses, immediate repeats,
    /// "scratch that", spoken punctuation (line commands stay words when `terminal`), and the whitespace tidy.
    public static func apply(_ text: String, language: DictationLanguage, terminal: Bool) -> String {
        let rules = CleanupLanguageRules.rules(for: language)
        var tokens = tokenize(text)
        if rules.coverage != .noSpace { protect(&tokens, rules: rules, assemble: true) }
        if rules.coverage == .full {
            removeFillers(&tokens, rules: rules)
            removeRepeats(&tokens, rules: rules)
            applyRetraction(&tokens, rules: rules)
            convertPunctuation(&tokens, rules: rules, terminal: terminal, linesOnly: false)
        } else if rules.coverage == .generic {
            removeRepeats(&tokens, rules: rules)
        }
        return join(tidy(tokens), noSpace: rules.coverage == .noSpace)
    }

    /// Only the language's "new line" and "new paragraph" phrases, with step 1's protection and the article guard;
    /// everything else is returned as it was. Unchanged when `terminal`. The `none` route runs this.
    public static func lineCommands(_ text: String, language: DictationLanguage, terminal: Bool) -> String {
        let rules = CleanupLanguageRules.rules(for: language)
        guard !terminal, rules.phrasesByFirstWord.values.contains(where: { $0.contains { $0.mark.isLine } }) else {
            return text
        }
        var tokens = tokenize(text)
        protect(&tokens, rules: rules, assemble: false)
        guard convertPunctuation(&tokens, rules: rules, terminal: false, linesOnly: true) else { return text }
        return join(tokens, noSpace: false)
    }

    /// Replaces an em dash (with any spaces around it) or a spaced en dash that `input` did not contain with ", ".
    public static func removeDashes(_ output: String, input: String) -> String {
        var result = output
        if !input.contains("\u{2014}") {
            result = result.replacing(#/\s*\u{2014}\s*/#, with: ", ")
        }
        if !input.contains("\u{2013}") {
            result = result.replacing(#/\s+\u{2013}\s+/#, with: ", ")
        }
        return result
    }

    /// For `veryCasual` only: lowercases a capital at each sentence start (never "I" or an I-contraction, an ALL-CAPS
    /// word, or a word with an inner capital or a digit) and strips one final `.`. Other styles return `text`.
    public static func finishStyle(_ text: String, style: CleanupStyle) -> String {
        finishStyleReport(text, style: style).text
    }

    /// `finishStyle` with the fact the pipeline passes on: whether it took the final period, which the next dictation
    /// repairs (add-writing-styles-and-languages D4).
    public static func finishStyleReport(
        _ text: String, style: CleanupStyle
    ) -> (text: String, droppedFinalPeriod: Bool) {
        guard style == .veryCasual else { return (text, false) }
        var characters = Array(lowercaseSentenceStarts(text))
        if characters.last == ".", characters.dropLast().last != "." {
            characters.removeLast()
            return (String(characters), true)
        }
        return (String(characters), false)
    }

    /// Lowercases a capital at each sentence start, leaving "I" and its contractions, an ALL-CAPS word, a word with an
    /// inner capital or a digit, and a `protected` glossary word (its `TermFold.key`, as `CasingPass` takes them) as
    /// they are. Very casual and a kind whose style asks for lowercase sentence starts both use it
    /// (add-writing-styles-and-languages D4).
    public static func lowercaseSentenceStarts(_ text: String, protected: Set<String> = []) -> String {
        var characters = Array(text)
        var atSentenceStart = true
        var index = 0
        while index < characters.count {
            if characters[index].isWhitespace {
                if characters[index].isNewline { atSentenceStart = true }
                index += 1
                continue
            }
            var end = index
            while end < characters.count, !characters[end].isWhitespace { end += 1 }
            let word = String(characters[index..<end])
            if atSentenceStart, let first = word.firstIndex(where: \.isLetter) {
                let position = index + word.distance(from: word.startIndex, to: first)
                if characters[position].isUppercase, !keepsCapital(word),
                    !protected.contains(TermFold.key(CleanupToken.strip(word).core))
                {
                    characters[position] = Character(characters[position].lowercased())
                }
            }
            let closed = word.reversed().drop { "\"'\u{201D}\u{2019})]".contains($0) }
            atSentenceStart = closed.first.map { ".!?\u{2026}".contains($0) } ?? false
            index = end
        }
        return String(characters)
    }

    private static func keepsCapital(_ word: String) -> Bool {
        let core = CleanupToken.strip(word).core
        if core == "I" || core.hasPrefix("I'") || core.hasPrefix("I\u{2019}") { return true }
        let letters = core.filter(\.isLetter)
        if letters.count >= 2, letters.allSatisfy(\.isUppercase) { return true }
        return core.dropFirst().contains(where: \.isUppercase) || core.contains(where: \.isNumber)
    }

    // MARK: Tokens

    static func tokenize(_ text: String) -> [CleanupToken] {
        var tokens: [CleanupToken] = []
        var current = ""
        for character in text {
            if character.isNewline {
                if !current.isEmpty { tokens.append(CleanupToken(current)) }
                current = ""
                tokens.append(CleanupToken("\n"))
            } else if character.isWhitespace {
                if !current.isEmpty { tokens.append(CleanupToken(current)) }
                current = ""
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { tokens.append(CleanupToken(current)) }
        return tokens
    }

    static func join(_ tokens: [CleanupToken], noSpace: Bool) -> String {
        var result = ""
        var previousIsBreak = true
        for token in tokens {
            if !previousIsBreak && !token.isBreak { result.append(" ") }
            result.append(token.text)
            previousIsBreak = token.isBreak
        }
        return noSpace ? removeCJKSpaces(result) : result
    }

    /// Step 6: a token of bare punctuation joins the word before it.
    private static func tidy(_ tokens: [CleanupToken]) -> [CleanupToken] {
        var result: [CleanupToken] = []
        for token in tokens {
            if !token.text.isEmpty, token.text.allSatisfy({ ",.;:!?".contains($0) }), let last = result.last,
                !last.isBreak
            {
                result[result.count - 1].setText(last.text + token.text)
            } else {
                result.append(token)
            }
        }
        return result
    }

    private static func removeCJKSpaces(_ text: String) -> String {
        let characters = Array(text)
        var result = ""
        for (index, character) in characters.enumerated() {
            if character == " ", index > 0, index + 1 < characters.count,
                CleanupToken.isCJK(characters[index - 1]) || CleanupToken.isCJK(characters[index + 1])
            {
                continue
            }
            result.append(character)
        }
        return result
    }

    // MARK: Step 1, protected spans

    /// Assembles spoken emails and URLs ending in a domain word into one frozen token (or, when `assemble` is false,
    /// only freezes the span's tokens), then freezes every identifier.
    static func protect(_ tokens: inout [CleanupToken], rules: CleanupLanguageRules, assemble: Bool) {
        var index = 2
        while index < tokens.count {
            guard let start = spanStart(tokens, domainIndex: index, rules: rules) else {
                index += 1
                continue
            }
            if assemble {
                var joined = ""
                for position in start...index {
                    let token = tokens[position]
                    if (position - start).isMultiple(of: 2) {
                        joined += position == index ? token.text : token.strippedCore
                    } else {
                        joined += separator(token.lower, rules: rules)
                    }
                }
                tokens.replaceSubrange(start...index, with: [CleanupToken(joined, frozen: true)])
                index = start + 1
            } else {
                for position in start...index { tokens[position].frozen = true }
                index += 1
            }
        }
        for position in tokens.indices where tokens[position].isIdentifier { tokens[position].frozen = true }
    }

    private static func spanStart(_ tokens: [CleanupToken], domainIndex: Int, rules: CleanupLanguageRules) -> Int? {
        let domain = tokens[domainIndex]
        guard domain.lead.isEmpty, CleanupLanguageRules.domainWords.contains(domain.lower) else { return nil }
        let dot = tokens[domainIndex - 1]
        guard dot.isPlain, rules.dotWords.contains(dot.lower) else { return nil }
        var start = domainIndex - 2
        guard isSpanWord(tokens[start], rules: rules) else { return nil }
        var seenAt = false
        while start >= 2 {
            let separatorToken = tokens[start - 1]
            let word = tokens[start - 2]
            guard separatorToken.isPlain, isSeparator(separatorToken.lower, rules: rules),
                isSpanWord(word, rules: rules)
            else { break }
            if rules.atWords.contains(separatorToken.lower) {
                if seenAt || rules.notLocalPart.contains(word.lower) { break }
                seenAt = true
            }
            start -= 2
        }
        return seenAt || rules.allowsBareDomain(domain.lower) ? start : nil
    }

    private static func isSeparator(_ word: String, rules: CleanupLanguageRules) -> Bool {
        rules.atWords.contains(word) || rules.dotWords.contains(word) || rules.underscoreWords.contains(word)
            || rules.dashWords.contains(word)
    }

    private static func separator(_ word: String, rules: CleanupLanguageRules) -> String {
        if rules.atWords.contains(word) { return "@" }
        if rules.dotWords.contains(word) { return "." }
        if rules.underscoreWords.contains(word) { return "_" }
        return "-"
    }

    private static func isSpanWord(_ token: CleanupToken, rules: CleanupLanguageRules) -> Bool {
        token.isPlain && !token.lower.isEmpty && !isSeparator(token.lower, rules: rules)
            && token.lower.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }

    // MARK: Steps 2 to 4

    private static func removeFillers(_ tokens: inout [CleanupToken], rules: CleanupLanguageRules) {
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            let next = index + 1 < tokens.count ? tokens[index + 1] : nil
            let conditional =
                rules.conditionalFillers.contains(token.lower)
                && (token.trail.contains(",") || next.map { !$0.frozen && rules.isFiller($0.lower) } == true)
            guard !token.frozen, token.lead.isEmpty, rules.isFiller(token.lower) || conditional else {
                index += 1
                continue
            }
            let ending = token.trail.filter { ".!?".contains($0) }
            if index > 0, !tokens[index - 1].isBreak {
                if !ending.isEmpty {
                    tokens[index - 1].endSentence(with: String(ending))
                } else if tokens[index - 1].text.last == ",", !startsSentence(tokens, at: index - 1) {
                    // "I was, um, thinking" reads "I was thinking"; an opening "So, uh, let's go" keeps its comma.
                    tokens[index - 1].endSentence(with: "", dropClauseMark: true)
                }
            }
            remove(&tokens, index..<index + 1)
        }
    }

    private static func startsSentence(_ tokens: [CleanupToken], at index: Int) -> Bool {
        index == 0 || tokens[index - 1].isBreak || tokens[index - 1].endsSentence
    }

    private static func removeRepeats(_ tokens: inout [CleanupToken], rules: CleanupLanguageRules) {
        var changed = true
        while changed {
            changed = false
            for length in stride(from: 3, through: 1, by: -1) {
                var index = 0
                while index + 2 * length <= tokens.count {
                    if isRepeat(tokens, at: index, length: length, rules: rules) {
                        remove(&tokens, index..<index + length)
                        changed = true
                    } else {
                        index += 1
                    }
                }
            }
        }
    }

    private static func isRepeat(
        _ tokens: [CleanupToken], at index: Int, length: Int, rules: CleanupLanguageRules
    ) -> Bool {
        if length == 1, rules.keepRepeats.contains(tokens[index].lower) { return false }
        for offset in 0..<length {
            let first = tokens[index + offset]
            let second = tokens[index + length + offset]
            guard first.lower == second.lower, first.isRepeatable, second.isRepeatable,
                !first.endsSentence
            else { return false }
            if offset < length - 1, second.endsSentence { return false }
        }
        return true
    }

    private static func applyRetraction(_ tokens: inout [CleanupToken], rules: CleanupLanguageRules) {
        let cue = rules.retraction
        guard !cue.isEmpty else { return }
        var index = 0
        while index + cue.count <= tokens.count {
            let words = tokens[index..<index + cue.count]
            let matches = zip(words, cue).allSatisfy { !$0.frozen && $0.lower == $1 }
            let inner = words.dropLast().allSatisfy { $0.trail.isEmpty }
            let after = index + cue.count < tokens.count ? tokens[index + cue.count].lower : nil
            guard matches, inner, after.map({ !rules.retractionExceptNext.contains($0) }) ?? true else {
                index += 1
                continue
            }
            var start = index
            if index > 0, !tokens[index - 1].isBreak {
                start = index - 1
                while start > 0, !tokens[start - 1].isBreak, !tokens[start - 1].endsClause { start -= 1 }
            }
            let cueEnding = tokens[index + cue.count - 1].trail.filter { ".!?".contains($0) }
            let atEnd = index + cue.count == tokens.count
            remove(&tokens, start..<index + cue.count)
            if atEnd, start > 0, !tokens[start - 1].isBreak {
                tokens[start - 1].endSentence(with: String(cueEnding), dropClauseMark: true)
            }
            index = start
        }
    }

    /// Removes `range`; when it started a sentence with a capital, the next word takes the capital.
    private static func remove(_ tokens: inout [CleanupToken], _ range: Range<Int>) {
        let first = tokens[range.lowerBound]
        let atSentenceStart =
            range.lowerBound == 0 || tokens[range.lowerBound - 1].isBreak || tokens[range.lowerBound - 1].endsSentence
        let capital = !first.frozen && first.strippedCore.first?.isUppercase == true
        tokens.removeSubrange(range)
        if atSentenceStart, capital, range.lowerBound < tokens.count {
            tokens[range.lowerBound].capitalize()
        }
    }

    // MARK: Step 5, spoken punctuation

    /// Converts the language's phrases in place; returns whether anything changed.
    @discardableResult
    private static func convertPunctuation(
        _ tokens: inout [CleanupToken], rules: CleanupLanguageRules, terminal: Bool, linesOnly: Bool
    ) -> Bool {
        var changed = false
        var index = 0
        while index < tokens.count {
            guard let phrase = phraseMatch(tokens, at: index, rules: rules, linesOnly: linesOnly),
                convertible(phrase, tokens: tokens, at: index, rules: rules, terminal: terminal)
            else {
                index += 1
                continue
            }
            let range = index..<index + phrase.words.count
            switch phrase.mark {
            case .newLine, .newParagraph:
                tokens.replaceSubrange(range, with: [CleanupToken(phrase.mark == .newLine ? "\n" : "\n\n")])
                index += 1
            case .punctuation(let mark, _, _):
                tokens[index - 1].attach(mark)
                tokens.removeSubrange(range)
                if ".!?".contains(mark), index < tokens.count { tokens[index].capitalize() }
            }
            changed = true
        }
        return changed
    }

    private static func phraseMatch(
        _ tokens: [CleanupToken], at index: Int, rules: CleanupLanguageRules, linesOnly: Bool
    ) -> CleanupLanguageRules.Phrase? {
        rules.phrasesByFirstWord[tokens[index].lower]?.first { phrase in
            guard !linesOnly || phrase.mark.isLine, index + phrase.words.count <= tokens.count else { return false }
            for (offset, word) in phrase.words.enumerated() {
                let token = tokens[index + offset]
                guard !token.frozen, token.lead.isEmpty, token.lower == word else { return false }
                if offset < phrase.words.count - 1, !token.trail.isEmpty { return false }
            }
            return true
        }
    }

    private static func convertible(
        _ phrase: CleanupLanguageRules.Phrase, tokens: [CleanupToken], at index: Int, rules: CleanupLanguageRules,
        terminal: Bool
    ) -> Bool {
        let previous = index > 0 ? tokens[index - 1] : nil
        if let previous, previous.trail.isEmpty, rules.articles.contains(previous.lower) { return false }
        let nextIndex = index + phrase.words.count
        let next = nextIndex < tokens.count ? tokens[nextIndex] : nil
        switch phrase.mark {
        case .newLine, .newParagraph:
            return !terminal
        case .punctuation(_, let clauseEnd, let comma):
            guard let previous, !previous.isBreak else { return false }
            if comma, isNumber(previous, rules: rules), let next, isNumber(next, rules: rules) { return false }
            if clauseEnd {
                guard let next else { return true }
                return !tokens[nextIndex - 1].trail.isEmpty || next.isBreak
                    || next.strippedCore.first?.isUppercase == true
                    || phraseMatch(tokens, at: nextIndex, rules: rules, linesOnly: false) != nil
            }
            return true
        }
    }

    private static func isNumber(_ token: CleanupToken, rules: CleanupLanguageRules) -> Bool {
        token.lower.first?.isNumber == true || rules.numberWords.contains(token.lower)
    }
}

/// One whitespace-separated word of the rule pass, with its punctuation kept on it.
struct CleanupToken: Sendable {
    private(set) var text: String
    var frozen: Bool
    /// The text without leading and trailing punctuation, original case.
    private(set) var strippedCore: String
    /// `strippedCore` lowercased, typographic apostrophes as `'`.
    private(set) var lower: String
    private(set) var lead: String
    private(set) var trail: String

    static let edgePunctuation: Set<Character> = [
        ".", ",", ";", ":", "!", "?", "\"", "'", "(", ")", "[", "]", "{", "}", "\u{201C}", "\u{201D}", "\u{2018}",
        "\u{2019}", "\u{AB}", "\u{BB}", "\u{BF}", "\u{A1}", "\u{2026}",
    ]

    init(_ text: String, frozen: Bool = false) {
        self.text = text
        self.frozen = frozen
        (lead, strippedCore, trail) = Self.strip(text)
        lower = strippedCore.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
    }

    static func strip(_ text: String) -> (lead: String, core: String, trail: String) {
        let characters = Array(text)
        var start = 0
        var end = characters.count
        while start < end, edgePunctuation.contains(characters[start]) { start += 1 }
        while end > start, edgePunctuation.contains(characters[end - 1]) { end -= 1 }
        return (String(characters[..<start]), String(characters[start..<end]), String(characters[end...]))
    }

    var isBreak: Bool { !text.isEmpty && text.allSatisfy(\.isNewline) }
    var isPlain: Bool { lead.isEmpty && trail.isEmpty && !isBreak }
    var endsSentence: Bool { trail.contains { ".!?\u{2026}".contains($0) } }
    var endsClause: Bool { trail.contains { ".!?,;:\u{2026}".contains($0) } }
    var isRepeatable: Bool {
        !frozen && !isBreak && !lower.isEmpty && lower.allSatisfy { $0.isLetter || $0 == "'" || $0 == "-" }
    }

    /// A digit, underscore, `@`, an inner capital (an uppercase letter after a lowercase one) or an inner dot.
    var isIdentifier: Bool { Self.isIdentifier(strippedCore) }

    static func isIdentifier(_ core: String) -> Bool {
        if core.contains(where: { $0.isNumber || $0 == "_" || $0 == "@" }) { return true }
        let characters = Array(core)
        for index in characters.indices.dropFirst() {
            if characters[index].isUppercase, characters[index - 1].isLowercase { return true }
            if characters[index] == ".", index + 1 < characters.count,
                characters[index - 1].isLetter || characters[index - 1].isNumber,
                characters[index + 1].isLetter || characters[index + 1].isNumber
            {
                return true
            }
        }
        return false
    }

    static func isCJK(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x3000...0x303F, 0x3040...0x30FF, 0x31F0...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
            0xFF00...0xFFEF:
            return true
        default:
            return false
        }
    }

    mutating func setText(_ value: String) {
        self = CleanupToken(value, frozen: frozen)
    }

    mutating func capitalize() {
        guard !frozen, !isBreak, let first = strippedCore.first, first.isLowercase else { return }
        setText(lead + first.uppercased() + String(strippedCore.dropFirst()) + trail)
    }

    /// Attaches a spoken mark, replacing a clause mark the word already had (and a period, unless it is frozen).
    mutating func attach(_ mark: String) {
        var value = text
        while let last = value.last, ",;:".contains(last) || (last == "." && !frozen) { value.removeLast() }
        setText(value + mark)
    }

    /// Ends the word with `ending` unless it already ends a sentence; `dropClauseMark` first removes `, ; :`.
    mutating func endSentence(with ending: String, dropClauseMark: Bool = false) {
        var value = text
        if dropClauseMark || !ending.isEmpty {
            while let last = value.last, ",;:".contains(last) { value.removeLast() }
        }
        if !ending.isEmpty, !CleanupToken(value).endsSentence { value += ending }
        setText(value)
    }
}
