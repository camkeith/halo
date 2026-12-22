import Foundation
import HaloCore
import HaloPlatform
import Testing

/// The controller's part of writing styles (add-writing-styles-and-languages D4, D8, D12): the period that goes back
/// in front of the next dictation, the signs read from the same field, and the codes of the done line.
@MainActor
struct DictationControllerStyleTests {
    @MainActor private final class Reports {
        var all: [(kind: WritingKind, signs: [StyleSign])] = []
    }

    private let rig = DictationRig()
    private let reports = Reports()

    /// Notes as a personal message: Halo leaves out its final period.
    init() {
        rig.cleanupSettings.move("com.apple.Notes", to: .personal)
        rig.cleanupSettings.onStyleSigns = { [reports] _, kind, signs in reports.all.append((kind, signs)) }
        rig.controller.startListening()
    }

    /// One dictation of `text` with `before` read in front of the caret.
    private func dictate(_ text: String, before: String?, after: String = "", region: String? = nil) async {
        rig.speech.setDefaultText(text)
        rig.ax.setContext(
            ContextRead(
                caret: before.map { ContextCaret(before: String($0.suffix(16)), after: after) }, around: before,
                aroundCaret: before?.utf16.count, fieldRegion: region))
        let written = field
        await DictationControllerTests.dictate(rig)
        #expect(await eventually { field != written })
    }

    private var field: String { rig.world.snapshot.value.value }

    @Test func aSecondDictationInTheSameMessagePutsThePeriodBack() async {
        await dictate("Cameron is late.", before: "Hi ")
        #expect(field == "Hi Cameron is late")
        await dictate("Be there at five.", before: "Hi Cameron is late")
        #expect(field == "Hi Cameron is late. Be there at five")
        // What Halo keeps is the dictation, without the mark it put back.
        #expect(rig.controller.lastTranscript?.text == "Be there at five")
        #expect(rig.controller.insertionTiming.insertedText == ". Be there at five")
        // And a third goes on from the second.
        await dictate("Bring the deck.", before: "Hi Cameron is late. Be there at five")
        #expect(field == "Hi Cameron is late. Be there at five. Bring the deck")
    }

    @Test func typingInBetweenOrNoContextPutsNothingBack() async {
        await dictate("Cameron is late.", before: "Hi ")
        await dictate("Be there at five.", before: "Hi Cameron is late!")
        #expect(rig.controller.insertionTiming.insertedText == " Be there at five")
        await dictate("Cameron is late.", before: "Hi ")
        await dictate("Be there at five.", before: nil)
        #expect(rig.controller.insertionTiming.insertedText == "Be there at five")
    }

    @Test func anotherFieldAndAStartWithPunctuationPutNothingBack() async {
        await dictate("Cameron is late.", before: "Hi ")
        await dictate("... or not.", before: "Hi Cameron is late")
        #expect(rig.controller.insertionTiming.insertedText.hasPrefix("..."))
        await dictate("Cameron is late.", before: "Hi ")
        rig.ax.setFocus(focus(.native, token: 2), pid: DictationRig.notes.pid)
        await dictate("Be there at five.", before: "Hi Cameron is late")
        #expect(!rig.controller.insertionTiming.insertedText.hasPrefix("."))
    }

    /// The focus moves to another app while the model works on a dictation that would put a period back: the words are
    /// cleaned again for that app and go there without it.
    @Test func aTargetThatMovesDuringCleanupGetsNoPeriod() async {
        await dictate("Cameron is late.", before: "Hi ")
        rig.cleanup.answer(.hang)
        let second = Task { await dictate("Be there at five.", before: "Hi Cameron is late") }
        #expect(await eventually { rig.cleanup.hungCount == 1 })
        rig.frontmost = DictationRig.mail
        rig.cleanup.answer(.failure(.modelNotReady))
        rig.cleanup.releaseHung()
        await second.value
        #expect(rig.controller.lastOutcome == .inserted(.verified))
        #expect(rig.controller.insertionTiming.insertedText == "Be there at five.")
    }

