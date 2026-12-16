/// Names read on screen at the start of a dictation, for that dictation's glossary only (add-personalization D9).
/// Never stored, never logged.
public enum ScreenNames {
    public static let maximumNames = 40
    /// Words per name: an author prefix or a run of capitalized words.
    static let maximumWords = 3
    static let lengthRange = 2...60

    /// The words whose common-word answers `extract` needs: every capitalized or inner-capital word without a digit.
    public static func candidates(windowTitle: String?, around: String?, thread: [String]) -> Set<String> {
        var words = Set<String>()
        for line in lines(windowTitle: windowTitle, around: around, thread: thread) {
            for word in nameWords(line) where word.nameLike { words.insert(word.text) }
        }
        return words
    }

    /// Names from the window title, then the thread lines, then the text around the caret: author prefixes
    /// ("Name:" at a line start, up to three words) and runs of up to three capitalized or inner-capital words, with
    /// common words trimmed from a run's ends. A name has no digit, is 2 to 60 characters long and has at least one
    /// word that is not common. At most `maximumNames`, without repeats by `TermFold.key`.
    public static func extract(
        windowTitle: String?, around: String?, thread: [String], commonWords: CommonWords
    ) -> [String] {
        var names: [String] = []
        var keys = Set<String>()
        func add(_ words: [String]) {
            guard !words.isEmpty, words.count <= maximumWords, words.contains(where: { !commonWords.isCommon($0) })
            else { return }
            let name = words.joined(separator: " ")
            let key = TermFold.key(name)
            guard lengthRange.contains(name.count), !key.isEmpty, keys.insert(key).inserted else { return }
            names.append(name)
        }
        for line in lines(windowTitle: windowTitle, around: around, thread: thread) {
            let words = nameWords(line)
            var run: [NameWord] = []
            func flush() {
                var trimmed = run[...]
                while let first = trimmed.first, commonWords.isCommon(first.text) { trimmed.removeFirst() }
                while let last = trimmed.last, commonWords.isCommon(last.text) { trimmed.removeLast() }
                add(trimmed.map(\.text))
                run = []
            }
            for word in words {
                if word.nameLike, run.isEmpty || word.joinedToPrevious {
                    run.append(word)
                } else {
                    if !run.isEmpty { flush() }
                    if word.nameLike { run.append(word) }
                }
                if word.endsAuthorPrefix, !run.isEmpty { flush() }
            }
            if !run.isEmpty { flush() }
            if names.count >= maximumNames { break }
        }
        return Array(names.prefix(maximumNames))
    }

    // MARK: Words

    private struct NameWord {
        /// The word without a trailing possessive.
        let text: String
        /// Capitalized or inner-capital, with no digit.
        let nameLike: Bool
        /// Only a single space separates it from the previous word.
        let joinedToPrevious: Bool
        /// A colon follows it, and it is among the first three words of the line (an author prefix "Name:").
        let endsAuthorPrefix: Bool
    }

    private static func lines(windowTitle: String?, around: String?, thread: [String]) -> [Substring] {
        var lines: [Substring] = []
        if let windowTitle { lines += windowTitle.split(whereSeparator: \.isNewline) }
        for item in thread { lines += item.split(whereSeparator: \.isNewline) }
        if let around { lines += around.split(whereSeparator: \.isNewline) }
        return lines
    }

    private static func nameWords(_ line: Substring) -> [NameWord] {
        let text = String(line)
        let tokens = SnapTokenizer.tokens(text, mergingLetters: false)
        var words: [NameWord] = []
        for (index, token) in tokens.enumerated() {
            let word = String(text[token.base])
            let capitalized = word.first?.isUppercase == true
            let innerCapital = word.dropFirst().contains(where: \.isUppercase)
            let joined = index > 0 && text[tokens[index - 1].range.upperBound..<token.range.lowerBound] == " "
            let colon = text[token.range.upperBound...].first == ":"
            words.append(
                NameWord(
                    text: word, nameLike: (capitalized || innerCapital) && !word.contains(where: \.isNumber),
                    joinedToPrevious: joined, endsAuthorPrefix: colon && index < maximumWords))
        }
        return words
    }
}
