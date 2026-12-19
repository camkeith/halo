import Foundation

/// Wall-clock budgets in these tests are this Mac's numbers. Shared CI runners can starve a process for hundreds of
/// milliseconds, so a run with `HALO_TIMING_SLACK` set (or, for `make test-core`, which CI runs without the Xcode
/// runner's variables, with `CI` set) multiplies them by 1000, which keeps the "it happens" checks and drops the
/// "it happens this fast" ones. Local runs keep the strict budgets (CLAUDE.md section 8).
func timingBudget(_ limit: Duration) -> Duration {
    let environment = ProcessInfo.processInfo.environment
    let slack = environment["HALO_TIMING_SLACK"].flatMap(Int.init) ?? (environment["CI"] == nil ? 1 : 1000)
    return limit * max(1, slack)
}

/// How long `body` takes on the continuous clock.
func measure(_ body: () -> Void) -> Duration {
    let clock = ContinuousClock()
    let start = clock.now
    body()
    return clock.now - start
}

/// How long a poll waits for something that should happen. CI slack stretches it, but only to a minute: a poll that
/// never succeeds has to fail its own test, not use up the whole job.
func waitLimit(_ limit: Duration) -> Duration {
    min(timingBudget(limit), max(limit, .seconds(60)))
}
