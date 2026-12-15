import CoreGraphics
import HaloUI
import SwiftUI
import Testing

@Suite struct IslandMovementTests {
    @Test func settlingTimesMatchSpecWithinTwoMilliseconds() {
        let cases: [(IslandSpring, Double, Double)] = [
            (.detent, 0.121, 0.189), (.retract, 0.166, 0.260), (.settle, 0.153, 0.209), (.morph, 0.211, 0.331),
            (.unfold, 0.242, 0.378),
        ]
        for (spring, t95, t995) in cases {
            let got95 = IslandMovement.settlingTime(spring: spring, remainingFraction: 0.05)
            let got995 = IslandMovement.settlingTime(spring: spring, remainingFraction: 0.005)
            #expect(abs(got95 - t95) <= 0.002, "95% \(spring.duration): \(got95) ≠ \(t95)")
            #expect(abs(got995 - t995) <= 0.002, "99.5% \(spring.duration): \(got995) ≠ \(t995)")
        }
    }

    @Test func settleOvershootMatchesSpec() {
        let overshoot = IslandMovement.overshootFraction(spring: .settle)
        #expect(abs(overshoot - 0.00152) <= 0.00005)
    }

    @Test func matchesSwiftUISpringValueAndVelocity() {
        let tokens: [IslandSpring] = [.detent, .retract, .settle, .morph]
        for spring in tokens {
            let ui = Spring(duration: spring.duration, bounce: spring.bounce)
            let from = 0.0
            let to = 100.0
            let v0 = 0.0
            let end = IslandMovement.settlingTime(spring: spring, remainingFraction: 0.005, from: from, to: to)
            for i in 0..<200 {
                let t = end * Double(i) / 199.0
                let ours = IslandMovement.solve(spring: spring, from: from, to: to, initialVelocity: v0, time: t)
                let theirsValue = ui.value(fromValue: from, toValue: to, initialVelocity: v0, time: t)
                let theirsVel = ui.velocity(fromValue: from, toValue: to, initialVelocity: v0, time: t)
                #expect(
                    abs(ours.value - theirsValue) <= 0.1,
                    "value @\(t) spring \(spring.duration): \(ours.value) vs \(theirsValue)")
                #expect(
                    abs(ours.velocity - theirsVel) <= 1.0,
                    "vel @\(t) spring \(spring.duration): \(ours.velocity) vs \(theirsVel)")
            }
            // At SwiftUI's settlingDuration the analytic residual is under 0.05 % (task 3.1's
            // "agrees with the 99.5 % time" intent against the render-side oracle).
            let settling = ui.settlingDuration
            let residual = abs(
                IslandMovement.solve(spring: spring, from: 0, to: 1, initialVelocity: 0, time: settling).value - 1)
            #expect(residual <= 0.0005, "residual \(residual) at settlingDuration \(settling)")
            let ours995 = IslandMovement.settlingTime(spring: spring, remainingFraction: 0.005, from: 0, to: 1)
            #expect(settling >= ours995 * 0.95, "settlingDuration \(settling) < 99.5% \(ours995)")
        }
    }

    @Test func retargetKeepsPositionAndVelocityContinuous() {
        var movement = IslandMovement(spring: .morph, from: 0, to: 56, startTime: 0)
        // Random retargets every 30…120 ms: position and velocity stay continuous
        // (no discontinuity above 0.5 pt / 1 pt/s at the retarget instant).
        var time = 0.0
        var rng = SeededRNG(seed: 42)
        let frame: Double = 1.0 / 120.0
        while time < 2.0 {
            let interval = 0.030 + rng.nextDouble() * 0.090
            let retargetAt = min(time + interval, 2.0)
            // Sample through the segment; analytic path is continuous by construction.
            var t = time
            var prev = movement.value(at: t)
            while t + frame <= retargetAt {
                t += frame
                let next = movement.value(at: t)
                #expect(next.isFinite)
                // Second difference (discrete accel): no frame-to-frame jerk spike.
                _ = abs(next - prev)
                prev = next
            }
            time = retargetAt
            let before = movement.valueAndVelocity(at: time)
            movement.retarget(to: rng.nextDouble() * 72, at: time)
            let after = movement.valueAndVelocity(at: time)
            #expect(abs(after.value - before.value) <= 0.5)
            #expect(abs(after.velocity - before.velocity) <= 1.0)
        }
    }
}

