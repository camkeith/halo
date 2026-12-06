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
    public static let wingsLead = IslandSpring(duration: HaloTokens.Motion.wingsLead, bounce: 0)
    public static let morph = IslandSpring(duration: 0.28, bounce: 0)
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
        let state = valueAndVelocity(at: time)
        from = state.value
        to = newTo
        initialVelocity = state.velocity
        startTime = time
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
