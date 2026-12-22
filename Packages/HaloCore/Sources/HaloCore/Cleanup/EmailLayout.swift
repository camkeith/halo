import Foundation

/// Puts an email's greeting and sign-off on their own lines (add-writing-styles-and-languages D5). It runs after both
/// cleanup routes, because the rules route, which every email over 40 words takes, does no layout and the model's
/// layout of a shorter one was never measured.
///
/// It adds line breaks and at most one comma, and drops the period after a signed name. It never changes, adds or
/// removes a word, and it returns its input whenever it is not certain. English only: the phrases were checked for
/// English alone.
public enum EmailLayout {
    /// One word of the text with its place in it.
    struct Word {
        var core: String
        var trail: String
        var start: String.Index
        var end: String.Index

        var isCapitalized: Bool { core.first?.isUppercase == true }
        var endsSentence: Bool { trail.contains { ".!?\u{2026}".contains($0) } }
        var endsClause: Bool { trail.contains(",") }
    }

    /// Greeting phrases, lowercased, longest first so "good morning" wins over nothing.
    static let greetings: [[String]] = [
        ["good", "morning"], ["good", "afternoon"], ["good", "evening"],
        ["hi"], ["hello"], ["hey"], ["dear"],
    ]
    /// Sign-off phrases, lowercased.
    static let signOffs: [[String]] = [
        ["kind", "regards"], ["best", "regards"], ["best"], ["thanks"], ["regards"], ["sincerely"], ["cheers"],
    ]
    /// Sign-offs that stand without a signed name. "Thanks" and "Best" are left out: "Thanks." and "Best practices
    /// are the point." belong to the body (D5).
    static let standaloneSignOffs: Set<String> = ["kind regards", "best regards", "regards", "sincerely", "cheers"]
    /// How many words a greeting may name.
    static let nameLimit = 4

    /// Lays out `text` for an email.
    ///
    /// - Parameters:
    ///   - caretBefore: the text before the caret from the one context read, nil when none was read. A greeting is
    ///     laid out only at the start of a field.
    ///   - caretAfter: the text after the caret. A sign-off is laid out only when nothing but whitespace follows on
    ///     the caret's line.
    public static func apply(
        _ text: String, language: DictationLanguage, caretBefore: String? = nil, caretAfter: String? = nil
    ) -> String {
        guard language == .en, !text.isEmpty else { return text }
        let words = split(text)
        guard words.count >= 2 else { return text }
        let greeting = (caretBefore?.allSatisfy(\.isWhitespace) ?? true) ? greeting(in: words) : nil
        let signOff =
            (caretAfter.map(StyleFinisher.endsTheLine) ?? true)
            ? signOff(in: words, after: greeting?.lastWord ?? -1, greeted: greeting?.names ?? []) : nil
        guard greeting != nil || signOff != nil else { return text }
        // The body must keep at least one word of its own.
        let bodyStart = greeting.map { $0.lastWord + 1 } ?? 0
        let bodyEnd = signOff.map { $0.firstWord - 1 } ?? words.count - 1
        guard bodyStart <= bodyEnd else { return text }
        var result = ""
        if let greeting {
            result += text[text.startIndex..<words[greeting.lastWord].end]
            if greeting.addsComma { result = String(result.dropLast(words[greeting.lastWord].trail.count)) + "," }
            result += "\n\n"
        }
        result += text[words[bodyStart].start..<words[bodyEnd].end].trimmingCharacters(in: .whitespacesAndNewlines)
        if let signOff {
            result += "\n\n" + signOff.phrase
            if !signOff.names.isEmpty { result += "\n" + signOff.names.joined(separator: " ") }
        } else {
            result += text[words[bodyEnd].end...]
        }
        return result
    }

    // MARK: Greeting

    struct Greeting {
        /// The index of the last word of the greeting.
        var lastWord: Int
        /// The names it greets, so a sign-off does not read one of them as a signature.
        var names: [String]
        /// The greeting ends on a period or on a body word, so Halo writes the comma it is missing.
        var addsComma: Bool
    }

