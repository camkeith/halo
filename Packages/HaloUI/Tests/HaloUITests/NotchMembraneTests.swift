import CoreGraphics
import Foundation
import HaloUI
import QuartzCore
import Testing

/// add-notch-membrane M3, M5, M6, M8, M10, M11: the membrane's pure math, gate and band rule.
@Suite struct NotchMembraneTests {
    private let mac = NotchMetrics.thisMac
    /// The 13-inch Air fixture of `NotchMetricsTests` (N 156).
    private let air = NotchMetrics(
        fixture: .init(size: CGSize(width: 1470, height: 956), leftAuxWidth: 657, rightAuxWidth: 657, h: 32, m: 37))
    private typealias Island = HaloTokens.Island

    private func near(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 0.01) -> Bool { abs(a - b) <= tolerance }

    // MARK: Closeness

    @Test func closenessIsZeroAtAndBeyondTheBandAndOneAtTheHousing() {
        let h = mac.h
        #expect(NotchMembrane.closeness(CGPoint(x: 0, y: h + 72), metrics: mac) == 0)
        #expect(NotchMembrane.closeness(CGPoint(x: 0, y: h + 200), metrics: mac) == 0)
        #expect(NotchMembrane.closeness(CGPoint(x: mac.n / 2 + 72, y: 10), metrics: mac) == 0)
        #expect(NotchMembrane.closeness(CGPoint(x: 0, y: h), metrics: mac) == 1)
        #expect(NotchMembrane.closeness(CGPoint(x: 10, y: 10), metrics: mac) == 1)
        #expect(!NotchMembrane.inBand(CGPoint(x: 0, y: h + 72), metrics: mac))
        #expect(NotchMembrane.inBand(CGPoint(x: 0, y: h + 71.9), metrics: mac))
    }

    /// Review round 5 F1: a display arranged above the Mac gives points with y < 0; they are off the built-in
    /// screen, so they are outside the band with closeness 0, never level with the housing.
    @Test func pointsOffTheBuiltInScreenAreOutsideTheBand() {
        for point in [CGPoint(x: 0, y: -1), CGPoint(x: 0, y: -0.5), CGPoint(x: -120, y: -40), CGPoint(x: 90, y: -300)] {
            #expect(NotchMembrane.distance(point, metrics: mac) == .infinity, "\(point)")
            #expect(NotchMembrane.closeness(point, metrics: mac) == 0, "\(point)")
            #expect(!NotchMembrane.inBand(point, metrics: mac), "\(point)")
            #expect(NotchMembrane.target(pointer: point, metrics: mac).swell == 0, "\(point)")
        }
        #expect(NotchMembrane.closeness(CGPoint(x: 0, y: 0), metrics: mac) == 1, "the top edge is on the screen")
        #expect(NotchMembrane.onScreen(CGPoint(x: 0, y: 0), metrics: mac))
        let left = CGPoint(x: mac.frame.minX - mac.cx, y: 10)
        #expect(NotchMembrane.onScreen(left, metrics: mac))
        #expect(!NotchMembrane.onScreen(CGPoint(x: left.x - 1, y: 10), metrics: mac))
        #expect(!NotchMembrane.onScreen(CGPoint(x: mac.frame.maxX - mac.cx, y: 10), metrics: mac))
        #expect(!NotchMembrane.onScreen(CGPoint(x: 0, y: mac.frame.height), metrics: mac))
        var band = NotchMembrane.Band()
        #expect(band.sample(distance: NotchMembrane.distance(CGPoint(x: 0, y: 40), metrics: mac)) == .entry)
        #expect(band.sample(distance: NotchMembrane.distance(CGPoint(x: 0, y: -5), metrics: mac)) == .exit)
    }

