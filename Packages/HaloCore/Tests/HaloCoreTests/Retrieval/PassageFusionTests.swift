import Foundation
import Testing

@testable import HaloCore

@Suite struct PassageFusionTests {
    private func term(_ text: String) -> AskQuery.Term { AskQuery.Term(text: text) }

    @Test func agreementBeatsEitherSearchAlone() {
        let both = PassageFusion.score(wordRank: 3, coverage: 1, meaningRank: 3, age: nil)
        #expect(both > PassageFusion.score(wordRank: 1, coverage: 1, meaningRank: nil, age: nil))
        #expect(both > PassageFusion.score(wordRank: nil, coverage: 0, meaningRank: 1, age: nil))
    }

    @Test func aWeakWordMatchDoesNotOutrankTheBestMeaning() {
        let best = PassageFusion.score(wordRank: nil, coverage: 0, meaningRank: 1, age: nil)
        #expect(best > PassageFusion.score(wordRank: 1, coverage: 0.25, meaningRank: nil, age: nil))
        #expect(PassageFusion.coverage(of: [term("boiler"), term("price")], in: "The boiler is old.") == 0.5)
        #expect(PassageFusion.coverage(of: [], in: "anything") == 0)
    }

    @Test func recencyBreaksNearTiesOnly() {
        let day = 86_400.0
        func meaning(_ rank: Int, _ age: Double?) -> Double {
            PassageFusion.score(wordRank: nil, coverage: 0, meaningRank: rank, age: age)
        }
        #expect(meaning(2, 0) > meaning(1, 400 * day))
        #expect(meaning(1, 400 * day) > meaning(4, 0))
        #expect(meaning(1, -day) == meaning(1, 0))
    }

    @Test func splitCoversTheTextInOrderWithinTheLimit() {
        let sentence = "The gutter over the porch is cracked and water runs down the brick. "
        let text = "# House 🚀\n\n" + String(repeating: sentence, count: 40) + String(repeating: "a", count: 1_500)
        let windows = AskPassages.split(text)
        #expect(windows.count > 3)
        #expect(windows.allSatisfy { !$0.isEmpty && $0.count <= AskPassages.windowLimit })
        #expect(zip(windows, windows.dropFirst()).allSatisfy { $0.upperBound <= $1.lowerBound })
        let string = text as NSString
        let joined = windows.map { string.substring(with: NSRange(location: $0.lowerBound, length: $0.count)) }.joined()
        let bare = { (value: String) in value.filter { !$0.isWhitespace } }
        #expect(bare(joined) == bare(text))
        #expect(AskPassages.split("").isEmpty)
        #expect(AskPassages.split(" \n\t ").isEmpty)
        let emoji = String(repeating: "👩‍👩‍👧‍👦", count: 200)
        let cut = AskPassages.split(emoji).map {
            (emoji as NSString).substring(with: NSRange(location: $0.lowerBound, length: $0.count))
        }
        #expect(cut.joined() == emoji)
        #expect(cut.allSatisfy { !$0.unicodeScalars.contains("\u{FFFD}") })
    }
}

/// Gate G1's comparator, exactly as `Evals/brain/plain-hybrid-ranking-v1.json` freezes it.
@Suite struct PassageFusionBaselineTests {
    private static let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Evals/brain/plain-hybrid-ranking-v1.json")

    private func frozen() throws -> PlainHybridRanking {
        try JSONDecoder().decode(PlainHybridRanking.self, from: Data(contentsOf: Self.file))
    }

    private func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-15 }

    @Test func scoresAgreeWithHandCalculations() throws {
        let baseline = try frozen()
        let day = 86_400.0
        let ages: [String: Double] = ["a": 0, "b": 30 * day, "c": -day]
        let ranked = baseline.ranked(words: ["a", "b"], meaning: ["b", "c"], isBounded: false) { ages[$0] ?? 0 }
        #expect(ranked.map(\.id) == ["b", "a", "c"])
        // Now and the future weigh the same, so only the rank tells "a" from "c".
        let monthOld: Double = 1 + 0.3 * exp(-1.0)
        let expected: [Double] = [(1.0 / 62 + 1.0 / 61) * monthOld, 1.3 / 61, 1.3 / 62]
        for (one, score) in zip(ranked, expected) { #expect(close(one.score, score)) }

        let bounded = baseline.ranked(words: ["old", "new"], meaning: [], isBounded: true) { _ in
            Issue.record("A bounded search has no recency")
            return 0
        }
        #expect(bounded.map(\.id) == ["old", "new"])
        #expect(close(bounded[0].score, 1.0 / 61))
    }

    @Test func eachListCountsItsFirstTwoHundredAndTiesGoToTheSmallerID() throws {
        let baseline = try frozen()
        let words = Array(1...250)
        let meaning = Array(1_001...1_250)
        let ranked = baseline.ranked(words: words, meaning: meaning, isBounded: true) { _ in 0 }
        #expect(Set(ranked.map(\.id)) == Set(1...200).union(1_001...1_200))
        #expect(ranked.prefix(4).map(\.id) == [1, 1_001, 2, 1_002])
        #expect(baseline.ranked(words: [Int](), meaning: [], isBounded: false) { _ in 0 }.isEmpty)
    }

    /// Any two lists, against the same sum written the long way.
    @Test func randomListsMatchAScalarReference() throws {
        let baseline = try frozen()
        for _ in 0..<200 {
            let ids = Array(0..<Int.random(in: 1...40))
            let words = Array(ids.shuffled().prefix(Int.random(in: 0...ids.count)))
            let meaning = Array(ids.shuffled().prefix(Int.random(in: 0...ids.count)))
            let ages = ids.map { _ in Double.random(in: -5...400) * 86_400 }
            let isBounded = Bool.random()
            let ranked = baseline.ranked(words: words, meaning: meaning, isBounded: isBounded) { ages[$0] }
            let found = Set(ranked.map(\.id))
            #expect(found == Set(words).union(meaning) && found.count == ranked.count)
            for (id, score) in ranked {
                var expected = 0.0
                if let place = words.firstIndex(of: id) { expected += 1 / Double(61 + place) }
                if let place = meaning.firstIndex(of: id) { expected += 1 / Double(61 + place) }
                if !isBounded { expected *= 1 + 0.3 * exp(-max(0, ages[id]) / (30 * 86_400)) }
                #expect(close(score, expected))
            }
            for (one, next) in zip(ranked, ranked.dropFirst()) {
                #expect(one.score == next.score ? one.id < next.id : one.score > next.score)
            }
        }
    }

    @Test(arguments: [
        ("\"mmr\": false", "\"mmr\": true"), ("\"version\": 1", "\"version\": 2"),
        ("\"rankStartsAt\": 1", "\"rankStartsAt\": 0"), ("current-only", "all-versions"),
        ("\"recencyUnboundedOnly\": true", "\"recencyUnboundedOnly\": false"),
        ("\"missingListContribution\": 0", "\"missingListContribution\": 0.1"),
        ("stable-passage-id-ascending", "newest-first"), ("fts5-bm25-ascending", "tf-idf"),
    ])
    func anotherRuleIsNotTheFrozenComparator(rule: String, other: String) throws {
        let text = try String(contentsOf: Self.file, encoding: .utf8)
        #expect(text.contains(rule))
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(PlainHybridRanking.self, from: Data(text.replacing(rule, with: other).utf8))
        }
    }
}
