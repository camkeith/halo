import Foundation
import NaturalLanguage

/// The words a dictation was spoken in (add-speech-timing D5): word tokens in the dictation's language, with a
/// number counted at its spoken length ("1,250" is "one thousand two hundred fifty", five words).
public enum SpeakingWords {
    /// A number with more digits than this is said digit by digit (IDs, phone numbers).
    private static let maximumSpelledDigits = 9

    /// The word count of `text` in `language`; 0 for empty or whitespace-only text. Deterministic for the same
    /// text, language and macOS. Every tokenizer and formatter is local to the call.
    public static func count(_ text: String, language: DictationLanguage) -> Int {
        let nlLanguage = NLLanguage(language.rawValue)
        let locale = Locale(identifier: language.rawValue)
        let parser = NumberFormatter()
        parser.locale = locale
        parser.numberStyle = .decimal
        parser.isLenient = true
        let speller = NumberFormatter()
        speller.locale = locale
        speller.numberStyle = .spellOut
        let grouping = parser.groupingSeparator ?? ""
        let decimal = parser.decimalSeparator ?? ""
        let separators = Set(grouping.unicodeScalars).union(decimal.unicodeScalars)
        let words = countableWords(
            in: text, language: nlLanguage, grouping: grouping, decimal: decimal, size: parser.groupingSize
        )
        var total = 0
        for token in words {
            let digits = token.unicodeScalars.filter { CharacterSet.decimalDigits.contains($0) }.count
            let numeric =
                digits > 0
                && token.unicodeScalars.allSatisfy {
                    CharacterSet.decimalDigits.contains($0) || separators.contains($0)
                }
            guard numeric else {
                total += 1
                continue
            }
            guard digits <= maximumSpelledDigits else {
                total += digits
                continue
            }
            guard let number = parser.number(from: String(token)), let spoken = speller.string(from: number) else {
                total += 1
                continue
            }
            let spokenWords = wordRanges(
                in: spoken.replacingOccurrences(of: "\u{00AD}", with: ""), language: nlLanguage
            )
            total += max(spokenWords.count, 1)
        }
        return total
    }

    private static func countableWords(
        in text: String, language: NLLanguage, grouping: String, decimal: String, size: Int
    ) -> [Substring] {
        let ranges = wordRanges(in: text, language: language)
        // NLTokenizer splits at a no-break space even when it is the locale's numeric grouping separator.
        guard !grouping.isEmpty, grouping.allSatisfy(\.isWhitespace), size > 0 else {
            return ranges.map { text[$0] }
        }
        var words: [Substring] = []
        var index = 0
        while index < ranges.count {
            let first = ranges[index]
            var end = first.upperBound
            index += 1
            if let leading = digitCount(text[first]), leading <= size {
                while index < ranges.count {
                    let next = ranges[index]
                    guard text[end..<next.lowerBound] == grouping else { break }
                    let parts = text[next].components(separatedBy: decimal)
                    guard parts.count <= 2, digitCount(parts[0]) == size,
                        parts.count == 1 || digitCount(parts[1]) != nil
                    else { break }
                    end = next.upperBound
                    index += 1
                    if parts.count == 2 { break }
                }
            }
            words.append(text[first.lowerBound..<end])
        }
        return words
    }

    private static func digitCount(_ text: some StringProtocol) -> Int? {
        let scalars = text.unicodeScalars
        guard !scalars.isEmpty, scalars.allSatisfy({ CharacterSet.decimalDigits.contains($0) }) else { return nil }
        return scalars.count
    }

    private static func wordRanges(in text: String, language: NLLanguage) -> [Range<String.Index>] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        tokenizer.setLanguage(language)
        return tokenizer.tokens(for: text.startIndex..<text.endIndex)
    }
}
