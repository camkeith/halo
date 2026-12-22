import Foundation

/// The output guard (add-dictation-cleanup D4): the cleanup report's section 3.2 checks, run on the model's output
/// after the dash pass, against the raw transcript. It knows nothing about individual cases.
public enum CleanupGuard {
    /// Phrases that mean the speaker corrected themselves, so a lost identifier or a short output can be intended.
    static let correctionCues = [
        "no wait", "actually", "i mean", "scratch that", "make that", "never mind", "sorry", "instead", "rather",
    ]

    static let markdownEscapes = ["\\_", "\\*", "\\@", "\\#", "\\`"]

    /// Contractions and colloquial forms, apostrophes removed, and the words they stand for.
    static let expansions: [String: [String]] = [
        "im": ["i", "am"], "ive": ["i", "have"], "ill": ["i", "will"], "id": ["i", "would"],
        "youre": ["you", "are"], "youve": ["you", "have"], "youll": ["you", "will"], "youd": ["you", "would"],
        "hes": ["he", "is"], "shes": ["she", "is"], "its": ["it", "is"], "were": ["we", "are"],
        "weve": ["we", "have"], "well": ["we", "will"], "wed": ["we", "would"], "theyre": ["they", "are"],
        "theyve": ["they", "have"], "theyll": ["they", "will"], "theyd": ["they", "would"],
        "thats": ["that", "is"], "whats": ["what", "is"], "wheres": ["where", "is"], "whos": ["who", "is"],
        "theres": ["there", "is"], "heres": ["here", "is"], "lets": ["let", "us"], "dont": ["do", "not"],
        "doesnt": ["does", "not"], "didnt": ["did", "not"], "isnt": ["is", "not"], "arent": ["are", "not"],
        "wasnt": ["was", "not"], "werent": ["were", "not"], "havent": ["have", "not"], "hasnt": ["has", "not"],
        "hadnt": ["had", "not"], "wont": ["will", "not"], "wouldnt": ["would", "not"], "cant": ["can", "not"],
        "cannot": ["can", "not"], "couldnt": ["could", "not"], "shouldnt": ["should", "not"],
        "mustnt": ["must", "not"], "gonna": ["going", "to"], "wanna": ["want", "to"], "gotta": ["got", "to"],
        "kinda": ["kind", "of"], "sorta": ["sort", "of"], "lemme": ["let", "me"], "gimme": ["give", "me"],
        "okay": ["ok"], "ok": ["okay"],
    ]

    /// No `nt`: a negated contraction must keep its `not`, so "didn't" never meets "did" (review finding 1).
    static let suffixes = ["s", "es", "ed", "ing"]
    static let numberLetters: Set<String> = ["", "am", "pm", "st", "nd", "rd", "th"]

    /// The first check that trips, in D4 order, or nil when the output may be used.
    public static func check(input: String, output: String) -> CleanupGuardTrip? {
        let inputWords = words(input)
        let outputWords = words(output)
        let cue = hasCorrectionCue(inputWords)

        if outputWords.isEmpty {
            let filler = CleanupLanguageRules.english
            return inputWords.contains { !filler.isFiller($0) } ? .emptyOutput : nil
        }
        if markdownEscapes.contains(where: { output.contains($0) && !input.contains($0) }) { return .markdownEscape }
        if !cue {
            for token in input.split(whereSeparator: \.isWhitespace) {
                let core = CleanupToken.strip(String(token)).core
                if CleanupToken.isIdentifier(core), !output.contains(core) { return .lostIdentifier }
            }
        }
        let license = License(inputWords: inputWords, input: input)
        for token in tokens(output) where !license.allows(token) { return .novelWord }
        let prepassed = CleanupRules.apply(input, language: .en, terminal: false)
        let prepassedWords = words(prepassed)
        let inputCount = count(prepassed) - (cue ? restated(prepassedWords) : 0)
        let ratio = inputCount == 0 ? .infinity : Double(count(output)) / Double(inputCount)
        if ratio < (cue ? 0.45 : 0.7) || ratio > 1.35 { return .lengthRatio }
        let vocabulary = Vocabulary(outputWords: outputWords, output: output)
        if !cue, prepassedWords.contains(where: { !isRemovable($0) && !vocabulary.has($0) }) { return .lostWord }
        if cue, cueSpans(outputWords).count < cueSpans(prepassedWords).count,
            prepassedWords.allSatisfy({ cueWords.contains($0) || isFiller($0) || vocabulary.has($0) })
        {
            return .unappliedCorrection
        }
        return nil
    }

