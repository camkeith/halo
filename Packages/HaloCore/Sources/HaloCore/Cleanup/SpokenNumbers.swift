import Foundation

/// English spelled numbers to values, for the guard (add-dictation-cleanup D4): units, teens, tens, hundred,
/// thousand, million, ordinals to "thirty first", "half past" and year pairs ("twenty twenty six"). It is generous on
/// purpose: it returns every value a run could mean, because the guard only asks whether an output number came from
/// the input.
public enum SpokenNumbers {
    static let units: [String: Int] = [
        "zero": 0, "oh": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
        "nine": 9,
    ]
    static let teens: [String: Int] = [
        "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16,
        "seventeen": 17, "eighteen": 18, "nineteen": 19,
    ]
    static let tens: [String: Int] = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
    ]
    static let unitOrdinals: [String: Int] = [
        "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8, "ninth": 9,
    ]
    static let otherOrdinals: [String: Int] = [
        "tenth": 10, "eleventh": 11, "twelfth": 12, "thirteenth": 13, "fourteenth": 14, "fifteenth": 15,
        "sixteenth": 16, "seventeenth": 17, "eighteenth": 18, "nineteenth": 19, "twentieth": 20, "thirtieth": 30,
    ]
    static let scales: [String: Int] = ["hundred": 100, "thousand": 1_000, "million": 1_000_000]

    /// Whether `word` (lowercased, no punctuation) is part of a spelled number.
    public static func isNumberWord(_ word: String) -> Bool {
        units[word] != nil || teens[word] != nil || tens[word] != nil || unitOrdinals[word] != nil
            || otherOrdinals[word] != nil || scales[word] != nil
    }

    /// Every value the spelled numbers in `text` could mean, plus the numbers written with digits.
    public static func values(in text: String) -> Set<Int> {
        let words = text.lowercased().split { $0.isWhitespace || $0 == "-" }.map {
            String($0.filter { $0.isLetter || $0.isNumber || ",.:".contains($0) })
                .trimmingCharacters(in: .punctuationCharacters)
        }
        var result = Set<Int>()
        var run: [String] = []
        for (index, word) in words.enumerated() {
            if word.contains(where: \.isNumber) { result.formUnion(digitValues(word)) }
            let joinsRun = word == "and" && !run.isEmpty && index + 1 < words.count && isNumberWord(words[index + 1])
            if isNumberWord(word) || joinsRun {
                run.append(word)
                continue
            }
            if word == "past", index >= 1, index + 1 < words.count {
                if words[index - 1] == "half" { result.insert(30) }
                if words[index - 1] == "quarter" { result.insert(15) }
            }
            result.formUnion(runValues(run))
            run = []
        }
        result.formUnion(runValues(run))
        return result
    }

    /// The integers written with digits in one word: "23,450" is 23450, "3:15pm" is 3 and 15.
    public static func digitValues(_ word: String) -> Set<Int> {
        var result = Set<Int>()
        for group in word.split(whereSeparator: { !$0.isNumber && $0 != "," }) {
            let parts = group.split(separator: ",")
            if parts.count > 1, parts.dropFirst().allSatisfy({ $0.count == 3 }), let value = Int(parts.joined()) {
                result.insert(value)
            } else {
                for part in parts { if let value = Int(part) { result.insert(value) } }
            }
        }
        return result
    }

    private static func runValues(_ run: [String]) -> Set<Int> {
        let words = run.filter { $0 != "and" }
        guard !words.isEmpty else { return [] }
        var result = Set<Int>()
        if let whole = compose(run) { result.insert(whole) }
        var index = 0
        while index < words.count {
            let word = words[index]
            if let ten = tens[word] {
                result.insert(ten)
                if index + 1 < words.count, let unit = units[words[index + 1]] ?? unitOrdinals[words[index + 1]] {
                    result.insert(ten + unit)
                }
            }
            if let value = units[word] ?? teens[word] ?? unitOrdinals[word] ?? otherOrdinals[word] ?? scales[word] {
                result.insert(value)
            }
            index += 1
        }
        for start in words.indices {
            for end in words.indices where end > start {
                if let year = yearPair(Array(words[start...end])) { result.insert(year) }
            }
        }
        result.formUnion(digitJoins(words))
        return result
    }

    /// The digits of consecutive spelled groups written as one figure: "four fifteen" is 415, "eight oh two" is 802,
    /// "five five five one two" is 55512. A group is a unit, a teen, a ten or a ten with its unit; any other word
    /// (a scale or an ordinal) ends the sequence.
    private static func digitJoins(_ words: [String]) -> Set<Int> {
        var sequences: [[Int]] = [[]]
        var index = 0
        while index < words.count {
            let word = words[index]
            if let ten = tens[word] {
                if index + 1 < words.count, let unit = units[words[index + 1]], unit > 0 {
                    sequences[sequences.count - 1].append(ten + unit)
                    index += 2
                    continue
                }
                sequences[sequences.count - 1].append(ten)
            } else if let value = units[word] ?? teens[word] {
                sequences[sequences.count - 1].append(value)
            } else {
                sequences.append([])
            }
            index += 1
        }
        var result = Set<Int>()
        for groups in sequences {
            for start in groups.indices {
                var digits = String(groups[start])
                for next in groups.indices where next > start {
                    digits += String(groups[next])
                    guard digits.count <= 15, let value = Int(digits) else { break }
                    result.insert(value)
                }
            }
        }
        return result
    }

    /// The compositional value: "twenty three thousand four hundred and fifty" is 23450.
    private static func compose(_ run: [String]) -> Int? {
        var total = 0
        var current = 0
        for word in run where word != "and" {
            if let value = units[word] ?? teens[word] ?? tens[word] ?? unitOrdinals[word] ?? otherOrdinals[word] {
                current += value
            } else if word == "hundred" {
                current = (current == 0 ? 1 : current) * 100
            } else if let scale = scales[word] {
                total += (current == 0 ? 1 : current) * scale
                current = 0
            } else {
                return nil
            }
        }
        return total + current
    }

    /// Two two-digit groups: "twenty twenty six" is 2026, "nineteen oh five" is 1905.
    private static func yearPair(_ words: [String]) -> Int? {
        guard let (first, rest) = group(words), first >= 10, let (second, tail) = group(rest), tail.isEmpty else {
            return nil
        }
        return first * 100 + second
    }

    private static func group(_ words: [String]) -> (Int, [String])? {
        guard let word = words.first else { return nil }
        if let teen = teens[word] ?? otherOrdinals[word] { return (teen, Array(words.dropFirst())) }
        if let ten = tens[word] {
            if words.count > 1, let unit = units[words[1]] ?? unitOrdinals[words[1]], unit > 0 {
                return (ten + unit, Array(words.dropFirst(2)))
            }
            return (ten, Array(words.dropFirst()))
        }
        if word == "oh", words.count > 1, let unit = units[words[1]] ?? unitOrdinals[words[1]] {
            return (unit, Array(words.dropFirst(2)))
        }
        return nil
    }
}
