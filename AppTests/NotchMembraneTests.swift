import AppKit
import HaloPlatform
import HaloUI
import Synchronization
import Testing

@testable import Halo

/// add-notch-membrane task 6.1: the membrane in the renderer over fakes for the pointer, the monitors, the pop-up read,
/// the menu-tracking observer and the clock. No real cursor moves.
@MainActor @Suite struct NotchMembraneTests {
    /// The renderer's clock, moved by hand.
    @MainActor final class Clock {
        var now = 10.0
    }

    /// The pop-up reads, counted off the main actor.
    final class Reads: Sendable {
        let count = Atomic<Int>(0)
        let onMain = Atomic<Int>(0)
        let open = Atomic<Bool>(false)
    }

    /// A renderer with motion on, so the membrane gate opens.
    @MainActor struct Rig {
        let clock = Clock()
        let reads = Reads()
        let rig: NotchRig
        var host: IslandHost { rig.host }
        var canvas: FakeNotchCanvas { rig.canvas }
        var metrics: NotchMetrics { rig.metrics }

        init(increaseContrast: Bool = false) {
            let clock = clock
            let reads = reads
            rig = NotchRig(
                clock: { clock.now },
                membranePopUpRead: {
                    reads.count.add(1, ordering: .sequentiallyConsistent)
                    if pthread_main_np() != 0 { reads.onMain.add(1, ordering: .sequentiallyConsistent) }
                    return reads.open.load(ordering: .sequentiallyConsistent)
                })
            rig.update {
                $0.reduceMotion = false
                $0.increaseContrast = increaseContrast
            }
        }

        /// A global point from shape-local coordinates.
        func global(_ x: CGFloat, _ y: CGFloat) -> CGPoint { rig.global(x: x, y: y) }

        /// One approach-window sample at a shape-local point, 20 ms after the last.
        func approach(_ x: CGFloat, _ y: CGFloat, buttons: Int = 0, advance: Double = 0.02) {
            clock.now += advance
            rig.pointer.location = global(x, y)
            host.membraneSample(NotchPointer(location: global(x, y), buttons: buttons))
        }

        /// Lets the off-main pop-up read answer.
        func settleRead() async throws {
            try await waitUntil(timeout: timingBudget(.seconds(2))) { host.membraneCost.readInFlight == false }
            await NotchRig.turn()
        }

        /// Draws a swell for a pointer 36 pt below the housing centre and waits for the pop-up answer. The last two
        /// samples are 10 ms apart, so the sweep filter can judge them (review round 6 F2).
        func drawSwell() async throws {
            approach(0, metrics.h + 60)
            approach(0, metrics.h + 37, advance: 0.1)
            approach(0, metrics.h + 36, advance: 0.01)
            try await settleRead()
            try #require(host.membraneDrawn)
        }

        var lastTarget: NotchShape? { canvas.commits.last?.target }
        var readCount: Int { reads.count.load(ordering: .sequentiallyConsistent) }
    }

    // MARK: The gate and the approach window (M1, M10)

    @Test func approachWindowIsInOnlyWhileTheGateIsOpenAndNothingIsCommitted() {
        let r = Rig()
        #expect(r.host.membraneGateOpen)
        #expect(r.canvas.approachActive)
        let cases: [(String, (inout IslandHost.Snapshot) -> Void)] = [
            ("On click", { $0.settings.openOnClick = true }),
            ("Reduce Motion", { $0.reduceMotion = true }),
            ("presenting", { $0.hide = .hiddenWhilePresenting }),
            ("hidden", { $0.hide = .hiddenForOneHour }),
            ("locked", { $0.locked = true }),
            ("bar surface", { $0.surface = .floatingBar }),
            ("auto-hiding menu bar", { $0.metrics?.visibleFrame = NotchMetrics.thisMac.frame }),
            ("full screen", { $0.fullScreen = true }),
            ("unknown full screen", { $0.fullScreenUnconfirmed = true }),
            ("Space change", { $0.fullScreenPending = .spaceOrScreen }),
        ]
        for (name, change) in cases {
            let rig = Rig()
            rig.rig.update(change)
            #expect(!rig.canvas.approachActive, "\(name)")
            #expect(!rig.host.membraneGateOpen, "\(name)")
        }
        r.host.showControls()
        #expect(!r.canvas.approachActive, "a committed dial")
    }

    @Test func approachWindowLeavesAfterTheFirstWingFrame() async throws {
        let r = Rig()
        try await r.drawSwell()
        var approachAtCommit: Bool?
        r.canvas.afterCommit = { approachAtCommit = r.canvas.approachActive }
        r.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
        #expect(approachAtCommit == true, "no approach-window work before the first wing frame")
        #expect(r.canvas.commits.last?.content.membraneOnly == false)
        #expect(!r.host.membraneDrawn)
        await NotchRig.turn()
        #expect(!r.canvas.approachActive)
    }

    // MARK: Swell, relax and settle (M3, M4, M6)

