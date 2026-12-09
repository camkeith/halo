import CoreGraphics
import HaloUI
import Testing

/// Hover intent (improve-notch-island D10, report 17 §3.5). Every case runs on an injected clock.
@Suite struct HoverGateTests {
    private static let frame = 1.0 / 120

    private func move(
        _ gate: inout HoverGate, at time: Double, x: CGFloat = 100, y: CGFloat = 8,
        region: HoverGate.Region = .target, buttons: Int = 0, menuOpen: Bool = false, below: CGFloat = 0
    ) {
        gate.pointerMoved(
            HoverGate.Sample(
                time: time, location: CGPoint(x: x, y: y), region: region, pressedButtons: buttons,
                menuOpen: menuOpen, yBelowNotch: below))
    }

    /// Ticks every display frame through `end` and returns every phase seen on the way.
    @discardableResult
    private func still(_ gate: inout HoverGate, from start: Double, to end: Double) -> Set<String> {
        var seen: Set<String> = []
        var t = start
        while t <= end + 1e-9 {
            seen.insert("\(gate.tick(at: t))")
            t += Self.frame
        }
        return seen
    }

    // MARK: Sweep filter and Aware

    @Test func fastPassDoesNotShowAware() {
        var gate = HoverGate()
        var t = 0.0
        var x: CGFloat = 0
        while t <= 0.06 {
            move(&gate, at: t, x: x)
            t += Self.frame
            x += 1500 * CGFloat(Self.frame)
        }
        #expect(gate.phase == .rest)
    }

    @Test func horizontalSweepAtTwoHundredIsBlocked() {
        var gate = HoverGate()
        var t = 0.0
        var x: CGFloat = 0
        while t <= 0.08 {
            move(&gate, at: t, x: x)
            t += Self.frame
            x += 200 * CGFloat(Self.frame)
        }
        #expect(gate.phase == .rest)
    }

    @Test func aSlowReachShowsAwareThenOpens() {
        var gate = HoverGate()
        var t = 0.0
        var sawAware = false
        while t <= 0.35 {
            move(&gate, at: t)
            if gate.phase == .aware { sawAware = true }
            t += Self.frame
        }
        #expect(sawAware)
        #expect(gate.phase == .open)
        #expect(!gate.pinned)
    }

    @Test func awareLeavesOneHundredMillisecondsAfterExit() {
        var gate = HoverGate()
        move(&gate, at: 0)
        gate.tick(at: 0.05)
        #expect(gate.phase == .aware)
        move(&gate, at: 0.06, region: .outside)
        gate.tick(at: 0.15)
        #expect(gate.phase == .aware)
        gate.tick(at: 0.161)
        #expect(gate.phase == .rest)
    }

    // MARK: Arming

    /// A parked pointer through a push-to-talk dictation (Ready, land, rest) opens nothing; one fresh move
    /// inside then re-arms, and the dial opens within 300 ms.
    @Test func stationaryPointerThroughReadyLandAndRestOpensNothing() {
        var gate = HoverGate()
        move(&gate, at: 0)
        gate.shapeChanged(to: .compact, byPointer: false, at: 0.01)  // the hotkey: capture wings
        let during = still(&gate, from: 0.01, to: 3)
        gate.shapeChanged(to: .compact, byPointer: false, at: 3)  // Ready
        still(&gate, from: 3, to: 3.42)
        gate.shapeChanged(to: .none, byPointer: false, at: 3.42)  // land, rest
        let after = still(&gate, from: 3.42, to: 8)
        #expect(during == ["rest"] && after == ["rest"], "during \(during), after \(after)")
        #expect(!gate.armed)

        move(&gate, at: 8.5, x: 101)
        still(&gate, from: 8.5, to: 8.8)
        #expect(gate.phase == .open)
    }

    @Test func captureWingsAppearingUnderAStillPointerOpenNothing() {
        var gate = HoverGate()
        move(&gate, at: 0)
        gate.shapeChanged(to: .compact, byPointer: false, at: 0.02)
        let seen = still(&gate, from: 0.02, to: 4)
        #expect(seen == ["rest"])
        #expect(!gate.acknowledging)
    }

    @Test func escClosingAPinnedDialUnderAStillPointerOpensNothing() {
        var gate = HoverGate()
        move(&gate, at: 0)
        gate.openPinned(at: 0.01)
        #expect(gate.phase == .open && gate.pinned)
        still(&gate, from: 0.01, to: 1)
        #expect(gate.phase == .open)
        gate.dismiss(at: 1)  // Esc
        let seen = still(&gate, from: 1, to: 6)
        #expect(seen == ["rest"])
    }

