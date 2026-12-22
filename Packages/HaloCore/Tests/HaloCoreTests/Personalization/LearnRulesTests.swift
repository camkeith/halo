import HaloCore
import Testing

@Suite struct LearnRulesTests {
    private let common = CommonWords(notCommon: [
        "safeer", "szaphir", "owen", "marid", "eoin", "mairéad", "tyswakin", "thijs", "joaquín", "joaquin", "jaxon",
        "jackson", "aoife", "eefa", "neev", "kubectl",
    ])

    private func pairs(_ inserted: String, _ edited: String, tombstones: Set<TombstonePair> = []) -> [LearnedPair] {
        LearnRules.pairs(inserted: inserted, edited: edited, commonWords: common, tombstones: tombstones)
    }

    @Test func oneCorrection() {
        #expect(pairs("send it to Safeer", "send it to Szaphir") == [LearnedPair(wrong: "Safeer", right: "Szaphir")])
    }

    @Test func equalLengthSubstitutionSplitsPerWord() {
        #expect(
            pairs("ask Owen Marid about it", "ask Eoin Mairéad about it") == [
                LearnedPair(wrong: "Owen", right: "Eoin"), LearnedPair(wrong: "Marid", right: "Mairéad"),
            ])
    }

    @Test func oneWordToTwoNamesIsNotLearned() {
        #expect(pairs("ask Tyswakin about it", "ask Thijs Joaquín about it").isEmpty)
    }

    @Test func commonRightSideIsNotLearned() {
        #expect(pairs("ping", "Sure").isEmpty)
        #expect(pairs("we can ping them later", "we can call them later").isEmpty)
    }

    @Test func rewriteIsNotACorrection() {
        #expect(pairs("send it to Safeer after the meeting", "Szaphir has it now, thanks").isEmpty)
    }

    @Test func atMostThreePairs() {
        let found = pairs(
            "ask Safeer and Owen and Jaxon and Eefa today", "ask Szaphir and Eoin and Jackson and Aoife today")
        #expect(found.count == LearnRules.maximumPairs)
        #expect(found.last == LearnedPair(wrong: "Jaxon", right: "Jackson"))
    }

    @Test func tombstonedPairIsDropped() {
        let found = pairs(
            "send it to Safeer", "send it to Szaphir",
            tombstones: [TombstonePair(spanFold: "safeer", termFold: "szaphir")])
        #expect(found.isEmpty)
    }

    @Test func accentFixIsKept() {
        #expect(pairs("ask Joaquin today", "ask Joaquín today") == [LearnedPair(wrong: "Joaquin", right: "Joaquín")])
        #expect(pairs("Joaquin", "Joaquín") == [LearnedPair(wrong: "Joaquin", right: "Joaquín")])
    }

    /// QA personalize-3: a capital that only starts a sentence is grammar, so it is not learned as a spelling.
    @Test func sentenceStartCapitalIsNotLearned() {
        #expect(pairs("so we went home", "So we went home.").isEmpty)
        #expect(pairs("the meeting moved", "The meeting moved.").isEmpty)
        #expect(pairs("okay sounds good", "Okay, sounds good.").isEmpty)
        #expect(pairs("i think so", "I think so.").isEmpty)
        #expect(pairs("we left. so then we ate", "we left. So then we ate").isEmpty)
        #expect(pairs("we left\nso then we ate", "we left\nSo then we ate").isEmpty)
        // A name capitalized at a sentence start is still not told apart from grammar.
        #expect(pairs("szaphir has it", "Szaphir has it").isEmpty)
    }

    @Test func casingFixesThatAreNotGrammarAreKept() {
        #expect(pairs("send it to szaphir", "send it to Szaphir") == [LearnedPair(wrong: "szaphir", right: "Szaphir")])
        #expect(pairs("I work at apple now", "I work at Apple now") == [LearnedPair(wrong: "apple", right: "Apple")])
        #expect(pairs("iphone is great", "iPhone is great") == [LearnedPair(wrong: "iphone", right: "iPhone")])
        #expect(pairs("ask Szaphir", "ask szaphir") == [LearnedPair(wrong: "Szaphir", right: "szaphir")])
        // Lowercasing a common word is grammar too: it would keep "so" lowercase at the start of a sentence.
        #expect(pairs("and So we left", "and so we left").isEmpty)
    }

    /// Only a pure casing change can be grammar: accent and spacing fixes to common lowercase words are still learned.
    @Test func accentAndSpacingFixesToCommonWordsAreKept() {
        #expect(
            pairs("meet me at the cafe today", "meet me at the café today") == [
                LearnedPair(wrong: "cafe", right: "café")
            ])
        #expect(
            pairs("send your resume today", "send your résumé today") == [LearnedPair(wrong: "resume", right: "résumé")]
        )
        #expect(pairs("deja vu again", "déjà vu again") == [LearnedPair(wrong: "deja", right: "déjà")])
        #expect(
            pairs("we use the note book daily", "we use the notebook daily") == [
                LearnedPair(wrong: "note book", right: "notebook")
            ])
    }

    @Test func lowercaseCommonWrongSideIsNotLearned() {
        #expect(pairs("we need a knee for it", "we need a Neev for it").isEmpty)
    }

    @Test func locateFindsTheRegionBetweenAnchors() {
        let record = LearnRecord(
            inserted: "ask Owen Marid", anchorBefore: "Hi team,\n", anchorAfter: " about the budget.")
        let field = "Hi team,\nask Eoin Mairéad about the budget. Thanks"
        #expect(LearnRules.locate(record: record, fieldRegion: field) == "ask Eoin Mairéad")
        let recased = "HI TEAM,\nask Eoin Mairéad About the budget."
        #expect(LearnRules.locate(record: record, fieldRegion: recased) == "ask Eoin Mairéad")
    }

    @Test func locatePicksTheClosestPair() {
        let record = LearnRecord(inserted: "x", anchorBefore: "<", anchorAfter: ">")
        #expect(LearnRules.locate(record: record, fieldRegion: "< far < near > end >") == " near ")
    }

    @Test func locateFailsWhenAnAnchorIsGone() {
        let record = LearnRecord(inserted: "ask Owen", anchorBefore: "Hi team,", anchorAfter: " about the budget.")
        #expect(LearnRules.locate(record: record, fieldRegion: "ask Eoin about the budget.") == nil)
        #expect(LearnRules.locate(record: record, fieldRegion: "Hi team, ask Eoin") == nil)
        #expect(LearnRules.locate(record: record, fieldRegion: "") == nil)
    }

    @Test func emptyAnchorsMeanTheRegionEdges() {
        let record = LearnRecord(inserted: "ask Owen", anchorBefore: "", anchorAfter: "")
        #expect(LearnRules.locate(record: record, fieldRegion: "ask Eoin") == "ask Eoin")
    }
}
