import Foundation
import HaloCore
import Testing

@testable import HaloPlatform

/// Stage 2 of the term-recall harness (add-personalization D20). Opt-in only: `HALO_MODEL_TESTS=1 swift test
/// --package-path Packages/HaloPlatform --filter PersonalizationRecallScoreTests`, after stage 1
/// (`PersonalizationRecallTests`) wrote the hypotheses. Scores six rows with the live spell checker as the common-word
/// source, times snap and the lookups, writes `build/eval/personalization-report.json`, then asserts the gates.
/// Reads prepared local files only.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_MODEL_TESTS"] == "1"))
struct PersonalizationRecallScoreTests {
    /// The working directory is not always the repository, so the root comes from this file.
    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let split = ProcessInfo.processInfo.environment["HALO_EARNINGS_SPLIT"] ?? "dev"
    static let casesURL = root.appending(path: "build/eval/earnings22-\(split)/cases.json")
    static let hypothesesURL = root.appending(path: "build/eval/personalization-hypotheses.json")
    static let reportURL = root.appending(path: "build/eval/personalization-report.json")
    static let paddedSize = 1_000

    struct Case: Decodable {
        let id: Int
        let text: String
        let dictionary: [String]
        let keywords: [String]
    }

    struct Hypothesis: Decodable {
        let id: Int
        let ultra: String
        let ctcCbw1: String
        let ctcCbw0: String
    }

    struct Row: Encodable {
        var spoken = 0
        var found = 0
        var exact = 0
        var distractors = 0
        var falseAlarms = 0
        var replacements: Int?
        /// Everyday words the speaker said and the transcript had right, which snap replaced with a listed name.
        var everydayOverwritten: Int?
        var recall: Double { spoken == 0 ? 0 : Double(found) / Double(spoken) }
        var exactRecall: Double { spoken == 0 ? 0 : Double(exact) / Double(spoken) }

        enum CodingKeys: String, CodingKey {
            case spoken, found, exact, distractors, falseAlarms, replacements, everydayOverwritten, recall, exactRecall
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(spoken, forKey: .spoken)
            try container.encode(found, forKey: .found)
            try container.encode(exact, forKey: .exact)
            try container.encode(distractors, forKey: .distractors)
            try container.encode(falseAlarms, forKey: .falseAlarms)
            try container.encodeIfPresent(replacements, forKey: .replacements)
            try container.encodeIfPresent(everydayOverwritten, forKey: .everydayOverwritten)
            try container.encode(recall, forKey: .recall)
            try container.encode(exactRecall, forKey: .exactRecall)
        }
    }

    struct Report: Encodable {
        let split: String
        let clips: Int
        let ultra: Row
        let ultraSnap: Row
        let ctcCbw1: Row
        let ctcCbw1Snap: Row
        let ctcCbw0: Row
        let ctcCbw0Snap: Row
        /// Everyday words in the references, and those the spell checker knows only with a capital.
        let everydayWords: Int
        let everydayCapitalizedWords: Int
        /// `everydayOverwritten` for Ultra plus snap with every call's names in one dictionary of 1,000 terms.
        let everydayOverwrittenThousandTerms: Int
        let snapP50MillisecondsCallList: Double
        let snapP50MillisecondsThousandTerms: Double
        let commonWordsFirstLookupMilliseconds: Double
        let commonWordsPerClipP50Milliseconds: Double
        let commonWordsPerClipMaxMilliseconds: Double
        let memoryBytes: UInt64
        let macOS: String
    }

    static var inputsPresent: Bool {
        FileManager.default.fileExists(atPath: casesURL.path)
            && FileManager.default.fileExists(atPath: hypothesesURL.path)
    }