    @Test func closenessFallsMonotonicallyWithDistance() {
        var last: CGFloat = 2
        for step in 0...80 {
            let c = NotchMembrane.closeness(CGPoint(x: 0, y: mac.h + CGFloat(step)), metrics: mac)
            #expect(c <= last)
            last = c
        }
        var lastSide: CGFloat = 2
        for step in 0...80 {
            let c = NotchMembrane.closeness(CGPoint(x: mac.n / 2 + CGFloat(step), y: 15), metrics: mac)
            #expect(c <= lastSide)
            lastSide = c
        }
    }

    // MARK: Worked values (M3)

    @Test func pointer36BelowTheHousingCentre() {
        let shape = NotchMembrane.target(pointer: CGPoint(x: 0, y: mac.h + 36), metrics: mac)
        let base = NotchMembrane.base(metrics: mac)
        #expect(near(NotchMembrane.closeness(CGPoint(x: 0, y: mac.h + 36), metrics: mac), 0.5))
        #expect(near(shape.swell, 3.5))
        #expect(near(shape.w + shape.tilt, base + 2), "right wall +2 pt")
        #expect(near(shape.w - shape.tilt, base + 0.5), "left wall +0.5 pt")
        #expect(shape.d == mac.h)
    }

    @Test func pointer6BelowTheHousingAtX30() {
        let point = CGPoint(x: 30, y: mac.h + 6)
        #expect(near(NotchMembrane.closeness(point, metrics: mac), 0.98))
        #expect(near(NotchMembrane.target(pointer: point, metrics: mac).swell, 6.86))
    }

    @Test func pointerInTheMenuBar36RightOfTheHousing() {
        let shape = NotchMembrane.target(pointer: CGPoint(x: 128.5, y: 15), metrics: mac)
        #expect(near(shape.swell, 1.27))
        #expect(near(shape.swellX, 67.9))
        #expect(shape.tilt > 0, "leans right")
    }

    @Test func pointer72OrMoreFromTheHousingDrawsNothing() {
        for point in [CGPoint(x: 0, y: mac.h + 72), CGPoint(x: 400, y: 10), CGPoint(x: -300, y: 300)] {
            let shape = NotchMembrane.target(pointer: point, metrics: mac)
            #expect(shape.swell == 0)
            #expect(shape.tilt == 0)
            #expect(shape.e == 0)
            #expect(shape.w == NotchMembrane.base(metrics: mac))
        }
    }

    @Test func swellIsBoundedBySevenPoints() {
        var largest: CGFloat = 0
        for x in stride(from: -200, through: 200, by: 7.0) {
            for y in stride(from: 0, through: 140, by: 3.0) {
                let s = NotchMembrane.target(pointer: CGPoint(x: x, y: y), metrics: mac).swell
                #expect(s >= 0 && s <= Island.membraneSwell)
                largest = max(largest, s)
            }
        }
        #expect(largest > 6.8)
    }

    @Test func belowFactorAndSwellFloor() {
        #expect(NotchMembrane.below(y: 0, metrics: mac) == 0)
        #expect(NotchMembrane.below(y: 1.2 * mac.h, metrics: mac) == 1)
        // Inside the housing before Aware (M7): c = 1, b from y; 2.45 pt at the housing's top edge.
        let top = NotchMembrane.target(closeness: 1, pointer: CGPoint(x: 0, y: 0), metrics: mac)
        #expect(near(top.swell, 2.45))
    }

    // MARK: Lean

    @Test func leanSidesFollowTheSignOfX() {
        let right = NotchMembrane.target(pointer: CGPoint(x: 20, y: mac.h + 10), metrics: mac)
        let left = NotchMembrane.target(pointer: CGPoint(x: -20, y: mac.h + 10), metrics: mac)
        let centre = NotchMembrane.target(pointer: CGPoint(x: 0, y: mac.h + 10), metrics: mac)
        #expect(right.tilt > 0)
        #expect(left.tilt < 0)
        #expect(near(right.tilt, -left.tilt))
        #expect(centre.tilt > 0, "x = 0 counts as the right side")
        let c = NotchMembrane.closeness(CGPoint(x: 20, y: mac.h + 10), metrics: mac)
        let base = NotchMembrane.base(metrics: mac)
        #expect(near(right.w + right.tilt, base + Island.membraneLeanNear * c))
        #expect(near(right.w - right.tilt, base + Island.membraneLeanFar * c))
    }

