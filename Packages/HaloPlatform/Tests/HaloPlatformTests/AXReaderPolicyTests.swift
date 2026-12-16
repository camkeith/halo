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
        let started = AsyncStream.makeStream(of: Void.self)
        let gate = AsyncStream.makeStream(of: Void.self)
        async let first = policy.read(pid: 9) { () -> Int? in
            started.continuation.yield(())
            for await _ in gate.stream { break }
            return 1
        }
        // The yield happens after the policy records the in-flight window. A fixed sleep
        // loses that race on a busy runner, and the second read then returns its own value.
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        let second = await policy.read(pid: 9) { 2 as Int? }
        #expect(second == .unknown)
        gate.continuation.yield(())
        gate.continuation.finish()
        started.continuation.finish()
        _ = await first
    }
}