    @Test func aNoticeTimingOutUnderAStillPointerOpensNothing() {
        var gate = HoverGate()
        move(&gate, at: 0)
        gate.shapeChanged(to: .compact, byPointer: false, at: 0.01)
        #expect(!gate.pausesNoticeCountdown)
        still(&gate, from: 0.01, to: 4)
        gate.shapeChanged(to: .none, byPointer: false, at: 4)  // timed out
        let seen = still(&gate, from: 4, to: 9)
        #expect(seen == ["rest"])
    }

    /// Over compact wings only the dwell opens, so the 300 ms are exact.
    @Test func oneFreshMoveInsideThenThreeHundredMillisecondsOpens() {
        var gate = HoverGate()
        gate.shapeChanged(to: .compact, byPointer: false, at: 0)
        move(&gate, at: 1)
        still(&gate, from: 1, to: 1.29)
        #expect(gate.phase == .aware && gate.acknowledging)
        gate.tick(at: 1.3)
        #expect(gate.phase == .open)
    }

    @Test func aPointerInACoveredBandArmsNothing() {
        var gate = HoverGate()
        gate.shapeChanged(to: .compact, byPointer: false, at: 0)
        var t = 0.0
        var x: CGFloat = 20
        while t <= 1.5 {
            move(&gate, at: t, x: x, region: .coveredBand)
            #expect(!gate.armed && gate.phase == .rest)
            t += 0.02
            x += 0.2
        }
        gate.tick(at: 2)
        #expect(gate.phase == .rest && !gate.acknowledging)
    }

    // MARK: The compact hover acknowledgement

    @Test func compactWingsAcknowledgeAnArmedPointerAndReverseAfterExit() {
        var gate = HoverGate()
        gate.shapeChanged(to: .compact, byPointer: false, at: 0)
        move(&gate, at: 1)
        gate.tick(at: 1.05)
        #expect(gate.acknowledging)
        move(&gate, at: 1.1, region: .outside)
        gate.tick(at: 1.19)
        #expect(gate.acknowledging)
        gate.tick(at: 1.201)
        #expect(!gate.acknowledging && gate.phase == .rest)
    }

    @Test func anUnfoldedNoticeIsPausedByHoverButNothingOpensOverIt() {
        var gate = HoverGate()
        gate.shapeChanged(to: .expandedNotice, byPointer: false, at: 0)
        move(&gate, at: 0.5)
        #expect(gate.pausesNoticeCountdown)
        let seen = still(&gate, from: 0.5, to: 2)
        #expect(seen == ["rest"])
        move(&gate, at: 2.1, region: .outside)
        #expect(!gate.pausesNoticeCountdown)
        #expect(HoverGate.resumedNoticeRemaining(0.3) == 1)
        #expect(HoverGate.resumedNoticeRemaining(2.5) == 2.5)
    }

    // MARK: The hub

    @Test func noHoverSequenceEverOpensTheHub() {
        var gate = HoverGate()
        var rng = SeededGenerator(seed: 7)
        var t = 0.0
        var p = CGPoint(x: 100, y: 10)
        let regions: [HoverGate.Region] = [.target, .target, .target, .keepZone, .coveredBand, .outside]
        let contents: [HoverGate.Content] = [.none, .compact, .expandedNotice]
        for _ in 0..<10_000 {
            t += 0.002 + rng.unit() * 0.05
            switch rng.below(10) {
            case 0: gate.tick(at: t)
            case 1: gate.shapeChanged(to: contents[rng.below(3)], byPointer: rng.below(2) == 0, at: t)
            case 2: gate.pollTopEdge(outside: rng.below(2) == 0, at: t)
            default:
                p.x += CGFloat(rng.unit() * 40 - 20)
                p.y = max(0, p.y + CGFloat(rng.unit() * 10 - 5))
                move(
                    &gate, at: t, x: p.x, y: p.y, region: regions[rng.below(regions.count)],
                    buttons: rng.below(20) == 0 ? 1 : 0, menuOpen: rng.below(50) == 0, below: p.y - 32)
            }
            #expect(gate.phase != .hub)
        }
    }

    @Test func recentTogglesTheHubAndAClickClosesIt() {
        var gate = HoverGate()
        gate.click(at: 0)
        gate.recentClicked(at: 0.4)
        #expect(gate.phase == .hub)
        gate.recentClicked(at: 0.8)
        #expect(gate.phase == .open)
        gate.recentClicked(at: 1)
        gate.click(at: 1.2)
        #expect(gate.phase == .rest)
    }

    // MARK: Click-only