    // MARK: Centre clamp, taper, zero shape

    @Test func centreClampOnThisMacAndTheAir() {
        #expect(near(NotchMembrane.centreLimit(metrics: mac), 67.9))
        #expect(near(NotchMembrane.centreLimit(metrics: air), 53.4))
        #expect(near(NotchMembrane.target(pointer: CGPoint(x: -500, y: 40), metrics: air).swellX, -53.4))
        #expect(NotchMembrane.target(pointer: CGPoint(x: 12, y: 40), metrics: air).swellX == 12)
    }

    @Test func taperIsZeroAtTheCorners() {
        let shape = NotchShape(w: 100, d: 32, e: 5, r: 10, swell: 7, swellX: -82)
        #expect(NotchMembrane.lowerEdge(x: -90, from: -90, to: 90, d: 32, shape: shape) == 32)
        #expect(NotchMembrane.lowerEdge(x: 90, from: -90, to: 90, d: 32, shape: shape) == 32)
        #expect(NotchMembrane.lowerEdge(x: 0, from: -90, to: 90, d: 32, shape: shape) > 32)
        // A negative swell never lifts the edge above d.
        var negative = shape
        negative.swell = -3
        #expect(NotchMembrane.lowerEdge(x: -82, from: -90, to: 90, d: 32, shape: negative) == 32)
    }

    @Test func zeroShapeIsTheHousingPlusOverdrawWithNoEars() {
        let zero = NotchMembrane.zeroShape(metrics: mac)
        #expect(zero.w == mac.n / 2 + Island.overdraw)
        #expect(zero.d == mac.h)
        #expect(zero.e == 0)
        #expect(zero.swell == 0 && zero.tilt == 0)
        #expect(!zero.usesMembraneForm)
    }

    @Test func sweepingFlattensTheSwell() {
        let point = CGPoint(x: 0, y: mac.h + 6)
        let shape = NotchMembrane.target(pointer: point, metrics: mac, sweeping: true)
        #expect(shape.swell == 0 && shape.tilt == 0 && shape.e == 0)
    }

    // MARK: Clicks (M8)

    @Test func menuBarBandsRunFromTheHousingToThePanelEdges() {
        let bands = NotchMembrane.menuBarBands(metrics: mac)
        let half = IslandPanelSpec.panelSize(metrics: mac).width / 2
        #expect(bands.count == 2)
        #expect(bands[0] == CGRect(x: -half, y: 0, width: half - mac.n / 2, height: mac.t))
        #expect(bands[1] == CGRect(x: mac.n / 2, y: 0, width: half - mac.n / 2, height: mac.t))
        // The near ear tip at c = 1 lies inside a band on both sides (review 2 F6).
        let base = NotchMembrane.base(metrics: mac)
        for side: CGFloat in [-1, 1] {
            let tip = CGPoint(x: side * (base + 9 - 0.5), y: 0.5)
            #expect(bands.contains { $0.contains(tip) })
        }
        let excluded = NotchMembrane.excludedRects(metrics: mac)
        #expect(excluded.first == NotchMembrane.housing(metrics: mac))
        #expect(excluded.count == 3)
    }

    @Test func edgeOpacityFollowsTheDrawnSwell() {
        #expect(NotchMembrane.edgeOpacity(swell: 0) == 0)
        #expect(NotchMembrane.edgeOpacity(swell: 0.5) == 0.5)
        #expect(NotchMembrane.edgeOpacity(swell: 1) == 1)
        #expect(NotchMembrane.edgeOpacity(swell: 6) == 1)
        #expect(NotchMembrane.edgeOpacity(swell: -1) == 0)
    }

    // MARK: Band entry and exit (M6)

