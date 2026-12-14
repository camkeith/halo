import Foundation
import Testing

@testable import HaloData

/// Opt-in budget (improve-timeline D3, D14, Q2): `HALO_PERF_TESTS=1`, never in CI. The library's snapshot load of
/// 10,000 dictation rows; a p95 over 100 ms is the trigger for store-side paging, so the test fails there.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_PERF_TESTS"] == "1"))
struct LibraryRowsPerformanceTests {
    @Test func p95IsUnderOneHundredMilliseconds() async throws {
        let (fixture, store) = try await seededStore(
            Seed(notes: 0, dictations: 10_000, meetings: 0, tags: 0, folders: 0))
        defer { fixture.remove() }
        #expect(try await store.libraryRows(.dictation).count == 10_000)
        var durations: [Duration] = []
        for _ in 0..<20 {
            let started = ContinuousClock.now
            _ = try await store.libraryRows(.dictation)
            durations.append(ContinuousClock.now - started)
        }
        durations.sort()
        let p95 = durations[Int(Double(durations.count - 1) * 0.95)]
        print("libraryRows p95 \(p95)")
        #expect(p95 < .milliseconds(100), "p95 \(p95)")
    }
}