    /// The greeting at the very start of `words`, or nil when the start is body text.
    static func greeting(in words: [Word]) -> Greeting? {
        guard let phrase = match(greetings, in: words, at: 0) else { return nil }
        let first = words[0]
        // "Hello, can you send it": the phrase itself carries the comma.
        if words[phrase - 1].endsClause { return Greeting(lastWord: phrase - 1, names: [], addsComma: false) }
        if words[phrase - 1].endsSentence {
            // "Hi." on its own is not a greeting Halo lays out.
            return phrase < words.count && first.trail == "." ? Greeting(lastWord: 0, names: [], addsComma: true) : nil
        }
        var names: [String] = []
        var index = phrase
        while index < words.count, names.count <= nameLimit {
            let word = words[index]
            if word.endsClause {
                guard word.isCapitalized || names.isEmpty else { return nil }
                return Greeting(lastWord: index, names: names + [word.core], addsComma: false)
            }
            if word.endsSentence {
                guard word.isCapitalized, word.trail == "." || word.trail == "!" else { return nil }
                return Greeting(
                    lastWord: index, names: names + [word.core], addsComma: word.trail == ".")
            }
            guard word.isCapitalized else { return nil }
            // A capitalized word whose follower is lowercase starts the body; one followed by another capital is a
            // name. All capitals to the end is a text Halo leaves alone.
            guard index + 1 < words.count else { return nil }
            if !words[index + 1].isCapitalized && !words[index + 1].endsSentence {
                return index == phrase && names.isEmpty
                    ? Greeting(lastWord: phrase - 1, names: [], addsComma: true)
                    : Greeting(lastWord: index - 1, names: names, addsComma: true)
            }
            names.append(word.core)
            index += 1
        }
        return nil
    }

    // MARK: Sign-off

    struct SignOff {
        /// The index of the first word of the sign-off.
        var firstWord: Int
        /// The phrase as it goes on its own line, with the comma a signed name needs.
        var phrase: String
        /// The signed name, without the period the speech engine put after it.
        var names: [String]
    }

    /// The sign-off at the very end of `words`, or nil when the end is body text. `after` is the greeting's last word,
    /// so a one-line text is not read as both.
    static func signOff(in words: [Word], after: Int, greeted: [String]) -> SignOff? {
        // At most three signed names, so the phrase starts within the last five words.
        for start in max(after + 1, words.count - 5)..<words.count {
            guard start > 0, let phrase = match(signOffs, in: words, at: start) else { continue }
            guard words[start - 1].endsSentence else { continue }
            let names = words[phrase...]
            guard names.count <= 3, names.allSatisfy({ $0.isCapitalized && ($0.trail.isEmpty || $0.trail == ".") })
            else { continue }
            guard names.dropLast().allSatisfy({ $0.trail.isEmpty }) else { continue }
            let phraseWords = words[start..<phrase]
            let text = phraseWords.map(\.core).joined(separator: " ")
            if names.isEmpty {
                guard Self.standaloneSignOffs.contains(text.lowercased()) else { continue }
                guard phraseWords.last?.trail.isEmpty == true || phraseWords.last?.trail == "." else { continue }
                return SignOff(firstWord: start, phrase: text, names: [])
            }
            // "Thanks, Jon." in an email that greets Jon is the body thanking Jon, not a signature.
            let folded = names.map { $0.core.lowercased() }
            guard !greeted.contains(where: { folded.contains($0.lowercased()) }) else { continue }
            guard phraseWords.last?.trail.isEmpty == true || phraseWords.last?.trail == "," else { continue }
            return SignOff(firstWord: start, phrase: text + ",", names: names.map(\.core))
        }
        return nil
    }

    // MARK: Words

    /// `text` as whitespace-separated words with their places; punctuation stays with its word.
    static func split(_ text: String) -> [Word] {
        var words: [Word] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard !text[index].isWhitespace else {
                index = text.index(after: index)
                continue
            }
            var end = index
            while end < text.endIndex, !text[end].isWhitespace { end = text.index(after: end) }
            let piece = String(text[index..<end])
            let parts = CleanupToken.strip(piece)
            words.append(Word(core: parts.core, trail: parts.trail, start: index, end: end))
            index = end
        }
        return words
    }

    /// The index just past a phrase of `phrases` that starts at `index`, or nil. A phrase word may not carry
    /// punctuation of its own, apart from the last one.
    static func match(_ phrases: [[String]], in words: [Word], at index: Int) -> Int? {
        for phrase in phrases {
            guard index + phrase.count <= words.count else { continue }
            let piece = words[index..<(index + phrase.count)]
            guard piece.enumerated().allSatisfy({ $0.element.core.lowercased() == phrase[$0.offset] }) else { continue }
            guard piece.dropLast().allSatisfy({ $0.trail.isEmpty }) else { continue }
            return index + phrase.count
        }
        return nil
    }
}
