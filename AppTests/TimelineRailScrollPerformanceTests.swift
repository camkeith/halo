import AppKit
import HaloUI
import Testing

@testable import Halo

/// Opt-in budget (improve-timeline D3, D14, K5): `TEST_RUNNER_HALO_PERF_TESTS=1 make test`, never in CI. The main
/// window with 10,000 dictations (25 a day over 400 days) loads 49 older pages; each page's state change plus the
/// window's layout stays under 50 ms at p95.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HALO_PERF_TESTS"] == "1"))
@MainActor struct TimelineRailScrollPerformanceTests {
    @Test func pageLoadP95IsUnderFiftyMilliseconds() async throws {
        let host = try await RailHost.shown(RailFixture.days(400, perDay: 25))
        defer { host.close() }
        let content = try #require(host.window.contentView)
        let clock = ContinuousClock()
        var samples: [Duration] = []
        for _ in 0..<49 {
            let started = clock.now
            host.model.state.loadOlderTimeline()
            content.layoutSubtreeIfNeeded()
            samples.append(clock.now - started)
            // Lets the list take the page and the view settle its anchor before the next load.
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(host.model.state.timelinePageLimit == 50 * TimelineRail.pageSize)
        #expect(!host.model.state.timelineRail.hasOlder)
        samples.sort()
        let p95 = samples[Int(Double(samples.count - 1) * 0.95)]
        print("rail page load p95 \(p95)")
        #expect(p95 < timingBudget(.milliseconds(50)), "p95 \(p95)")
    }
}
