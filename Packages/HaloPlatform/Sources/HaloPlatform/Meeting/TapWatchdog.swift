/// The system audio tap's stall rule (add-meeting-capture D3). Pure: times are seconds on any monotonic clock.
///
/// An idle tap delivers no buffers, so silence counts as a stall only while another process plays audio: no IO
/// cycle for 3 s while a non-Halo process runs output rebuilds the tap once, and a second stall within 10 s of that
/// rebuild makes the Others track unavailable.
public struct TapWatchdog: Sendable, Equatable {
    public enum Verdict: Sendable, Equatable {
        case ok
        case rebuild
        case unavailable
    }

    public static let stallSeconds = 3.0
    public static let repeatSeconds = 10.0

    private var lastActivity: Double
    private var lastRebuild: Double?

    /// A watchdog for a tap that started at `now`.
    public init(now: Double) {
        lastActivity = now
    }

    /// An IO cycle arrived at `now`.
    public mutating func cycle(at now: Double) {
        lastActivity = now
    }

    /// The verdict at `now`. `othersPlaying` is read only when no cycle came for the stall time.
    public mutating func check(at now: Double, othersPlaying: @autoclosure () -> Bool) -> Verdict {
        guard now - lastActivity >= Self.stallSeconds else { return .ok }
        guard othersPlaying() else {
            // Nothing plays, so nothing is due: the stall clock starts again from here.
            lastActivity = now
            return .ok
        }
        if let lastRebuild, now - lastRebuild < Self.repeatSeconds { return .unavailable }
        lastRebuild = now
        lastActivity = now
        return .rebuild
    }
}
