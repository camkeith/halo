import Foundation
import HaloCore
import Testing

/// Opt-in budget (add-date-picker D20): `HALO_PERF_TESTS=1`. Never set in CI, because hosted runners vary.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_PERF_TESTS"] == "1"))
struct DateResolverPerformanceTests {
    @Test func resolveUnderTwoMillisecondsPerCall() {
        let resolver = DateResolver(calendar: DateFixture.calendar())
        let phrase = "on wednesday, december 9, 2026 at 3:30pm"
        #expect(phrase.count == 40)
        #expect(resolver.resolve(phrase, now: DateFixture.now, preference: .upcoming) != nil)
        let calls = 1_000
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<calls {
            _ = resolver.resolve(phrase, now: DateFixture.now, preference: .upcoming)
        }
        let average = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000 / Double(calls)
        #expect(average < 2, "average \(average) ms")
    }
}