    @Test(.enabled("no hypotheses: run make personalization-eval-data and stage 1 first", { Self.inputsPresent }))
    @MainActor func score() throws {
        let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: Self.casesURL))
        let hypotheses = Dictionary(
            uniqueKeysWithValues: try JSONDecoder().decode(
                [Hypothesis].self, from: Data(contentsOf: Self.hypothesesURL)
            ).map { ($0.id, $0) })
        try #require(cases.allSatisfy { hypotheses[$0.id] != nil }, "the hypotheses do not cover every clip")

        let speller = SpellCheckerCommonWords()
        let firstStart = ContinuousClock.now
        _ = speller.answers(for: ["the"], language: .en)
        let firstLookup = Self.milliseconds(since: firstStart)

        var rows = Array(repeating: Row(), count: 6)
        for index in [1, 3, 5] {
            rows[index].replacements = 0
            rows[index].everydayOverwritten = 0
        }
        var lookupTimes: [Double] = []
        var snapTimes: [Double] = []
        for item in cases {
            let hypothesis = hypotheses[item.id]!
            let glossary = Glossary(entries: item.keywords.map { GlossaryEntry(canonical: $0) })
            let termWords = Self.answers(speller, for: item.keywords.flatMap(SnapPass.lookupWords))
            for (offset, text) in [hypothesis.ultra, hypothesis.ctcCbw1, hypothesis.ctcCbw0].enumerated() {
                let lookupStart = ContinuousClock.now
                let lookups = speller.answers(for: SnapPass.lookupWords(text), language: .en)
                if offset == 0 { lookupTimes.append(Self.milliseconds(since: lookupStart)) }
                let commonWords = termWords.merging(lookups)
                let snapStart = ContinuousClock.now
                let snapped = SnapPass.apply(text, glossary: glossary, commonWords: commonWords)
                if offset == 0 { snapTimes.append(Self.milliseconds(since: snapStart)) }
                Self.tally(&rows[offset * 2], text, item)
                Self.tally(&rows[offset * 2 + 1], snapped.text, item)
                rows[offset * 2 + 1].replacements! += snapped.replacements.count
                rows[offset * 2 + 1].everydayOverwritten! += Self.everydayOverwritten(
                    snapped.replacements, in: item.text)
            }
        }

        let thousand = Self.thousandTerms(cases, hypotheses, speller)
        let everyday = cases.flatMap { Self.words($0.text) }.filter(Self.isEveryday)
        let report = Report(
            split: Self.split, clips: cases.count, ultra: rows[0], ultraSnap: rows[1], ctcCbw1: rows[2],
            ctcCbw1Snap: rows[3], ctcCbw0: rows[4], ctcCbw0Snap: rows[5],
            everydayWords: everyday.count,
            everydayCapitalizedWords: everyday.count { !SpellLookup.live.isCorrect($0.lowercased(), "en") },
            everydayOverwrittenThousandTerms: thousand.overwritten,
            snapP50MillisecondsCallList: Self.median(snapTimes),
            snapP50MillisecondsThousandTerms: Self.median(thousand.times),
            commonWordsFirstLookupMilliseconds: firstLookup,
            commonWordsPerClipP50Milliseconds: Self.median(lookupTimes),
            commonWordsPerClipMaxMilliseconds: lookupTimes.max() ?? 0,
            memoryBytes: ProcessInfo.processInfo.physicalMemory,
            macOS: ProcessInfo.processInfo.operatingSystemVersionString)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(report).write(to: Self.reportURL, options: .atomic)

        // The gates (D20), asserted only here, after the report is written.
        #expect(report.ultraSnap.recall >= 0.64)
        #expect(report.ultraSnap.falseAlarms <= report.ultra.falseAlarms + 2)
        #expect(report.ctcCbw1Snap.recall >= report.ultraSnap.recall)
    }

    // MARK: Scoring

    /// Spoken names found (by fold) and found with their listed spelling; distractor pairs and false alarms: a listed
    /// name that is not one of the clip's spoken names and not in its reference text, found in the output.
    static func tally(_ row: inout Row, _ output: String, _ item: Case) {
        let words = Self.words(output)
        for name in item.dictionary {
            row.spoken += 1
            if contains(words, name, exact: false) { row.found += 1 }
            if contains(words, name, exact: true) { row.exact += 1 }
        }
        let spoken = Set(item.dictionary.map(TermFold.match))
        let reference = Self.words(item.text)
        for name in item.keywords
        where !spoken.contains(TermFold.match(name)) && !contains(reference, name, exact: false) {
            row.distractors += 1
            if contains(words, name, exact: false) { row.falseAlarms += 1 }
        }
    }

    /// The text's words: runs of letters and digits, so punctuation, apostrophes and hyphens are boundaries.
    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// Whether the name's words appear as consecutive words of the output: compared by match fold, or exactly as
    /// written when `exact`.
    static func contains(_ words: [String], _ name: String, exact: Bool) -> Bool {
        let key: (String) -> String = exact ? { $0 } : { TermFold.match($0) }
        let target = Self.words(name).map(key)
        guard !target.isEmpty, words.count >= target.count else { return false }
        let folded = words.map(key)
        return (0...(folded.count - target.count)).contains { (start: Int) -> Bool in
            folded[start..<(start + target.count)].elementsEqual(target)
        }
    }

    // MARK: Timing

    /// Snap's time per clip on Ultra's output with the call list padded to 1,000 terms by the other calls' names.
    @MainActor static func thousandTerms(
        _ cases: [Case], _ hypotheses: [Int: Hypothesis], _ speller: SpellCheckerCommonWords
    ) -> (times: [Double], overwritten: Int) {
        var pool: [String] = []
        var seen = Set<String>()
        for name in cases.flatMap(\.keywords) where seen.insert(TermFold.key(name)).inserted { pool.append(name) }
        let poolWords = answers(speller, for: pool.flatMap(SnapPass.lookupWords))
        var overwritten = 0
        let times = cases.map { item in
            var terms = item.keywords
            var keys = Set(terms.map(TermFold.key))
            for name in pool where terms.count < paddedSize && keys.insert(TermFold.key(name)).inserted {
                terms.append(name)
            }
            var filler = 0
            while terms.count < paddedSize {
                filler += 1
                terms.append("Fixture Term \(filler)")
            }
            let glossary = Glossary(entries: terms.map { GlossaryEntry(canonical: $0) })
            let text = hypotheses[item.id]!.ultra
            let commonWords = poolWords.merging(speller.answers(for: SnapPass.lookupWords(text), language: .en))
            let start = ContinuousClock.now
            let snapped = SnapPass.apply(text, glossary: glossary, commonWords: commonWords)
            let time = milliseconds(since: start)
            overwritten += everydayOverwritten(snapped.replacements, in: item.text)
            return time
        }
        return (times, overwritten)
    }

    /// A word the spell checker knows as written, in lowercase or with a capital ("Monday"). Asked directly, so the
    /// count does not depend on the rule it checks.
    @MainActor static func isEveryday(_ word: String) -> Bool {
        let lower = word.lowercased()
        return word.contains(where: \.isLetter)
            && Set([word, lower, lower.prefix(1).uppercased() + lower.dropFirst()]).contains {
                SpellLookup.live.isCorrect($0, "en")
            }
    }

    /// Replacements of everyday words the reference has too: heard right, then changed to another word.
    @MainActor static func everydayOverwritten(_ replacements: [Replacement], in reference: String) -> Int {
        let said = words(reference)
        return replacements.count { change in
            TermFold.match(change.original) != TermFold.match(change.replacement)
                && contains(said, change.original, exact: false) && !contains(said, change.replacement, exact: false)
                && words(change.original).allSatisfy(isEveryday)
        }
    }

    /// The answers for many words, a spell checker call's worth at a time, as the app does when it publishes a
    /// glossary.
    @MainActor static func answers(_ speller: SpellCheckerCommonWords, for words: [String]) -> CommonWords {
        let unique = Array(Set(words))
        var answers = CommonWords()
        var start = 0
        while start < unique.count {
            let end = min(unique.count, start + SpellCheckerCommonWords.lookupLimit)
            answers = answers.merging(speller.answers(for: unique[start..<end], language: .en))
            start = end
        }
        return answers
    }

    static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        (ContinuousClock.now - start) / .milliseconds(1)
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }
}
