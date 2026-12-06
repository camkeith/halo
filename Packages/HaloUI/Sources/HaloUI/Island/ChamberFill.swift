import Foundation

/// Processing chamber fill: linear to 0.95 over the estimate, then hold (design.md 6.1).
public struct ChamberFill: Sendable, Equatable {
    public var estimateSeconds: Double
    public var holdLevel: Double

    public init(estimateSeconds: Double, holdLevel: Double = 0.95) {
        self.estimateSeconds = max(0, estimateSeconds)
        self.holdLevel = holdLevel
    }

    /// Fill level at `elapsed` seconds since processing began. Never resets.
    public func level(elapsed: Double) -> Double {
        let t = max(0, elapsed)
        guard estimateSeconds > 1e-9 else { return holdLevel }
        let linear = (t / estimateSeconds) * holdLevel
        return min(holdLevel, linear)
    }
}