    @Test func bandEntryAndExitAreComputedFromDistance() {
        var band = NotchMembrane.Band()
        #expect(band.sample(distance: 100) == nil)
        #expect(band.sample(distance: 50) == .entry)
        #expect(band.sample(distance: 0) == nil, "crossing into the housing is not a new entry")
        #expect(band.sample(distance: 20) == nil)
        #expect(band.sample(distance: 72) == .exit)
        #expect(band.sample(distance: 80) == nil)
        #expect(band.sample(distance: 10) == .entry)
        band.reset()
        #expect(!band.inBand)
        #expect(band.sample(distance: 10) == .entry)
        band.reset()
        band.resume(distance: 10)
        #expect(band.inBand)
        #expect(band.sample(distance: 12) == nil, "a pointer-caused return continues the entry")
    }

    // MARK: Gate (M10)

    @Test func gateOpensOnlyWhenEveryClauseHolds() {
        typealias M = NotchMembrane
        let open = M.GateInputs()
        #expect(M.gate(open, wasOpen: false) == .open)
        var i = open
        i.sensorOn = false
        #expect(M.gate(i, wasOpen: true) == .closed(.remove))
        i = open
        i.reduceMotion = true
        #expect(M.gate(i, wasOpen: true) == .closed(.remove))
        i = open
        i.openOnClick = true
        #expect(M.gate(i, wasOpen: true) == .closed(.retract))
        i = open
        i.menuBarAutoHides = true
        #expect(M.gate(i, wasOpen: true) == .closed(.retract))
        i = open
        i.fullScreen = .fullScreen
        #expect(M.gate(i, wasOpen: true) == .closed(.remove))
        i.fullScreen = .pendingAfterSpaceChange
        #expect(M.gate(i, wasOpen: true) == .closed(.remove))
        i.fullScreen = .unknown
        #expect(M.gate(i, wasOpen: true) == .closed(.retract))
    }

    @Test func pendingReadAfterAnActivationHoldsThePreviousValue() {
        var i = NotchMembrane.GateInputs(fullScreen: .pendingAfterActivation)
        #expect(NotchMembrane.gate(i, wasOpen: true) == .open)
        #expect(!NotchMembrane.gate(i, wasOpen: false).isOpen)
        i.openOnClick = true
        #expect(NotchMembrane.gate(i, wasOpen: true) == .closed(.retract))
        // A removing clause wins over a retracting one.
        i.reduceMotion = true
        #expect(NotchMembrane.gate(i, wasOpen: true) == .closed(.remove))
    }

    // MARK: Approach band (M2)

    @Test func approachRectOnThisMacAndTheAir() {
        #expect(IslandPanelSpec.approachRect(metrics: mac) == CGRect(x: 699, y: 1013, width: 329, height: 104))
        let airRect = IslandPanelSpec.approachRect(metrics: air)
        #expect(airRect.width == 300)
        #expect(airRect.height == 104)
        #expect(airRect.maxY == air.top)
    }

    @Test func approachRectOnScreensLeftOfAndAboveTheMainDisplay() {
        let left = NotchMetrics(
            fixture: .init(
                origin: CGPoint(x: -1728, y: 0), size: CGSize(width: 1728, height: 1117), leftAuxWidth: 771,
                rightAuxWidth: 772, h: 32, m: 34))
        #expect(IslandPanelSpec.approachRect(metrics: left) == CGRect(x: 699 - 1728, y: 1013, width: 329, height: 104))
        let above = NotchMetrics(
            fixture: .init(
                origin: CGPoint(x: 0, y: 1117), size: CGSize(width: 1728, height: 1117), leftAuxWidth: 771,
                rightAuxWidth: 772, h: 32, m: 34))
        #expect(IslandPanelSpec.approachRect(metrics: above) == CGRect(x: 699, y: 1013 + 1117, width: 329, height: 104))
    }

    @Test func approachRectIsCutToTheScreen() {
        // A notch close to the screen's left edge: the band is cut at the frame.
        let edge = NotchMetrics(
            fixture: .init(size: CGSize(width: 400, height: 300), leftAuxWidth: 20, rightAuxWidth: 195, h: 32, m: 34))
        let rect = IslandPanelSpec.approachRect(metrics: edge)
        #expect(rect.minX == 0)
        #expect(edge.frame.contains(rect))
    }

