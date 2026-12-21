/// What the raw transcript has where one of the prompt's words should be (add-word-calibration D5).
public enum HeardWord: Sendable, Equatable {
    /// The word itself: also split, joined, in another case or accent, spelled in letters, or with a possessive or
    /// plural ending.
    case right
    /// Something else, as the transcript writes it.
    case form(String)
    /// The word's letters, but not its symbols: "C" for "C++".
    case symbols(String)
    /// More words than snap can match.
    case tooLong(String)
    /// Nothing between the neighbors.
    case missing
    /// The transcript does not say clearly what stands there.
    case unclear
}

/// Finds what was heard for each of a prompt's words by matching the prompt's fixed words to the transcript
/// (add-word-calibration D5). Anything ambiguous is `unclear`, so nothing is learned from it.
public enum CalibrationAligner {
    /// Snap matches spans of up to three words, so a longer form could never be used.
    public static let maximumFormWords = 3
    /// A form shorter or longer than the word by more than this factor is not a mishearing of it.
    static let maximumLengthFactor = 3
    private static let fillers: Set<String> = ["um", "uh", "er", "erm", "hmm", "ahm", "ah", "euh", "eh", "ehm"]

    /// Small words a speaker or the model puts around a name ("this is Graphana"). Saved as part of a spelling, they
    /// would be deleted from later dictations.
    private static let functionWords: Set<String> = [
        "a", "about", "after", "also", "am", "an", "and", "are", "as", "at", "be", "but", "by", "can", "for", "from",
        "has", "have", "he", "her", "his", "i", "if", "im", "in", "is", "it", "its", "me", "my", "no", "not", "now",
        "of", "oh", "ok", "okay", "on", "or", "our", "please", "she", "so", "that", "thats", "the", "their", "then",
        "there", "they", "this", "to", "was", "we", "well", "were", "will", "with", "yes", "you", "your",
    ]

    private struct Token {
        let range: Range<String.Index>
        /// With and without a possessive ending.
        let text: String
        let base: String
        let key: String
        let baseKey: String
        /// Its symbols, such as the "++" of "C++" or the "&" after "Johnson" in "Johnson & Johnson", and the token
        /// with them.
        let marks: String
        let marked: String

        init(_ token: SnapToken, in source: String) {
            range = token.range
            text = String(source[token.range])
            base = String(source[token.base])
            key = TermFold.key(text)
            baseKey = TermFold.key(base)
            var after = source[range.upperBound...].prefix(while: CalibrationRules.isMark)
            if after.isEmpty {
                // Symbols standing alone belong to the word before them; "@halo" keeps its own.
                let alone = source[range.upperBound...].drop(while: \.isWhitespace).prefix(
                    while: CalibrationRules.isMark)
                if source[alone.endIndex...].first?.isWhitespace ?? true { after = alone }
            }
            var before = source[..<range.lowerBound].reversed().prefix(while: CalibrationRules.isMark).count
            let start = source.index(range.lowerBound, offsetBy: -before)
            // Symbols between two tokens ("AT&T") belong to the first one.
            if start > source.startIndex, source[source.index(before: start)].isLetter { before = 0 }
            let first = source.index(range.lowerBound, offsetBy: -before)
            marks = String(source[first..<range.lowerBound] + after)
            marked = String(source[first..<after.endIndex])
        }
    }

    /// One answer per word of `prompt.words`, in order.
    public static func heard(_ prompt: CalibrationPrompt, transcript: String) -> [HeardWord] {
        let heard = tokens(transcript)
        let (fixed, slots) = parts(prompt)
        guard !fixed.isEmpty else {
            guard slots.count == 1 else { return slots.map { _ in .unclear } }
            return [read(heard[...], word: slots[0].word, sentence: [])]
        }
        let places = anchors(fixed, heard.map(\.key))
        guard places.compactMap(\.self).count * 2 >= fixed.count else { return slots.map { _ in .unclear } }
        return slots.map { slot in
            guard slot.index > 0, slot.index < fixed.count, let before = places[slot.index - 1],
                let after = places[slot.index], before < after
            else { return .unclear }
            return read(heard[(before + 1)..<after], word: slot.word, sentence: Set(fixed))
        }
    }

    /// The text that stands where each of the prompt's words should be, up to the nearest fixed words found on both
    /// sides, so a word elsewhere in the sentence is not taken for it. Empty when this is not the prompt's sentence.
    static func places(_ prompt: CalibrationPrompt, in text: String) -> [Substring] {
        let heard = tokens(text)
        let (fixed, slots) = parts(prompt)
        guard !fixed.isEmpty else { return slots.map { _ in text[...] } }
        let places = anchors(fixed, heard.map(\.key))
        guard places.compactMap(\.self).count * 2 >= fixed.count else { return slots.map { _ in "" } }
        return slots.map { slot in
            let before = places[..<slot.index].compactMap(\.self).last
            let after = places[slot.index...].compactMap(\.self).first
            let start = before.map { heard[$0].range.upperBound } ?? text.startIndex
            let end = after.map { heard[$0].range.lowerBound } ?? text.endIndex
            return start < end ? text[start..<end] : ""
        }
    }

    /// The prompt's fixed words, and each of its own words with the number of fixed words before it.
    private static func parts(_ prompt: CalibrationPrompt) -> (fixed: [String], slots: [(word: String, index: Int)]) {
        var fixed: [String] = []
        var slots: [(word: String, index: Int)] = []
        for piece in prompt.pieces {
            switch piece {
            case .text(let text): fixed += tokens(text).map(\.key)
            case .word(let word): slots.append((word, fixed.count))
            }
        }
        return (fixed, slots)
    }

