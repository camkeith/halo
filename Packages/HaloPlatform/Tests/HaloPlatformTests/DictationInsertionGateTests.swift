import Foundation
import HaloCore
import Testing

@testable import HaloPlatform

/// add-voice-commands slice 2, audit note 1: a dictation finished while a voice command writes into another app waits
/// for that write, then reads its target again; with no command writing it takes the same path as before.
@MainActor
struct DictationInsertionGateTests {
    private let rig = DictationRig()
    private var controller: DictationController { rig.controller }

    private func dictate() async {
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.clock.sleepers == 3 })
        rig.advance(.milliseconds(300))
        rig.fnUp()
    }

    @Test func withNoCommandWritingTheGateIsCheckedOnceAndNothingWaits() async {
        let gate = InsertionGate()
        controller.insertionGate = gate
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(rig.world.snapshot.value.value == "Hi hello there")
        #expect(gate.checks == 1 && gate.waits == 0)
    }

    @Test func aDictationFinishedDuringACommandWriteInsertsAfterIt() async {
        let gate = InsertionGate()
        controller.insertionGate = gate
        controller.startListening()
        gate.hold()
        await dictate()
        #expect(await eventually { gate.waiting == 1 })
        if case .finalizing = controller.state {} else { Issue.record("not finalizing: \(controller.state)") }
        #expect(rig.world.snapshot.value.value == "Hi ")
        // The command's text lands, then it lets go.
        rig.world.update { $0.value = TextState(value: "Hi Sure, Friday works.", caret: 22) }
        gate.release()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(rig.world.snapshot.value.value == "Hi Sure, Friday works.hello there")
        #expect(gate.waits == 1)
    }

    @Test func aCommandWriteThatNeverEndsHoldsTheWordsForPasteLast() async {
        let gate = InsertionGate()
        controller.insertionGate = gate
        controller.startListening()
        gate.hold()
        await dictate()
        #expect(await eventually { gate.waiting == 1 })
        // The wait's own timer is set before the clock moves.
        #expect(await eventually { rig.clock.hasPendingSleep(dueIn: DictationController.commandWriteLimit) })
        rig.advance(DictationController.commandWriteLimit)
        #expect(await rig.waitFor { $0 == .failed(.notInserted(.interrupted, appName: "Notes")) })
        #expect(rig.world.snapshot.value.value == "Hi ")
        #expect(controller.lastTranscript?.text == "hello there")
    }

    /// After the wait the target is read again (D7): a password field there refuses the words.
    @Test func afterTheWaitAPasswordFieldRefusesTheWords() async {
        let gate = InsertionGate()
        controller.insertionGate = gate
        controller.startListening()
        gate.hold()
        await dictate()
        #expect(await eventually { gate.waiting == 1 })
        rig.ax.setFocus(focus(.native, secure: true), pid: DictationRig.notes.pid)
        gate.release()
        #expect(await rig.waitFor { $0 == .failed(.notInserted(.secureField, appName: "Notes")) })
        #expect(rig.world.snapshot.value.value == "Hi ")
    }

    @Test func theGateReleasesEveryWaiterOnlyWhenTheLastHoldEnds() async {
        let gate = InsertionGate()
        #expect(await gate.waitForRelease(limit: .seconds(1)) { _ in })
        gate.hold()
        gate.hold()
        let first = Task { await gate.waitForRelease(limit: .seconds(60)) { try? await Task.sleep(for: $0) } }
        #expect(await eventually { gate.waiting == 1 })
        gate.release()
        #expect(gate.waiting == 1)
        gate.release()
        #expect(await first.value)
        // An extra release does nothing.
        gate.release()
        #expect(!gate.isHeld)
    }
}
