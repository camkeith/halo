import Foundation

/// How long a wait may last before its test fails. `make test` under CI sets `HALO_TIMING_SLACK`, which stretches it,
/// but only to five minutes: a wait that never ends has to fail its own test, not use up the whole job.
func waitLimit(_ limit: Duration) -> Duration {
    let slack = ProcessInfo.processInfo.environment["HALO_TIMING_SLACK"].flatMap(Int.init) ?? 1
    return min(limit * max(1, slack), max(limit, .seconds(300)))
}