    @Test func approachSwellsTowardThePointerAndRelaxesWhenItLeaves() async throws {
        let r = Rig()
        r.approach(0, r.metrics.h + 60)
        r.approach(0, r.metrics.h + 37, advance: 0.1)
        r.approach(0, r.metrics.h + 36, advance: 0.01)
        #expect(r.canvas.commits.isEmpty, "nothing draws until the pop-up answer arrives")
        try await r.settleRead()
        let swell = try #require(r.canvas.commits.last)
        #expect(swell.spring == .membrane)
        #expect(swell.content.membraneOnly)
        #expect(abs(swell.target.swell - 3.5) < 0.01)
        #expect(r.rig.pointer.installed == 1, "the monitors run while the swell is drawn")
        #expect(r.canvas.sensorActive, "the housing stays the sensor's")
        #expect(r.host.committed == nil)

        r.approach(0, r.metrics.h + 120, advance: 0.1)
        let relax = try #require(r.lastTarget)
        #expect(relax.swell == 0 && relax.tilt == 0)
        #expect(r.host.membraneDrawn, "the relaxing tail is still drawn")
        r.canvas.hullSettled = true
        r.canvas.onHullFrame?()
        #expect(!r.host.membraneDrawn)
        #expect(r.canvas.orderOuts == 1)
        #expect(r.rig.pointer.installed == 0, "no monitor once the swell settles")
        #expect(r.canvas.ignoresMouseEvents)
        #expect(!r.host.membraneCost.observer, "the observer leaves with the pointer")
    }

    @Test func aStillPointerKeepsItsSwell() async throws {
        let r = Rig()
        try await r.drawSwell()
        r.canvas.hullSettled = true
        r.canvas.onHullFrame?()
        try await Task.sleep(for: .milliseconds(400))
        #expect(r.host.membraneDrawn)
        #expect(r.canvas.orderOuts == 0)
    }

    @Test func aSweepShowsNothing() async throws {
        let r = Rig()
        r.approach(-150, 15)
        #expect(r.host.membraneCost.inBand, "the pass enters the band at its side edge")
        for x in stride(from: -130.0, through: 130.0, by: 20) {
            r.approach(x, 15, advance: 0.01)
        }
        try await r.settleRead()
        #expect(r.canvas.commits.allSatisfy { $0.target.swell == 0 }, "a pass along the menu bar draws no swell")
        // Review round 5 F2: the entry's first sample has no move of its own, so it never starts the read.
        #expect(r.readCount == 0, "a pass along the menu bar makes no pop-up read")
        // Review round 6 F4: the observer comes with the first sample judged a reach, so a pass installs none.
        #expect(r.rig.menuTracking.behaviors.isEmpty, "a pass along the menu bar installs no menu-tracking observer")
    }

    /// Review round 6 F2: a pass that stops in the band and then goes on fast makes no pop-up read. The resumed
    /// motion's first sample has no move of its own in the sweep filter, as an entry's first sample has none.
    @Test func aPassResumedAfterAPauseInTheBandMakesNoRead() async throws {
        let r = Rig()
        r.approach(-150, 15)
        for x in stride(from: -130.0, through: -110, by: 20) {
            r.approach(x, 15, advance: 0.01)
        }
        r.approach(-90, 15, advance: 0.2)
        for x in stride(from: -70.0, through: 130, by: 20) {
            r.approach(x, 15, advance: 0.01)
        }
        try await r.settleRead()
        #expect(r.readCount == 0, "the resumed pass makes no pop-up read")
        #expect(r.canvas.commits.allSatisfy { $0.target.swell == 0 })
        #expect(r.rig.menuTracking.behaviors.isEmpty)
    }

    /// Review round 7 F2: a pause shorter than the sweep window but longer than `SweepFilter.motionGap` starts a new
    /// motion, so the first sample after it is not judged against the last one before it. 600 pt/s with a 45 ms stop
    /// and 400 pt/s with a 40 ms stop, both at 120 Hz along the menu bar, make no read and install no observer.
    @Test func aPassThatPausesBrieflyInTheBandMakesNoRead() async throws {
        for (step, pause) in [(5.0, 0.045), (10.0 / 3, 0.040)] {
            let r = Rig()
            var x = -150.0
            r.approach(x, 15)
            for _ in 0..<12 {
                x += step
                r.approach(x, 15, advance: 0.0083)
            }
            x += step
            r.approach(x, 15, advance: pause)
            for _ in 0..<40 {
                x += step
                r.approach(x, 15, advance: 0.0083)
            }
            try await r.settleRead()
            #expect(r.readCount == 0, "step \(step) pause \(pause): the paused pass makes no pop-up read")
            #expect(r.canvas.commits.allSatisfy { $0.target.swell == 0 })
            #expect(r.rig.menuTracking.behaviors.isEmpty, "step \(step) pause \(pause): no observer")
        }
    }

    /// Review round 5 F2: an entry's first sample alone starts no pop-up read; the second, a few ms later and not a
    /// sweep, does.
    @Test func theEntrysFirstSampleAloneStartsNoRead() async throws {
        let r = Rig()
        r.approach(0, r.metrics.h + 40)
        #expect(r.host.membraneCost.inBand)
        #expect(!r.host.membraneCost.readInFlight)
        try await r.settleRead()
        #expect(r.readCount == 0)
        r.approach(0, r.metrics.h + 38, advance: 0.002)
        #expect(!r.host.membraneCost.readInFlight, "two samples closer than the judge span")
        r.approach(0, r.metrics.h + 36, advance: 0.008)
        #expect(r.host.membraneCost.readInFlight)
        try await r.settleRead()
        #expect(r.readCount == 1)
        #expect(r.host.membraneDrawn)
    }

