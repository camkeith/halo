import Foundation
import HaloCore

/// Finds memories' words in other text, as Forget compares them (add-agent-memory D6): one word after the other, whatever
/// their case, accents, width, marks and line breaks. Chinese, Japanese, Thai and Korean have no spaces or write endings
/// onto a word, so each of their letters is a word of its own here.
struct MemoryPhrases {
    /// By their first word, so one pass over a text looks for all of them.
    private var phrases: [String: [[String]]] = [:]
    /// The words of each phrase that tell which fact it is: every word that is not common, and all of them when each is.
    /// A name or a number does not make the rest harmless.
    private var telling: [[String]: Set<String>] = [:]

    init(_ words: [String]) {
        for words in words {
            let phrase = Self.tokens(words)
            guard let first = phrase.first else { continue }
            phrases[first, default: []].append(phrase)
            let rare = phrase.filter { !MemoryHarmless.isCommon($0) }
            telling[phrase] = Set(rare.isEmpty ? phrase : rare)
        }
    }

    func isSaid(in text: String?) -> Bool {
        guard let text, !phrases.isEmpty else { return false }
        return isSaid(in: Self.tokens(text))
    }

    func isSaid(in tokens: [String]) -> Bool {
        tokens.indices.contains { start in
            phrases[tokens[start]]?.contains { tokens[start...].starts(with: $0) } == true
        }
    }

    /// True when the words are said across an end of `range` in `text`: they start before it and end inside it or after
    /// it, or start inside it and end after it. A word that the end cuts counts on both sides.
    func isSaid(across range: NSRange, of text: NSString) -> Bool {
        let longest = phrases.values.joined().map(\.count).max() ?? 0
        guard longest > 0 else { return false }
        let lower = Self.reach(text, from: range.location, words: longest, isBackward: true)
        let upper = Self.reach(text, from: NSMaxRange(range), words: longest, isBackward: false)
        let window = text.substring(with: NSRange(location: lower, length: upper - lower)) as NSString
        let (start, end) = (range.location - lower, NSMaxRange(range) - lower)
        let all = Self.tokens(window as String)
        /// The words up to an offset, and whether a word goes across it.
        func split(at offset: Int) -> (count: Int, isInsideAWord: Bool) {
            let before = Self.tokens(window.substring(to: offset)).count
            return (before, before + Self.tokens(window.substring(from: offset)).count > all.count)
        }
        let (before, cutsFirst) = split(at: start)
        let firstInside = cutsFirst ? before - 1 : before
        let (through, cutsLast) = split(at: end)
        let firstAfter = cutsLast ? through - 1 : through
        return all.indices.contains { first in
            phrases[all[first]]?.contains { phrase in
                let last = first + phrase.count
                return all[first...].starts(with: phrase)
                    && (first < before && last > firstInside || first < through && last > firstAfter)
            } == true
        }
    }

    /// An offset at least `words` whole words away from `location`, or the end of the text.
    private static func reach(_ text: NSString, from location: Int, words: Int, isBackward: Bool) -> Int {
        var size = 64 * (words + 1)
        while true {
            let bound = isBackward ? max(0, location - size) : min(text.length, location + size)
            if bound == 0 || bound == text.length { return bound }
            let piece = NSRange(location: min(bound, location), length: abs(location - bound))
            // One more word, because the first or the last can be cut.
            if tokens(text.substring(with: piece)).count > words {
                let character = text.rangeOfComposedCharacterSequence(at: bound)
                return isBackward || character.location == bound ? character.location : NSMaxRange(character)
            }
            size *= 2
        }
    }

    /// As `isSaid`, and not across a heading of a note: words above it and in it are two statements.
    func isSaid(inNote body: String) -> Bool {
        var section: [Substring] = []
        func isSaidInSection() -> Bool { isSaid(in: section.joined(separator: "\n")) }
        for line in body.split(whereSeparator: \.isNewline) {
            guard line.firstMatch(of: /^ {0,3}#{1,6}(?:\s|$)/) != nil else {
                section.append(line)
                continue
            }
            if isSaidInSection() || isSaid(in: String(line)) { return true }
            section = []
        }
        return isSaidInSection()
    }

    /// True when a text that was cut at its start or end holds the words as far as they go, and at least two of them and
    /// half. The cut can be inside a word, and an excerpt has no mark where it was cut. Beside only one whole word, less
    /// than three letters of the next say too little. With `telling` one of them must also tell which fact it is, for a
    /// text that nobody knows was cut: "Say hello to my sister" is not the start of "My sister is Mia".
    func isCutOff(in text: String?, telling isTelling: Bool = false) -> Bool {
        guard let text else { return false }
        let tokens = Self.tokens(text)
        return phrases.values.joined().contains { phrase in
            let least = max(2, (phrase.count + 1) / 2)
            guard least <= min(phrase.count, tokens.count) else { return false }
            func tells(_ part: ArraySlice<String>) -> Bool {
                !isTelling || part.contains { telling[phrase]?.contains($0) == true }
            }
            func fits(_ part: String, beside whole: Int) -> Bool {
                whole > 1 || part.count > 2 || phrase.contains(part)
            }
            if tokens.count <= phrase.count, tokens.allSatisfy({ fits($0, beside: tokens.count - 1) }),
                (0...(phrase.count - tokens.count)).contains(where: { start in
                    let part = phrase[start..<(start + tokens.count)]
                    return tells(part) && part.joined(separator: " ").contains(tokens.joined(separator: " "))
                })
            {
                return true
            }
            return (least...min(phrase.count, tokens.count)).contains { count in
                let (start, end) = (tokens.prefix(count), tokens.suffix(count))
                let (last, first) = (end[end.endIndex - 1], start[0])
                return end.dropLast() == phrase.prefix(count - 1) && phrase[count - 1].hasPrefix(last)
                    && fits(last, beside: count - 1) && tells(phrase.prefix(count))
                    || start.dropFirst() == phrase.suffix(count - 1)
                        && phrase[phrase.count - count].hasSuffix(first)
                        && fits(first, beside: count - 1) && tells(phrase.suffix(count))
            }
        }
    }

    /// Without case, accents and width, as `tokens` gives each word.
    static func folded(_ text: String) -> String {
        text.utf8.allSatisfy { $0 < 0x80 }
            ? text.lowercased()
            : text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    static func tokens(_ text: String) -> [String] {
        let folded = folded(text)
        var tokens: [String] = []
        var word = String.UnicodeScalarView()
        func end() {
            guard !word.isEmpty else { return }
            tokens.append(String(word))
            word.removeAll(keepingCapacity: true)
        }
        for scalar in folded.unicodeScalars {
            if isUnspaced(scalar) {
                end()
                tokens.append(String(scalar))
            } else if isInWord(scalar) {
                word.append(scalar)
            } else {
                end()
            }
        }
        end()
        return tokens
    }

    private static func isInWord(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.isASCII { return ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .nonspacingMark,
            .spacingMark, .decimalNumber, .letterNumber, .otherNumber:
            return true
        default: return false
        }
    }

    private static func isUnspaced(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0E01...0x0EDF, 0x1000...0x109F, 0x1780...0x17DD,  // Thai and Lao, Burmese, Khmer
            0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF,  // kana, Han
            0xAC00...0xD7A3:  // Korean
            true
        default: false
        }
    }
}
