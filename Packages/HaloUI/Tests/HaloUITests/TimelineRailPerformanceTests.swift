import Foundation
import Testing

@testable import HaloUI

/// Opt-in budgets for building the rail (improve-timeline D3, D14, K5): runs only with `HALO_PERF_TESTS=1`, never in
/// CI. 10,000 items (4,000 notes, 4,000 dictations, 2,000 meetings) over 400 days, in the unoptimized `swift test`
/// build the budgets were set for.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HALO_PERF_TESTS"] == "1"))
struct TimelineRailPerformanceTests {
    private let calendar = LibraryTestSupport.calendar("America/Los_Angeles")
    private let now = LibraryTestSupport.now
    private let state = Self.seeded(now: LibraryTestSupport.now)

    /// A cold build of the default page: a fresh memo each time, p95 under 12 ms over 100 builds (the unoptimized
    /// floor of filtering, sorting and the day pass over 10,000 items is about 9 ms; design.md "Measurements").
    @Test func coldDefaultPageUnderTwelveMilliseconds() {
        let p95 = Self.p95(runs: 100) {
            _ = state.rail(lens: .allTime, kinds: Self.kinds, calendar: calendar, now: now, memo: TimelineRowMemo())
        }
        print("rail cold page p95 \(p95)")
        #expect(p95 < .milliseconds(12), "p95 \(p95)")
    }

    /// A warm rebuild of the whole library (the memo filled, the clock one minute later each time), p95 under 16 ms.
    @Test func warmFullRebuildUnderSixteenMilliseconds() {
        let memo = TimelineRowMemo()
        let first = state.rail(
            lens: .allTime, kinds: Self.kinds, calendar: calendar, now: now, limit: 10_000, memo: memo)
        #expect(first.rowIDs.count == 10_000)
        #expect(memo.count == 10_000)
        var minute = 0
        let p95 = Self.p95(runs: 100) {
            minute += 1
            _ = state.rail(
                lens: .allTime, kinds: Self.kinds, calendar: calendar, now: now.addingTimeInterval(Double(minute) * 60),
                limit: 10_000, memo: memo)
        }
        print("rail warm full p95 \(p95)")
        #expect(p95 < .milliseconds(16), "p95 \(p95)")
    }

    /// A cold build of the whole library, recorded with a 100 ms ceiling over 10 builds.
    @Test func coldFullBuildUnderOneHundredMilliseconds() {
        let p95 = Self.p95(runs: 10) {
            _ = state.rail(
                lens: .allTime, kinds: Self.kinds, calendar: calendar, now: now, limit: 10_000, memo: TimelineRowMemo())
        }
        print("rail cold full p95 \(p95)")
        #expect(p95 < .milliseconds(100), "p95 \(p95)")
    }

    private static let kinds: Set<ItemKind> = [.note, .dictation, .meeting]

    /// Home with every kind shipped: of every five items two are notes, two dictations and one a meeting, evenly
    /// spaced over the 400 days before `now`; notes are filed in one of eight folders.
    private static func seeded(now: Date) -> LibraryViewState {
        let start = now.addingTimeInterval(-400 * 86_400)
        let step = 400 * 86_400 / 10_000.0
        var snapshot = LibrarySnapshot(folders: (0..<8).map { LibraryFolder(id: "f\($0)", name: "Folder \($0)") })
        for index in 0..<10_000 {
            let date = start.addingTimeInterval(Double(index) * step)
            switch index % 5 {
            case 0, 1:
                snapshot.notes.append(
                    LibraryItem(id: "n\(index)", title: "Note \(index)", createdAt: date, folderID: "f\(index % 8)"))
            case 2, 3:
                snapshot.dictations.append(
                    LibraryItem(
                        id: "d\(index)", title: "Dictation", createdAt: date, kind: .dictation,
                        preview: "Dictation \(index) for the rail budget.", appName: "Mail",
                        audioMilliseconds: 3_000))
            default:
                snapshot.meetings.append(
                    LibraryItem(id: "m\(index)", title: "Meeting \(index)", createdAt: date, kind: .meeting))
            }
        }
        let registry = LibrarySectionRegistry(shipped: [.home, .notes, .meetings, .dictations, .folders])
        return LibraryViewState(section: .home, snapshot: snapshot, registry: registry)
    }

    /// The 95th percentile of `runs` timed calls of `body`.
    private static func p95(runs: Int, _ body: () -> Void) -> Duration {
        let clock = ContinuousClock()
        var samples: [Duration] = []
        for _ in 0..<runs {
            let started = clock.now
            body()
            samples.append(clock.now - started)
        }
        samples.sort()
        return samples[Int(Double(samples.count - 1) * 0.95)]
    }
}
