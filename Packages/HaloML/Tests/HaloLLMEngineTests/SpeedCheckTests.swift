import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloLLMEngine

/// The speed check's repetitions, median and spread, and paused time (add-llm-service D14, task 6.7).
@Suite(.timeLimit(.minutes(1))) struct SpeedCheckTests {
    @Test func threeRunsGiveTheMedianAndSpread() async throws {
        let rates = Mutex([100.0, 120.0, 110.0])
        let summary = try await SpeedCheck.measure {
            let decode = rates.withLock { $0.removeFirst() }
            return SpeedCheck.Run(prefillTokensPerSecond: decode * 10, decodeTokensPerSecond: decode, seconds: 2)
        }
        #expect(summary.runs == 3)
        #expect(summary.decodeTokensPerSecond == 110)
        #expect(summary.prefillTokensPerSecond == 1_100)
        #expect(abs(summary.spreadPercent - 20.0 / 110.0 * 100) < 0.0001)
    }

    @Test func aRunOverTenSecondsStopsAtTwo() async throws {
        let count = Mutex(0)
        let summary = try await SpeedCheck.measure {
            let number = count.withLock {
                $0 += 1
                return $0
            }
            return SpeedCheck.Run(
                prefillTokensPerSecond: 100, decodeTokensPerSecond: number == 1 ? 10 : 20,
                seconds: number == 1 ? 11 : 9)
        }
        #expect(count.withLock { $0 } == 2)
        #expect(summary.runs == 2)
        #expect(summary.decodeTokensPerSecond == 15)
    }

    @Test func pausedTimeIsExcluded() async throws {
        let clock = ManualClock()
        let gate = GPUGate(now: clock.now, watchdogInterval: nil)
        let entered = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        let steps = Mutex(0)
        final class PausingRunner: StepRunner {
            let inner: TimedRunner
            let onStep: () -> Void
            init(inner: TimedRunner, onStep: @escaping () -> Void) {
                self.inner = inner
                self.onStep = onStep
            }
            func prefill(_ tokens: ArraySlice<Int>) throws {
                onStep()
                try inner.prefill(tokens)
            }
            func decode(after token: Int) throws -> Int {
                onStep()
                return try inner.decode(after: token)
            }
        }
        let runner = PausingRunner(inner: TimedRunner(clock: clock, msPerToken: 1, msPerDecode: 10)) {
            if steps.withLock({
                $0 += 1
                return $0
            }) == 3 {
                entered.signal()
                proceed.wait()
            }
        }
        let task = Task {
            try await Generator(gate: gate, now: clock.now).run(
                runner: runner, prompt: Array(repeating: 97, count: 2_048), parameters: SpeedCheck.parameters)
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                entered.wait()
                continuation.resume()
            }
        }
        await gate.setGuard(held: true, sequence: 1)
        proceed.signal()
        try await Task.sleep(for: .milliseconds(100))
        // Five seconds pass while dictation holds the gate.
        clock.advance(by: .seconds(5))
        await gate.setGuard(held: false, sequence: 2)
        let output = try await task.value
        let run = SpeedCheck.Run(output)
        #expect(output.guardWaits == 1)
        #expect(output.tokens.count == SpeedCheck.decodeTokens)
        // 2,047 prefill tokens at 1 ms and 128 decode steps at 10 ms; none of the 5 s pause.
        #expect(abs(run.seconds - (2.047 + 1.28)) < 0.001)
        #expect(abs(run.decodeTokensPerSecond - 100) < 0.01)
    }
}
