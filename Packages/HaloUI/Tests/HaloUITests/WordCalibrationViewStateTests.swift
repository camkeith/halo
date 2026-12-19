import HaloUI
import Testing

/// What the Teach Halo Your Words window says (add-word-calibration): no claim the check did not prove, the risk of
/// an ordinary word in plain words, and buttons named for what they do.
@Suite struct WordCalibrationViewStateTests {
    private typealias S = WordCalibrationViewState

    private func finding(_ result: S.Result, isOn: Bool = false) -> S.Finding {
        S.Finding(id: "1", word: "Priya", result: result, isOn: isOn)
    }

    @Test func wordsNeedOneValidEntry() {
        #expect(!S.Words(fields: ["", " "]).canContinue)
        #expect(S.Words(fields: ["", "Priya"]).canContinue)
        #expect(!S.Words(fields: ["Priya", "!"], notes: [1: S.Words.invalidNote]).canContinue)
    }

    @Test func theWordsStepSaysWhatComesNext() {
        #expect(S.Words(fields: [""]).sentence.hasSuffix("two or three short sentences."))
        #expect(S.Words(fields: [""], hasSentences: false).sentence.hasSuffix("You'll say each one aloud."))
    }

    @Test func readTitlesAndProgress() {
        let sentence = [S.Piece("Please put "), S.Piece("Priya", isWord: true), S.Piece(" on the list today.")]
        let word = [S.Piece("Priya", isWord: true)]
        #expect(S.Read(pieces: sentence, number: 2, count: 3, stage: .ready).progress == "Sentence 2 of 3")
        #expect(S.Read(pieces: word, number: 1, count: 2, stage: .ready).progress == "Word 1 of 2")
        #expect(S.Read(pieces: sentence, stage: .ready).progress == nil)
        #expect(S.Read(pieces: sentence, stage: .ready).title == "Read this aloud")
        #expect(S.Read(pieces: word, isCheck: true, stage: .ready).title == "Now say it to check")
        #expect(S.Read(pieces: sentence, isCheck: true, stage: .ready, saved: 1).progress == "Saved 1 spelling")
    }

    @Test func onlyAMishearingCanBeSaved() {
        let heard = "pre"
        #expect(finding(.misheard(heard)).canSave)
        #expect(finding(.common(heard)).canSave)
        #expect(finding(.removed(heard)).canSave)
        #expect(finding(.removed(heard)).line.contains("You removed that spelling"))
        for result in [
            S.Result.right, .saved(heard), .undone(heard), .otherWord(heard), .unreadable(heard), .symbols(heard),
            .tooLong(heard), .unclear, .missing,
        ] {
            #expect(!finding(result).canSave)
            #expect(finding(result).risk == nil)
        }
        #expect(
            finding(.common(heard)).risk
                == "\u{201C}pre\u{201D} is an everyday word or name. If you turn this on, Halo writes Priya every time it hears \u{201C}pre\u{201D}."
        )
        #expect(finding(.common("pre a")).risk?.contains("are everyday words or names") == true)
    }

    @Test func thePrimaryButtonNamesWhatItDoes() {
        #expect(
            S.Review(findings: [finding(.misheard("preya"), isOn: true)], newWords: 1).primaryTitle == "Save 1 Spelling"
        )
        #expect(S.Review(findings: [finding(.misheard("preya"))], newWords: 1).primaryTitle == "Add 1 Word")
        #expect(S.Review(findings: [finding(.common("pre"))]).primaryTitle == "Done")
        #expect(S.Review(findings: [finding(.right)]).sentence == "Halo already hears this right.")
        #expect(
            S.Review(findings: [finding(.right)], newWords: 2).sentence.hasSuffix("add 2 new words to your dictionary.")
        )
        #expect(
            S.Review(findings: [finding(.unclear)]).sentence == "Halo didn't catch everything. You can read it again.")
        #expect(S.Review(findings: [finding(.saved("preya"))]).sentence == "There is nothing new to correct.")
    }

    @Test func theOutcomeClaimsOnlyWhatWasChecked() {
        let right = S.Checked(word: "Priya", isRight: true)
        let wrong = S.Checked(word: "kubectl", isRight: false)
        #expect(S.Outcome(checked: [right], wrote: "").title == "That came out right")
        #expect(S.Outcome(checked: [right], wrote: "", unchecked: 2).sentence.hasSuffix("2 words still to check."))
        #expect(S.Outcome(checked: [right, wrong], wrote: "").title == "kubectl is still wrong")
        #expect(
            S.Outcome(checked: [wrong, .init(word: "Priya", isRight: false)], wrote: "").title
                == "These are still wrong")
        #expect(S.Outcome(checked: [right, wrong], wrote: "").sentence.contains("did not fix it"))
    }

    /// VoiceOver hears nothing from Halo while the microphone is open.
    @Test func nothingIsAnnouncedWhileListening() {
        let pieces = [S.Piece("Priya", isWord: true)]
        #expect(S(.read(.init(pieces: pieces, stage: .listening))).announcement.isEmpty)
        #expect(S(.read(.init(pieces: pieces, stage: .writing))).announcement.isEmpty)
        #expect(
            S(.read(.init(pieces: pieces, stage: .problem(.nothingHeard)))).announcement
                == S.Problem.nothingHeard.line)
        #expect(S(.review(.init(findings: [finding(.common("pre"))]))).announcement.contains("Halo heard"))
    }

    @Test func everyBlockAndProblemHasALine() {
        for block in [
            S.Block.microphone(denied: false), .microphone(denied: true), .modelMissing, .modelLoading, .libraryClosed,
            .dictating, .meeting,
        ] {
            #expect(!block.line.isEmpty)
        }
        #expect(S.Problem.allCases.allSatisfy { !$0.line.isEmpty })
        #expect(S.Block.microphone(denied: true).actionTitle == "Open System Settings")
        #expect(S.Block.dictating.actionTitle == nil)
    }
}
