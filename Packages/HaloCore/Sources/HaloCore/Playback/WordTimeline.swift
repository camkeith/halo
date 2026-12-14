import Foundation
import NaturalLanguage

/// Maps timed recognized words onto the text the detail shows now (add-transcript-player D5): raw, cleaned, corrected,
/// with dictionary replacements and snippet expansions. Shown and recognized word tokens are diffed; tokens in common
/// are anchors and take their word's times. Shown tokens between two anchors take the times of the recognized tokens
/// removed in the same gap (a substitution), or share the silence between the anchors when nothing was removed there.
/// Recognized tokens with no shown counterpart (fillers cleanup removed) light nothing. A timeline whose anchored share
/// is under one half is not drawn, because a mostly interpolated highlight would claim timing Halo does not have.
public struct WordTimeline: Sendable, Equatable {
    /// How a shown token got its time.
    public enum Anchor: Sendable, Equatable {
        /// Interpolated: no recognized word matches it.
        case none
        /// The same word was recognized.
        case literal
        /// A replacement or snippet expansion whose original or trigger was heard in the same gap.
        case provenance
    }

    public struct Entry: Sendable, Equatable {
        /// UTF-16 range in the shown text.
        public var range: NSRange
        public var text: String
        public var startMilliseconds: Int
        public var endMilliseconds: Int
        public var anchor: Anchor
    }

    /// Below this anchored share the timeline is not drawn.
    public static let minimumCoverage = 0.5
    /// A word stays current this long after its end, so short gaps between words do not flicker.
    public static let holdMilliseconds = 300

    public private(set) var entries: [Entry]
    /// Anchored shown tokens (literal plus provenance) over shown tokens; 0 for no tokens.
    public private(set) var coverage: Double

    /// Whether the timeline is good enough to draw (coverage at least one half).
    public var isUsable: Bool { !entries.isEmpty && coverage >= Self.minimumCoverage }

    /// Aligns `words` (recognized, in recording order) to `shownText`. `provenanceRanges` are the UTF-16 ranges of live
    /// replacement and snippet markers in the shown text.
    public init(
        shownText: String, words: [TranscriptWord], language: DictationLanguage, provenanceRanges: [NSRange] = []
    ) {
        let shown = Self.tokens(in: shownText, language: language)
        let recognized = Self.recognizedTokens(words, language: language)
        guard !shown.isEmpty else {
            entries = []
            coverage = 0
            return
        }
        let shownKeys = shown.map(\.key)
        let recognizedKeys = recognized.map(\.key)
        let difference = shownKeys.difference(from: recognizedKeys)
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        let keptRecognized = recognized.indices.filter { !removed.contains($0) }
        let keptShown = shown.indices.filter { !inserted.contains($0) }
        // Anchor pairs (shown index, recognized index), in order on both sides.
        let anchors = Array(zip(keptShown, keptRecognized))

        var result = shown.map {
            Entry(range: $0.range, text: $0.text, startMilliseconds: 0, endMilliseconds: 0, anchor: .none)
        }
        for (shownIndex, recognizedIndex) in anchors {
            result[shownIndex].startMilliseconds = recognized[recognizedIndex].start
            result[shownIndex].endMilliseconds = recognized[recognizedIndex].end
            result[shownIndex].anchor = .literal
        }
        let lastEnd = recognized.last?.end ?? 0
        // Gaps: before the first anchor, between anchors, after the last.
        var bounds: [(shown: Int, recognized: Int)] = [(-1, -1)]
        bounds.append(contentsOf: anchors.map { (shown: $0.0, recognized: $0.1) })
        bounds.append((shown.count, recognized.count))
        for pair in zip(bounds, bounds.dropFirst()) {
            let (before, after) = pair
            let shownGap = (before.shown + 1)..<after.shown
            guard !shownGap.isEmpty else { continue }
            let recognizedGap = (before.recognized + 1)..<after.recognized
            let heard = !recognizedGap.isEmpty
            let spanStart: Int
            let spanEnd: Int
            if heard {
                spanStart = recognized[recognizedGap.lowerBound].start
                spanEnd = recognized[recognizedGap.upperBound - 1].end
            } else {
                spanStart = before.recognized >= 0 ? recognized[before.recognized].end : 0
                spanEnd = after.recognized < recognized.count ? recognized[after.recognized].start : lastEnd
            }
            let weights = shownGap.map { max(1, shown[$0].text.utf16.count) }
            let total = Double(weights.reduce(0, +))
            let length = Double(max(0, spanEnd - spanStart))
            var cursor = 0
            for (offset, shownIndex) in shownGap.enumerated() {
                let start = spanStart + Int((Double(cursor) / total * length).rounded())
                cursor += weights[offset]
                let end = spanStart + Int((Double(cursor) / total * length).rounded())
                result[shownIndex].startMilliseconds = start
                result[shownIndex].endMilliseconds = end
                if heard,
                    provenanceRanges.contains(where: { NSIntersectionRange($0, shown[shownIndex].range).length > 0 })
                {
                    result[shownIndex].anchor = .provenance
                }
            }
        }
        // Guarantees: starts never decrease, ends at least their starts, inside the audio.
        var previousStart = 0
        for index in result.indices {
            let start = min(max(result[index].startMilliseconds, previousStart), max(lastEnd, previousStart))
            result[index].startMilliseconds = start
            result[index].endMilliseconds = min(max(result[index].endMilliseconds, start), max(lastEnd, start))
            previousStart = start
        }
        entries = result
        let anchored = result.lazy.filter { $0.anchor != .none }.count
        coverage = Double(anchored) / Double(result.count)
    }