    // MARK: One slot

    private static func read(_ slot: ArraySlice<Token>, word: String, sentence: Set<String>) -> HeardWord {
        var said = Array(slot)
        guard !said.isEmpty else { return .missing }
        let term = TermFold.key(word)
        guard !term.isEmpty else { return .unclear }
        if isWord(said, term) { return itself(said, word) }
        for times in [3, 2] where said.count >= times && said.count.isMultiple(of: times) {
            let size = said.count / times
            let first = said[0..<size].map(\.baseKey)
            let repeats = stride(from: size, to: said.count, by: size).allSatisfy {
                said[$0..<($0 + size)].map(\.baseKey) == first
            }
            if repeats {
                said = Array(said[(said.count - size)...])
                break
            }
        }
        if isWord(said, term) { return itself(said, word) }
        // The word with something else next to it ("Cameron camron") says nothing clear.
        for start in said.indices {
            for end in start..<said.count where isWord(Array(said[start...end]), term) { return .unclear }
        }
        guard !fillers.contains(said[0].key), !fillers.contains(said[said.count - 1].key) else { return .unclear }
        guard let form = trimmed(said, term, sentence: sentence) else { return .unclear }
        said = form
        let key = said.map(\.baseKey).joined()
        guard !key.isEmpty, key.count <= term.count * maximumLengthFactor, term.count <= key.count * maximumLengthFactor
        else { return .unclear }
        let text = (said.dropLast().map(\.text) + [said[said.count - 1].base]).joined(separator: " ")
        return wordCount(said) <= maximumFormWords ? .form(text) : .tooLong(text)
    }

    /// Right when the symbols are there too.
    private static func itself(_ said: [Token], _ word: String) -> HeardWord {
        said.map(\.marks).joined() == CalibrationRules.marks(word)
            ? .right : .symbols(said.map(\.marked).joined(separator: " "))
    }

    /// The form without the function words and sentence words around it ("this is Graphana", "Graphana and"). A word
    /// that brings the form closer to the term is part of what was heard: it stays when the term has it there too ("the
    /// ranis" for Theranos), and otherwise nothing is clear (nil).
    private static func trimmed(_ said: [Token], _ term: String, sentence: Set<String>) -> [Token]? {
        func isSmall(_ token: Token) -> Bool { functionWords.contains(token.key) || sentence.contains(token.key) }
        var form = said[...]
        for leading in [true, false] {
            let small = (leading ? Array(form) : form.reversed()).prefix(while: isSmall).count
            let rests = (0...min(small, form.count - 1)).map { leading ? form.dropFirst($0) : form.dropLast($0) }
            // The closest rest; of equal ones the shortest.
            form = rests.reversed().max { closeness($0, term) < closeness($1, term) } ?? form
            guard form.count > 1, let edge = leading ? form.first : form.last, isSmall(edge) else { continue }
            guard leading ? term.hasPrefix(edge.key) : term.hasSuffix(edge.key) else { return nil }
        }
        return form.count == 1 && said.count > 1 && isSmall(form[form.startIndex]) ? nil : Array(form)
    }

    /// How alike the two are in spelling and in sound.
    private static func closeness(_ said: ArraySlice<Token>, _ term: String) -> Double {
        let key = said.map(\.baseKey).joined()
        return StringSimilarity.levenshteinRatio(key, term)
            + StringSimilarity.jaroWinkler(StringSimilarity.metaphone(key), StringSimilarity.metaphone(term))
    }

    private static func isWord(_ said: [Token], _ term: String) -> Bool {
        let start = said.dropLast().map(\.key).joined()
        let whole = [start + said[said.count - 1].key, start + said[said.count - 1].baseKey]
        return whole.contains { $0 == term || $0 == term + "s" || $0 == term + "es" }
    }

    /// Words as snap counts them: spelled letters in a row are one word.
    private static func wordCount(_ said: [Token]) -> Int {
        var count = 0
        var inLetters = false
        for token in said {
            let letter = token.text.count == 1 && token.text.first?.isLetter == true
            if !(letter && inLetters) { count += 1 }
            inLetters = letter
        }
        return count
    }

    // MARK: Fixed words

    /// For each fixed word, its place in the transcript when every longest matching puts it there, else nil.
    private static func anchors(_ fixed: [String], _ heard: [String]) -> [Int?] {
        let (n, m) = (fixed.count, heard.count)
        var before = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        var after = before
        for i in 0..<n {
            for j in 0..<m {
                before[i + 1][j + 1] =
                    fixed[i] == heard[j] ? before[i][j] + 1 : max(before[i][j + 1], before[i + 1][j])
            }
        }
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                after[i][j] = fixed[i] == heard[j] ? after[i + 1][j + 1] + 1 : max(after[i + 1][j], after[i][j + 1])
            }
        }
        let longest = before[n][m]
        return fixed.indices.map { i in
            // A longest matching that skips this word makes its place uncertain.
            if (0...m).contains(where: { before[i][$0] + after[i + 1][$0] == longest }) { return nil }
            let places = heard.indices.filter {
                fixed[i] == heard[$0] && before[i][$0] + 1 + after[i + 1][$0 + 1] == longest
            }
            return places.count == 1 ? places[0] : nil
        }
    }

    private static func tokens(_ text: String) -> [Token] {
        SnapTokenizer.tokens(text, mergingLetters: false).map { Token($0, in: text) }
    }
}