    @Test func clickOnlyShowsAwareButOnlyAClickOpens() {
        let reasons: [(String, Bool)] = [
            ("full screen", IslandFullScreen.clickOnly(.attributeTrue, menuBarAutoHides: false)),
            ("unknown", IslandFullScreen.clickOnly(.timeout, menuBarAutoHides: false)),
            ("auto-hide", IslandFullScreen.clickOnly(.normalWindow, menuBarAutoHides: true)),
            ("On click", IslandFullScreen.clickOnly(.normalWindow, menuBarAutoHides: false, openOnClick: true)),
        ]
        #expect(!IslandFullScreen.clickOnly(.normalWindow, menuBarAutoHides: false, openOnClick: false))
        for (reason, clickOnly) in reasons {
            var gate = HoverGate(clickOnly: clickOnly)
            move(&gate, at: 0)
            gate.tick(at: 0.05)
            #expect(gate.phase == .aware, "\(reason)")
            // A 300 ms dwell and a rest commit pass; nothing opens.
            still(&gate, from: 0.05, to: 1)
            #expect(gate.phase == .aware, "\(reason)")
            gate.click(at: 1)
            #expect(gate.phase == .open, "\(reason)")
        }
    }

    // MARK: Closing and guards

    @Test func anUnpinnedDialClosesAfterTheGraceAndHoverDoesNotReopenItDuringTheCooldown() {
        var gate = HoverGate()
        move(&gate, at: 0)
        still(&gate, from: 0, to: 0.31)
        #expect(gate.phase == .open)
        move(&gate, at: 1, y: 300, region: .outside)
        gate.tick(at: 1.239)
        #expect(gate.phase == .open)
        gate.tick(at: 1.24)
        #expect(gate.phase == .rest)
        // Back inside at once: Aware may show, but hover does not reopen until 400 ms after the close.
        var t = 1.25
        while t < 1.24 + 0.399 {
            move(&gate, at: t)
            #expect(gate.phase != .open, "reopened at \(t)")
            t += Self.frame
        }
        still(&gate, from: t, to: 2)
        #expect(gate.phase == .open)
    }

    @Test func aClickOpensDuringTheCooldown() {
        var gate = HoverGate()
        gate.click(at: 0)
        gate.click(at: 0.5)
        #expect(gate.phase == .rest)
        gate.click(at: 0.6)
        #expect(gate.phase == .open)
    }

    @Test func aPinnedDialIgnoresPointerExit() {
        var gate = HoverGate()
        gate.openPinned(at: 0)
        move(&gate, at: 0.1, y: 300, region: .outside)
        still(&gate, from: 0.1, to: 2)
        gate.pollTopEdge(outside: true, at: 2.1)
        gate.pollTopEdge(outside: true, at: 2.2)
        #expect(gate.phase == .open && gate.pinned)
    }

    @Test func aHeldButtonNeverCloses() {
        var gate = HoverGate()
        gate.click(at: 0)
        move(&gate, at: 0.1, y: 300, region: .outside, buttons: 1)
        still(&gate, from: 0.1, to: 1)
        #expect(gate.phase == .open)
    }

    @Test func anOpenMenuSuppressesAwareUntilThePointerDropsBelowTheMenuBar() {
        var gate = HoverGate()
        var t = 0.0
        while t <= 0.2 {
            move(&gate, at: t, menuOpen: true)
            t += Self.frame
        }
        #expect(gate.phase == .rest)
        #expect(gate.menuGuardActive)
        move(&gate, at: 0.3, y: 10, region: .outside, below: 30)
        #expect(!gate.menuGuardActive)
    }

    @Test(arguments: [false, true])
    func anExternalMenuRetractsAwareOrAnOpenDial(alreadyOpen: Bool) {
        var gate = HoverGate()
        move(&gate, at: 1)
        #expect(gate.tick(at: 1.06) == .aware)
        if alreadyOpen { #expect(gate.tick(at: 1.31) == .open) }

        move(&gate, at: 1.4, menuOpen: true)
        #expect(gate.phase == .rest)
        #expect(!gate.armed && gate.menuGuardActive)
        move(&gate, at: 1.5)
        #expect(gate.tick(at: 2) == .rest)
        move(&gate, at: 2.1, region: .outside, below: 30)
        #expect(!gate.menuGuardActive)
        move(&gate, at: 2.2)
        #expect(gate.tick(at: 2.6) == .open)
    }

    @Test func topEdgeNeedsTwoOutsideSamples() {
        var gate = HoverGate()
        gate.click(at: 0)
        #expect(gate.phase == .open)
        move(&gate, at: 0, y: 1, region: .outside)
        gate.pollTopEdge(outside: true, at: 0.08)
        #expect(gate.phase == .open)
        gate.pollTopEdge(outside: true, at: 0.16)
        #expect(gate.phase == .rest)
    }
}

/// Deterministic generator for the random walk (no Foundation random in the assertion path).
private struct SeededGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed == 0 ? 1 : seed }
    mutating func unit() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(state >> 11) / Double(1 << 53)
    }
    mutating func below(_ n: Int) -> Int { min(n - 1, Int(unit() * Double(n))) }
}