    /// Review round 5 F1: with a display arranged above the Mac, a sample above the built-in screen's top edge is a
    /// band exit with closeness 0, so the swell relaxes, the panel orders out and nothing stays installed.
    @Test func aSampleAboveTheScreenTopIsABandExit() async throws {
        let r = Rig()
        try await r.drawSwell()
        #expect(r.rig.pointer.installed == 1)
        #expect(r.host.membraneCost.observer)
        r.approach(0, -10, advance: 0.1)
        #expect(!r.host.membraneCost.inBand, "above the screen is outside the band")
        let relax = try #require(r.lastTarget)
        #expect(relax.swell == 0 && relax.tilt == 0 && relax.e == 0)
        r.canvas.hullSettled = true
        r.canvas.onHullFrame?()
        #expect(!r.host.membraneDrawn)
        #expect(r.canvas.orderOuts == 1, "the hull panel orders out")
        #expect(r.rig.pointer.installed == 0, "no monitors")
        #expect(!r.host.membraneCost.observer, "no menu-tracking observer")
        // Moves across the column above the notch commit nothing and read nothing.
        let commits = r.canvas.commits.count
        for x in stride(from: -150.0, through: 150.0, by: 25) {
            r.approach(x, -40, advance: 0.1)
        }
        #expect(r.canvas.commits.count == commits)
        #expect(!r.host.membraneCost.observer)
        #expect(r.readCount == 1)
    }

    @Test func retargetsWithinOneFrameWaitForTheNextHullFrame() async throws {
        let r = Rig()
        try await r.drawSwell()
        r.canvas.hullSettled = false
        let count = r.canvas.commits.count
        r.approach(10, r.metrics.h + 30, advance: 0.001)
        #expect(r.canvas.commits.count == count, "coalesced")
        #expect(r.host.pendingMembraneTarget != nil)
        r.canvas.onHullFrame?()
        #expect(r.canvas.commits.count == count + 1)
        #expect(r.host.pendingMembraneTarget == nil)
    }

    // MARK: The hotkey and stale targets (M4, M10, review 2 F2)

    @Test func aPendingTargetNeverReplacesTheWings() async throws {
        let r = Rig()
        try await r.drawSwell()
        r.canvas.hullSettled = false
        r.approach(20, r.metrics.h + 20, advance: 0.001)
        try #require(r.host.pendingMembraneTarget != nil)
        r.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
        let wings = try #require(r.canvas.commits.last)
        #expect(r.host.pendingMembraneTarget == nil)
        r.canvas.onHullFrame?()
        r.approach(30, r.metrics.h + 10)
        #expect(r.canvas.commits.last?.target == wings.target, "no swell after the wings committed")
        #expect(!r.host.membraneDrawn)
    }

    @Test func aParkedPointerAfterADictationShowsNothingUntilItMoves() async throws {
        let r = Rig()
        try await r.drawSwell()
        r.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
        let session = UUID()
        r.rig.update { $0.state = .listening(.pushToTalk, sessionID: session) }
        r.rig.update { $0.state = .idle }
        await NotchRig.turn()
        let count = r.canvas.commits.count
        #expect(!r.host.membraneCost.armed)
        #expect(r.canvas.commits.suffix(from: count).allSatisfy { !$0.content.membraneOnly })
        r.approach(0, r.metrics.h + 30)
        r.approach(0, r.metrics.h + 29, advance: 0.01)
        try await r.settleRead()
        #expect(r.host.membraneDrawn, "the first move draws it again")
    }

    // MARK: Routing and clicks (M6, M8)

    @Test func monitorMovesNeverReachTheHoverGateWhileOnlyTheMembraneIsDrawn() async throws {
        let r = Rig()
        try await r.drawSwell()
        // Monitor moves in the band, beside and below the housing, for longer than any dwell.
        for step in 0..<20 {
            r.clock.now += 0.05
            r.rig.pointer.send(.moved, to: r.global(CGFloat(step) - 10, r.metrics.h + 8))
        }
        r.host.hoverTick(at: r.clock.now)
        #expect(r.host.committed == nil, "the swell is not a hover target")
        #expect(r.host.membraneDrawn)
    }

    @Test func theSameSensorSequenceCommitsAwareAndTheDialAtTheSameTimes() async throws {
        func run(withSwell: Bool) async throws -> [NotchShapeState?] {
            let r = Rig()
            if withSwell { try await r.drawSwell() }
            r.clock.now = 100
            var trace: [NotchShapeState?] = []
            let housing = r.global(0, r.metrics.h / 2)
            r.rig.pointer.location = housing
            r.host.reachedSensor()
            if withSwell { r.rig.pointer.send(.moved, to: housing) }
            for _ in 0..<12 {
                r.clock.now += 0.05
                r.host.pointer(.moved, NotchPointer(location: housing, buttons: 0))
                r.host.hoverTick(at: r.clock.now)
                trace.append(r.host.committed)
            }
            return trace
        }
        let plain = try await run(withSwell: false)
        let swell = try await run(withSwell: true)
        #expect(plain == swell)
        #expect(plain.contains(.aware(notice: false)))
        #expect(plain.contains { $0?.isExpanded == true })
    }

