import Foundation

/// Display-link pause policy for the live meter (design.md 12.3, R21).
///
/// Pure and clock-injected: after `silenceDuration` with the gate closed, `isPaused` becomes true.
/// A `gateOpened` edge clears the pause immediately (host wakes `CADisplayLink` within one frame).
public struct SilencePause: Sendable, Equatable {
    public static let silenceDuration: TimeInterval = 0.3

    public private(set) var isPaused: Bool
    private var closedSince: TimeInterval?

    public init(isPaused: Bool = false) {
        self.isPaused = isPaused
        self.closedSince = nil
    }

    /// Advances with one meter sample at `now` (monotonic seconds).
    public mutating func update(gateOpen: Bool, gateOpened: Bool, now: TimeInterval) {
        if gateOpened || gateOpen {
            isPaused = false
            closedSince = nil
            return
        }
        if let start = closedSince {
            if now - start >= Self.silenceDuration {
                isPaused = true
            }
        } else {
            closedSince = now
            if Self.silenceDuration <= 0 {
                isPaused = true
            }
        }
    }
}
