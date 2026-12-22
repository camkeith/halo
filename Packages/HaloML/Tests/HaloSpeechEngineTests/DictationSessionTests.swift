import FluidAudio
import Foundation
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

    /// No session kind opens with `.alwaysOnLive` since always-on became flags only (add-always-on D7); the scheduler
    /// keeps the kind, so this pins how a live job appends if a later change uses it again.
    @Test func aLiveJobSlidingAppendRunsAtUtility() async throws {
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

    // MARK: Word boosting (add-personalization D6)

    static let rescored = BoostRescore(
        text: "send it to szaphir",
        replacements: [BoostReplacement(original: "safeer", replacement: "szaphir")])

    func boostedSession(
        _ pending: PendingBoost, runner: FakeRunner? = nil, scheduler: AneScheduler = AneScheduler(),
        deadline: @escaping BoostDeadline = { await Gate().wait() }
    ) -> DictationSession {
        DictationSession(
            runner: runner ?? self.runner, scheduler: scheduler, engine: .ultra, language: .en, boost: pending,
            boostDeadline: deadline, rewarm: {})
    }

    /// A pending boost whose build has finished with `session`.
    func readyBoost(_ session: FakeBoostSession?) async -> PendingBoost {
        let pending = PendingBoost()
        pending.start { session }
        await eventually("boost built") {
            if case .ready = pending.readiness { return true }
            return false
        }
        return pending
    }

    @Test func readyVocabularyRescoresTheBatchPass() async throws {
        let boost = FakeBoostSession(result: Self.rescored)
        let session = boostedSession(await readyBoost(boost))
        await session.append(ramp(0..<16_000))
        let result = try await session.finish()
        #expect(result.mode == .batch)
        #expect(result.text == "send it to szaphir")
        guard case .rescored(let replacements, let milliseconds)? = result.boost else {
            Issue.record("expected a rescored outcome, got \(String(describing: result.boost))")
            return
        }
        #expect(replacements == Self.rescored.replacements)
        #expect(milliseconds != nil)
        let rescore = try #require(boost.rescores.withLock { $0.first })
        #expect(rescore.text == "fake text")
        #expect(rescore.tokenCount == 1)
        #expect(rescore.sampleCount == 16_000)
    }

    @Test func rescoringThatChangesNothingKeepsTheTextAndReportsNoReplacements() async throws {
        let session = boostedSession(await readyBoost(FakeBoostSession(result: nil)))
        await session.append(ramp(0..<16_000))
        let result = try await session.finish()
        #expect(result.text == "fake text")
        guard case .rescored(let replacements, _)? = result.boost else {
            Issue.record("expected a rescored outcome")
            return
        }
        #expect(replacements.isEmpty)
    }

    @Test func vocabularyNotReadyByTheDeadlineIsSkippedAsLate() async throws {
        let build = Gate()
        let boost = FakeBoostSession(result: Self.rescored)
        let pending = PendingBoost()
        pending.start {
            await build.wait()
            return boost
        }
        // The deadline has already passed when the decode finishes: the test clock never waits.
        let session = boostedSession(pending, deadline: {})
        await session.append(ramp(0..<16_000))
        let result = try await session.finish()
        #expect(result.text == "fake text")
        #expect(result.boost == .skipped(.late))
        #expect(boost.rescores.withLock { $0.isEmpty })
        build.open()
    }

    @Test func noVocabularyMeansNoBoostOutcome() async throws {
        let session = boostedSession(PendingBoost())
        await session.append(ramp(0..<16_000))
        let result = try await session.finish()
        #expect(result.text == "fake text")
        #expect(result.boost == nil)
    }

    @Test func rescoringRunsInTheDecodesSchedulerJob() async throws {
        let scheduler = AneScheduler()
        let seen = Mutex<(lastUse: ContinuousClock.Instant?, decodes: Int)?>(nil)
        let runner = runner
        let boost = FakeBoostSession(result: Self.rescored) {
            let lastUse = await scheduler.lastUse(of: .ultra)
            let decodes = runner.calls.withLock { $0.batchInputs.count }
            seen.withLock { $0 = (lastUse, decodes) }
        }
        let session = boostedSession(await readyBoost(boost), scheduler: scheduler)
        await session.append(ramp(0..<16_000))
        _ = try await session.finish()
        // The decode ran, and no scheduler job had ended yet: rescoring is inside the decode's job.
        let observed = try #require(seen.withLock { $0 })
        #expect(observed.decodes == 1)
        #expect(observed.lastUse == nil)
        #expect(await scheduler.lastUse(of: .ultra) != nil)
    }

    @Test func promotionWithAReadyBoostSessionBoostsTheSlidingWindow() async throws {
        let replacements = [BoostReplacement(original: "neve whether", replacement: "bellwether")]
        let runner = FakeRunner(slidingReplacements: replacements)
        let boost = FakeBoostSession()
        let session = boostedSession(await readyBoost(boost), runner: runner)
        await session.append(ramp(0..<240_001))
        let sliding = try #require(runner.calls.withLock { $0.slidingSessions.first })
        // The boost session is handed over when the window is made, before its first append.
        #expect((sliding.boost as? FakeBoostSession) === boost)
        #expect(sliding.calls.withLock { $0.samples.count } == 240_001)
        let result = try await session.finish()
        #expect(result.mode == .slidingWindow)
        #expect(result.boost == .rescored(replacements: replacements, milliseconds: nil))
        #expect(boost.rescores.withLock { $0.isEmpty })
    }

    @Test func promotionWithoutAVocabularyOpensAnUnboostedWindow() async throws {
        let runner = FakeRunner(slidingReplacements: [BoostReplacement(original: "a", replacement: "b")])
        let session = boostedSession(PendingBoost(), runner: runner)
        await session.append(ramp(0..<240_001))
        #expect(runner.calls.withLock { $0.slidingSessions.first?.boost } == nil)
        let result = try await session.finish()
        #expect(result.boost == nil)
    }

    @Test func promotionWhileTheVocabularyIsBuildingIsLate() async throws {
        let build = Gate()
        let pending = PendingBoost()
        pending.start {
            await build.wait()
            return FakeBoostSession()
        }
        let runner = FakeRunner(slidingReplacements: [BoostReplacement(original: "a", replacement: "b")])
        let session = boostedSession(pending, runner: runner)
        await session.append(ramp(0..<240_001))
        #expect(runner.calls.withLock { $0.slidingSessions.first?.boost } == nil)
        build.open()
        let result = try await session.finish()
        #expect(result.boost == .skipped(.late))
    }

    // MARK: Speech time (add-speech-timing D2, D3)

    /// Onsets 0.00, 0.40 and 2.00 s: one 480 ms run and one 80 ms run.
    static let timedStarts = [0.0, 0.4, 2.0]

    @Test func batchPassReportsItsSpeechTime() async throws {
        let session = DictationSession(
            runner: FakeRunner(timings: FakeRunner.onsets(Self.timedStarts)), scheduler: AneScheduler(), engine: .ultra,
            language: .en, rewarm: {})
        await session.append(ramp(0..<16_000))
        let result = try await session.finish()
        #expect(result.mode == .batch)
        #expect(result.speechMilliseconds == 560)
    }

    @Test func rescoredBatchPassKeepsItsSpeechTime() async throws {
        let boost = await readyBoost(FakeBoostSession(result: Self.rescored))
        let session = boostedSession(boost, runner: FakeRunner(timings: FakeRunner.onsets(Self.timedStarts)))
        await session.append(ramp(0..<16_000))
        let result = try await session.finish()
        #expect(result.text == "send it to szaphir")
        #expect(result.speechMilliseconds == 560)
    }

    @Test func passWithoutTimingsHasNoSpeechTime() async throws {
        let session = DictationSession(
            runner: FakeRunner(timings: FakeRunner.onsets([])), scheduler: AneScheduler(), engine: .ultra,
            language: .en, rewarm: {})
        await session.append(ramp(0..<16_000))
        let result = try await session.finish()
        #expect(result.text == "fake text")
        #expect(result.speechMilliseconds == nil)
    }

    @Test func noAudioHasNoSpeechTime() async throws {
        let result = try await makeSession().finish()
        #expect(result.speechMilliseconds == nil)
    }

    @Test func unboostedLongDictationReportsTheSlidingSpeechTime() async throws {
        let runner = FakeRunner(slidingSpeechMilliseconds: 12_340)
        let session = DictationSession(
            runner: runner, scheduler: AneScheduler(), engine: .ultra, language: .en, rewarm: {})
        await session.append(ramp(0..<200_000))
        await session.append(ramp(200_000..<240_001))
        #expect(runner.calls.withLock { $0.slidingSessions.first?.boost } == nil)
        let result = try await session.finish()
        #expect(result.mode == .slidingWindow)
        #expect(result.speechMilliseconds == 12_340)
        #expect(runner.calls.withLock { $0.batchInputs }.isEmpty)
    }

    @Test func slidingUpdatesReportTheirAppliedReplacements() throws {
        let results = try CtcBoostBackendTests.rescoringResults([
            ("neve whether", "bellwether", true), ("sentry", "Sentry", false),
        ])
        let update = SlidingWindowTranscriptionUpdate(
            text: "check with bellwether", isConfirmed: false, confidence: 0.5, timestamp: Date(),
            ctcReplacements: results)
        #expect(
            FluidAudioSlidingSession.replacements(in: update) == [
                BoostReplacement(original: "neve whether", replacement: "bellwether")
            ])
        let plain = SlidingWindowTranscriptionUpdate(
            text: "nothing", isConfirmed: true, confidence: 0.9, timestamp: Date())
        #expect(FluidAudioSlidingSession.replacements(in: plain).isEmpty)
    }
}