    /// The last entry whose start is at or before `milliseconds`; nil before the first word.
    public func index(at milliseconds: Int) -> Int? {
        var low = 0
        var high = entries.count
        while low < high {
            let middle = (low + high) / 2
            if entries[middle].startMilliseconds <= milliseconds { low = middle + 1 } else { high = middle }
        }
        return low == 0 ? nil : low - 1
    }

    /// The word being spoken at `milliseconds`: the last word started, until 300 ms after its end. Nil during a longer
    /// pause and before the first word.
    public func current(at milliseconds: Int) -> Int? {
        guard let index = index(at: milliseconds) else { return nil }
        return milliseconds < entries[index].endMilliseconds + Self.holdMilliseconds ? index : nil
    }

    /// The UTF-16 offset where the played prefix ends (the end of the last word started); 0 before the first word.
    public func playedUpperBound(at milliseconds: Int) -> Int {
        guard let index = index(at: milliseconds) else { return 0 }
        return NSMaxRange(entries[index].range)
    }

    /// The start of the first word after `milliseconds`; nil past the last one.
    public func start(after milliseconds: Int) -> Int? {
        let next = index(at: milliseconds).map { $0 + 1 } ?? 0
        return entries.indices.contains(next) ? entries[next].startMilliseconds : nil
    }

    /// The start of the word before the one at `milliseconds`, so pressing again while playing keeps moving back; the
    /// first word's own start within it, nil before it. Words that share a start count as one.
    public func start(before milliseconds: Int) -> Int? {
        guard let index = index(at: milliseconds) else { return nil }
        let start = entries[index].startMilliseconds
        return entries[..<index].last { $0.startMilliseconds < start }?.startMilliseconds ?? start
    }

    /// Up to `limit` shown words spoken at or after `milliseconds`, for the hover read-out.
    public func words(near milliseconds: Int, limit: Int = 6) -> [String] {
        guard limit > 0, !entries.isEmpty else { return [] }
        let first = current(at: milliseconds) ?? ((index(at: milliseconds) ?? -1) + 1)
        guard first < entries.count else { return [] }
        return entries[first..<min(entries.count, first + limit)].map(\.text)
    }

    /// The entry whose range holds UTF-16 offset `location`, for a click on a word.
    public func entry(containing location: Int) -> Int? {
        entries.firstIndex { NSLocationInRange(location, $0.range) }
    }

    // MARK: Tokens

    struct Token {
        var key: String
        var text: String
        var range: NSRange
    }

    struct TimedToken {
        var key: String
        var start: Int
        var end: Int
    }

    /// Word tokens of `text` with their UTF-16 ranges, through `NLTokenizer` in `language`.
    static func tokens(in text: String, language: DictationLanguage) -> [Token] {
        tokens(in: text, tokenizer: tokenizer(for: language))
    }

    static func tokenizer(for language: DictationLanguage) -> NLTokenizer {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.setLanguage(NLLanguage(rawValue: language.rawValue))
        return tokenizer
    }

    static func tokens(in text: String, tokenizer: NLTokenizer) -> [Token] {
        guard !text.isEmpty else { return [] }
        tokenizer.string = text
        var tokens: [Token] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let word = String(text[range])
            let key = fold(word)
            if !key.isEmpty { tokens.append(Token(key: key, text: word, range: NSRange(range, in: text))) }
            return true
        }
        return tokens
    }

    /// Each recognized word split into tokens the same way; a word that splits shares its span by character count.
    static func recognizedTokens(_ words: [TranscriptWord], language: DictationLanguage) -> [TimedToken] {
        var result: [TimedToken] = []
        result.reserveCapacity(words.count)
        let tokenizer = tokenizer(for: language)
        // A recognized word of letters and digits alone is one token in a space-delimited language; only the others
        // go through the tokenizer.
        let spaced = language.isUltraLanguage
        for word in TimingWindows.monotonic(words) {
            if spaced, !word.text.isEmpty, word.text.unicodeScalars.allSatisfy(CharacterSet.alphanumerics.contains) {
                result.append(
                    TimedToken(key: fold(word.text), start: word.startMilliseconds, end: word.endMilliseconds))
                continue
            }
            let parts = tokens(in: word.text, tokenizer: tokenizer)
            if parts.count == 1 {
                result.append(TimedToken(key: parts[0].key, start: word.startMilliseconds, end: word.endMilliseconds))
                continue
            }
            let total = Double(parts.reduce(0) { $0 + max(1, $1.text.utf16.count) })
            let length = Double(word.endMilliseconds - word.startMilliseconds)
            var cursor = 0
            for part in parts {
                let start = word.startMilliseconds + Int((Double(cursor) / total * length).rounded())
                cursor += max(1, part.text.utf16.count)
                let end = word.startMilliseconds + Int((Double(cursor) / total * length).rounded())
                result.append(TimedToken(key: part.key, start: start, end: end))
            }
        }
        return result
    }

    /// The comparison key: case, diacritic and width insensitive, apostrophes unified, surrounding punctuation dropped.
    static func fold(_ word: String) -> String {
        // Plain ASCII letters and digits only need lowercasing.
        if word.utf8.allSatisfy({
            ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A)
        }) {
            return word.lowercased()
        }
        let unified = word.replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(
            of: "\u{02BC}", with: "'")
        let folded = unified.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return folded.trimmingCharacters(in: .punctuationCharacters.union(.symbols).union(.whitespacesAndNewlines))
    }
}