    /// Task 1.2: the lowest alpha that tracked every move is one 8-bit step, never zero (a `.clear` window loses
    /// most events), and it stays at or below the sensor's alpha.
    @Test func approachAlphaIsOneEightBitStep() {
        #expect(IslandPanelSpec.approachAlpha > 0)
        #expect((IslandPanelSpec.approachAlpha * 255).rounded() == 1)
        #expect(IslandPanelSpec.approachAlpha <= IslandPanelSpec.sensorAlpha)
    }
}

/// add-notch-membrane M5: D10's sweep test as a shared filter.
@Suite struct SweepFilterTests {
    @Test func fastHorizontalPassIsASweep() {
        var filter = SweepFilter()
        filter.record(CGPoint(x: 0, y: 10), at: 0)
        filter.record(CGPoint(x: 20, y: 11), at: 0.02)
        #expect(filter.isSweep)
    }

    @Test func slowOrVerticalMovesAreNotSweeps() {
        var slow = SweepFilter()
        slow.record(CGPoint(x: 0, y: 10), at: 0)
        slow.record(CGPoint(x: 2, y: 10), at: 0.02)
        #expect(!slow.isSweep)
        var vertical = SweepFilter()
        vertical.record(CGPoint(x: 0, y: 10), at: 0)
        vertical.record(CGPoint(x: 5, y: 40), at: 0.02)
        #expect(!vertical.isSweep)
        var single = SweepFilter()
        single.record(.zero, at: 0)
        #expect(!single.isSweep)
    }

    @Test func movesOlderThanTheWindowAreDropped() {
        var filter = SweepFilter()
        filter.record(CGPoint(x: 0, y: 10), at: 0)
        filter.record(CGPoint(x: 30, y: 10), at: 0.02)
        #expect(filter.isSweep)
        filter.record(CGPoint(x: 30, y: 10), at: 0.2)
        #expect(filter.moves.count == 1)
        #expect(!filter.isSweep)
        filter.reset()
        #expect(filter.moves.isEmpty)
    }

    /// add-notch-membrane M9, review round 5 F2 and round 6 F2: the filter judges a motion only with two moves within
    /// the window spanning `judgeSpan`, so the first sample of an entry, or of a motion resumed after a pause, never
    /// counts as "not a sweep".
    @Test func judgesOnlyTwoMovesSpanningTheJudgeSpanWithinTheWindow() {
        var filter = SweepFilter()
        #expect(!filter.judgeable)
        filter.record(CGPoint(x: 0, y: 10), at: 1)
        #expect(!filter.judgeable, "a motion's first move alone")
        filter.record(CGPoint(x: 4, y: 10), at: 1.002)
        #expect(!filter.judgeable, "two moves closer than the span")
        filter.record(CGPoint(x: 16, y: 10), at: 1.008)
        #expect(filter.judgeable)
        #expect(filter.isSweep)
        filter.record(CGPoint(x: 20, y: 10), at: 1.2)
        #expect(!filter.judgeable, "the first move after a pause longer than the window")
        #expect(!filter.isSweep)
        filter.record(CGPoint(x: 60, y: 10), at: 1.21)
        #expect(filter.judgeable)
        #expect(filter.isSweep, "the resumed pass is judged a sweep")
        filter.reset()
        #expect(!filter.judgeable)
    }