    @Test func clicksPassThroughTheBandAndOnlyTheDrawnSwellTakesOne() async throws {
        let r = Rig()
        r.approach(0, r.metrics.h + 60)
        r.approach(0, r.metrics.h + 3, advance: 0.1)
        r.approach(0, r.metrics.h + 2, advance: 0.01)
        try await r.settleRead()
        let tester = try #require(r.host.hitTester)
        let target = try #require(r.host.membraneTarget)
        #expect(target.swell > 6)
        let inSwell = r.global(0, r.metrics.h + 3)
        #expect(tester.contains(inSwell), "the black below the housing takes the click")
        #expect(!tester.contains(r.global(0, r.metrics.h / 2)), "the housing stays the sensor's")
        #expect(!tester.contains(r.global(r.metrics.n / 2 + 2, 10)), "the lean beside the housing is click-through")
        #expect(!tester.contains(r.global(0, r.metrics.h + 40)), "the band outside the swell is click-through")
        r.rig.pointer.send(.moved, to: r.global(60, r.metrics.h + 30))
        #expect(r.canvas.ignoresMouseEvents)
        r.rig.pointer.send(.moved, to: inSwell)
        #expect(!r.canvas.ignoresMouseEvents)
        r.rig.pointer.send(.leftDown, to: inSwell)
        #expect(r.host.committed?.isExpanded == true, "a click on the swell opens the dial")
    }

    @Test func aClickInTheBandOutsideTheSwellDoesNothing() async throws {
        let r = Rig()
        try await r.drawSwell()
        r.rig.pointer.send(.leftDown, to: r.global(80, r.metrics.h + 40))
        #expect(r.host.committed == nil)
    }

    @Test func theNearEarTipAndAStaleGapStayClickThrough() async throws {
        for side: CGFloat in [-1, 1] {
            let r = Rig()
            r.host.setGaps(left: 120, right: 120)
            r.approach(side * 60, r.metrics.h + 60)
            r.approach(side * (r.metrics.n / 2), r.metrics.h + 1, advance: 0.1)
            r.approach(side * (r.metrics.n / 2), r.metrics.h, advance: 0.01)
            try await r.settleRead()
            let tester = try #require(r.host.hitTester)
            let target = try #require(r.host.membraneTarget)
            let near = target.w + side * target.tilt + target.e
            #expect(near > r.metrics.n / 2 + 8, "fully leaning")
            #expect(!tester.contains(r.global(side * (near - 0.5), 0.5)), "ear tip at y 0.5, side \(side)")
            #expect(!tester.contains(r.global(side * (r.metrics.n / 2 + 3), 12)), "the lean, stale gap, side \(side)")
        }
    }

    // MARK: Pointer-caused exits (M6, R5, review 2 F1)

    @Test func aGraceTickAwareExitWithAStillPointerKeepsTheSwell() async throws {
        let r = Rig()
        try await r.drawSwell()
        let housing = r.global(0, r.metrics.h / 2)
        r.rig.pointer.location = housing
        r.host.reachedSensor()
        r.clock.now += 0.06
        r.host.hoverTick(at: r.clock.now)
        try #require(r.host.committed == .aware(notice: false))
        #expect(r.host.membraneCost.observer, "Aware the pointer opened keeps the observer (review round 7 F1)")
        // Leave downward, into the band, and stop.
        let below = r.global(0, r.metrics.h + 20)
        r.rig.pointer.send(.moved, to: below)
        r.clock.now += 0.15
        r.host.hoverTick(at: r.clock.now)
        #expect(r.host.committed == nil)
        #expect(r.host.membraneDrawn)
        let back = try #require(r.canvas.commits.last)
        #expect(back.spring == .detent)
        #expect(back.target.swell > 0)
        #expect(r.host.membraneCost.observer)
        #expect(r.rig.pointer.installed == 1, "the membrane's hit shape")
        #expect(r.readCount == 1, "a pointer-caused return makes no second read")
        try await Task.sleep(for: .milliseconds(400))
        #expect(r.host.membraneDrawn, "still drawn past the settle delay")
        #expect(r.canvas.orderOuts == 0)
        #expect(r.rig.pointer.installed == 1)
    }

    /// Review round 6 F1: a pointer-caused Aware exit into the band before the entry has a pop-up answer adds the
    /// menu-tracking observer back, so the swell the answer then draws relaxes when a menu opens through the band.
    @Test func aPointerExitBeforeThePopUpAnswerAddsTheObserverBack() async throws {
        let r = Rig()
        // A fast pass along the menu bar into the housing: every sample is a sweep, so no read starts.
        r.approach(-150, 15)
        for x in stride(from: -130.0, through: -10, by: 20) {
            r.approach(x, 15, advance: 0.01)
        }
        #expect(r.readCount == 0)
        let housing = r.global(0, r.metrics.h / 2)
        r.rig.pointer.location = housing
        r.host.reachedSensor()
        r.clock.now += 0.06
        r.host.hoverTick(at: r.clock.now)
        try #require(r.host.committed == .aware(notice: false))
        #expect(!r.host.membraneCost.observer, "no observer while Aware is committed")
        // Leave slowly downward into the band, with no pop-up answer yet.
        r.rig.pointer.send(.moved, to: r.global(0, r.metrics.h + 20))
        r.clock.now += 0.15
        r.host.hoverTick(at: r.clock.now)
        try #require(r.host.committed == nil)
        #expect(r.host.membraneCost.observer, "the exit continues the entry, with its observer")
        try await r.settleRead()
        #expect(r.readCount == 1)
        #expect(r.host.membraneDrawn, "the answer draws the swell")
        #expect(r.host.membraneCost.observer)
        r.rig.menuTracking.began()
        #expect(r.lastTarget?.swell == 0, "a menu opened through the band relaxes the swell")
    }

