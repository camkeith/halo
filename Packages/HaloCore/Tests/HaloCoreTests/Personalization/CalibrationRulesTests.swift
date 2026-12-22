import HaloCore
import Testing

@Suite struct CalibrationRulesTests {
    private let common = CommonWords(notCommon: ["pria", "cuttle", "priya", "preeya", "maya", "safeer", "ya"])
    private let glossary = Glossary(
        entries: [
            GlossaryEntry(
                canonical: "Priya",
                aliases: [
                    GlossaryAlias(text: "Preeya", source: .learned), GlossaryAlias(text: "prior", source: .learned),
                    GlossaryAlias(text: "prayer", source: .manual),
                ]),
            GlossaryEntry(canonical: "Maya", aliases: [GlossaryAlias(text: "Mya", source: .manual)]),
        ],
        tombstones: [TombstonePair(spanFold: "prea", termFold: "priya")])

    private func verdict(_ form: String, word: String = "Priya", words: [String] = []) -> CalibrationVerdict {
        CalibrationRules.verdict(.form(form), word: word, words: words, glossary: glossary, commonWords: common)
    }

    @Test func plainAnswersPassThrough() {
        for (heard, expected) in [
            (HeardWord.right, CalibrationVerdict.right), (.missing, .missing), (.unclear, .unclear),
        ] {
            #expect(
                CalibrationRules.verdict(heard, word: "Priya", words: [], glossary: glossary, commonWords: common)
                    == expected)
        }
    }

    @Test func anUncommonFormIsASpelling() {
        #expect(verdict("Pria") == .spelling("Pria"))
        #expect(verdict("cube cuttle", word: "kubectl") == .spelling("cube cuttle"))
        #expect(verdict("pre ya") == .spelling("pre ya"))
    }

    @Test func commonWordsNeedTheUsersDecision() {
        #expect(verdict("pre") == .common("pre"))
        #expect(verdict("Pre") == .common("Pre"))
        #expect(verdict("cube control", word: "kubectl") == .common("cube control"))
        // A word nobody looked up counts as common.
        #expect(verdict("unlooked") == .common("unlooked"))
    }

    /// "Monday" is no word in lowercase, and still one a person says every day.
    @Test func wordsWrittenWithACapitalNeedTheUsersDecision() {
        let words = CommonWords(notCommon: ["monday", "priya"], capitalized: ["monday"])
        for form in ["Monday", "monday"] {
            #expect(
                CalibrationRules.verdict(
                    .form(form), word: "Mundey", words: [], glossary: .empty, commonWords: words) == .common(form))
        }
        #expect(
            CalibrationRules.verdict(
                .form("Monday Priya"), word: "Mundey", words: [], glossary: .empty, commonWords: words)
                == .spelling("Monday Priya"))
    }

    /// A spelling the person removed comes back for them to decide, unless it is off for a stronger reason.
    @Test func aRemovedSpellingIsNotAutomatic() {
        func verdict(_ form: String) -> CalibrationVerdict {
            CalibrationRules.verdict(
                .form(form), word: "Priya", words: [], glossary: glossary, commonWords: common,
                removed: ["pria", "pre", "prea"])
        }
        #expect(verdict("Pria") == .removed("Pria"))
        #expect(verdict("pre") == .common("pre"))
        #expect(verdict("Prea") == .undone("Prea"))
        #expect(verdict("Safeer") == .spelling("Safeer"))
    }

    @Test func spelledLettersAreNotCommonWords() {
        #expect(verdict("K D", word: "Katie") == .spelling("K D"))
    }

    @Test func anUndonePairIsNeverOffered() {
        #expect(verdict("Prea") == .undone("Prea"))
        #expect(verdict("pre a") == .undone("pre a"))
    }

    @Test func anotherWordsFormIsNeverOffered() {
        #expect(verdict("Maya") == .otherWord("Maya", other: "Maya"))
        #expect(verdict("Mya") == .otherWord("Mya", other: "Maya"))
        #expect(verdict("Pria", words: ["Priya", "Pria"]) == .otherWord("Pria", other: "Pria"))
    }

    @Test func aSavedFormSaysSo() {
        #expect(verdict("preeya") == .saved("preeya"))
        #expect(verdict("prayer") == .saved("prayer"))
        // Snap ignores a learned alias that is a common word, so the person still has to decide.
        #expect(verdict("prior") == .common("prior"))
    }

    @Test func aFormSnapCannotMatchIsNotOffered() {
        #expect(verdict("Прия") == .unreadable("Прия"))
    }

    /// Every spelling offered by default is one snap applies to a lowercase dictation, as a learned alias.
    @Test func offeredSpellingsWorkInSnap() {
        for form in ["pria", "pre ya", "safeer"] {
            #expect(verdict(form) == .spelling(form))
            let taught = Glossary(entries: [
                GlossaryEntry(
                    canonical: "Priya", aliases: [GlossaryAlias(text: form, source: .learned, learnedVia: .teach)])
            ])
            #expect(
                SnapPass.apply("I asked \(form) about it", glossary: taught, commonWords: common).text
                    == "I asked Priya about it")
        }
    }

    /// Why a common form is saved as a manual alias: snap ignores a learned one (D7).
    @Test func commonFormsNeedAManualAlias() {
        for (source, expected) in [(VocabularySource.learned, "ask pre now"), (.manual, "ask Priya now")] {
            let taught = Glossary(entries: [
                GlossaryEntry(
                    canonical: "Priya", aliases: [GlossaryAlias(text: "pre", source: source, learnedVia: .teach)])
            ])
            #expect(SnapPass.apply("ask pre now", glossary: taught, commonWords: common).text == expected)
        }
    }

    @Test func takesMerge() {
        #expect(CalibrationRules.merged([.right, .right]) == [.right])
        #expect(CalibrationRules.merged([.right, .spelling("Pria")]) == [.spelling("Pria")])
        #expect(CalibrationRules.merged([.spelling("Pria"), .spelling("pria")]) == [.spelling("Pria")])
        #expect(
            CalibrationRules.merged([.spelling("Pria"), .common("pre")]) == [.spelling("Pria"), .common("pre")])
        #expect(CalibrationRules.merged([.unclear, .right]) == [.right])
        #expect(CalibrationRules.merged([.missing, .unclear]) == [.unclear])
        #expect(CalibrationRules.merged([.missing]) == [.missing])
    }

    private func right(_ word: String, _ written: String) -> Bool {
        let prompt = CalibrationPrompt([.text("Please put "), .word(word), .text(" on the list today.")])
        return CalibrationRules.checked(prompt, wrote: "Please put \(written) on the list today.")[0]
    }

    @Test func aCheckNeedsTheExactSpelling() {
        #expect(right("Priya", "Priya"))
        #expect(right("Priya", "Priya's"))
        #expect(right("Halo Labs", "Halo Labs"))
        #expect(!right("Priya", "priya"))
        #expect(!right("Priya", "Priyanka"))
        #expect(!right("Halo Labs", "Halo and Labs"))
        #expect(!right("Priya", ""))
    }

    @Test func aCheckNeedsTheSymbols() {
        #expect(right("C++", "C++"))
        #expect(right("C#", "C#"))
        #expect(right("Yahoo!", "Yahoo!"))
        #expect(!right("C++", "C"))
        #expect(!right("C#", "C++"))
        #expect(!right("C", "C++"))
        #expect(!right("Yahoo!", "Yahoo"))
        #expect(!right("Node.js", "Node JS"))
    }

    /// The word has to stand in its own place: the sentence may hold it somewhere else.
    @Test func aCheckLooksOnlyWhereTheWordWasRead() {
        #expect(!right("list", "lisp"))
        #expect(right("list", "list"))
        let pair = CalibrationPrompt([
            .text("Please put "), .word("kubectl"), .text(" and then "), .word("nginx"), .text(" on the list."),
        ])
        #expect(
            CalibrationRules.checked(pair, wrote: "Please put nginx and then kubectl on the list.") == [false, false])
        #expect(
            CalibrationRules.checked(pair, wrote: "Please put kubectl and then engine X on the list.")
                == [true, false])
        // Cleanup may change the words around it.
        #expect(CalibrationRules.checked(pair, wrote: "Please put kubectl, nginx on the list.") == [true, true])
        #expect(CalibrationRules.checked(pair, wrote: "kubectl and nginx are great.") == [false, false])
        #expect(CalibrationRules.checked(CalibrationPrompt([.word("nginx")]), wrote: "Nginx.") == [false])
        #expect(CalibrationRules.checked(CalibrationPrompt([.word("nginx")]), wrote: "nginx.") == [true])
    }

    @Test func takeLevels() {
        func quality(_ samples: [Float]) -> TakeLevel.Quality {
            var level = TakeLevel()
            level.add(samples)
            return level.quality
        }
        #expect(quality([]) == .silent)
        #expect(quality([Float](repeating: 0.001, count: 16_000)) == .silent)
        #expect(quality([Float](repeating: 0.2, count: 16_000)) == .fit)
        // One sample at full scale in a second is not clipping; sixteen are.
        #expect(quality([Float](repeating: 0.2, count: 15_999) + [1]) == .fit)
        #expect(quality([Float](repeating: 0.2, count: 15_984) + [Float](repeating: -1, count: 16)) == .clipped)
    }
}