    static let cuePhrases = correctionCues.map { $0.split(separator: " ").map(String.init) }
    static let cueWords = Set(cuePhrases.joined())

    /// Words a faithful cleanup may drop without a correction cue: the joins and units a written number replaces.
    /// Fillers, spelled numbers and single letters (a spelled name or "p m") are removable too.
    static let numberFormWords: Set<String> = ["and", "dollar", "dollars", "cent", "cents", "percent", "point"]

    static func isFiller(_ word: String) -> Bool { CleanupLanguageRules.english.isFiller(word) }

    static func isRemovable(_ word: String) -> Bool {
        isFiller(word) || SpokenNumbers.isNumberWord(word) || numberFormWords.contains(word)
            || (word.count == 1 && word.allSatisfy(\.isLetter))
    }

    /// The positions of the correction cues in `words`, left to right, without overlaps.
    static func cueSpans(_ words: [String]) -> [Range<Int>] {
        var spans: [Range<Int>] = []
        var index = 0
        while index < words.count {
            if let phrase = cuePhrases.first(where: { words[index...].starts(with: $0) }) {
                spans.append(index..<index + phrase.count)
                index += phrase.count
            } else {
                index += 1
            }
        }
        return spans
    }

    /// Words before a cue that the speaker says again after it ("send it to mark I mean send it to cameron" restates
    /// "send it to"): a correct correction drops one copy, so the length ratio does not count them. Spelled numbers
    /// and single letters are left out, because `count` already merges their runs.
    static func restated(_ words: [String]) -> Int {
        let spans = cueSpans(words)
        var total = 0
        for (index, span) in spans.enumerated() {
            let start = index == 0 ? 0 : spans[index - 1].upperBound
            let end = index + 1 < spans.count ? spans[index + 1].lowerBound : words.count
            var after = words[span.upperBound..<end].filter(countsAlone)
            for word in words[start..<span.lowerBound] where countsAlone(word) {
                if let match = after.firstIndex(of: word) {
                    after.remove(at: match)
                    total += 1
                }
            }
        }
        return total
    }

    static func countsAlone(_ word: String) -> Bool {
        !SpokenNumbers.isNumberWord(word)
            && !(word.count == 1 && word.allSatisfy(\.isLetter) && word != "a" && word != "i")
    }

    /// What the output still says, for the lost-word and unapplied-correction checks.
    struct Vocabulary {
        var words: Set<String>
        var stems: Set<String>
        var numbers: Set<Int>

        init(outputWords: [String], output: String) {
            var words = Set(outputWords)
            for word in outputWords {
                words.formUnion(word.split { "@._-/:".contains($0) }.map(String.init))
                words.formUnion(CleanupGuard.expansions[word] ?? [])
            }
            self.words = words
            stems = Set(words.flatMap(CleanupGuard.stems))
            numbers = SpokenNumbers.values(in: output)
        }

        /// Whether the output keeps an input word: the word, its parts, its expansion, a shared stem, or for a
        /// spelled number its value.
        func has(_ word: String) -> Bool {
            if words.contains(word) { return true }
            let parts = word.split { "@._-/".contains($0) }
            if parts.count > 1 { return parts.allSatisfy { has(String($0)) } }
            if SpokenNumbers.isNumberWord(word), !SpokenNumbers.values(in: word).isDisjoint(with: numbers) {
                return true
            }
            if let expansion = CleanupGuard.expansions[word], expansion.allSatisfy(words.contains) { return true }
            return !Set(CleanupGuard.stems(word)).isDisjoint(with: stems)
        }
    }