    /// Commits Aware from a drawn swell with the pointer on the housing.
    private func awareFromSwell(_ r: Rig) async throws {
        try await r.drawSwell()
        r.rig.pointer.location = r.global(0, r.metrics.h / 2)
        r.host.reachedSensor()
        r.clock.now += 0.06
        r.host.hoverTick(at: r.clock.now)
        try #require(r.host.committed == .aware(notice: false))
    }

    /// Review round 7 F1: a menu opened beside the housing while Aware shows (the band there is click-through, so
    /// the status item takes the click) is seen by the observer Aware keeps, and the pointer-caused exit into the open
    /// menu hands back no swell. Before the fix the observer was removed with Aware, the notification was lost and
    /// the hand-back reused the entry's stale "no pop-up" answer.
    @Test func aMenuOpenedWhileAwareShowsKeepsTheHandBackFlat() async throws {
        let r = Rig()
        try await awareFromSwell(r)
        r.reads.open.store(true, ordering: .sequentiallyConsistent)
        r.rig.menuTracking.began()
        let commits = r.canvas.commits.count
        r.rig.pointer.send(.moved, to: r.global(30, r.metrics.h + 28))
        r.clock.now += 0.15
        r.host.hoverTick(at: r.clock.now)
        try #require(r.host.committed == nil)
        #expect(!r.host.membraneDrawn, "no swell toward the open menu")
        #expect(r.canvas.commits.dropFirst(commits).allSatisfy { $0.target.swell == 0 })
        #expect(r.rig.pointer.installed == 0, "no monitors follow the pointer into the menu")
        r.approach(30, r.metrics.h + 30, advance: 0.01)
        r.approach(30, r.metrics.h + 32, advance: 0.01)
        #expect(!r.host.membraneDrawn, "flat until the pointer leaves the band and enters it again")
    }

    /// Review round 7 F1: a button held through a pointer-caused Aware exit blocks the swell, as it does in a sample.
    @Test func aButtonHeldThroughAnAwareExitKeepsTheHandBackFlat() async throws {
        let r = Rig()
        try await awareFromSwell(r)
        r.rig.pointer.buttons = 1
        let commits = r.canvas.commits.count
        r.rig.pointer.send(.moved, to: r.global(30, r.metrics.h + 28))
        r.clock.now += 0.15
        r.host.hoverTick(at: r.clock.now)
        try #require(r.host.committed == nil)
        #expect(!r.host.membraneDrawn, "no swell under a held button")
        #expect(r.canvas.commits.dropFirst(commits).allSatisfy { $0.target.swell == 0 })
        #expect(r.host.membraneCost.observer, "the pointer is in the band")
        r.rig.pointer.buttons = 0
        r.approach(30, r.metrics.h + 30, advance: 0.01)
        r.approach(30, r.metrics.h + 32, advance: 0.01)
        try await r.settleRead()
        #expect(!r.host.membraneDrawn, "flat until the pointer leaves the band and enters it again")
    }

    /// Review round 7 F1: the click beside the housing that closes a dial holds its button through the exit, so the
    /// dial hands back no swell toward the menu that click opens.
    @Test func aClickThatClosesTheDialHandsBackNoSwell() async throws {
        let r = Rig()
        try await r.drawSwell()
        let housing = r.global(0, r.metrics.h / 2)
        r.rig.pointer.location = housing
        r.host.reachedSensor()
        for _ in 0..<12 where r.host.committed?.isExpanded != true {
            r.clock.now += 0.05
            r.host.pointer(.moved, NotchPointer(location: housing, buttons: 0))
            r.host.hoverTick(at: r.clock.now)
        }
        try #require(r.host.committed?.isExpanded == true)
        #expect(r.host.membraneCost.observer, "the dial the pointer opened keeps the observer")
        r.clock.now += 0.5
        let beside = r.global(r.metrics.n / 2 + 20, r.metrics.t / 2)
        r.rig.pointer.buttons = 1
        r.rig.pointer.send(.leftDown, to: beside)
        try #require(r.host.committed == nil)
        #expect(!r.host.membraneDrawn, "a held button blocks the hand-back")
        #expect(r.lastTarget?.swell == 0)
        #expect(r.host.membraneCost.observer, "the pointer is in the band, so a later menu still relaxes")
    }

    /// Review round 7 F1: the observer Aware or the dial keeps leaves when the exit lands outside the band, and with
    /// any exit the pointer did not cause.
    @Test func theObserverKeptThroughAwareOrTheDialLeavesWithItsExit() async throws {
        let away = Rig()
        try await awareFromSwell(away)
        #expect(away.host.membraneCost.observer)
        away.rig.pointer.send(.moved, to: away.global(0, away.metrics.h + 300))
        away.clock.now += 0.15
        away.host.hoverTick(at: away.clock.now)
        try #require(away.host.committed == nil)
        #expect(!away.host.membraneCost.observer, "an exit outside the band removes it")

        let key = Rig()
        try await awareFromSwell(key)
        #expect(key.host.membraneCost.observer)
        key.host.showControls()
        try #require(key.host.committed?.isExpanded == true)
        #expect(!key.host.membraneCost.observer, "the shortcut's dial removes it")
        key.host.dialKey(.close)
        try #require(key.host.committed == nil)
        #expect(!key.host.membraneCost.observer, "and the key close adds none back")
    }