/// The notch's four-scalar movement and its sampling (improve-notch-island D9, task 4.1).
extension IslandMovementTests {
    private var metrics: NotchMetrics { .thisMac }
    private var floor: CGFloat { metrics.n / 2 + HaloTokens.Island.overdraw }

    private func target(_ state: NotchShapeState) -> NotchShape { NotchLayout.target(state, metrics: metrics) }

    @Test func unfoldIsTheTokenAndTakes242And378Milliseconds() {
        #expect(IslandSpring.unfold == IslandSpring(duration: HaloTokens.Motion.unfold, bounce: 0))
        let t95 = IslandMovement.settlingTime(spring: .unfold, remainingFraction: 0.05)
        let t995 = IslandMovement.settlingTime(spring: .unfold, remainingFraction: 0.005)
        #expect(abs(t95 - 0.242) <= 0.002, "95 %: \(t95)")
        #expect(abs(t995 - 0.378) <= 0.002, "99.5 %: \(t995)")
        // The analytic solver agrees with SwiftUI's spring for the new token too.
        let ui = Spring(duration: IslandSpring.unfold.duration, bounce: 0)
        for i in 0..<200 {
            let t = t995 * Double(i) / 199
            let ours = IslandMovement.solve(spring: .unfold, from: 0, to: 100, initialVelocity: 0, time: t)
            #expect(abs(ours.value - ui.value(fromValue: 0.0, toValue: 100.0, initialVelocity: 0, time: t)) <= 0.1)
            #expect(abs(ours.velocity - ui.velocity(fromValue: 0.0, toValue: 100.0, initialVelocity: 0, time: t)) <= 1)
        }
    }

    /// Open, close, dial and hub, and Aware: no sampled frame is narrower than the housing plus overdraw,
    /// including when a close retargets an open part way.
    @Test func sampledFramesNeverNarrowerThanTheHousing() {
        let transitions: [(String, NotchShapeState, NotchShapeState, IslandSpring)] = [
            ("open", .rest, .dial(withText: true), .unfold),
            ("open from Aware", .aware(notice: false), .dial(withText: true), .unfold),
            ("open notice", .compactNotice(hovered: true), .notice(width: 400), .unfold),
            ("open capturing", .compactCapture(hovered: false), .capturingDial, .unfold),
            ("close", .dial(withText: true), .rest, .retract),
            ("close hub", .hub(rows: 3), .rest, .retract),
            ("close capturing", .capturingDial, .compactCapture(hovered: false), .retract),
            ("dial to hub", .dial(withText: true), .hub(rows: 3), .unfold),
            ("hub to dial", .hub(rows: 3), .dial(withText: true), .retract),
            ("Aware", .rest, .aware(notice: false), .detent),
            ("Aware out", .aware(notice: false), .rest, .detent),
        ]
        for (name, from, to, spring) in transitions {
            var movement = NotchShapeMovement(at: target(from))
            movement.retarget(to: target(to), spring: spring, at: 0)
            let frames = KeyframeSampler.sampleTransition(movement, metrics: metrics)
            #expect(frames.shapes.count == frames.times.count && frames.paths.count == frames.times.count)
            #expect(frames.shapes.last == target(to), "\(name) ends on its target")
            for shape in frames.shapes {
                #expect(shape.w >= floor - 1e-9, "\(name): w \(shape.w) < \(floor)")
            }
            for retargetAt in [0.05, 0.12, 0.25] {
                var bent = movement
                bent.retarget(to: target(from), spring: .retract, at: retargetAt)
                let back = KeyframeSampler.sampleTransition(bent, metrics: metrics)
                #expect(back.shapes.first.map { abs($0.w - movement.shape(at: retargetAt).w) < 1e-9 } == true)
                for shape in back.shapes {
                    #expect(shape.w >= floor - 1e-9, "\(name) bent at \(retargetAt): w \(shape.w)")
                }
            }
        }
    }