    /// Whitespace-separated tokens without the list markers that start a line (`-`, `*`, `1.`).
    static func tokens(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).flatMap { line in
            let tokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard let first = tokens.first, isListMarker(first) else { return tokens }
            return Array(tokens.dropFirst())
        }
    }

    static func isListMarker(_ token: String) -> Bool {
        if ["-", "*", "\u{2022}"].contains(token) { return true }
        guard let last = token.last, last == "." || last == ")" else { return false }
        let number = token.dropLast()
        return !number.isEmpty && number.allSatisfy(\.isNumber)
    }

    /// Words lowercased, surrounding punctuation and apostrophes removed; empty words dropped.
    static func words(_ text: String) -> [String] {
        tokens(text).map(normalize).filter { !$0.isEmpty }
    }

    static func normalize(_ word: String) -> String {
        CleanupToken.strip(word).core.lowercased().filter { $0 != "'" && $0 != "\u{2019}" }
    }

    static func hasCorrectionCue(_ words: [String]) -> Bool {
        let joined = " " + words.joined(separator: " ") + " "
        return correctionCues.contains { joined.contains(" \($0) ") }
    }

    /// Words for the length ratio: a spelled-number run and a run of single letters each count once.
    static func count(_ text: String) -> Int {
        var total = 0
        var previous: String?
        for word in words(text) {
            let number = SpokenNumbers.isNumberWord(word) || (word == "and" && previous == "number")
            let letter = word.count == 1 && word.allSatisfy(\.isLetter) && word != "a" && word != "i"
            let kind = number ? "number" : letter ? "letter" : "word"
            if kind == "word" || kind != previous { total += 1 }
            previous = kind
        }
        return total
    }

    /// What the input allows the output to say.
    struct License {
        var words: Set<String>
        var stems: Set<String>
        var numbers: Set<Int>

        init(inputWords: [String], input: String) {
            var words = Set(inputWords)
            for word in inputWords { words.formUnion(CleanupGuard.expansions[word] ?? []) }
            var run = ""
            for word in inputWords + [""] {
                if word.count == 1, word.allSatisfy(\.isLetter) {
                    run += word
                    continue
                }
                let letters = Array(run)
                for start in letters.indices {
                    for end in letters.indices where end > start { words.insert(String(letters[start...end])) }
                }
                run = ""
            }
            self.words = words
            stems = Set(words.flatMap(CleanupGuard.stems))
            numbers = SpokenNumbers.values(in: input)
        }

        func allows(_ token: String) -> Bool {
            let word = CleanupGuard.normalize(token)
            if word.isEmpty { return true }
            return allowsWord(word)
        }

        private func allowsWord(_ word: String) -> Bool {
            if words.contains(word) { return true }
            let parts = word.split { "@._-/".contains($0) }
            if parts.count > 1 { return parts.allSatisfy { allowsWord(String($0)) } }
            if word.contains(where: \.isNumber) { return allowsNumber(word) }
            if !Set(CleanupGuard.stems(word)).isDisjoint(with: stems) { return true }
            if let expansion = CleanupGuard.expansions[word], expansion.allSatisfy(words.contains) { return true }
            return false
        }

        private func allowsNumber(_ word: String) -> Bool {
            let letters = String(word.filter(\.isLetter))
            guard CleanupGuard.numberLetters.contains(letters),
                word.allSatisfy({ $0.isLetter || $0.isNumber || "$,.:%".contains($0) })
            else { return false }
            return SpokenNumbers.digitValues(word).allSatisfy { numbers.contains($0) }
        }
    }

    /// The word and its bases without `s`, `es`, `ed` or `ing`, each also without a final `e` or a doubled
    /// final consonant, so "shipped" meets "ship" and "making" meets "make".
    static func stems(_ word: String) -> [String] {
        let bases =
            [word]
            + suffixes.compactMap { suffix in
                word.hasSuffix(suffix) && word.count > suffix.count + 1 ? String(word.dropLast(suffix.count)) : nil
            }
        return bases.flatMap { base -> [String] in
            var forms = [base]
            if base.hasSuffix("e"), base.count > 2 { forms.append(String(base.dropLast())) }
            let tail = Array(base.suffix(2))
            if tail.count == 2, tail[0] == tail[1], !"aeiou".contains(tail[0]) { forms.append(String(base.dropLast())) }
            return forms
        }
    }
}
