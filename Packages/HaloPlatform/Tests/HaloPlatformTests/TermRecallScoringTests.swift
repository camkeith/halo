import Foundation
import HaloCore
import Testing

@testable import HaloPlatform

/// The dictionary-recall benchmark's pure scoring (add-dictionary-recall-bench D3) on invented text, so the split and
/// the counting are checked in every run while the measurement itself stays opt-in.
struct TermRecallScoringTests {
    @Test func wordsAreRunsOfLettersAndDigits() {
        #expect(
            TermRecall.words("Cameron's note, dated 2026-12-21.") == [
                "Cameron", "s", "note", "dated", "2026", "12", "21",
            ])
    }

    @Test func aTermMatchesConsecutiveWordsByFold() {
        let output = TermRecall.Output("I sent it to Cameron Zorvane this morning")
        #expect(TermRecall.contains(output, TermRecall.term("Cámeron Zörvane")))
        #expect(TermRecall.contains(output, TermRecall.term("cameron")))
        #expect(!TermRecall.contains(output, TermRecall.term("Zorvane Cameron")))
        #expect(!TermRecall.contains(output, TermRecall.term("Jon")))
    }

    @Test func aTermWithoutALatinFoldIsNeverFound() {
        #expect(TermRecall.term("日本語").isEmpty)
        #expect(!TermRecall.contains(TermRecall.Output("日本語 it said"), TermRecall.term("日本語")))
    }

    @Test func aTermLongerThanTheOutputIsNotFound() {
        #expect(!TermRecall.contains(TermRecall.Output("Cameron"), TermRecall.term("Cameron Jon")))
    }

    @Test func easyTermsAreTheOnesUltraAlreadyWrote() {
        let split = TermRecall.split(
            spoken: ["Cameron", "Zorvane", "Vexlight Loom"], plain: "Cameron told the Vexlight Loom team about zorvane")
        #expect(split.easy == ["Cameron", "Zorvane", "Vexlight Loom"])
        #expect(split.hard.isEmpty)
    }

    @Test func aNameUltraMissedIsHard() {
        let split = TermRecall.split(spoken: ["Quillbrook", "Cameron"], plain: "Quill Brook spoke with Cameron")
        #expect(split.hard == ["Quillbrook"])
        #expect(split.easy == ["Cameron"])
    }

    @Test func falseAlarmsAreCountedPerThousandReferenceWords() {
        #expect(TermRecall.perThousand(3, referenceWords: 1_500) == 2.0)
        #expect(TermRecall.perThousand(0, referenceWords: 0) == 0)
    }

    @Test func sharesAreStoredAsPercentWithOneDecimal() {
        #expect(TermRecall.percent(41, of: 71) == 57.7)
        #expect(TermRecall.percent(0, of: 0) == 0)
        #expect(TermRecall.percent(71, of: 71) == 100)
    }
}
