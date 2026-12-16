import Foundation
import HaloCore
import HaloPlatform
import Testing

/// `DictationController.replaceLastTranscript(id:text:)` (add-dictation-history D7, task 5.3).
@MainActor
struct LastTranscriptTests {
    private let rig = DictationRig()

    private var controller: DictationController { rig.controller }

    /// One push-to-talk dictation that is copied (typing is off), so the field still reads "Hi ".
    private func dictateCopied() async -> UUID? {
        let log = SignalLog(controller.signals())
        rig.scope = .notGranted
        controller.startListening()
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.clock.sleepers == 3 })
        rig.advance(.milliseconds(300))
        rig.fnUp()
        #expect(await eventually { log.settled.count == 1 })
        rig.scope = .full
        return log.keyDowns.first
    }

    @Test func aMatchingIDReplacesTheTextOnly() async throws {
        let id = try #require(await dictateCopied())
        let before = try #require(controller.lastTranscript)
        #expect(before.sessionID == id)
        controller.replaceLastTranscript(id: id, text: "Hello there.")
        let after = try #require(controller.lastTranscript)
        #expect(after.text == "Hello there.")
        #expect(after.language == before.language)
        #expect(after.time == before.time)
        #expect(after.cancelled == before.cancelled)
        #expect(after.sessionID == id)
    }

    @Test func anotherIDChangesNothing() async throws {
        _ = try #require(await dictateCopied())
        let before = controller.lastTranscript
        controller.replaceLastTranscript(id: UUID(), text: "Hello there.")
        #expect(controller.lastTranscript == before)
        #expect(controller.lastTranscript?.text == "hello there")
    }

    @Test func deletingQueuedWordsDoesNotCancelAnUnrelatedPaste() async throws {
        let id = try #require(await dictateCopied())
        controller.replaceLastTranscript(id: id, text: "Deleted words.")
        controller.pasteLast()
        controller.forgetDictations([id])
        #expect(controller.lastTranscript == nil)

        let retained = try #require(await dictateCopied())
        controller.replaceLastTranscript(id: retained, text: "Retained words.")
        controller.pasteLast()
        controller.forgetDictations([id])
        #expect(controller.lastTranscript?.sessionID == retained)
        #expect(await eventually { rig.world.snapshot.value.value == "Hi Retained words." })
    }

    @Test func pasteLastInsertsTheReplacedText() async throws {
        let id = try #require(await dictateCopied())
        #expect(rig.world.snapshot.value.value == "Hi ")
        controller.replaceLastTranscript(id: id, text: "Hello there.")
        controller.pasteLast()
        #expect(await eventually { rig.world.snapshot.value.value == "Hi Hello there." })
    }
}