    @Test func aKeyClosedDialShowsNothingAndAMoveWithinTheSettleDelayKeepsThePanel() async throws {
        let r = Rig()
        r.rig.pointer.location = r.global(0, r.metrics.h + 20)
        r.host.showControls()
        r.host.dialKey(.close)
        #expect(!r.host.membraneDrawn, "a key close does not hand back")
        #expect(!r.canvas.sensorActive, "the retract the pointer did not cause leaves the sensor out")
        r.approach(0, r.metrics.h + 25)
        r.approach(0, r.metrics.h + 24, advance: 0.01)
        try await r.settleRead()
        #expect(r.host.membraneDrawn)
        #expect(r.canvas.sensorActive, "the housing is the sensor's under the swell (review 3 F1)")
        try await Task.sleep(for: .milliseconds(450))
        #expect(r.canvas.orderOuts == 0, "the stale settle task never ordered the panel out under the swell")
        #expect(r.canvas.sensorActive)
        // The housing still reaches Aware with the swell drawn.
        let housing = r.global(0, r.metrics.h / 2)
        r.rig.pointer.location = housing
        r.host.reachedSensor()
        r.clock.now += 0.06
        r.host.hoverTick(at: r.clock.now)
        #expect(r.host.committed == .aware(notice: false))
    }

    @Test func aKeyClosedDialKeepsFadingUnderTheSwellAndThenLeavesNoFadeBehind() async throws {
        let r = Rig()
        r.rig.pointer.location = r.global(0, r.metrics.h + 20)
        r.host.showControls()
        let dialBody = try #require(r.canvas.commits.last?.content.body)
        try #require(dialBody != .none)
        r.host.dialKey(.close)
        r.approach(0, r.metrics.h + 25)
        r.approach(0, r.metrics.h + 24, advance: 0.01)
        try await r.settleRead()
        let swell = try #require(r.canvas.commits.last)
        #expect(swell.content.membraneOnly)
        #expect(swell.content.body == dialBody, "the closing body keeps its fade under the swell (review 3 F3)")
        try await Task.sleep(for: .milliseconds(450))
        #expect(r.host.membraneDrawn)
        #expect(r.canvas.commits.last?.content.body == NotchContentState.Body.none, "the faded body leaves")
        #expect(r.canvas.commits.last?.target == r.host.membraneTarget, "on the same target")
        // The fade is over, so the hotkey does not take the hide-all path (review 3 F3).
        let orderOuts = r.canvas.orderOuts
        r.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
        #expect(r.canvas.orderOuts == orderOuts, "no order-out on the hotkey path")
        #expect(r.canvas.commits.last?.content.membraneOnly == false)
    }

    @Test func aPointerClosedDialHandsBackAndEndsItsFade() async throws {
        let r = Rig()
        try await r.drawSwell()
        let housing = r.global(0, r.metrics.h / 2)
        r.rig.pointer.location = housing
        r.host.reachedSensor()
        for _ in 0..<12 where r.host.committed?.isExpanded != true {
            r.clock.now += 0.05
            r.host.pointer(.moved, NotchPointer(location: housing, buttons: 0))
            r.host.hoverTick(at: r.clock.now)
        }
        try #require(r.host.committed?.isExpanded == true)
        // A click in the menu bar beside the housing closes the dial by pointer, with the pointer in the band.
        r.clock.now += 0.5
        let beside = r.global(r.metrics.n / 2 + 20, r.metrics.t / 2)
        r.rig.pointer.location = beside
        r.rig.pointer.send(.leftDown, to: beside)
        try #require(r.host.committed == nil)
        try #require(r.host.membraneDrawn, "the dial hands back to the membrane")
        try await Task.sleep(for: .milliseconds(450))
        #expect(r.host.membraneDrawn)
        #expect(r.canvas.orderOuts == 0)
        #expect(r.canvas.commits.last?.content.body == NotchContentState.Body.none, "the faded body leaves")
        let orderOuts = r.canvas.orderOuts
        r.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
        #expect(r.canvas.orderOuts == orderOuts, "no order-out on the hotkey path (review 3 F3)")
    }

    // MARK: Gate close with a swell drawn (M10, review R8)

    @Test(arguments: [
        "fullScreen", "spaceChange", "openOnClick", "autoHide", "timeout", "reduceMotion", "presenting", "hidden",
        "locked", "surface",
    ])
    func closingTheGateClearsADrawnSwell(cause: String) async throws {
        let r = Rig()
        try await r.drawSwell()
        let orderOuts = r.canvas.orderOuts
        r.rig.update {
            switch cause {
            case "fullScreen": $0.fullScreen = true
            case "spaceChange": $0.fullScreenPending = .spaceOrScreen
            case "openOnClick": $0.settings.openOnClick = true
            case "autoHide": $0.metrics?.visibleFrame = NotchMetrics.thisMac.frame
            case "timeout": $0.fullScreenUnconfirmed = true
            case "reduceMotion": $0.reduceMotion = true
            case "presenting": $0.hide = .hiddenWhilePresenting
            case "hidden": $0.hide = .hiddenForOneHour
            case "locked": $0.locked = true
            default: $0.surface = .floatingBar
            }
        }
        // Hide for 1 hour draws Halo's farewell card, a committed shape with its own hit target.
        if r.host.committed == nil {
            #expect(r.rig.pointer.installed == 0, "no monitor")
            #expect(r.canvas.ignoresMouseEvents)
        }
        #expect(!r.host.membraneCost.observer, "no observer")
        #expect(!r.canvas.approachActive, "approach window out")
        let retracts = ["openOnClick", "autoHide", "timeout"].contains(cause)
        if retracts {
            #expect(r.canvas.commits.last?.spring == .membrane)
            #expect(r.lastTarget?.swell == 0)
            r.canvas.hullSettled = true
            r.canvas.onHullFrame?()
        }
        #expect(r.canvas.orderOuts > orderOuts, "hull panel out")
        #expect(!r.host.membraneDrawn)
    }

