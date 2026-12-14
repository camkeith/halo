import Foundation
import HaloUI
import Testing

/// The expanded body's click gate (improve-notch-island D9, task 4.3), on an injected clock.
@Suite struct BodyClickGateTests {
    @Test func theOpenDelayIsUnfoldsNinetyFivePercentTime() {
        let t95 = IslandMovement.settlingTime(spring: .unfold, remainingFraction: 0.05)
        #expect(abs(BodyClickGate.openDelay - t95) <= 0.001)
    }

    @Test func rejectsEarlyClicksAndAcceptsFrom242Milliseconds() {
        var gate = BodyClickGate()
        let open = 100.0
        gate.openStarted = open
        #expect(!gate.accepts(at: open + 0.150, reveal: .open))
        #expect(!gate.accepts(at: open + 0.241, reveal: .open))
        #expect(gate.accepts(at: open + 0.242, reveal: .open))
        #expect(gate.accepts(at: open + 0.242, reveal: .notice))
        #expect(!gate.accepts(at: open + 0.242, reveal: .closed))
    }

    @Test func rejectsForThreeHundredMillisecondsAfterASwap() {
        var gate = BodyClickGate()
        gate.openStarted = 0
        let swap = 5.0
        gate.swappedAt = swap
        #expect(!gate.accepts(at: swap, reveal: .open))
        #expect(!gate.accepts(at: swap + 0.150, reveal: .open))
        #expect(!gate.accepts(at: swap + 0.299, reveal: .open))
        #expect(gate.accepts(at: swap + 0.300, reveal: .open))
    }

    @Test func aSwapDuringTheOpenKeepsTheLaterLimit() {
        var gate = BodyClickGate()
        gate.openStarted = 0
        gate.swappedAt = 0.1
        #expect(!gate.accepts(at: 0.25, reveal: .open))
        #expect(gate.accepts(at: 0.4, reveal: .open))
    }

    @Test func noClicksOnceTheCloseStarts() {
        var gate = BodyClickGate()
        gate.openStarted = 0
        gate.closeAt = 1
        #expect(gate.accepts(at: 0.9, reveal: .open))
        #expect(!gate.accepts(at: 1, reveal: .open))
    }
}
