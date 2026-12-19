import Foundation

/// Wall-clock budgets in these tests are this Mac's numbers. Shared CI runners can starve the main
/// run loop for hundreds of milliseconds, so `make test` under CI sets `HALO_TIMING_SLACK` to 1000
/// (through `TEST_RUNNER_HALO_TIMING_SLACK`), which keeps the "it happens" checks and drops the
/// "it happens this fast" ones. Local runs keep the strict budgets; latency gates belong to the
/// nightly job, not pull-request CI (CLAUDE.md section 8).
func timingBudget(_ limit: Duration) -> Duration {
    let slack = ProcessInfo.processInfo.environment["HALO_TIMING_SLACK"].flatMap(Int.init) ?? 1
    return limit * max(1, slack)
}

/// How long a poll waits for something that should happen. CI slack stretches it, as `timingBudget` does, but only to
/// a minute: a poll that never succeeds has to fail its own test, not use up the whole job.
func waitLimit(_ limit: Duration) -> Duration {
    min(timingBudget(limit), max(limit, .seconds(60)))
}
