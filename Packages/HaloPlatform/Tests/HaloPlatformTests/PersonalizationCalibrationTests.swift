import Foundation
import HaloCore
import Testing

@testable import HaloPlatform

/// The same-speaker comparison (add-word-calibration D16): for each speaker and name said in two or more clips,
/// learn the spellings from the first clip with the rules "Teach Halo your words" uses, then score the name in that
/// speaker's other clips, with and without them. Opt-in like `PersonalizationRecallScoreTests`, whose hypotheses it
/// reads; `learn` runs first, then `PersonalizationRecallTests.calibratedHypotheses`, then `score`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_MODEL_TESTS"] == "1"), .serialized)
@MainActor struct PersonalizationCalibrationTests {
    typealias Recall = PersonalizationRecallScoreTests
    typealias Row = Recall.Row

    nonisolated static let spellingsURL = Recall.root.appending(path: "build/eval/calibration-spellings.json")
    nonisolated static let lessonsURL = Recall.root.appending(path: "build/eval/calibration-lessons.json")
    nonisolated static let hypothesesURL = Recall.root.appending(path: "build/eval/calibration-hypotheses.json")
    nonisolated static let reportURL = Recall.root.appending(path: "build/eval/calibration-report.json")

    struct Case: Decodable {
        let id: Int
        let text: String
        let keywords: [String]
        let call: String
        let start: Double
        let speakers: [String: Int]
    }

    /// One speaker in one clip that holds at least one held-out name.
    struct Item: Codable {
        let id: Int
        let speaker: Int
        let keywords: [String]
        /// The names to score: this speaker said them here, and they were learned from an earlier clip.
        let names: [String]
        /// What the session saves by default, by name.
        let spellings: [String: [String]]
        /// The same plus every common form, as if the person turned each one on.
        let common: [String: [String]]
    }

    /// What one name's first clip taught.
    struct Lesson: Codable {
        let call: String
        let speaker: Int
        let name: String
        let clip: Int
        let spellings: [String]
        let common: [String]
    }

    struct Boosted: Decodable {
        let id: Int
        let speaker: Int
        let ctcCbw1: String
    }

    struct Report: Encodable {
        let split: String
        let speakers: Int
        let names: Int
        let clips: Int
        /// First clips by what they taught.
        let outcomes: [String: Int]
        let snap: Row
        let snapLearned: Row
        let snapLearnedAndCommon: Row
        let boostSnap: Row
        let boostSnapLearned: Row
        /// Held-out names that came out only with, or only without, the learned spellings.
        let gained: Int
        let lost: Int
        let boostGained: Int
        let boostLost: Int
        /// The same three snap rows over every other clip of the calls that taught something, whoever speaks in it:
        /// what the spellings do where nobody planned to say the name.
        let callClips: Int
        let callSnap: Row
        let callSnapLearned: Row
        let callSnapLearnedAndCommon: Row
    }

    private struct Key: Hashable {
        let call: String
        let speaker: Int
        let name: String
    }

    nonisolated static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private static func read<Value: Decodable>(_ type: Value.Type, _ url: URL) throws -> Value {
        try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }

    /// The speakers and names said in two or more clips, each with its clips in call order.
    private static func groups(_ cases: [Case]) -> [Key: [Case]] {
        var groups: [Key: [Case]] = [:]
        for item in cases.sorted(by: { ($0.start, $0.id) < ($1.start, $1.id) }) {
            for (name, speaker) in item.speakers {
                groups[Key(call: item.call, speaker: speaker, name: name), default: []].append(item)
            }
        }
        return groups.filter { $0.value.count > 1 }
    }

    /// The reference text as a prompt with `name` as its slots.
    static func prompt(_ text: String, name: String) -> CalibrationPrompt {
        var pieces: [CalibrationPrompt.Piece] = []
        var rest = text[...]
        while let found = rest.range(of: name, options: [.caseInsensitive, .diacriticInsensitive]) {
            pieces += [.text(String(rest[..<found.lowerBound])), .word(name)]
            rest = rest[found.upperBound...]
        }
        return CalibrationPrompt(pieces + [.text(String(rest))])
    }

    /// What the first clip teaches about one name.
    private static func verdicts(_ item: Case, name: String, heard: String, speller: SpellCheckerCommonWords)
        -> [CalibrationVerdict]
    {
        let glossary = Glossary(entries: item.keywords.map { GlossaryEntry(canonical: $0) })
        let answers = CalibrationAligner.heard(prompt(item.text, name: name), transcript: heard)
        return CalibrationRules.merged(
            answers.map { answer in
                var common = CommonWords()
                if case .form(let form) = answer {
                    common = speller.answers(for: SnapPass.lookupWords(form), language: .en)
                }
                return CalibrationRules.verdict(
                    answer, word: name, words: [], glossary: glossary, commonWords: common)
            })
    }

