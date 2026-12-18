import HaloCore
import Testing

@Suite struct CalibrationAlignerTests {
    private func heard(_ word: String, _ said: String) -> HeardWord {
        let prompt = CalibrationPrompt([.text("Please put "), .word(word), .text(" on the list today.")])
        return CalibrationAligner.heard(prompt, transcript: "Please put \(said) on the list today.")[0]
    }

    private let pair = CalibrationPrompt([
        .text("Please put "), .word("Priya"), .text(" and then "), .word("kubectl"), .text(" on the list."),
    ])

    @Test func theWordItselfIsRight() {
        #expect(heard("Priya", "Priya") == .right)
        #expect(heard("Priya", "priya") == .right)
        #expect(heard("kubectl", "KubeCTL") == .right)
        #expect(heard("Joaquín", "Joaquin") == .right)
        #expect(heard("Joaquin", "Joaquín") == .right)
        #expect(heard("Straße", "Strasse") == .right)
    }

    @Test func splitAndJoinedWordsAreRight() {
        #expect(heard("pgvector", "PG vector") == .right)
        #expect(heard("Halo Labs", "HaloLabs") == .right)
        #expect(heard("Coca-Cola", "Coca Cola") == .right)
    }

    @Test func possessivesAndPluralsAreRight() {
        #expect(heard("Priya", "Priya's") == .right)
        #expect(heard("Priya", "Priya\u{2019}s") == .right)
        #expect(heard("Priya", "Priyas") == .right)
        #expect(heard("Levi's", "Levi's") == .right)
        #expect(heard("Levi's", "Levis") == .right)
        #expect(heard("Kafka", "Kafkas") == .right)
    }

    @Test func acronymsReadAsLettersAreRight() {
        #expect(heard("SQL", "S Q L") == .right)
        #expect(heard("SQL", "S.Q.L.") == .right)
        #expect(heard("AWS", "A W S") == .right)
    }

    @Test func mishearings() {
        #expect(heard("kubectl", "cube cuttle") == .form("cube cuttle"))
        #expect(heard("Priya", "Pria") == .form("Pria"))
        #expect(heard("Priya", "pre") == .form("pre"))
        #expect(heard("Nguyen", "win") == .form("win"))
        #expect(heard("SQL", "sequel") == .form("sequel"))
        #expect(heard("Siobhan", "Shivon") == .form("Shivon"))
    }

    @Test func aMisheardPossessiveDropsItsEnding() {
        #expect(heard("Priya", "Pria's") == .form("Pria"))
    }

    @Test func punctuationInsideAFormIsNotKept() {
        #expect(heard("Priya", "pre, ya") == .form("pre ya"))
    }

    @Test func spelledLettersCountAsOneWord() {
        #expect(heard("Kaydee", "K A Y D") == .form("K A Y D"))
    }

    @Test func aWordSaidTwiceCountsOnce() {
        #expect(heard("Priya", "Priya, Priya") == .right)
        #expect(heard("Priya", "Pria Pria") == .form("Pria"))
        #expect(heard("Priya", "Pria Pria Pria") == .form("Pria"))
        #expect(heard("kubectl", "cube cuttle cube cuttle") == .form("cube cuttle"))
    }

    @Test func rightAndWrongTogetherIsUnclear() {
        #expect(heard("Priya", "Priya pria") == .unclear)
        #expect(heard("Priya", "pria Priya") == .unclear)
    }

    @Test func longOddOrFilledFormsAreUnclear() {
        #expect(heard("Priya", "one of the four then") == .unclear)
        #expect(heard("Priya", "um pria") == .unclear)
        #expect(heard("Priya", "pria um") == .unclear)
        #expect(heard("Priya", "um") == .unclear)
        #expect(heard("Bo", "bolognese") == .unclear)
        #expect(heard("Kubernetes", "cue") == .unclear)
    }

    /// Snap matches up to three words, so a longer form gets its own answer.
    @Test func fourWordsAreTooLong() {
        #expect(heard("Kubernetes", "cube burn eat ease") == .tooLong("cube burn eat ease"))
        #expect(heard("Kubernetes", "cube burn eaties") == .form("cube burn eaties"))
    }