    /// Review round 7 F2: a pause shorter than the window but longer than `motionGap` ends the motion, so the first
    /// move after it is not judged against the last move before it (5 pt over 45 ms would read as 111 pt/s).
    @Test func aShortPauseStartsANewMotion() {
        var filter = SweepFilter()
        for i in 0..<6 { filter.record(CGPoint(x: Double(i) * 5, y: 15), at: 1 + Double(i) * 0.0083) }
        #expect(filter.judgeable)
        #expect(filter.isSweep, "600 pt/s along the menu bar")
        let paused = 1 + 5 * 0.0083 + 0.045
        filter.record(CGPoint(x: 30, y: 15), at: paused)
        #expect(filter.moves.count == 1, "the move after the pause starts a new motion")
        #expect(!filter.judgeable, "the first move after a 45 ms pause")
        filter.record(CGPoint(x: 35, y: 15), at: paused + 0.0083)
        #expect(filter.judgeable)
        #expect(filter.isSweep, "the resumed pass is judged on its own moves")
        // A gap within `motionGap` (a 60 Hz event a little late) stays one motion.
        var steady = SweepFilter()
        steady.record(CGPoint(x: 0, y: 15), at: 2)
        steady.record(CGPoint(x: 1, y: 15), at: 2.024)
        #expect(steady.moves.count == 2)
    }

    @Test func keepsAtMostSixteenMoves() {
        var filter = SweepFilter()
        for i in 0..<40 { filter.record(CGPoint(x: Double(i), y: 0), at: Double(i) * 0.001) }
        #expect(filter.moves.count == SweepFilter.capacity)
    }
}

/// add-notch-membrane M11, review 2 F12: under Increase Contrast the lower edge's opacity follows the drawn swell,
/// sampled from the same spring samples as the path, including during a sweep's relax.
@MainActor @Suite struct MembraneEdgeOpacityTests {
    private let metrics = NotchMetrics.thisMac

    private func track(_ layer: NotchHullLayer) throws -> (opacities: [Double], paths: CAKeyframeAnimation) {
        let edge = try #require(
            layer.lowerEdge.animation(forKey: NotchHullLayer.edgeOpacityKey) as? CAKeyframeAnimation)
        let path = try #require(layer.hull.animation(forKey: "path") as? CAKeyframeAnimation)
        #expect(edge.keyTimes == path.keyTimes)
        #expect(edge.duration == path.duration)
        return (try #require(edge.values as? [Double]), path)
    }

    @Test func opacityKeyframesAreTheDrawnSwellOverEdgeFull() throws {
        let layer = NotchHullLayer(metrics: metrics, at: 0)
        layer.apply(NotchMembrane.zeroShape(metrics: metrics), spring: nil, at: 0)
        let swell = NotchMembrane.target(pointer: CGPoint(x: 0, y: metrics.h + 6), metrics: metrics)
        let keyframes = try #require(layer.apply(swell, spring: .membrane, edgeFollowsSwell: true, at: 0))
        let grow = try track(layer)
        #expect(grow.opacities.count == keyframes.shapes.count)
        for (shape, opacity) in zip(keyframes.shapes, grow.opacities) {
            #expect(abs(opacity - Double(min(1, max(0, shape.swell)))) < 1e-9)
            if shape.swell >= 1 { #expect(opacity == 1, "full whenever the bulge is 1 pt or deeper") }
        }
        #expect(layer.lowerEdge.opacity == 1)

        // A sweep forces c to 0 in one sample; the edge fades with the relaxing bulge, not at once.
        let relax = try #require(
            layer.apply(NotchMembrane.zeroShape(metrics: metrics), spring: .membrane, edgeFollowsSwell: true, at: 0.05))
        let fade = try track(layer)
        #expect(fade.opacities.first == 1, "the edge is still full as the relax starts")
        for (shape, opacity) in zip(relax.shapes, fade.opacities) where shape.swell >= 1 {
            #expect(opacity == 1)
        }
        #expect(layer.lowerEdge.opacity == 0)
    }

    @Test func otherShapesKeepAnOpaqueEdge() {
        let layer = NotchHullLayer(metrics: metrics, at: 0)
        layer.apply(
            NotchLayout.target(.aware(notice: false), metrics: metrics), spring: .detent, edgeFollowsSwell: false,
            at: 0)
        #expect(layer.lowerEdge.animation(forKey: NotchHullLayer.edgeOpacityKey) == nil)
        #expect(layer.lowerEdge.opacity == 1)
    }
}
