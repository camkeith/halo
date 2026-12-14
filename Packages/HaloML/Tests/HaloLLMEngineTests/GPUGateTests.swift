import Foundation
import Testing

@testable import HaloLLMEngine

/// The service's dictation gate with a hand-moved clock (add-llm-service D9, task 6.1).
@Suite(.timeLimit(.minutes(1))) struct GPUGateTests {
    let clock = ManualClock()
    let gate: GPUGate

    init() {
        gate = GPUGate(now: clock.now, watchdogInterval: nil)
    }

    @Test func anOlderSequenceIsIgnored() async {
        await gate.setGuard(held: true, sequence: 2)
        await gate.setGuard(held: false, sequence: 1)
        #expect(await gate.isHeld)
        #expect(gate.flag.isHeld)
        await gate.setGuard(held: false, sequence: 3)
        #expect(!(await gate.isHeld))
        #expect(!gate.flag.isHeld)
        await gate.setGuard(held: true, sequence: 2)
        #expect(!(await gate.isHeld))
    }

    @Test func heartbeatsKeepItHeldForTenMinutes() async {
        await gate.setGuard(held: true, sequence: 1)
        for second in stride(from: 5, through: 600, by: 5) {
            clock.advance(by: .seconds(5))
            if second % 20 == 0 { await gate.setGuard(held: true, sequence: 1) }
            await gate.checkSilence()
            #expect(await gate.isHeld, "released at \(second) s")
        }
    }

    @Test func fortyFiveSilentSecondsRelease() async {
        await gate.setGuard(held: true, sequence: 1)
        clock.advance(by: .seconds(44))
        await gate.checkSilence()
        #expect(await gate.isHeld)
        clock.advance(by: .seconds(1))
        await gate.checkSilence()
        #expect(!(await gate.isHeld))
    }

    @Test func invalidationReleasesAndAcceptsANewClient() async {
        await gate.setGuard(held: true, sequence: 9)
        await gate.connectionInvalidated()
        #expect(!(await gate.isHeld))
        await gate.setGuard(held: true, sequence: 1)
        #expect(await gate.isHeld)
    }

    @Test func replacementHoldSurvivesOldOwnerTeardown() async {
        let old = UUID()
        let replacement = UUID()
        await gate.setGuard(held: true, sequence: 100, session: old)
        await gate.setGuard(held: true, sequence: 2, session: replacement)
        await gate.connectionInvalidated(session: old)
        #expect(gate.flag.isHeld)
        await gate.connectionInvalidated(session: replacement)
        #expect(!gate.flag.isHeld)
    }

    @Test func replacementHoldIgnoresItsOwnStaleRelease() async {
        let replacement = UUID()
        await gate.setGuard(held: true, sequence: 2, session: replacement)
        await gate.setGuard(held: false, sequence: 1, session: replacement)
        #expect(gate.flag.isHeld)
        await gate.setGuard(held: false, sequence: 3, session: replacement)
        #expect(!gate.flag.isHeld)
    }

    @Test func aDifferentConnectionCannotRenewAnExpiredHold() async {
        let owner = UUID()
        let unrelated = UUID()
        await gate.setGuard(held: true, sequence: 1, session: owner)
        clock.advance(by: GPUGate.silenceRelease)
        await gate.setGuard(held: true, sequence: 1, session: unrelated)
        await gate.checkSilence()
        #expect(gate.flag.isHeld)
        await gate.connectionInvalidated(session: unrelated)
        #expect(!gate.flag.isHeld)
    }

    @Test func waitUntilOpenReturnsAtOnceWhenOpenAndOnRelease() async {
        #expect(await gate.waitUntilOpen() == false)
        await gate.setGuard(held: true, sequence: 1)
        let gate = gate
        let waiter = Task { await gate.waitUntilOpen() }
        try? await Task.sleep(for: .milliseconds(50))
        await gate.setGuard(held: false, sequence: 2)
        #expect(await waiter.value)
    }

    @Test func aCancelledWaitReturns() async {
        await gate.setGuard(held: true, sequence: 1)
        let gate = gate
        let waiter = Task { await gate.waitUntilOpen() }
        try? await Task.sleep(for: .milliseconds(50))
        waiter.cancel()
        _ = await waiter.value
        #expect(await gate.isHeld)
    }

    @Test func heldTimeAccumulates() async {
        await gate.setGuard(held: true, sequence: 1)
        clock.advance(by: .seconds(3))
        #expect(await gate.heldDuration == .seconds(3))
        await gate.setGuard(held: false, sequence: 2)
        clock.advance(by: .seconds(5))
        #expect(await gate.heldDuration == .seconds(3))
    }
}