    /// Saved, "my Shevonne" would delete "my" from later dictations.
    @Test func aNeighborIsNotPartOfAForm() {
        for said in ["my Shevonne", "a Shevonne", "the Shevonne", "Shevonne is", "to my Shevonne"] {
            #expect(heard("Siobhan", said) == .unclear, "\(said)")
        }
        // Small words that carry the term's sound stay.
        #expect(heard("Theranos", "the ranis") == .form("the ranis"))
        #expect(heard("Anthropic", "and tropic") == .form("and tropic"))
        #expect(heard("nginx", "engine ex") == .form("engine ex"))
        #expect(heard("Asana", "a sauna") == .form("a sauna"))
    }

    @Test func symbolsMakeADifferentWord() {
        #expect(heard("C++", "C") == .symbols("C"))
        #expect(heard("C++", "C#") == .symbols("C#"))
        #expect(heard("C", "C++") == .symbols("C++"))
        #expect(heard("C++", "C++") == .right)
        #expect(heard("C#", "C#.") == .right)
        #expect(heard("AT&T", "AT&T") == .right)
        #expect(heard("AT&T", "ATT") == .symbols("ATT"))
        #expect(heard("Node.js", "Node JS") == .right)
        #expect(heard("Yahoo!", "Yahoo") == .right)
    }

    @Test func nothingThereIsMissing() {
        let prompt = CalibrationPrompt([.text("Please put "), .word("Priya"), .text(" on the list.")])
        #expect(CalibrationAligner.heard(prompt, transcript: "Please put on the list.") == [.missing])
    }

    @Test func twoWordsInOneSentence() {
        #expect(
            CalibrationAligner.heard(pair, transcript: "Please put pre a and then cube cuttle on the list.")
                == [.form("pre a"), .form("cube cuttle")])
        #expect(
            CalibrationAligner.heard(pair, transcript: "Please put Priya and then cube control on the list.")
                == [.right, .form("cube control")])
    }

    @Test func aMissingNeighborIsUnclearOnlyForItsOwnWord() {
        #expect(
            CalibrationAligner.heard(pair, transcript: "Please put pria and kubectl on the list.")
                == [.form("pria"), .unclear])
        #expect(
            CalibrationAligner.heard(pair, transcript: "Please pupria and then cube cuttle on the list.")
                == [.unclear, .form("cube cuttle")])
    }

    /// A neighbor that stands in two places leaves the word's edges open.
    @Test func anAmbiguousNeighborIsUnclear() {
        #expect(
            CalibrationAligner.heard(pair, transcript: "Please put pre and ya and then kubectl on the list.")[0]
                == .unclear)
        #expect(heard("Priya", "pria on") == .unclear)
    }

    @Test func aSentenceReadTwiceIsUnclear() {
        let text = "Please put pria and then cube cuttle on the list."
        #expect(CalibrationAligner.heard(pair, transcript: text + " " + text) == [.unclear, .unclear])
    }

    @Test func anotherSentenceIsUnclear() {
        #expect(CalibrationAligner.heard(pair, transcript: "What time is it?") == [.unclear, .unclear])
        #expect(CalibrationAligner.heard(pair, transcript: "") == [.unclear, .unclear])
        // Under half of the fixed words match, though both neighbors of the first word do.
        let long = CalibrationPrompt([.text("One two three four five six put "), .word("Priya"), .text(" on")])
        #expect(CalibrationAligner.heard(long, transcript: "put pria on") == [.unclear])
    }

    @Test func aWordAloneIsTheWholeTranscript() {
        let alone = CalibrationPrompt([.word("kubectl")])
        #expect(CalibrationAligner.heard(alone, transcript: "Cube cuttle.") == [.form("Cube cuttle")])
        #expect(CalibrationAligner.heard(alone, transcript: "kubectl") == [.right])
        #expect(CalibrationAligner.heard(alone, transcript: "") == [.missing])
        #expect(
            CalibrationAligner.heard(alone, transcript: "I would like to say it")
                == [.tooLong("I would like to say it")])
    }

    @Test func otherScripts() {
        let alone = CalibrationPrompt([.word("Прия")])
        #expect(CalibrationAligner.heard(alone, transcript: "прия") == [.right])
        #expect(CalibrationAligner.heard(CalibrationPrompt([.word("Priya")]), transcript: "Прия") == [.form("Прия")])
    }
}
