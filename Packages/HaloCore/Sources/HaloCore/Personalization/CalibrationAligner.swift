/// What the raw transcript has where one of the prompt's words should be (add-word-calibration D5).
public enum HeardWord: Sendable, Equatable {
    /// The word itself: also split, joined, in another case or accent, spelled in letters, or with a possessive or
    /// plural ending.
    case right
    /// Something else, as the transcript writes it.
    case form(String)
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

    private struct Token {
        /// With and without a possessive ending.
        let text: String
        let base: String
        let key: String
        let baseKey: String

        init(_ token: SnapToken, in source: String) {
            text = String(source[token.range])
            base = String(source[token.base])
            key = TermFold.key(text)
            baseKey = TermFold.key(base)
        }
    }

    /// One answer per word of `prompt.words`, in order.
    public static func heard(_ prompt: CalibrationPrompt, transcript: String) -> [HeardWord] {
        let heard = tokens(transcript)
        var fixed: [String] = []
        /// Each word with the number of fixed words before it.
        var slots: [(word: String, index: Int)] = []
        for piece in prompt.pieces {
            switch piece {
            case .text(let text): fixed += tokens(text).map(\.key)
            case .word(let word): slots.append((word, fixed.count))
            }
        }
        guard !fixed.isEmpty else {
            guard slots.count == 1 else { return slots.map { _ in .unclear } }
            return [read(heard[...], word: slots[0].word)]
        }
        let places = anchors(fixed, heard.map(\.key))
        guard places.compactMap(\.self).count * 2 >= fixed.count else { return slots.map { _ in .unclear } }
        return slots.map { slot in
            guard slot.index > 0, slot.index < fixed.count, let before = places[slot.index - 1],
                let after = places[slot.index], before < after
            else { return .unclear }
            return read(heard[(before + 1)..<after], word: slot.word)
        }
    }

    // MARK: One slot

    private static func read(_ slot: ArraySlice<Token>, word: String) -> HeardWord {
        var said = Array(slot)
        guard !said.isEmpty else { return .missing }
        let term = TermFold.key(word)
        guard !term.isEmpty else { return .unclear }
        if isWord(said, term) { return .right }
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
        if isWord(said, term) { return .right }
        // The word with something else next to it ("Priya pria") says nothing clear.
        for start in said.indices {
            for end in start..<said.count where isWord(Array(said[start...end]), term) { return .unclear }
        }
        guard wordCount(said) <= maximumFormWords, !fillers.contains(said[0].key) else { return .unclear }
        let key = said.map(\.baseKey).joined()
        guard !key.isEmpty, key.count <= term.count * maximumLengthFactor, term.count <= key.count * maximumLengthFactor
        else { return .unclear }
        return .form((said.dropLast().map(\.text) + [said[said.count - 1].base]).joined(separator: " "))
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
