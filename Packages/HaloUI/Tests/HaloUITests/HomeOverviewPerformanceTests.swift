import Foundation
import Testing

@testable import HaloUI

/// Opt-in budget for building Home's Overview (add-home-dashboard D4), which is worked out again on every change of
/// the window state: runs only with `HALO_PERF_TESTS=1`, never in CI. 10,000 items over 400 days, in the unoptimized
/// `swift test` build.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HALO_PERF_TESTS"] == "1"))
struct HomeOverviewPerformanceTests {
    /// p95 under 10 ms over 100 builds, in the morning, when Since yesterday is worked out too.
    @Test func tenThousandItemsUnderTenMilliseconds() {
        let calendar = LibraryTestSupport.calendar("America/Los_Angeles")
        let now = LibraryTestSupport.local(calendar, 2026, 12, 4, 9, 5)
        let step = 400 * 86_400 / 10_000.0
        var snapshot = LibrarySnapshot()
        for index in 0..<10_000 {
            let date = now.addingTimeInterval(-Double(index) * step)
            switch index % 5 {
            case 0, 1:
                snapshot.notes.append(LibraryItem(id: "n\(index)", title: "Note \(index)", createdAt: date))
            case 2, 3:
                snapshot.dictations.append(
                    LibraryItem(
                        id: "d\(index)", title: "Dictation", createdAt: date, kind: .dictation,
                        preview: "Dictation \(index)", audioMilliseconds: 3_000))
            default:
                snapshot.meetings.append(
                    LibraryItem(id: "m\(index)", title: "Meeting \(index)", createdAt: date, kind: .meeting))
            }
        }
        let state = LibraryWindowState(
            registry: LibrarySectionRegistry(shipped: [.home, .notes, .meetings, .dictations]), snapshot: snapshot,
            load: .ready, calendar: calendar, fixedNow: now)
        let clock = ContinuousClock()
        var samples: [Duration] = []
        for _ in 0..<100 {
            let started = clock.now
            _ = state.homeOverview()
            samples.append(clock.now - started)
        }
        samples.sort()
        let p95 = samples[Int(Double(samples.count - 1) * 0.95)]
        print("home overview p95 \(p95)")
        #expect(p95 < .milliseconds(10), "p95 \(p95)")
    }
}