    /// Words that went into Halo's own window came last, so the place in the other app is forgotten.
    @Test(arguments: [false, true])
    func wordsInHalosOwnWindowForgetThePlace(composer usesComposer: Bool) async {
        await dictate("Cameron is late.", before: "Hi ")
        let note = FakeOwnTarget()
        let composer = DictationControllerInProcessTests.FakeComposer()
        if usesComposer {
            rig.controller.inProcessTarget = composer.provider
        } else {
            rig.inserter.ownTarget = { note }
        }
        rig.speech.setDefaultText("See the note.")
        let settled = rig.controller.lastOutcomeDate
        rig.fnDown()
        #expect(await rig.waitForListening())
        // The composer takes no clipboard snapshot, so it schedules one sleep less.
        #expect(await eventually { rig.clock.sleepers == (usesComposer ? 2 : 3) })
        rig.advance(.milliseconds(300))
        rig.fnUp()
        #expect(await eventually { rig.controller.lastOutcomeDate != settled })
        rig.advance(.seconds(2))
        #expect((usesComposer ? composer.words : note.inserted).count == 1)

        rig.controller.inProcessTarget = nil
        rig.inserter.ownTarget = { nil }
        await dictate("Be there at five.", before: "Hi Cameron is late")
        #expect(!rig.controller.insertionTiming.insertedText.hasPrefix("."))
    }

    /// A look at another app in between does not lose the place.
    @Test func theMemoOutlivesALookAtAnotherApp() async {
        await dictate("Cameron is late.", before: "Hi ")
        rig.controller.dropInsertionRecord(unlessIn: DictationRig.mail.pid)
        await dictate("Be there at five.", before: "Hi Cameron is late")
        #expect(rig.controller.insertionTiming.insertedText == ". Be there at five")
    }

    @Test func aKindThatKeepsItsPeriodHasNothingToPutBack() async {
        rig.cleanupSettings.move("com.apple.Notes", to: .email)
        await dictate("Cameron is late.", before: "Hi ")
        await dictate("Be there at five.", before: "Hi Cameron is late.")
        #expect(field == "Hi Cameron is late. Be there at five.")
    }

    @Test func anEditInTheSameFieldIsReportedWithItsKind() async {
        await dictate("Jon has the deck.", before: "Hi ")
        #expect(field == "Hi Jon has the deck")
        #expect(reports.all.isEmpty)
        // The owner put the period back before dictating again.
        await dictate("See you.", before: "Hi Jon has the deck.", region: "Hi Jon has the deck.")
        #expect(await eventually { reports.all.count == 1 })
        #expect(reports.all.first?.kind == .personal)
        #expect(reports.all.first?.signs == [StyleSign(trait: .finalPeriod, value: .keep)])
    }

    @Test(arguments: ["learning off", "cleanup off", "rules only", "chosen"])
    func nothingIsReportedWhen(_ condition: String) async {
        switch condition {
        case "learning off": rig.personalization.learn = false
        case "cleanup off": rig.cleanupSettings.enabled = false
        case "rules only": rig.cleanupSettings.add("com.apple.Notes")
        default: rig.cleanupSettings.setFinalPeriod(.never, for: .personal)
        }
        await dictate("Jon has the deck.", before: "Hi ")
        let written = field
        await dictate(
            "See you.", before: written + "!",
            region: written.hasSuffix(".") ? "Hi Jon has the deck" : "Hi Jon has the deck.")
        #expect(reports.all.isEmpty)
    }

    @Test func theDoneLineCarriesTheStyleCodes() {
        var cleaned = CleanedTranscript(
            transcript: "on my way", text: "On my way", route: .rules, reason: .tooLong, trip: nil, modelID: nil,
            milliseconds: 1, kind: .personal, droppedFinalPeriod: true)
        func line(_ cleaned: CleanedTranscript?) -> String {
            DictationController.doneLine(
                mode: .pushToTalk, outcome: ("inserted", "none"), insertion: nil, engine: .ultra,
                audioMilliseconds: 900, endToInsertMilliseconds: 140, pauses: 0, cleanup: cleaned)
        }
        #expect(line(cleaned).hasSuffix(" kind=personal period=dropped"))
        cleaned.periodRepaired = true
        #expect(line(cleaned).hasSuffix(" kind=personal period=repaired"))
        #expect(line(nil).hasSuffix(" kind=none period=none"))
    }
}
