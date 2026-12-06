import HaloCore
import Synchronization
import Testing

@testable import HaloSpeechEngine

@Suite struct DictationSessionTests {
    final class Counter: Sendable {
        let value = Mutex(0)
    }

    let runner = FakeRunner()
    let rewarms = Counter()

    func makeSession(_ language: DictationLanguage = .en) -> DictationSession {
        let rewarms = rewarms
        return DictationSession(
            runner: runner, scheduler: AneScheduler(), engine: .ultra, language: language,
            rewarm: { rewarms.value.withLock { $0 += 1 } })
    }

    private func ramp(_ range: Range<Int>) -> [Float] {
        range.map { Float($0) }
    }

    private var slidingSessions: [FakeSlidingSession] {
        runner.calls.withLock { $0.slidingSessions }
    }

    @Test func fifteenSecondsIsOneBatchCall() async throws {
        let session = makeSession()
        let samples = ramp(0..<DictationSession.batchLimitSamples)
        #expect(samples.count == 240_000)
        await session.append(samples)
        let result = try await session.finish()
        #expect(result.mode == .batch)
        #expect(result.text == "fake text")
        #expect(runner.calls.withLock { $0.batchInputs } == [samples])
        #expect(slidingSessions.isEmpty)
    }

    @Test func alwaysOnSlidingAppendRunsAsALiveJob() async throws {
        let session = DictationSession(
            runner: runner, scheduler: AneScheduler(), engine: .ultra, language: .en, jobKind: .alwaysOnLive,
            rewarm: {})
        // Detached low, like AneSchedulerTests.alwaysOnLiveRunsAtUtility: awaiting from the suite escalates
        // the live job to the suite's priority, so the recorded priority would not be the job's own.
        let samples = ramp(0..<240_001)
        let finished = Mutex(false)
        Task.detached(priority: .low) {
            await session.append(samples)
            finished.withLock { $0 = true }
        }
        await eventually("sliding append ran") { finished.withLock { $0 } }
        let priority = slidingSessions.first?.calls.withLock { $0.appendPriorities.last }
        #expect(priority == .utility)
        #expect(runner.calls.withLock { $0.batchInputs }.isEmpty)
    }

    @Test func pastFifteenSecondsPromotesToTheSlidingWindow() async throws {
        let session = makeSession()
        await session.append(ramp(0..<100_000))
        await session.append(ramp(100_000..<200_000))
        await session.append(ramp(200_000..<240_001))
        let result = try await session.finish()
        #expect(result.mode == .slidingWindow)
        #expect(runner.calls.withLock { $0.batchInputs }.isEmpty)
        #expect(slidingSessions.count == 1)
        #expect(slidingSessions.first?.calls.withLock { $0.samples } == ramp(0..<240_001))
    }

    @Test func bothPathsCarryTheSessionLanguage() async throws {
        let batch = makeSession(.pl)
        await batch.append(ramp(0..<16_000))
        _ = try await batch.finish()
        #expect(runner.calls.withLock { $0.batchLanguages } == [.pl])

        let promoted = makeSession(.pl)
        await promoted.append(ramp(0..<240_001))
        _ = try await promoted.finish()
        #expect(slidingSessions.map(\.language) == [.pl])
    }

    @Test func noAudioGivesEmptyTextAndNoRunnerCall() async throws {
        let result = try await makeSession().finish()
        #expect(result.text.isEmpty)
        #expect(result.mode == .batch)
        #expect(runner.calls.withLock { $0.batchInputs }.isEmpty)
        #expect(slidingSessions.isEmpty)
    }

    @Test func cancelAfterPromotionCancelsTheSlidingSession() async throws {
        let session = makeSession()
        await session.append(ramp(0..<240_001))
        await session.cancel()
        #expect(slidingSessions.first?.calls.withLock { $0.cancelled } == true)
    }

    @Test func rewarmRunsOnEachBatchAppendAndNeverAfterPromotion() async throws {
        let session = makeSession()
        await session.append(ramp(0..<100_000))
        await session.append(ramp(100_000..<200_000))
        #expect(rewarms.value.withLock { $0 } == 2)
        await session.append(ramp(200_000..<240_001))
        await session.append(ramp(240_001..<300_000))
        #expect(rewarms.value.withLock { $0 } == 2)
    }
}
