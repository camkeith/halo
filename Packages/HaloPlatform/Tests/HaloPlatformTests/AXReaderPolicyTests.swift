import Foundation
import HaloPlatform
import Testing

@Suite struct AXReaderPolicyTests {
    @Test func fastReadReturnsValue() async {
        let policy = AXReaderPolicy()
        let result = await policy.read(pid: 42) { "ok" as String? }
        #expect(result == .value("ok"))
    }

    @Test func nilPerformIsUnknown() async {
        let policy = AXReaderPolicy()
        let result = await policy.read(pid: 1) { nil as String? }
        #expect(result == .unknown)
    }

    @Test func slowPerformTimesOutAsUnknown() async {
        let policy = AXReaderPolicy()
        let start = ContinuousClock.now
        let result = await policy.read(pid: 7) { () -> String? in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            return "late"
        }
        #expect(result == .unknown)
        // The 100 ms deadline answers long before the 2 s perform; the 1 s bound leaves CI room.
        let elapsed = start.duration(to: ContinuousClock.now)
        #expect(elapsed < timingBudget(.seconds(1)))
    }

    @Test func secondReadWhileFirstIsOutstandingIsUnknown() async {
        let policy = AXReaderPolicy()
        let gate = AsyncStream.makeStream(of: Bool.self)
        async let first = policy.read(pid: 9) { () -> Int? in
            for await _ in gate.stream { break }
            return 1
        }
        // Let the first request register its deadline window.
        try? await Task.sleep(nanoseconds: 10_000_000)
        let second = await policy.read(pid: 9) { 2 as Int? }
        #expect(second == .unknown)
        gate.continuation.yield(true)
        gate.continuation.finish()
        _ = await first
    }
}