    @Test(.enabled("no hypotheses: run stage 1 first", { Recall.inputsPresent }))
    func learn() throws {
        let cases = try Self.read([Case].self, Recall.casesURL)
        let heard = Dictionary(
            uniqueKeysWithValues: try Self.read([Recall.Hypothesis].self, Recall.hypothesesURL).map { ($0.id, $0) })
        let speller = SpellCheckerCommonWords()
        struct Place: Hashable {
            let id: Int
            let speaker: Int
        }
        var names: [Place: [String]] = [:]
        var outcomes: [String: Int] = [:]
        var lessons: [Lesson] = []
        for (key, clips) in Self.groups(cases).sorted(by: { ($0.key.call, $0.key.name) < ($1.key.call, $1.key.name) }) {
            let first = clips[0]
            let text = try #require(heard[first.id]).ultra
            let verdicts = Self.verdicts(first, name: key.name, heard: text, speller: speller)
            var spellings: [String] = []
            var common: [String] = []
            for verdict in verdicts {
                outcomes[Self.code(verdict), default: 0] += 1
                if case .spelling(let form) = verdict { spellings.append(form) }
                if case .common(let form) = verdict { common.append(form) }
            }
            lessons.append(
                Lesson(
                    call: key.call, speaker: key.speaker, name: key.name, clip: first.id, spellings: spellings,
                    common: common))
            for clip in clips.dropFirst() {
                names[Place(id: clip.id, speaker: key.speaker), default: []].append(key.name)
            }
        }
        let byID = Dictionary(uniqueKeysWithValues: cases.map { ($0.id, $0) })
        let items = names.sorted { ($0.key.id, $0.key.speaker) < ($1.key.id, $1.key.speaker) }.map { place, names in
            let item = byID[place.id]!
            // A spelling learned from this very clip never helps it.
            let usable = lessons.filter {
                $0.call == item.call && $0.speaker == place.speaker && $0.clip != item.id
            }
            return Item(
                id: item.id, speaker: place.speaker, keywords: item.keywords, names: names.sorted(),
                spellings: Dictionary(uniqueKeysWithValues: usable.map { ($0.name, $0.spellings) }),
                common: Dictionary(uniqueKeysWithValues: usable.map { ($0.name, $0.spellings + $0.common) }))
        }
        try JSONEncoder().encode(items).write(to: Self.spellingsURL, options: .atomic)
        try JSONEncoder().encode(lessons).write(to: Self.lessonsURL, options: .atomic)
        try JSONEncoder().encode(outcomes).write(
            to: Self.spellingsURL.deletingPathExtension().appendingPathExtension("outcomes.json"), options: .atomic)
        print("PersonalizationCalibrationTests: \(items.count) clips, first clips \(outcomes)")
        #expect(!items.isEmpty)
    }