    @Test func anAppActivationInTheSameSpaceChangesNothing() async throws {
        let r = Rig()
        try await r.drawSwell()
        let commits = r.canvas.commits.count
        let changes = r.canvas.approachChanges
        r.rig.update {
            $0.fullScreenPending = .activation
            $0.fullScreenUnconfirmed = true
        }
        #expect(r.host.membraneDrawn)
        #expect(r.canvas.commits.count == commits)
        #expect(r.canvas.approachChanges == changes, "no order call")
        #expect(r.canvas.orderOuts == 0)
        #expect(r.rig.pointer.installed == 1)
        #expect(r.host.membraneCost.observer)
        // The probe answers a normal window: still nothing changes.
        r.rig.update {
            $0.fullScreenPending = nil
            $0.fullScreenUnconfirmed = false
        }
        #expect(r.canvas.approachChanges == changes)
        #expect(r.host.membraneDrawn)
    }

    // MARK: Menu guard (M9)

    @Test func theMenuObserverExistsOnlyInTheBandAndDeliversImmediately() async throws {
        let r = Rig()
        #expect(!r.rig.menuTracking.installed, "none at rest")
        r.approach(0, r.metrics.h + 200)
        #expect(!r.rig.menuTracking.installed, "none outside the band")
        r.approach(0, r.metrics.h + 40, advance: 0.1)
        #expect(!r.rig.menuTracking.installed, "none before the entry is judged a reach (review round 6 F4)")
        r.approach(0, r.metrics.h + 39, advance: 0.01)
        #expect(r.rig.menuTracking.installed)
        #expect(r.rig.menuTracking.behaviors == [.deliverImmediately])
        try await r.settleRead()
        r.rig.menuTracking.began()
        #expect(r.lastTarget?.swell == 0, "menu tracking relaxes the swell at once")
        r.approach(0, r.metrics.h + 30, advance: 0.1)
        #expect(r.lastTarget?.swell == 0, "and it stays relaxed until a fresh entry")
        r.approach(0, r.metrics.h + 200, advance: 0.1)
        r.canvas.hullSettled = true
        r.canvas.onHullFrame?()
        #expect(!r.rig.menuTracking.installed)
    }

    @Test func thePopUpReadRunsOncePerEntryOffTheMainThread() async throws {
        let r = Rig()
        r.approach(0, r.metrics.h + 71.9)
        r.approach(0, r.metrics.h + 71.8, advance: 0.01)
        try await r.settleRead()
        // Brushing the band's outer edge with c > 0 reads; crossing onto the swell, into the housing and back does not.
        let afterFirst = r.readCount
        #expect(afterFirst == 1)
        r.approach(0, r.metrics.h + 10, advance: 0.1)
        r.approach(0, r.metrics.h / 2, advance: 0.1)
        r.approach(0, r.metrics.h + 20, advance: 0.1)
        try await r.settleRead()
        #expect(r.readCount == 1)
        #expect(r.reads.onMain.load(ordering: .sequentiallyConsistent) == 0)
        // A fresh entry reads again.
        r.approach(0, r.metrics.h + 300, advance: 0.1)
        r.approach(0, r.metrics.h + 20, advance: 0.1)
        r.approach(0, r.metrics.h + 18, advance: 0.01)
        try await r.settleRead()
        #expect(r.readCount == 2)
    }

    @Test func anOpenPopUpOrAHeldButtonBlocksTheSwell() async throws {
        let open = Rig()
        open.reads.open.store(true, ordering: .sequentiallyConsistent)
        open.approach(0, open.metrics.h + 30)
        open.approach(0, open.metrics.h + 25, advance: 0.01)
        try await open.settleRead()
        #expect(open.readCount == 1)
        open.approach(0, open.metrics.h + 20, advance: 0.1)
        #expect(!open.host.membraneDrawn)

        let held = Rig()
        held.approach(0, held.metrics.h + 30, buttons: 1)
        try await held.settleRead()
        held.approach(0, held.metrics.h + 20, advance: 0.1)
        #expect(!held.host.membraneDrawn)
    }

    /// Review round 6 F3: a button pressed while the pop-up read runs blocks the swell its answer would draw. Before
    /// a swell is drawn no drag event reaches Halo, so the answer reads the buttons itself.
    @Test func aButtonPressedDuringThePopUpReadBlocksTheSwell() async throws {
        let r = Rig()
        r.approach(0, r.metrics.h + 41)
        r.approach(0, r.metrics.h + 40, advance: 0.01)
        try #require(r.host.membraneCost.readInFlight)
        r.rig.pointer.buttons = 1
        try await r.settleRead()
        #expect(r.readCount == 1)
        #expect(!r.host.membraneDrawn, "no swell under a held button")
        r.rig.pointer.buttons = 0
        r.approach(0, r.metrics.h + 30, advance: 0.1)
        r.approach(0, r.metrics.h + 29, advance: 0.01)
        #expect(!r.host.membraneDrawn, "flat until the pointer leaves the band and enters again")
    }

