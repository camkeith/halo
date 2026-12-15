import CoreGraphics
import Foundation

/// Spring parameters matching SwiftUI `.spring(duration:bounce:)` (design.md §5).
/// Stiffness = (2π/duration)², damping ratio = 1 − bounce, mass 1.
public struct IslandSpring: Sendable, Equatable {
    public var duration: Double
    public var bounce: Double

    public init(duration: Double, bounce: Double) {
        self.duration = duration
        self.bounce = bounce
    }

    public var stiffness: Double {
        let omega = 2 * Double.pi / max(duration, 1e-6)
        return omega * omega
    }

    public var dampingRatio: Double { max(0, 1 - bounce) }

    public static let detent = IslandSpring(duration: HaloTokens.Motion.detent, bounce: 0)
    public static let retract = IslandSpring(duration: HaloTokens.Motion.retract, bounce: 0)
    public static let morph = IslandSpring(duration: 0.28, bounce: 0)
    /// Compact or Aware to any expanded view, and dial to hub (improve-notch-island D9): 242 / 378 ms.
    public static let unfold = IslandSpring(duration: HaloTokens.Motion.unfold, bounce: 0)
    /// The notch membrane (add-notch-membrane M4): 0.24 s, bounce 0, critically damped, so the swell never overshoots.
    public static let membrane = IslandSpring(duration: HaloTokens.Motion.membrane, bounce: 0)
    /// Existing `settle` token: response 0.24, dampingFraction 0.9 → bounce 0.1.
    public static let settle = IslandSpring(duration: 0.24, bounce: 0.1)
}

/// One analytic spring axis with retargeting (add-notch-island design.md 13.2 `IslandMovement`).
public struct IslandMovement: Sendable, Equatable {
    public var spring: IslandSpring
    public private(set) var from: Double
    public private(set) var to: Double
    public private(set) var initialVelocity: Double
    /// Time origin of the current segment (seconds).
    public private(set) var startTime: Double

    public init(
        spring: IslandSpring, from: Double = 0, to: Double = 0, initialVelocity: Double = 0,
        startTime: Double = 0
    ) {
        self.spring = spring
        self.from = from
        self.to = to
        self.initialVelocity = initialVelocity
        self.startTime = startTime
    }

    /// Retargets to a new end value from the analytic state at `time`, keeping velocity continuous.
    public mutating func retarget(to newTo: Double, at time: Double) {
        retarget(to: newTo, spring: spring, at: time)
    }

    /// Retargets to a new end value on `newSpring` from the analytic position and velocity at `time`
    /// (improve-notch-island D9: every transition starts from the current state, never the last target).
    public mutating func retarget(to newTo: Double, spring newSpring: IslandSpring, at time: Double) {
        let state = valueAndVelocity(at: time)
        from = state.value
        to = newTo
        initialVelocity = state.velocity
        startTime = time
        spring = newSpring
    }

    public func value(at time: Double) -> Double {
        valueAndVelocity(at: time).value
    }

    public func velocity(at time: Double) -> Double {
        valueAndVelocity(at: time).velocity
    }

    public func valueAndVelocity(at time: Double) -> (value: Double, velocity: Double) {
        let t = max(0, time - startTime)
        return Self.solve(
            spring: spring, from: from, to: to, initialVelocity: initialVelocity, time: t)
    }

    /// Time to reach `fraction` remaining error (for example 0.05 → 95 %, 0.005 → 99.5 %), from rest.
    public static func settlingTime(
        spring: IslandSpring, remainingFraction: Double, from: Double = 1, to: Double = 0
    ) -> Double {
        let threshold = abs(from - to) * remainingFraction
        guard threshold > 0 else { return 0 }
        // Binary search up to a few seconds.
        var lo = 0.0
        var hi = max(spring.duration * 8, 1)
        for _ in 0..<48 {
            let mid = 0.5 * (lo + hi)
            let err = abs(solve(spring: spring, from: from, to: to, initialVelocity: 0, time: mid).value - to)
            if err > threshold {
                lo = mid
            } else {
                hi = mid
            }
        }
        return hi
    }

    /// Peak overshoot fraction past `to` when starting from rest at `from` (0 for bounce 0).
    public static func overshootFraction(spring: IslandSpring) -> Double {
        guard spring.bounce > 1e-9 else { return 0 }
        let from = 0.0
        let to = 1.0
        var peak = 0.0
        let end = settlingTime(spring: spring, remainingFraction: 0.001, from: from, to: to) + spring.duration
        var t = 0.0
        let dt = 0.0005
        while t <= end {
            let v = solve(spring: spring, from: from, to: to, initialVelocity: 0, time: t).value
            peak = max(peak, v - to)
            t += dt
        }
        return peak / abs(to - from)
    }