    @Test(
        .enabled(
            "run learn, then PersonalizationRecallTests.calibratedHypotheses",
            { Self.exists(Self.spellingsURL) && Self.exists(Self.hypothesesURL) && Recall.inputsPresent }))
    func score() throws {
        let cases = try Self.read([Case].self, Recall.casesURL)
        let items = try Self.read([Item].self, Self.spellingsURL)
        let heard = Dictionary(
            uniqueKeysWithValues: try Self.read([Recall.Hypothesis].self, Recall.hypothesesURL).map { ($0.id, $0) })
        let boosted = Dictionary(
            uniqueKeysWithValues: try Self.read([Boosted].self, Self.hypothesesURL).map {
                ("\($0.id)/\($0.speaker)", $0.ctcCbw1)
            })
        let outcomes = try Self.read(
            [String: Int].self,
            Self.spellingsURL.deletingPathExtension().appendingPathExtension("outcomes.json"))
        let texts = Dictionary(uniqueKeysWithValues: cases.map { ($0.id, $0.text) })
        let speller = SpellCheckerCommonWords()
        var rows = Array(repeating: Row(), count: 5)
        var (gained, lost, boostGained, boostLost) = (0, 0, 0, 0)
        for item in items {
            let hypothesis = try #require(heard[item.id])
            let withSpellings = try #require(boosted["\(item.id)/\(item.speaker)"])
            let reference = Recall.Case(
                id: item.id, text: texts[item.id]!, dictionary: item.names, keywords: item.keywords)
            let outputs = [
                Self.snapped(hypothesis.ultra, item, [:], speller),
                Self.snapped(hypothesis.ultra, item, item.spellings, speller),
                Self.snapped(hypothesis.ultra, item, item.common, speller, common: true),
                Self.snapped(hypothesis.ctcCbw1, item, [:], speller),
                Self.snapped(withSpellings, item, item.spellings, speller),
            ]
            for (index, output) in outputs.enumerated() { Self.tally(&rows[index], output, reference) }
            let found = outputs.map { Recall.words($0.text) }
            for name in item.names {
                let hits = found.map { Recall.contains($0, name, exact: false) }
                if hits[1], !hits[0] { gained += 1 }
                if hits[0], !hits[1] { lost += 1 }
                if hits[4], !hits[3] { boostGained += 1 }
                if hits[3], !hits[4] { boostLost += 1 }
            }
        }
        let lessons = Dictionary(
            grouping: try Self.read([Lesson].self, Self.lessonsURL).filter { !($0.spellings + $0.common).isEmpty },
            by: \.call)
        var callRows = Array(repeating: Row(), count: 3)
        var callClips = 0
        for item in cases {
            let usable = (lessons[item.call] ?? []).filter { $0.clip != item.id }
            guard !usable.isEmpty else { continue }
            callClips += 1
            let text = try #require(heard[item.id]).ultra
            let spellings = Dictionary(usable.map { ($0.name, $0.spellings) }, uniquingKeysWith: +)
            let all = Dictionary(usable.map { ($0.name, $0.spellings + $0.common) }, uniquingKeysWith: +)
            let reference = Recall.Case(
                id: item.id, text: item.text, dictionary: Array(item.speakers.keys), keywords: item.keywords)
            let probe = Item(
                id: item.id, speaker: 0, keywords: item.keywords, names: [], spellings: spellings, common: all)
            Self.tally(&callRows[0], Self.snapped(text, probe, [:], speller), reference)
            Self.tally(&callRows[1], Self.snapped(text, probe, spellings, speller), reference)
            Self.tally(&callRows[2], Self.snapped(text, probe, all, speller, common: true), reference)
        }
        let groups = Self.groups(cases)
        let report = Report(
            split: Recall.split, speakers: Set(groups.keys.map { "\($0.call)/\($0.speaker)" }).count,
            names: groups.count, clips: items.count, outcomes: outcomes, snap: rows[0], snapLearned: rows[1],
            snapLearnedAndCommon: rows[2], boostSnap: rows[3], boostSnapLearned: rows[4], gained: gained, lost: lost,
            boostGained: boostGained, boostLost: boostLost, callClips: callClips, callSnap: callRows[0],
            callSnapLearned: callRows[1], callSnapLearnedAndCommon: callRows[2])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(report)
        try data.write(to: Self.reportURL, options: .atomic)
        print(String(bytes: data, encoding: .utf8) ?? "")
        #expect(rows[1].spoken == groups.values.reduce(0) { $0 + $1.count - 1 })
    }

    /// Snap with the call's names as the dictionary and these spellings. A common form is a manual alias, as a save
    /// stores it.
    private static func snapped(
        _ text: String, _ item: Item, _ spellings: [String: [String]], _ speller: SpellCheckerCommonWords,
        common: Bool = false
    ) -> SnapResult {
        let glossary = Glossary(
            entries: item.keywords.map { name in
                GlossaryEntry(
                    canonical: name,
                    aliases: (spellings[name] ?? []).map {
                        GlossaryAlias(text: $0, source: common ? .manual : .learned, learnedVia: .teach)
                    })
            })
        let words = Recall.answers(speller, for: item.keywords.flatMap(SnapPass.lookupWords))
            .merging(speller.answers(for: SnapPass.lookupWords(text), language: .en))
        return SnapPass.apply(text, glossary: glossary, commonWords: words)
    }

    /// The recall harness's tally, with the everyday words snap wrote a name over.
    private static func tally(_ row: inout Row, _ output: SnapResult, _ item: Recall.Case) {
        Recall.tally(&row, output.text, item)
        row.everydayOverwritten =
            (row.everydayOverwritten ?? 0) + Recall.everydayOverwritten(output.replacements, in: item.text)
    }

    private static func code(_ verdict: CalibrationVerdict) -> String {
        switch verdict {
        case .right: "right"
        case .spelling: "spelling"
        case .common: "common"
        case .saved: "saved"
        case .undone: "undone"
        case .otherWord: "otherWord"
        case .unreadable: "unreadable"
        case .removed: "removed"
        case .symbols: "symbols"
        case .tooLong: "tooLong"
        case .unclear: "unclear"
        case .missing: "missing"
        }
    }
}
