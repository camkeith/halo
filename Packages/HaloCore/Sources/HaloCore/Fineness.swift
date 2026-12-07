/// How much of a dictation's output is the user's own words: the share of output words a word-level diff against
/// the raw transcript keeps unchanged, per mille and rounded down (add-dictation-history D6, DESIGN.md Fineness).
/// Copy describes Halo's edit, never the user.
public struct Fineness: Sendable, Equatable {
    /// The longest differing span, on either side, that `measure` diffs. Swift's Myers diff keeps one vector per
    /// edit step, so memory grows with the square of the edit distance; a longer span is not measured.
    public static let maximumMiddleWords = 2_000

    /// Output words the diff keeps unchanged.
    public let unchanged: Int
    /// Words in the output.
    public let outputWords: Int
    /// `unchanged / outputWords` per mille, rounded down. 1000 when both texts are empty; 0 when Halo removed every
    /// word.
    public let perMille: Int

    /// 100 only when every output word is unchanged, otherwise rounded down and at most 99.
    public var yourPercent: Int {
        perMille == 1000 ? 100 : min(99, outputWords == 0 ? 0 : unchanged * 100 / outputWords)
    }

    public var cleanedPercent: Int { 100 - yourPercent }

    /// "100% your words", or "96% your words, 4% cleaned up".
    public var line: String {
        yourPercent == 100 ? "100% your words" : "\(yourPercent)% your words, \(cleanedPercent)% cleaned up"
    }

    /// The list row's figure, "96% your words"; nil when nothing changed, so rows stay quiet.
    public var compactLine: String? {
        perMille == 1000 ? nil : "\(yourPercent)% your words"
    }

    /// The per-mille reading for the popover and the line's accessibility value, "fineness 962".
    public var popover: String { "fineness \(perMille)" }

    /// Measures `output` against `raw`. Words are maximal runs of non-whitespace characters, compared exactly
    /// (case and punctuation count). Returns nil (unknown) when the differing middle on either side is longer than
    /// `maximumMiddleWords`.
    public static func measure(raw: String, output: String) -> Fineness? {
        let rawWords = raw.split(whereSeparator: \.isWhitespace)
        let outputWords = output.split(whereSeparator: \.isWhitespace)
        if rawWords == outputWords {
            return Fineness(unchanged: outputWords.count, outputWords: outputWords.count, perMille: 1000)
        }
        if outputWords.isEmpty { return Fineness(unchanged: 0, outputWords: 0, perMille: 0) }

        var prefix = 0
        while prefix < rawWords.count, prefix < outputWords.count, rawWords[prefix] == outputWords[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < rawWords.count - prefix, suffix < outputWords.count - prefix,
            rawWords[rawWords.count - 1 - suffix] == outputWords[outputWords.count - 1 - suffix]
        {
            suffix += 1
        }
        let middleRaw = rawWords[prefix..<(rawWords.count - suffix)]
        let middleOutput = outputWords[prefix..<(outputWords.count - suffix)]
        guard middleRaw.count <= maximumMiddleWords, middleOutput.count <= maximumMiddleWords else { return nil }

        let unchanged = outputWords.count - middleOutput.difference(from: middleRaw).insertions.count
        return Fineness(
            unchanged: unchanged, outputWords: outputWords.count, perMille: unchanged * 1000 / outputWords.count)
    }
}
