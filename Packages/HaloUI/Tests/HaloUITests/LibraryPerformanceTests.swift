import Foundation
import Testing

@testable import HaloUI

/// Opt-in (add-date-picker D20). Run on an idle Mac, never in CI.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_PERF_TESTS"] == "1"))
struct LibraryPerformanceTests {
    @Test func marksForTenThousandItemsTakeUnderEightMilliseconds() throws {
        let calendar = LibraryTestSupport.calendar("America/Los_Angeles")
        let now = LibraryTestSupport.now
        let today = calendar.startOfDay(for: now)
        let end = try #require(calendar.date(byAdding: .day, value: 42, to: today))
        let interval = DateInterval(start: today, end: end)
        let items = (0..<10_000).map { index in
            LibraryItem(id: "\(index)", title: "Dictation", createdAt: today.addingTimeInterval(Double(index) * 360))
        }
        let state = LibraryWindowState(
            registry: .shipping, snapshot: LibrarySnapshot(dictations: items), calendar: calendar, fixedNow: now)
        let expected = Set((0..<42).compactMap { calendar.date(byAdding: .day, value: $0, to: today) })
        #expect(state.daysWithItems(in: interval) == expected)

        let clock = ContinuousClock()
        let start = clock.now
        let marks = state.daysWithItems(in: interval)
        let elapsed = start.duration(to: clock.now)
        #expect(marks == expected)
        #expect(elapsed < .milliseconds(8))
    }
}