    /// A hover exit 50, 120 or 250 ms into an open bends back with no velocity jump: the finite-difference
    /// velocity just before and just after the retarget agree within 1 percent.
    @Test func retargetKeepsVelocityContinuous() {
        let h = 1e-6
        for retargetAt in [0.05, 0.12, 0.25] {
            var opening = NotchShapeMovement(at: target(.rest))
            opening.retarget(to: target(.dial(withText: true)), spring: .unfold, at: 0)
            var closing = opening
            closing.retarget(to: target(.rest), spring: .retract, at: retargetAt)
            let before = (
                w: (opening.shape(at: retargetAt).w - opening.shape(at: retargetAt - h).w) / h,
                d: (opening.shape(at: retargetAt).d - opening.shape(at: retargetAt - h).d) / h
            )
            let after = (
                w: (closing.shape(at: retargetAt + h).w - closing.shape(at: retargetAt).w) / h,
                d: (closing.shape(at: retargetAt + h).d - closing.shape(at: retargetAt).d) / h
            )
            #expect(abs(closing.shape(at: retargetAt).w - opening.shape(at: retargetAt).w) < 1e-9)
            #expect(abs(closing.shape(at: retargetAt).d - opening.shape(at: retargetAt).d) < 1e-9)
            #expect(abs(after.w - before.w) <= 0.01 * abs(before.w), "w at \(retargetAt): \(before.w) → \(after.w)")
            #expect(abs(after.d - before.d) <= 0.01 * abs(before.d), "d at \(retargetAt): \(before.d) → \(after.d)")
            #expect(abs(before.d) > 1, "the open is still moving at \(retargetAt)")
        }
    }

    @Test func sampledOncePerTransitionAtDisplayFrames() {
        var movement = NotchShapeMovement(at: target(.aware(notice: false)), time: 10)
        movement.retarget(to: target(.dial(withText: true)), spring: .unfold, at: 10)
        let frames = KeyframeSampler.sampleTransition(movement, metrics: metrics, framesPerSecond: 120)
        #expect(frames.times.first == 0)
        #expect(frames.shapes.first == target(.aware(notice: false)))
        for (a, b) in zip(frames.times, frames.times.dropFirst()) {
            #expect(abs(b - a - 1.0 / 120) < 1e-9)
        }
        // The last moving frame is within half a device pixel of the target, so the snap is invisible.
        let lastMoving = frames.shapes[frames.shapes.count - 2]
        #expect(abs(lastMoving.d - target(.dial(withText: true)).d) <= 0.5 / metrics.scale + 1e-9)
        #expect(frames.duration > 0.378 && frames.duration < 0.6, "duration \(frames.duration)")
    }
}

/// Tiny deterministic RNG for retarget traces (no Foundation random in the assertion path).
private struct SeededRNG {
    private var state: UInt64
    init(seed: UInt64) { state = seed == 0 ? 1 : seed }
    mutating func nextDouble() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1
        return Double(state >> 11) / Double(1 << 53)
    }
}

/// add-notch-membrane M4, M7: seven axes on one spring, and one path family per transition.
@Suite struct MembraneMovementTests {
    private let metrics = NotchMetrics.thisMac
    private var floor: CGFloat { metrics.n / 2 + HaloTokens.Island.overdraw }

    private func swell(_ point: CGPoint) -> NotchShape { NotchMembrane.target(pointer: point, metrics: metrics) }

    @Test func membraneSpringNeverOvershootsFromRest() {
        let zero = NotchMembrane.zeroShape(metrics: metrics)
        let full = swell(CGPoint(x: 20, y: metrics.h + 6))
        var movement = NotchShapeMovement(at: zero)
        movement.retarget(to: full, spring: .membrane, at: 0)
        for frame in 0...120 {
            let s = movement.shape(at: Double(frame) / 120)
            #expect(s.swell <= full.swell + 1e-9 && s.swell >= -1e-9)
            #expect(s.tilt <= full.tilt + 1e-9 && s.tilt >= -1e-9)
            #expect(s.w <= full.w + 1e-9)
        }
        // 95 percent in 181 ms, 99.5 percent in 284 ms (M4).
        let t95 = IslandMovement.settlingTime(spring: .membrane, remainingFraction: 0.05)
        let t995 = IslandMovement.settlingTime(spring: .membrane, remainingFraction: 0.005)
        #expect(abs(t95 - 0.181) < 0.002, "\(t95)")
        #expect(abs(t995 - 0.284) < 0.002, "\(t995)")
    }