    /// Analytic sample. Critically damped when bounce == 0; underdamped otherwise.
    public static func solve(
        spring: IslandSpring, from: Double, to: Double, initialVelocity: Double, time: Double
    ) -> (value: Double, velocity: Double) {
        let t = max(0, time)
        let delta = from - to
        if abs(delta) < 1e-15 && abs(initialVelocity) < 1e-15 {
            return (to, 0)
        }
        let omega0 = 2 * Double.pi / max(spring.duration, 1e-6)
        let zeta = spring.dampingRatio

        if abs(zeta - 1) < 1e-9 || spring.bounce <= 0 {
            // Critically damped: x(t) = to + (δ + (v0 + ωδ)t) e^(−ωt)
            let omega = omega0
            let a = initialVelocity + omega * delta
            let expTerm = exp(-omega * t)
            let value = to + (delta + a * t) * expTerm
            let velocity = (a - omega * delta - omega * a * t) * expTerm
            return (value, velocity)
        }

        if zeta > 1 {
            // Overdamped (not used by island tokens); fall back to critical.
            let omega = omega0
            let a = initialVelocity + omega * delta
            let expTerm = exp(-omega * t)
            return (to + (delta + a * t) * expTerm, (a - omega * delta - omega * a * t) * expTerm)
        }

        // Underdamped.
        let omegaD = omega0 * sqrt(max(0, 1 - zeta * zeta))
        let expTerm = exp(-zeta * omega0 * t)
        let cosT = cos(omegaD * t)
        let sinT = sin(omegaD * t)
        let c2 = (initialVelocity + zeta * omega0 * delta) / max(omegaD, 1e-9)
        let value = to + expTerm * (delta * cosT + c2 * sinT)
        // Derivative:
        // d/dt [e^(-ζωt) (δ cos ωd t + c2 sin ωd t)]
        let damp = -zeta * omega0
        let bracket = delta * cosT + c2 * sinT
        let bracketDot = -delta * omegaD * sinT + c2 * omegaD * cosT
        let velocity = expTerm * (damp * bracket + bracketDot)
        return (value, velocity)
    }
}

/// The silhouette's scalars as one movement each, retargeted together on one spring (improve-notch-island D9):
/// w, d, e and r, plus the membrane's tilt, swell and swellX (add-notch-membrane M4), which stay 0 for every other
/// state. Times are seconds on the caller's clock.
public struct NotchShapeMovement: Sendable, Equatable {
    public private(set) var w: IslandMovement
    public private(set) var d: IslandMovement
    public private(set) var e: IslandMovement
    public private(set) var r: IslandMovement
    public private(set) var tilt: IslandMovement
    public private(set) var swell: IslandMovement
    public private(set) var swellX: IslandMovement

    /// A movement at rest on `shape`.
    public init(at shape: NotchShape, time: Double = 0) {
        func still(_ value: CGFloat) -> IslandMovement {
            IslandMovement(spring: .retract, from: Double(value), to: Double(value), startTime: time)
        }
        w = still(shape.w)
        d = still(shape.d)
        e = still(shape.e)
        r = still(shape.r)
        tilt = still(shape.tilt)
        swell = still(shape.swell)
        swellX = still(shape.swellX)
    }

    private var axes: [IslandMovement] { [w, d, e, r, tilt, swell, swellX] }

    /// The shape the movement is heading to.
    public var target: NotchShape {
        NotchShape(
            w: CGFloat(w.to), d: CGFloat(d.to), e: CGFloat(e.to), r: CGFloat(r.to), tilt: CGFloat(tilt.to),
            swell: CGFloat(swell.to), swellX: CGFloat(swellX.to))
    }

    /// When the current transition started.
    public var startTime: Double { w.startTime }

    /// The spring of the current transition.
    public var spring: IslandSpring { w.spring }

    /// Retargets every scalar to `shape` on `spring` from its position and velocity at `time`.
    public mutating func retarget(to shape: NotchShape, spring: IslandSpring, at time: Double) {
        let pairs = [
            (w, shape.w), (d, shape.d), (e, shape.e), (r, shape.r), (tilt, shape.tilt), (swell, shape.swell),
            (swellX, shape.swellX),
        ]
        let bounded = Self.springWithoutCrossing(spring, axes: pairs, at: time)
        w.retarget(to: Double(shape.w), spring: bounded, at: time)
        d.retarget(to: Double(shape.d), spring: bounded, at: time)
        e.retarget(to: Double(shape.e), spring: bounded, at: time)
        r.retarget(to: Double(shape.r), spring: bounded, at: time)
        tilt.retarget(to: Double(shape.tilt), spring: bounded, at: time)
        swell.retarget(to: Double(shape.swell), spring: bounded, at: time)
        swellX.retarget(to: Double(shape.swellX), spring: bounded, at: time)
    }

    private static func springWithoutCrossing(
        _ spring: IslandSpring, axes: [(IslandMovement, CGFloat)], at time: Double
    ) -> IslandSpring {
        guard spring.bounce == 0 else { return spring }
        var bounded = spring
        for (axis, target) in axes {
            let (value, velocity) = axis.valueAndVelocity(at: time)
            let distance = Double(target) - value
            guard distance != 0, velocity != 0, distance.sign == velocity.sign else { continue }
            // For the critical spring, the error keeps its sign when ω >= velocity / distance.
            // Increase stiffness only when needed, using the same spring for every axis.
            bounded.duration = min(bounded.duration, 2 * .pi * abs(distance / velocity))
        }
        return bounded
    }

    /// The unclamped shape at `time`.
    public func shape(at time: Double) -> NotchShape {
        NotchShape(
            w: CGFloat(w.value(at: time)), d: CGFloat(d.value(at: time)), e: CGFloat(e.value(at: time)),
            r: CGFloat(r.value(at: time)), tilt: CGFloat(tilt.value(at: time)), swell: CGFloat(swell.value(at: time)),
            swellX: CGFloat(swellX.value(at: time)))
    }

    /// The velocities at `time`, in points per second.
    public func velocity(at time: Double) -> NotchShape {
        NotchShape(
            w: CGFloat(w.velocity(at: time)), d: CGFloat(d.velocity(at: time)),
            e: CGFloat(e.velocity(at: time)), r: CGFloat(r.velocity(at: time)), tilt: CGFloat(tilt.velocity(at: time)),
            swell: CGFloat(swell.velocity(at: time)), swellX: CGFloat(swellX.velocity(at: time)))
    }

    /// True when every scalar is within `tolerance` points of its target at `time`.
    public func isSettled(at time: Double, tolerance: Double) -> Bool {
        axes.allSatisfy { abs($0.value(at: time) - $0.to) <= tolerance }
    }
}