    // MARK: Toasts, accessibility (M10, M13)

    @Test func aToastPlaysNoCueOverTheMembrane() async throws {
        let r = Rig()
        try await r.drawSwell()
        r.host.post(NoticeCatalog.d1(app: "Notes"))
        #expect(r.canvas.toastCues.isEmpty)
    }

    @Test func thePanelIsNoAccessibilityElementWhileOnlyTheMembraneIsDrawn() {
        let metrics = NotchMetrics.thisMac
        let content = NotchPanelContent(metrics: metrics, level: { -100 }, actions: NotchContentActions())
        var membrane = NotchContentState(metrics: metrics, shape: .rest, contentShown: false)
        membrane.membraneOnly = true
        let swell = NotchMembrane.target(pointer: CGPoint(x: 0, y: metrics.h + 20), metrics: metrics)
        content.show(membrane, target: swell, spring: .membrane, at: CACurrentMediaTime())
        #expect(!content.host.isAccessibilityElement())
        #expect(content.host.accessibilityChildren()?.isEmpty == true)
        let aware = NotchContentState(metrics: metrics, shape: .aware(notice: false))
        content.show(
            aware, target: NotchLayout.target(.aware(notice: false), metrics: metrics), spring: .detent,
            at: CACurrentMediaTime())
        #expect(content.host.isAccessibilityElement(), "Aware restores the group")
        #expect(content.host.accessibilityLabel() == "Halo")
    }

    @Test func increaseContrastEdgeFollowsTheDrawnSwell() async throws {
        let r = Rig(increaseContrast: true)
        try await r.drawSwell()
        let frame = try #require(r.canvas.commits.last)
        #expect(frame.content.lowerEdge)
        #expect(frame.content.membraneOnly)
        #expect(frame.content.increaseContrast)
    }

    @Test func increaseContrastEdgeStaysWhileAClosedGateRelaxesTheSwell() async throws {
        let r = Rig(increaseContrast: true)
        try await r.drawSwell()
        r.rig.update { $0.settings.openOnClick = true }
        let relax = try #require(r.canvas.commits.last)
        #expect(relax.spring == .membrane)
        #expect(relax.target.swell == 0)
        #expect(relax.content.membraneOnly)
        #expect(relax.content.lowerEdge, "the edge relaxes with the bulge (review 3 F2)")
        #expect(relax.content.increaseContrast)
    }

    // MARK: Window order on the live canvas (M1, review 2 F8, F9)

    @Test func theLiveCanvasKeepsSensorHullPanelApproachWindowOrder() throws {
        let metrics = NotchMetrics.thisMac
        let canvas = LiveNotchCanvas(
            metrics: metrics, level: { -100 }, actions: NotchContentActions(), sensor: { _ in })
        defer {
            canvas.approachActive = false
            canvas.sensorActive = false
            canvas.orderOut()
        }
        #expect(canvas.approachWindow.ignoresMouseEvents)
        canvas.approachWindow.ignoresMouseEvents = false
        #expect(canvas.approachWindow.ignoresMouseEvents, "clicks always pass through")
        #expect(canvas.approachWindow.level.rawValue == IslandPanelSpec.level)
        #expect(canvas.approachWindow.sharingType == .none)
        #expect(canvas.approachWindow.frame == IslandPanelSpec.approachRect(metrics: metrics))
        #expect(canvas.approachWindow.backgroundColor.alphaComponent > 0)
        #expect(canvas.approachWindow.collectionBehavior == canvas.sensorWindow.collectionBehavior)
        #expect(!canvas.approachWindow.approach.isAccessibilityElement())

        canvas.sensorActive = true
        canvas.approachActive = true
        var membrane = NotchContentState(metrics: metrics, shape: .rest, contentShown: false)
        membrane.membraneOnly = true
        canvas.commit(
            membrane, target: NotchMembrane.target(pointer: CGPoint(x: 0, y: 60), metrics: metrics), spring: .membrane,
            at: CACurrentMediaTime())

        func order() throws -> (sensor: Int, panel: Int, approach: Int) {
            let numbers =
                NSWindow.windowNumbers(options: [])?.map(\.intValue)
                ?? ((CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? [])
                .filter { ($0[kCGWindowOwnerPID as String] as? Int32) == getpid() }
                .compactMap { $0[kCGWindowNumber as String] as? Int }
            let sensor = try #require(numbers.firstIndex(of: canvas.sensorWindow.windowNumber))
            let panel = try #require(numbers.firstIndex(of: canvas.panel.windowNumber))
            let approach = try #require(numbers.firstIndex(of: canvas.approachWindow.windowNumber))
            return (sensor, panel, approach)
        }
        let first = try order()
        #expect(first.sensor < first.panel && first.panel < first.approach, "\(first)")

        let reorders = canvas.reorderCalls
        for step in 0..<50 {
            let point = CGPoint(x: CGFloat(step) - 25, y: 50)
            canvas.commit(
                membrane, target: NotchMembrane.target(pointer: point, metrics: metrics), spring: .membrane,
                at: CACurrentMediaTime())
        }
        #expect(canvas.reorderCalls == reorders, "no reorder over 50 retargets with the panel visible")
        let after = try order()
        #expect(after.sensor < after.panel && after.panel < after.approach, "\(after)")
    }
}