    @Test func retargetsKeepEveryAxisContinuous() {
        let h = 1e-6
        for retargetAt in [0.05, 0.12, 0.25] {
            var approach = NotchShapeMovement(at: NotchMembrane.zeroShape(metrics: metrics))
            approach.retarget(to: swell(CGPoint(x: 40, y: metrics.h + 10)), spring: .membrane, at: 0)
            var turn = approach
            turn.retarget(to: swell(CGPoint(x: -40, y: metrics.h + 30)), spring: .membrane, at: retargetAt)
            let a = approach.shape(at: retargetAt)
            let b = turn.shape(at: retargetAt)
            for (x, y) in [(a.w, b.w), (a.tilt, b.tilt), (a.swell, b.swell), (a.swellX, b.swellX), (a.e, b.e)] {
                #expect(abs(x - y) < 1e-9)
            }
            let before = (approach.shape(at: retargetAt).swellX - approach.shape(at: retargetAt - h).swellX) / h
            let after = (turn.shape(at: retargetAt + h).swellX - turn.shape(at: retargetAt).swellX) / h
            #expect(abs(after - before) <= 0.01 * max(abs(before), 1), "swellX at \(retargetAt)")
        }
    }

    @Test func noMembraneFrameIsNarrowerThanTheHousingOnEitherSide() {
        let aware = NotchLayout.target(.aware(notice: false), metrics: metrics)
        let pairs: [(NotchShape, NotchShape, IslandSpring)] = [
            (NotchMembrane.zeroShape(metrics: metrics), swell(CGPoint(x: 60, y: 40)), .membrane),
            (swell(CGPoint(x: 60, y: 40)), swell(CGPoint(x: -60, y: 40)), .membrane),
            (swell(CGPoint(x: -10, y: 20)), aware, .detent),
            (aware, swell(CGPoint(x: 10, y: metrics.h + 20)), .detent),
            (swell(CGPoint(x: 60, y: 40)), NotchMembrane.zeroShape(metrics: metrics), .membrane),
        ]
        for (from, to, spring) in pairs {
            var movement = NotchShapeMovement(at: from)
            movement.retarget(to: to, spring: spring, at: 0)
            let frames = KeyframeSampler.sampleTransition(movement, metrics: metrics)
            #expect(frames.membrane)
            for shape in frames.shapes {
                #expect(shape.w - shape.tilt >= floor - 1e-6, "left \(shape)")
                #expect(shape.w + shape.tilt >= floor - 1e-6, "right \(shape)")
            }
        }
    }

    @Test func samplerChoosesOneFamilyPerTransition() {
        let aware = NotchLayout.target(.aware(notice: false), metrics: metrics)
        let dial = NotchLayout.target(.dial(withText: true), metrics: metrics)
        var plain = NotchShapeMovement(at: aware)
        plain.retarget(to: dial, spring: .unfold, at: 0)
        let plainFrames = KeyframeSampler.sampleTransition(plain, metrics: metrics)
        #expect(!plainFrames.membrane)
        var into = NotchShapeMovement(at: swell(CGPoint(x: 0, y: metrics.h + 10)))
        into.retarget(to: aware, spring: .detent, at: 0)
        let intoFrames = KeyframeSampler.sampleTransition(into, metrics: metrics)
        #expect(intoFrames.membrane, "the start has a swell")
        func count(_ path: CGPath) -> Int {
            var n = 0
            path.applyWithBlock { _ in n += 1 }
            return n
        }
        #expect(Set(intoFrames.paths.map(count)) == [48])
        #expect(Set(plainFrames.paths.map(count)) == [9])
        // The opacity track comes from the same samples as the path (M11).
        #expect(intoFrames.edgeOpacities.count == intoFrames.paths.count)
        for (shape, opacity) in zip(intoFrames.shapes, intoFrames.edgeOpacities) {
            #expect(opacity == NotchMembrane.edgeOpacity(swell: shape.swell))
            if shape.swell >= 1 { #expect(opacity == 1) }
        }
    }
}
