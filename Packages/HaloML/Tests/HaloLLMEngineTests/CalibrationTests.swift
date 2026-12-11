import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloLLMEngine

/// A runner whose steps move a manual clock: `msPerToken` per prefill token and `msPerDecode` per decode step.
final class TimedRunner: StepRunner {
    let clock: ManualClock
    let msPerToken: Double
    let msPerDecode: Double

    init(clock: ManualClock, msPerToken: Double, msPerDecode: Double) {
        self.clock = clock
        self.msPerToken = msPerToken
        self.msPerDecode = msPerDecode
    }

    func prefill(_ tokens: ArraySlice<Int>) throws {
        clock.advance(by: .microseconds(Int(msPerToken * 1_000) * tokens.count))
    }

    func decode(after token: Int) throws -> Int {
        clock.advance(by: .microseconds(Int(msPerDecode * 1_000)))
        return 120
    }
}

/// The per-chip calibration seed (add-llm-service D8, task 6.6).
@Suite struct CalibrationTests {
    let clock = ManualClock()
    let defaults = UserDefaults(suiteName: "CalibrationTests-\(UUID())")!
    let prompt = (0..<600).map { 97 + $0 % 26 }

    @Test func theWarmUpIsDiscarded() async throws {
        let made = Mutex(0)
        let clock = clock
        let calibration = Calibration(defaults: ServiceDefaults(defaults))
        let seed = try await calibration.seed(
            for: spec4B,
            makeRunner: {
                let first = made.withLock {
                    $0 += 1
                    return $0 == 1
                }
                // The warm-up runner is 200 times slower, as a first pass with kernel compiles is.
                return first
                    ? TimedRunner(clock: clock, msPerToken: 100, msPerDecode: 1_000)
                    : TimedRunner(clock: clock, msPerToken: 0.5, msPerDecode: 10)
            }, prompt: prompt, now: clock.now)
        #expect(made.withLock { $0 } == 2)
        #expect(abs(seed.prefillMsPerToken - 0.5) < 0.001)
        #expect(abs(seed.decodeMsPerToken - 10) < 0.001)
    }

    @Test func cacheCreationFailureLeavesNoSeed() async throws {
        enum CacheFailure: Error { case allocation }

        let calibration = Calibration(defaults: ServiceDefaults(defaults))
        let attempts = Mutex(0)
        do {
            _ = try await calibration.seed(
                for: spec4B,
                makeRunner: {
                    let first = attempts.withLock {
                        $0 += 1
                        return $0 == 1
                    }
                    guard first else { throw CacheFailure.allocation }
                    return TimedRunner(clock: clock, msPerToken: 2, msPerDecode: 20)
                }, prompt: prompt, now: clock.now)
            Issue.record("Calibration succeeded after cache creation failed")
        } catch CacheFailure.allocation {
            #expect(attempts.withLock { $0 } == 2)
        }
        #expect(calibration.seed(for: spec4B) == nil)
    }

    @Test func theStoredSeedIsReusedOnTheNextLoad() async throws {
        let clock = clock
        _ = try await Calibration(defaults: ServiceDefaults(defaults)).seed(
            for: spec4B, makeRunner: { TimedRunner(clock: clock, msPerToken: 2, msPerDecode: 20) }, prompt: prompt,
            now: clock.now)
        let made = Mutex(0)
        let again = Calibration(defaults: ServiceDefaults(defaults))
        let seed = try await again.seed(
            for: spec4B,
            makeRunner: {
                made.withLock { $0 += 1 }
                return TimedRunner(clock: clock, msPerToken: 9, msPerDecode: 90)
            }, prompt: prompt, now: clock.now)
        #expect(made.withLock { $0 } == 0)
        #expect(abs(seed.prefillMsPerToken - 2) < 0.001)
        #expect(again.seed(for: spec9B) == nil)
    }

    @Test func everyStepWaitsForTheGuardAndHeldTimeIsNotMeasured() async throws {
        let clock = clock
        let pauses = Mutex(0)
        let seed = try await Calibration(defaults: ServiceDefaults(defaults)).seed(
            for: spec4B, makeRunner: { TimedRunner(clock: clock, msPerToken: 2, msPerDecode: 20) }, prompt: prompt,
            now: clock.now,
            pause: {
                // A guard held for 1 s before every step.
                pauses.withLock { $0 += 1 }
                clock.advance(by: .seconds(1))
            })
        // Warm-up prefill and decode, the measured prefill, and each measured decode step.
        #expect(pauses.withLock { $0 } == 3 + Calibration.decodeTokens)
        #expect(abs(seed.prefillMsPerToken - 2) < 0.001)
        #expect(abs(seed.decodeMsPerToken - 20) < 0.001)
    }

    @Test func aNewEngineMeasuresAgain() async throws {
        let clock = clock
        _ = try await Calibration(defaults: ServiceDefaults(defaults)).seed(
            for: spec4B, makeRunner: { TimedRunner(clock: clock, msPerToken: 2, msPerDecode: 20) }, prompt: prompt,
            now: clock.now)
        var engine = EngineVersion.current
        engine.mlxSwiftLM = "9.9.9"
        #expect(Calibration(defaults: ServiceDefaults(defaults), engine: engine).seed(for: spec4B) == nil)
    }
}
