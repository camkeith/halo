import CoreGraphics
import Foundation
import HaloCore
import Testing

@testable import HaloUI

/// Opt-in (add-calendar-views D25): runs only with `HALO_PERF_TESTS=1`, never in CI. A week of 300 events lays out in
/// under 4 ms at p95 in an optimized build (`swift test -c release -Xswiftc -enable-testing`).
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_PERF_TESTS"] == "1"))
struct TimeGridLayoutPerformanceTests {
    @Test func threeHundredEventsLayOutUnderFourMilliseconds() {
        let calendar = CalendarTestSupport.losAngeles
        let days = (7...13).map { CalendarTestSupport.at(calendar, 2026, 12, $0, 0, 0) }
        let items = (0..<300).map { index in
            let start = days[index % 7].addingTimeInterval(Double(index * 37 % 1_320) * 60)
            return TimeGridItem(key: index, start: start, end: start.addingTimeInterval(2_700), isAllDay: false)
        }
        var samples: [Double] = []
        for _ in 0..<200 {
            let started = DispatchTime.now().uptimeNanoseconds
            _ = TimeGridLayout(
                items: items, days: days, calendar: calendar, rules: CalendarTestSupport.rules, hourHeight: 48,
                dayWidth: 120, allDayOpen: false)
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
        }
        samples.sort()
        let p95 = samples[Int(Double(samples.count - 1) * 0.95)]
        print("time grid layout p95 \(p95) ms")
        #expect(p95 < 4, "p95 \(p95) ms")
    }
}
