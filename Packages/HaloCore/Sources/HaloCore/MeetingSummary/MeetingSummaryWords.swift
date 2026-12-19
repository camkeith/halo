import Foundation

/// The words that carry a line's meaning, folded so that "Budgets" in a summary finds "budget" in the transcript.
enum MeetingSummaryWords {
    private static let functionWords: Set<String> = [
        "about", "after", "again", "all", "also", "and", "any", "are", "around", "because", "been", "before", "being",
        "both", "but", "can", "could", "did", "does", "doing", "done", "down", "each", "for", "from", "get", "gets",
        "getting", "going", "gonna", "got", "had", "has", "have", "having", "her", "here", "him", "his", "how", "into",
        "its", "just", "like", "may", "might", "more", "most", "much", "must", "need", "needs", "not", "now", "off",
        "one", "only", "other", "our", "out", "over", "own", "same", "shall", "she", "should", "some", "such", "than",
        "that", "the", "their", "them", "then", "there", "these", "they", "this", "those", "through", "under", "until",
        "very", "was", "way", "were", "what", "when", "where", "which", "while", "who", "why", "will", "with", "within",
        "would", "yet", "you", "your",
        // Words a summary adds about the meeting itself.
        "agreed", "agree", "confirm", "confirmed", "decided", "decide", "discuss", "discussed", "discussion", "ensure",
        "everyone", "mentioned", "meeting", "noted", "others", "participant", "participants", "someone", "speaker",
        "speakers", "team",
    ]
    private static let numbers: [String: String] = [
        "zero": "0", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7",
        "eight": "8", "nine": "9", "ten": "10", "eleven": "11", "twelve": "12", "thirteen": "13", "fourteen": "14",
        "fifteen": "15", "sixteen": "16", "seventeen": "17", "eighteen": "18", "nineteen": "19", "twenty": "20",
        "thirty": "30", "forty": "40", "fifty": "50", "sixty": "60", "seventy": "70", "eighty": "80", "ninety": "90",
        "first": "1", "second": "2", "third": "3",
    ]

    /// Lowercased words without accents, in order. Chinese, Japanese and Thai text has no spaces: it yields pairs of
    /// characters instead.
    static func tokens(_ text: String) -> [String] {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        var result: [String] = []
        for word in folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            if word.unicodeScalars.contains(where: isUnspaced) {
                let characters = Array(word)
                if characters.count == 1 { result.append(String(word)) }
                for index in characters.indices.dropLast() { result.append(String(characters[index...(index + 1)])) }
            } else {
                result.append(String(word))
            }
        }
        return result
    }

    private static func isUnspaced(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0E00...0x0E7F, 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF: true
        default: false
        }
    }

    /// The stems of the words that carry meaning. Numbers are compared as digits.
    static func content(_ text: String) -> Set<String> {
        Set(tokens(text).compactMap(stem))
    }

    static func stem(_ word: String) -> String? {
        if let digits = numbers[word] { return digits }
        if word.allSatisfy(\.isNumber) { return word }
        guard word.count > 2 || word.unicodeScalars.contains(where: isUnspaced), !functionWords.contains(word)
        else { return nil }
        for suffix in ["ations", "ation", "ings", "ing", "ies", "ied", "ers", "ed", "es", "er", "s", "e", "y"]
        where word.hasSuffix(suffix) && word.count - suffix.count >= 3 {
            let root = String(word.dropLast(suffix.count))
            // "planning" and "plan" meet at "plan".
            if root.count > 3, let last = root.last, root.dropLast().last == last { return String(root.dropLast()) }
            return root
        }
        return word
    }

    static func digits(_ text: String) -> Set<String> {
        Set(content(text).filter { $0.allSatisfy(\.isNumber) })
    }

    /// Capitalized words that do not start the line: people, places and products. They must have been said.
    static func names(_ text: String) -> Set<String> {
        var result: Set<String> = []
        var startsSentence = true
        for word in text.split(whereSeparator: \.isWhitespace) {
            let bare = word.trimmingCharacters(in: .punctuationCharacters)
            if !startsSentence, bare.first?.isUppercase == true, bare != "I", !bare.hasPrefix("I'"),
                !bare.hasPrefix("I’")
            {
                result.formUnion(tokens(bare).filter { $0.count > 1 })
            }
            startsSentence = word.last.map { ".!?:".contains($0) } ?? false
        }
        return result.subtracting(["me"])
    }
}
