import Foundation

/// One-pole level follower for the island ribbon meter (design.md 12.3, T7).
/// Attack 15 ms, release 120 ms; coefficient from real frame `dt`.
public struct MeterFollower: Sendable, Equatable {
    public var value: Double
    public var attackSeconds: Double
    public var releaseSeconds: Double
    /// Skip writes under this absolute change (0.5 %).
    public var epsilon: Double

    public init(
        value: Double = 0, attackSeconds: Double = HaloTokens.Motion.liveAttack,
        releaseSeconds: Double = HaloTokens.Motion.liveRelease, epsilon: Double = 0.005
    ) {
        self.value = value
        self.attackSeconds = attackSeconds
        self.releaseSeconds = releaseSeconds
        self.epsilon = epsilon
    }

    /// One-pole coefficient for time constant `tau` at frame duration `dt`.
    public static func coefficient(tau: Double, dt: Double) -> Double {
        guard tau > 0, dt > 0 else { return 1 }
        return 1 - exp(-dt / tau)
    }

    /// Advances toward `target` (0…1). Returns whether `value` changed by at least `epsilon`.
    @discardableResult
    public mutating func tick(target: Double, dt: Double) -> Bool {
        let clamped = max(0, min(1, target))
        let tau = clamped > value ? attackSeconds : releaseSeconds
        let alpha = Self.coefficient(tau: tau, dt: dt)
        let next = value + (clamped - value) * alpha
        let changed = abs(next - value) >= epsilon
        if changed {
            value = next
        }
        return changed
    }
}
