import Foundation

/// Wall-clock budgets in these tests are this Mac's numbers. Shared CI runners are slower and
/// noisier, so `make test` under CI sets `HALO_TIMING_SLACK` (through
/// `TEST_RUNNER_HALO_TIMING_SLACK`) to widen them. Local runs keep the strict budgets; latency
/// gates belong to the nightly job, not pull-request CI (CLAUDE.md section 8).
func timingBudget(_ limit: Duration) -> Duration {
    let slack = ProcessInfo.processInfo.environment["HALO_TIMING_SLACK"].flatMap(Int.init) ?? 1
    return limit * max(1, slack)
}
