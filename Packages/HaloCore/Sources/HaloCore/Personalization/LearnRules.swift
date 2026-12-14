import Foundation

/// A spelling Halo may learn: write `right` when it hears `wrong`.
public struct LearnedPair: Sendable, Equatable, Hashable {
    public let wrong: String
    public let right: String

    public init(wrong: String, right: String) {
        self.wrong = wrong
        self.right = right
    }
}

/// What Halo remembers about its last verified insertion to find it again in the same field (add-personalization
/// D12): the inserted text and up to 40 UTF-16 units of the field before and after it. Memory only.
public struct LearnRecord: Sendable, Equatable {
    public let inserted: String
    public let anchorBefore: String
    public let anchorAfter: String

    public init(inserted: String, anchorBefore: String, anchorAfter: String) {
        self.inserted = inserted
        self.anchorBefore = anchorBefore
        self.anchorAfter = anchorAfter
    }
}

/// The auto-learn rules (add-personalization D11, D12; gap-dictation-personalization-context section 6.4).
public enum LearnRules {
    public static let maximumPairs = 3
    public static let maximumWordsPerSide = 3

    /// The pairs an edit of inserted text teaches: none when fewer than half of the inserted words survive (a
    /// rewrite); substitutions of 1 to 3 words per side, equal-length ones split into per-word pairs, one word
    /// becoming several never learned; casing, accent or spacing fixes kept, except a capital that only starts a
    /// sentence ("so" to "So" at the start of the edit or after `.`, `!`, `?` or a line break) and a casing-only fix
    /// to an all-lowercase common word, which are grammar, not spellings (accent and spacing fixes are always kept); otherwise the right side must hold a word that is
    /// not common and is not a lowercase common word, and a lowercase common word is never learned as the wrong side.
    /// At most `maximumPairs`, never a tombstoned pair.
    public static func pairs(
        inserted: String, edited: String, commonWords: CommonWords, tombstones: Set<TombstonePair>
    ) -> [LearnedPair] {
        let before = words(inserted)
        let afterTokens = SnapTokenizer.tokens(edited, mergingLetters: false)
        let after = afterTokens.map { String(edited[$0.range]) }
        guard !before.isEmpty else { return [] }
        let survived = commonSubsequence(before, after) { $0 == $1 || sameFold($0, $1) }.count
        guard survived * 2 >= before.count else { return [] }

        var found: [LearnedPair] = []
        /// Whether the edited word at `index` starts a sentence: the edit's first word, or one after a sentence end.
        func startsSentence(_ index: Int) -> Bool {
            guard index > 0 else { return true }
            let gap = edited[afterTokens[index - 1].range.upperBound..<afterTokens[index].range.lowerBound]
            return gap.contains { $0.isNewline || sentenceEnds.contains($0) }
        }
        for hunk in hunks(before, after) {
            let (left, right, start) = hunk
            guard (1...maximumWordsPerSide).contains(left.count), (1...maximumWordsPerSide).contains(right.count),
                !(left.count == 1 && right.count > 1)
            else { continue }
            let candidates: [(pair: LearnedPair, index: Int)] =
                left.count == right.count && left.count > 1
                ? zip(left, right).enumerated().filter { $0.element.0 != $0.element.1 }.map {
                    (LearnedPair(wrong: $0.element.0, right: $0.element.1), start + $0.offset)
                }
                : [(LearnedPair(wrong: left.joined(separator: " "), right: right.joined(separator: " ")), start)]
            for (pair, index) in candidates
            where learnable(pair, commonWords, tombstones, sentenceStart: startsSentence(index))
                && !found.contains(pair)
            {
                found.append(pair)
            }
        }
        return Array(found.prefix(maximumPairs))
    }

    /// The text between the record's anchors in the field region read at the next dictation: exact anchors first
    /// (the closest pair), then the same search ignoring case, accents and character width. Nil when either anchor is
    /// gone. An empty anchor stands for the region's start or end.
    public static func locate(record: LearnRecord, fieldRegion: String) -> String? {
        for options: String.CompareOptions in [[], [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]] {
            if let found = between(record.anchorBefore, record.anchorAfter, in: fieldRegion, options: options) {
                return found
            }
        }
        return nil
    }

    // MARK: Rules

    /// Punctuation that ends a sentence, so the next word may be capitalized for grammar alone.
    private static let sentenceEnds: Set<Character> = [".", "!", "?", "…", "。", "！", "？"]

