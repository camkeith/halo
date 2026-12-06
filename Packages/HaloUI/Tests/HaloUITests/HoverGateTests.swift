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
