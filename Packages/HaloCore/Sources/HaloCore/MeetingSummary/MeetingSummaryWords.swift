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
    private static let units: [String: Int] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
        "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16,
        "seventeen": 17, "eighteen": 18, "nineteen": 19,
        "first": 1, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8, "ninth": 9, "tenth": 10,
        "eleventh": 11, "twelfth": 12, "thirteenth": 13, "fourteenth": 14, "fifteenth": 15, "sixteenth": 16,
        "seventeenth": 17, "eighteenth": 18, "nineteenth": 19,
    ]
    private static let tens: [String: Int] = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
        "twentieth": 20, "thirtieth": 30,
    ]
    private static let scales: [String: Int] = ["thousand": 1_000, "million": 1_000_000]

    /// The words with every number as digits, so "four hundred and twelve", "412" and "$10,000" compare: the model
    /// writes digits where people speak words. Speech recognition can repeat a word for minutes, so "hundred" counts
    /// only after 1 to 99, and "thousand" and "million" once each, the larger first. A step that would overflow ends
    /// the number, and whatever is left over stays a word.
    static func withNumbers(_ words: [String]) -> [String] {
        var result: [String] = []
        var index = 0
        while index < words.count {
            let start = index
            var total = 0
            var group = 0
            var last: Int?
            var largest = Int.max
            scan: while index < words.count {
                let word = words[index]
                if let value = tens[word], last == nil || last == 0 || (last ?? 0) >= 100 {
                    (group, last) = (group + value, value)
                } else if let value = units[word],
                    last == nil || (last ?? 0) >= 100 || ((last ?? 0) >= 20 && value < 10 && value > 0)
                {
                    (group, last) = (group + value, value)
                } else if word == "hundred", (1...99).contains(group) {
                    (group, last) = (group * 100, 100)
                } else if let scale = scales[word], group > 0, scale < largest,
                    let sum = adding(group, times: scale, to: total)
                {
                    (total, group, last, largest) = (sum, 0, scale, scale)
                } else if word == "and", (last ?? 0) >= 100, index + 1 < words.count,
                    units[words[index + 1]] != nil || tens[words[index + 1]] != nil
                {
                } else {
                    break scan
                }
                index += 1
            }
            switch index - start {
            case 0:
                result.append(digits(words[index]) ?? words[index])
                index += 1
            case 1 where words[start] == "one": result.append("one")
            default: result.append(String(total + group))
            }
        }
        return result
    }

    private static func adding(_ group: Int, times scale: Int, to total: Int) -> Int? {
        let product = group.multipliedReportingOverflow(by: scale)
        let sum = total.addingReportingOverflow(product.partialValue)
        return product.overflow || sum.overflow ? nil : sum.partialValue
    }

    /// "12th" as "12"; nil for a word that is not a number.
    private static func digits(_ word: String) -> String? {
        let number = word.prefix(while: \.isNumber)
        return !number.isEmpty && ["st", "nd", "rd", "th"].contains(word.dropFirst(number.count)) ? String(number) : nil
    }

    /// Lowercased words without accents, in order. Chinese, Japanese and Thai text has no spaces: it yields pairs of
    /// characters instead.
    static func tokens(_ text: String) -> [String] {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacing(/(\d),(?=\d{3}(?!\d))/) { "\($0.1)" }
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
        Set(withNumbers(tokens(text)).compactMap(stem))
    }

    static func stem(_ word: String) -> String? {
        if word.allSatisfy(\.isNumber) { return word }
        guard word.count > 2 || word.unicodeScalars.contains(where: isUnspaced), !functionWords.contains(word)
        else { return nil }
        return root(word)
    }

    static func isFunctionWord(_ word: String) -> Bool { functionWords.contains(word) }

    /// "sends" and "sending" as "send".
    static func root(_ word: String) -> String {
        for suffix in ["ations", "ation", "ings", "ing", "ies", "ied", "ers", "ed", "es", "er", "s", "e", "y"]
        where word.hasSuffix(suffix) && word.count - suffix.count >= 3 {
            return undoubled(String(word.dropLast(suffix.count)))
        }
        return undoubled(word)
    }

    /// "planning" and "plan" meet at "plan", "called" and "call" at "cal".
    private static func undoubled(_ word: String) -> String {
        word.count > 3 && word.last == word.dropLast().last ? String(word.dropLast()) : word
    }

    static func digits(_ text: String) -> Set<String> {
        Set(content(text).filter { $0.allSatisfy(\.isNumber) })
    }

    /// The verb a task starts with.
    static func verb(_ text: String) -> String? { tokens(text).first.map(root) }

    /// "Do not send it" and "cancel the booking" are the opposite of doing it. "Don't forget it" is not.
    static func isOpposed(_ text: String) -> Bool {
        plain(text).replacing(/(\bnot|n't) forget\b/, with: "").contains(
            /\b(not|never|cannot|no longer|instead of|stop(s|ped|ping)?|cancel(s|l?ed|l?ing|lation)?|hold(ing)? off|postpon(e|ed|ing)|skip(ped|ping)?|drop(ped|ping)? (the|it|that|this|our|them)|scrap(ped|ping)?|avoid|against|abandon(ed)?|reject(s|ed)?|refus(e|es|ed)|declin(e|es|ed))\b|n't\b/
        )
    }

    /// Each text has a name or a number that the other lacks, or only one of them says not to.
    static func differ(_ first: String, _ second: String) -> Bool {
        if isOpposed(first) != isOpposed(second) { return true }
        func differ(_ a: Set<String>, _ b: Set<String>) -> Bool { !a.isSubset(of: b) && !b.isSubset(of: a) }
        return differ(digits(first), digits(second)) || differ(names(first), names(second))
    }

    /// Lowercased, with straight apostrophes.
    static func plain(_ text: String) -> String { text.replacing("\u{2019}", with: "'").lowercased() }

    /// "Me will review it" as "You will review it", "send it to Me" as "send it to you". The prompt calls the person
    /// Me, and the page speaks to them.
    static func addressed(_ text: String) -> String {
        var words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        for index in words.indices {
            let bare = words[index].trimmingCharacters(in: .punctuationCharacters)
            guard bare == "Me" || bare == "Me's" || bare == "Me\u{2019}s" else { continue }
            let previous = index > 0 ? words[index - 1] : ""
            let opens = index == 0 || ".!?".contains(previous.last ?? " ")
            let isSubject =
                opens || previous.last == "," || previous.last == ";"
                || ["while", "and", "but", "because", "that", "so", "if", "when", "after", "before"].contains(previous)
            let you = bare == "Me" ? "You" : "Your"
            words[index] = words[index].replacing(bare, with: opens ? you : you.lowercased())
            guard isSubject, bare == "Me", words[index].last == "u", index + 1 < words.count else { continue }
            let verb = words[index + 1]
            let forms = ["is": "are", "was": "were", "has": "have", "does": "do", "goes": "go", "isn't": "aren't"]
            if let form = forms[verb] {
                words[index + 1] = form
            } else if verb.hasSuffix("ies"), verb.count > 4 {
                words[index + 1] = verb.dropLast(3) + "y"
            } else if ["shes", "ches", "sses", "xes", "zzes"].contains(where: verb.hasSuffix) {
                words[index + 1] = String(verb.dropLast(2))
            } else if verb.hasSuffix("s"), !verb.hasSuffix("ss"), verb.count > 3, verb == verb.lowercased() {
                words[index + 1] = String(verb.dropLast())
            }
        }
        return words.joined(separator: " ")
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
        return result.subtracting(["me", "others"])
    }
}
