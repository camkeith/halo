import Carbon.HIToolbox
import CoreGraphics
import Foundation
import HaloData
import HaloPlatform
import Testing

@testable import Halo

/// Background notes work waits while a dictation runs (add-notes-editor D22): held from `keyDown` until 1 s after
/// `settled`, on a test clock.
@Suite @MainActor struct NotesWorkGateTests {
    @Test func ignoredModifierReleasesWaitersOnlyAfterTheInputQueueDrains() async throws {
        let gate = NotesWorkGate()
        let admission = gate.workAdmission
        let flags = CGEventFlags.maskSecondaryFn
        let event = KeyEvent.flags(keyCode: CGKeyCode(kVK_Function), flags: flags, machTime: 10)
        admission.willDeliverModifier(flags)
        admission.willDeliverModifier(flags)
        #expect(gate.isHeld && !gate.canPublishVaultWrite)

        var waiting = false
        var resumed = false
        let waiter = Task {
            waiting = true
            try await gate.waitForVaultWork()
            resumed = true
        }
        defer { waiter.cancel() }
        try await waitUntil { waiting }

        #expect(!admission.finishHandling(event))
        gate.inputDrained()
        #expect(gate.isHeld && !resumed)
        #expect(admission.finishHandling(event))
        gate.inputDrained()
        try await waitUntil { resumed }
        try await waiter.value
        #expect(!gate.isHeld && gate.canPublishVaultWrite)
    }

    @Test func aDeliveredPressHandsOffToTheSessionAndItsHoldOver() async throws {
        let clock = TestClock()
        let gate = NotesWorkGate(clock: clock)
        let session = UUID()
        let flags = CGEventFlags.maskSecondaryFn
        gate.workAdmission.willDeliverModifier(flags)
        gate.keyDown(session)
        #expect(gate.workAdmission.finishHandling(.flags(keyCode: CGKeyCode(kVK_Function), flags: flags, machTime: 10)))
        gate.inputDrained()
        #expect(gate.isHeld && !gate.canPublishVaultWrite)

        gate.settled(session)
        try await waitUntil { clock.sleepers == 1 }
        clock.advance(by: .milliseconds(999))
        #expect(gate.isHeld && !gate.canPublishVaultWrite)
        clock.advance(by: .milliseconds(1))
        try await waitUntil { gate.canPublishVaultWrite }
    }

    @Test func holdsFromKeyDownUntilOneSecondAfterSettled() async throws {
        let clock = TestClock()
        let gate = NotesWorkGate(clock: clock)
        let session = UUID()
        #expect(!gate.isHeld)
        #expect(gate.canPublishVaultWrite)

        gate.keyDown(session)
        #expect(gate.isHeld)
        let waiter = Task { await gate.waitUntilOpen() }
        gate.settled(session)
        try await waitUntil { clock.sleepers == 1 }
        clock.advance(by: .milliseconds(999))
        try await Task.sleep(for: .milliseconds(20))
        #expect(gate.isHeld)
        #expect(!gate.canPublishVaultWrite)

        clock.advance(by: .milliseconds(1))
        await waiter.value
        #expect(!gate.isHeld)
        #expect(gate.canPublishVaultWrite)
    }

    @Test func overlappingSessionsHoldUntilTheLastIsReleased() async throws {
        let clock = TestClock()
        let gate = NotesWorkGate(clock: clock)
        let first = UUID()
        let second = UUID()
        gate.keyDown(first)
        gate.settled(first)
        try await waitUntil { clock.sleepers == 1 }
        gate.keyDown(second)
        clock.advance(by: .seconds(1))
        try await Task.sleep(for: .milliseconds(20))
        #expect(gate.isHeld)

        gate.settled(second)
        try await waitUntil { clock.sleepers == 1 }
        clock.advance(by: .seconds(1))
        try await waitUntil { !gate.isHeld }
    }

    @Test func aNewKeyDownBeforeTheReleaseKeepsItHeld() async throws {
        let clock = TestClock()
        let gate = NotesWorkGate(clock: clock)
        let session = UUID()
        gate.keyDown(session)
        gate.settled(session)
        try await waitUntil { clock.sleepers == 1 }
        gate.keyDown(session)
        clock.advance(by: .seconds(2))
        try await Task.sleep(for: .milliseconds(20))
        #expect(gate.isHeld)
    }

    @Test func vaultWorkCanBeCancelledWithoutOpeningTheGate() async throws {
        let clock = TestClock()
        let gate = NotesWorkGate(clock: clock)
        let session = UUID()
        gate.keyDown(session)
        var entered = 0
        var resumed = false
        let cancelled = Task {
            entered += 1
            try await gate.waitForVaultWork()
        }
        let remaining = Task {
            entered += 1
            try await gate.waitForVaultWork()
            resumed = true
        }
        defer {
            cancelled.cancel()
            remaining.cancel()
        }
        try await waitUntil { entered == 2 }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(gate.isHeld)
        #expect(!resumed)

        gate.settled(session)
        try await waitUntil { clock.sleepers == 1 }
        clock.advance(by: .seconds(1))
        try await waitUntil { resumed }
        try await remaining.value
    }

    /// Idle saves wait while held; a blur save commits at once.
    @Test func aBlurSaveDuringAHoldCommitsAtOnce() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Draft", at: rig.instant)
        let session = try await rig.open(id)
        let dictation = UUID()
        rig.gate.keyDown(dictation)

        type("idle", in: session.view)
        // The idle save and the 10 s maximum wait.
        try await waitUntil { rig.clock.sleepers == 2 }
        rig.clock.advance(by: .seconds(2))
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await rig.body(id) == "")

        await session.didBlur()
        #expect(try await rig.body(id) == "idle")
        #expect(rig.gate.isHeld)

        rig.gate.settled(dictation)
        try await waitUntil { rig.clock.sleepers == 1 }
        rig.clock.advance(by: .seconds(1))
        try await waitUntil { !rig.gate.isHeld }
    }
}
