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
        let output = TermRecall.Output("I sent it to Joaquin Nunez this morning")
        #expect(TermRecall.contains(output, TermRecall.term("Joaquín Núñez")))
        #expect(TermRecall.contains(output, TermRecall.term("joaquin")))
        #expect(!TermRecall.contains(output, TermRecall.term("Nunez Joaquin")))
        #expect(!TermRecall.contains(output, TermRecall.term("Jon")))
    }

    @Test func aTermWithoutALatinFoldIsNeverFound() {
        #expect(TermRecall.term("東芝").isEmpty)
        #expect(!TermRecall.contains(TermRecall.Output("東芝 said so"), TermRecall.term("東芝")))
    }

    @Test func aTermLongerThanTheOutputIsNotFound() {
        #expect(!TermRecall.contains(TermRecall.Output("Hirata"), TermRecall.term("Hirata Brough")))
    }

    @Test func easyTermsAreTheOnesUltraAlreadyWrote() {
        let split = TermRecall.split(
            spoken: ["Hirata", "Kioxia", "Asahi Shimbun"], plain: "Hirata told the Asahi Shimbun about kioxia")
        #expect(split.easy == ["Hirata", "Kioxia", "Asahi Shimbun"])
        #expect(split.hard.isEmpty)
    }

    @Test func aNameUltraMissedIsHard() {
        let split = TermRecall.split(spoken: ["Hatazawa", "Hirata"], plain: "Hata Zawa spoke with Hirata")
        #expect(split.hard == ["Hatazawa"])
        #expect(split.easy == ["Hirata"])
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
