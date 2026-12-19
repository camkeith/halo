import Foundation

/// How long a poll waits for something that should happen. CI slack stretches it, but only to a minute: a poll that
/// never succeeds has to fail its own test, not use up the whole job.
func waitLimit(_ limit: Duration) -> Duration {
    let slack = ProcessInfo.processInfo.environment["HALO_TIMING_SLACK"].flatMap(Int.init) ?? 1
    return min(limit * max(1, slack), max(limit, .seconds(60)))
}
