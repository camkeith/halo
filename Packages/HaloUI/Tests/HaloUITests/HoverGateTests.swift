import CoreGraphics
import HaloUI
import Testing

@Suite struct HoverGateTests {
    @Test func fastPassDoesNotPeek() {
        var gate = HoverGate()
        // 1,500 pt/s horizontal sweep across the sensor in ~50 ms.
        var t = 0.0
        var x: CGFloat = 0
        while t <= 0.06 {
            _ = gate.handle(
                HoverGate.Sample(
                    time: t, location: CGPoint(x: x, y: 8), insideSensor: true,
                    insideKeepZone: true))
            t += 1.0 / 120.0
            x += 1500.0 / 120.0
        }
        #expect(gate.phase == .rest)
    }

    @Test func horizontalSweepAtTwoHundredBlocked() {
        var gate = HoverGate()
        var t = 0.0
        var x: CGFloat = 0
        while t <= 0.08 {
            _ = gate.handle(
                HoverGate.Sample(
                    time: t, location: CGPoint(x: x, y: 8), insideSensor: true,
                    insideKeepZone: true))
            t += 1.0 / 120.0
            x += 200.0 / 120.0
        }
        #expect(gate.phase == .rest)
    }

    @Test func slowPresencePeeksThenOpens() {
        var gate = HoverGate()
        var t = 0.0
        while t <= 0.35 {
            _ = gate.handle(
                HoverGate.Sample(
                    time: t, location: CGPoint(x: 100, y: 8), insideSensor: true,
                    insideKeepZone: true))
            t += 1.0 / 120.0
        }
        #expect(gate.phase == .open || gate.phase == .peek)
        // Continue to dwell open.
        while t <= 0.40 {
            _ = gate.handle(
                HoverGate.Sample(
                    time: t, location: CGPoint(x: 100, y: 8), insideSensor: true,
                    insideKeepZone: true))
            t += 1.0 / 120.0
        }
        #expect(gate.phase == .open)
    }

    /// A pointer that glides in and stops sends no more samples; re-sampling at each deadline still peeks and then
    /// opens the dial (QA F10).
    @Test func pointerAtRestOpensWhenTheHostSamplesAtEachDeadline() {
        var gate = HoverGate()
        let point = CGPoint(x: 100, y: 8)
        func sample(_ time: Double) {
            gate.handle(HoverGate.Sample(time: time, location: point, insideSensor: true, insideKeepZone: true))
        }
        // Glide in: the last motion sample arrives 10 ms after entering, then nothing.
        sample(0)
        sample(0.010)
        #expect(gate.phase == .rest)
        var now = 0.010
        var steps = 0
        while gate.phase != .open, let next = gate.nextDeadline(after: now), steps < 10 {
            now = next + 0.001
            sample(now)
            steps += 1
        }
        #expect(gate.phase == .open)
        #expect(now < 0.35)
    }

    @Test func nothingIsDueOutsideTheSensorOrOnceTheDialHolds() {
        var gate = HoverGate()
        #expect(gate.nextDeadline(after: 0) == nil)
        gate.click(at: 0)
        gate.handle(
            HoverGate.Sample(time: 0.01, location: CGPoint(x: 100, y: 8), insideSensor: true, insideKeepZone: true))
        #expect(gate.nextDeadline(after: 0.01) == nil)
        // Leaving the keep zone and stopping still closes after the exit grace.
        gate.handle(
            HoverGate.Sample(time: 0.02, location: CGPoint(x: 600, y: 300), insideSensor: false, insideKeepZone: false))
        let due = gate.nextDeadline(after: 0.02) ?? 0
        #expect(abs(due - 0.26) < 0.001)
        gate.handle(
            HoverGate.Sample(
                time: due + 0.001, location: CGPoint(x: 600, y: 300), insideSensor: false,
                insideKeepZone: false))
        #expect(gate.phase == .rest)
    }

    @Test func clickOpensFromRest() {
        var gate = HoverGate()
        gate.click(at: 0)
        #expect(gate.phase == .open)
    }

    @Test func clickOnlyBlocksDwellOpen() {
        var gate = HoverGate(clickOnly: true)
        var t = 0.0
        while t <= 0.5 {
            _ = gate.handle(
                HoverGate.Sample(
                    time: t, location: CGPoint(x: 100, y: 8), insideSensor: true,
                    insideKeepZone: true))
            t += 1.0 / 120.0
        }
        #expect(gate.phase == .peek)
        gate.click(at: t)
        #expect(gate.phase == .open)
    }

    @Test func menuOpenSuppressesPeek() {
        var gate = HoverGate()
        var t = 0.0
        while t <= 0.2 {
            _ = gate.handle(
                HoverGate.Sample(
                    time: t, location: CGPoint(x: 100, y: 8), insideSensor: true,
                    insideKeepZone: true, menuOpen: true, yBelowNotch: 0))
            t += 1.0 / 120.0
        }
        #expect(gate.phase == .rest)
        #expect(gate.menuGuardActive)
    }

    @Test func topEdgeNeedsTwoOutsideSamples() {
        var gate = HoverGate()
        gate.click(at: 0)
        #expect(gate.phase == .open)
        gate.pollTopEdge(outside: true, at: 0.08)
        #expect(gate.phase == .open)
        gate.pollTopEdge(outside: true, at: 0.16)
        #expect(gate.phase == .rest)
    }
}