    private static func learnable(
        _ pair: LearnedPair, _ commonWords: CommonWords, _ tombstones: Set<TombstonePair>, sentenceStart: Bool
    ) -> Bool {
        guard
            !tombstones.contains(TombstonePair(spanFold: TermFold.key(pair.wrong), termFold: TermFold.key(pair.right)))
        else { return false }
        let rightWords = pair.right.split(separator: " ").map(String.init)
        let wrongWords = pair.wrong.split(separator: " ").map(String.init)
        if sameFold(pair.wrong, pair.right) {
            // An accent or spacing fix ("cafe" to "café", "note book" to "notebook") is a spelling; only a pure
            // casing change can be grammar.
            guard pair.wrong.lowercased() == pair.right.lowercased() else { return true }
            if sentenceStart, sentenceCapital(pair) { return false }
            return pair.right.contains(where: \.isUppercase) || !rightWords.allSatisfy(commonWords.isCommon)
        }
        guard rightWords.contains(where: { !commonWords.isCommon($0) }) else { return false }
        if !pair.right.contains(where: \.isUppercase), rightWords.allSatisfy(commonWords.isCommon) { return false }
        if !pair.wrong.contains(where: \.isUppercase), wrongWords.allSatisfy(commonWords.isCommon) { return false }
        return true
    }

    /// `right` is `wrong` with only its first letter capitalized ("so" to "So").
    private static func sentenceCapital(_ pair: LearnedPair) -> Bool {
        guard let first = pair.wrong.first, first.isLowercase, let capital = pair.right.first else { return false }
        return String(capital) == first.uppercased() && pair.right.dropFirst() == pair.wrong.dropFirst()
    }

    /// A casing, accent or spacing fix: the same non-empty match fold.
    private static func sameFold(_ a: String, _ b: String) -> Bool {
        let fold = TermFold.match(a)
        return !fold.isEmpty && fold == TermFold.match(b)
    }

    private static func words(_ text: String) -> [String] {
        SnapTokenizer.tokens(text, mergingLetters: false).map { String(text[$0.range]) }
    }

    /// The runs of words between the exact common subsequence's matches, as (removed, inserted, index of the first
    /// inserted word); a run with one side empty is an insertion or deletion, not a substitution, and is skipped.
    private static func hunks(_ before: [String], _ after: [String]) -> [([String], [String], Int)] {
        let matches = commonSubsequence(before, after, ==) + [(before.count, after.count)]
        var result: [([String], [String], Int)] = []
        var (i, j) = (0, 0)
        for (matchI, matchJ) in matches {
            if matchI > i, matchJ > j { result.append((Array(before[i..<matchI]), Array(after[j..<matchJ]), j)) }
            (i, j) = (matchI + 1, matchJ + 1)
        }
        return result
    }

    /// The index pairs of a longest common subsequence under `equal`.
    private static func commonSubsequence(
        _ a: [String], _ b: [String], _ equal: (String, String) -> Bool
    ) -> [(Int, Int)] {
        guard !a.isEmpty, !b.isEmpty else { return [] }
        var table = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i][j] = equal(a[i], b[j]) ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var pairs: [(Int, Int)] = []
        var (i, j) = (0, 0)
        while i < a.count, j < b.count {
            if equal(a[i], b[j]) {
                pairs.append((i, j))
                (i, j) = (i + 1, j + 1)
            } else if table[i + 1][j] >= table[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        return pairs
    }

    private static func between(
        _ before: String, _ after: String, in region: String, options: String.CompareOptions
    ) -> String? {
        var starts: [String.Index] = []
        if before.isEmpty {
            starts = [region.startIndex]
        } else {
            var searchFrom = region.startIndex
            while let found = region.range(of: before, options: options, range: searchFrom..<region.endIndex) {
                starts.append(found.upperBound)
                searchFrom = region.index(after: found.lowerBound)
            }
        }
        var best: (range: Range<String.Index>, length: Int)?
        for start in starts {
            let end: String.Index
            if after.isEmpty {
                end = region.endIndex
            } else {
                guard let found = region.range(of: after, options: options, range: start..<region.endIndex) else {
                    continue
                }
                end = found.lowerBound
            }
            let length = region.distance(from: start, to: end)
            if length < best?.length ?? .max { best = (start..<end, length) }
        }
        return best.map { String(region[$0.range]) }
    }
}
