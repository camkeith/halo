import FluidAudio
import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloSpeechEngine

/// The word timing pass (add-transcript-player D4) with fake runners: windows, stitching, scheduling, cancellation.
@Suite(.timeLimit(.minutes(1))) struct WordTimingTests {
    /// Two words in every window, at 2 s and 8 s into it, so both are owned by the window that decoded them.
    static let twoWords: @Sendable ([Float]) -> [TokenTiming] = { _ in
        [
            TokenTiming(token: "▁alpha", tokenId: 1, startTime: 2.0, endTime: 2.3, confidence: 1),
            TokenTiming(token: "▁bra", tokenId: 2, startTime: 8.0, endTime: 8.2, confidence: 1),
            TokenTiming(token: "vo", tokenId: 3, startTime: 8.2, endTime: 8.4, confidence: 1),
        ]
    }

    private static func samples(seconds: Double) -> [Float] {
        [Float](repeating: 0.01, count: Int(seconds * Double(SpeechAudioFormat.sampleRate)))
    }

    @Test func historyWithWordTimesReturnsStitchedWordsInOrder() async throws {
        let store = try FakeStore()
        defer { store.remove() }
        try store.install(.ultra)
        let runner = FakeRunner(timings: Self.twoWords)
        let engine = SpeechEngine(
            loader: FakeLoader(runners: [.ultra: runner]).load, apple: FakeAppleBackend(languages: []),
            root: store.root, specs: store.specs, keepAlive: {})
        _ = await engine.prepare()
        await eventually("ultra ready") { await engine.status.engines[.ultra] == .ready }
        let (id, session) = try await engine.beginSession(language: .en, kind: .history, wordTimes: true).get()
        #expect(id == .ultra)
        let timed = try #require(session as? any WordTimedSession)
        await timed.append(Self.samples(seconds: 40))
        let (text, words) = try await timed.finishWithWords(isCancelled: { false })
        // Windows start at 0, 14 and 28 s.
        #expect(words.map(\.startMilliseconds) == [2_000, 8_000, 16_000, 22_000, 30_000, 36_000])
        #expect(words.map(\.text) == ["alpha", "bravo", "alpha", "bravo", "alpha", "bravo"])
        #expect(words[1].endMilliseconds == 8_400)
        #expect(text == "alpha bravo alpha bravo alpha bravo")
    }

    /// A timing pass honours the preferred engine (add-model-self-test D20): the app sends dictation's route, so a
    /// ready Ultra whose check failed is not used when v2 is asked for; with no pick the table decides (D4).
    @Test func aTimingPassHonoursThePreferredEngine() async throws {
        let store = try FakeStore()
        defer { store.remove() }
        try store.install(.ultra)
        try store.install(.parakeetV2)
        let ultra = FakeRunner(timings: Self.twoWords)
        let v2 = FakeRunner(timings: Self.twoWords)
        let engine = SpeechEngine(
            loader: FakeLoader(runners: [.ultra: ultra, .parakeetV2: v2]).load,
            apple: FakeAppleBackend(languages: [.en]), root: store.root, specs: store.specs, keepAlive: {})
        _ = await engine.prepare()
        await eventually("both ready") {
            let engines = await engine.status.engines
            return engines[.ultra] == .ready && engines[.parakeetV2] == .ready
        }
        let (timed, session) = try await engine.beginSession(
            language: .en, kind: .history, preferred: .parakeetV2, wordTimes: true
        ).get()
        #expect(timed == .parakeetV2)
        let pass = try #require(session as? TimedHistorySession)
        let audio = Self.samples(seconds: 10)
        await pass.append(audio)
        let (_, words) = try await pass.finishWithWords(isCancelled: { false })
        #expect(words.map(\.text) == ["alpha", "bravo"])
        // Each runner also decoded one second of silence when it loaded; only v2 decoded the recording.
        #expect(v2.calls.withLock { $0.batchInputs.contains(audio) })
        #expect(!ultra.calls.withLock { $0.batchInputs.contains(audio) })
        let (unpicked, _) = try await engine.beginSession(language: .en, kind: .history, wordTimes: true).get()
        #expect(unpicked == .ultra)
    }

    @Test func aDictationSessionIgnoresWordTimes() async throws {
        let store = try FakeStore()
        defer { store.remove() }
        try store.install(.ultra)
        let engine = SpeechEngine(
            loader: FakeLoader(runners: [.ultra: FakeRunner()]).load, apple: FakeAppleBackend(languages: []),
            root: store.root, specs: store.specs, keepAlive: {})
        _ = await engine.prepare()
        await eventually("ultra ready") { await engine.status.engines[.ultra] == .ready }
        let (_, dictation) = try await engine.beginSession(language: .en, kind: .dictation, wordTimes: true).get()
        #expect(dictation is DictationSession)
        // Always-on never opens a dictation session (add-always-on D7); it goes through `beginMeetingSession`.
        guard case .failure(let error) = await engine.beginSession(language: .en, kind: .alwaysOn, wordTimes: true)
        else {
            Issue.record("an always-on session opened as a dictation session")
            return
        }
        #expect(error == .engineFailed(description: "meeting session kind"))
        let (_, history) = try await engine.beginSession(language: .en, kind: .history).get()
        #expect(history is DictationSession)
    }

    @Test func noEngineFailsWithNoEngine() async throws {
        let store = try FakeStore()
        defer { store.remove() }
        let engine = SpeechEngine(
            loader: FakeLoader(runners: [:]).load, apple: FakeAppleBackend(languages: []), root: store.root,
            specs: store.specs, keepAlive: {})
        let result = await engine.beginSession(language: .en, kind: .history, wordTimes: true)
        guard case .failure(let error) = result else {
            Issue.record("expected a failure")
            return
        }
        #expect(error == .noEngine(.en))
    }

    @Test func tenMinutesAreFortyOrMoreSeparateHistoryJobs() async throws {
        let runner = FakeRunner(timings: Self.twoWords)
        let words = try await WordTimingPass.run(
            samples: Self.samples(seconds: 600), runner: runner, scheduler: AneScheduler(), engine: .ultra,
            language: .en, isCancelled: { false })
        let calls = runner.calls.withLock { $0.batchInputs.count }
        #expect(calls >= 40)
        #expect(runner.calls.withLock { $0.batchInputs.allSatisfy { $0.count <= TimingWindows.maxSamples } })
        for (a, b) in zip(words, words.dropFirst()) { #expect(a.startMilliseconds <= b.startMilliseconds) }
    }

    @Test func aShortRecordingIsPaddedToOneSecond() async throws {
        let runner = FakeRunner(timings: { _ in [] })
        _ = try await WordTimingPass.run(
            samples: Self.samples(seconds: 0.6), runner: runner, scheduler: AneScheduler(), engine: .ultra,
            language: .en, isCancelled: { false })
        #expect(runner.calls.withLock { $0.batchInputs.map(\.count) } == [16_000])
    }

    @Test func aDictationFinalQueuedMidPassRunsAfterAtMostOneWindow() async throws {
        let permits = Permits()
        let runner = FakeRunner(timings: Self.twoWords, permits: permits)
        let scheduler = AneScheduler()
        let order = Mutex<[String]>([])
        let pass = Task {
            try await WordTimingPass.run(
                samples: Self.samples(seconds: 600), runner: runner, scheduler: scheduler, engine: .ultra,
                language: .en, isCancelled: { false })
        }
        // Window 1 is decoding (holding the slot).
        await eventually("first window running") { runner.calls.withLock { $0.batchInputs.count } == 1 }
        let final = Task {
            try await scheduler.run(.dictationFinal, engine: .ultra) {
                order.withLock { $0.append("final after \(runner.calls.withLock { $0.batchInputs.count })") }
            }
        }
        await eventually("final queued") { await scheduler.queuedKinds.contains(.dictationFinal) }
        // The pass's next window is not queued yet (it is submitted only after window 1 ends), so the final is next.
        #expect(await scheduler.queuedKinds == [.dictationFinal])
        permits.release()
        try await final.value
        #expect(order.withLock { $0 } == ["final after 1"])
        permits.release(1_000)
        _ = try await pass.value
    }

    @Test func cancellingDuringTheThirdWindowStartsNoFourth() async throws {
        let permits = Permits()
        let runner = FakeRunner(timings: Self.twoWords, permits: permits)
        let cancelled = Mutex(false)
        let pass = Task {
            try await WordTimingPass.run(
                samples: Self.samples(seconds: 600), runner: runner, scheduler: AneScheduler(), engine: .ultra,
                language: .en, isCancelled: { cancelled.withLock { $0 } })
        }
        permits.release(2)
        await eventually("third window running") { runner.calls.withLock { $0.batchInputs.count } == 3 }
        cancelled.withLock { $0 = true }
        permits.release()
        await #expect(throws: WordTimingCancelled.self) { try await pass.value }
        #expect(runner.calls.withLock { $0.batchInputs.count } == 3)
    }

    @Test func appleWordsKeepAtMostTheirLastSecondAndAFifth() {
        let words = [
            TranscriptWord(text: "after", startMilliseconds: 1_000, endMilliseconds: 4_000),
            TranscriptWord(text: "short", startMilliseconds: 4_000, endMilliseconds: 4_300),
        ]
        let capped = AppleWordTiming.capped(words)
        #expect(capped[0].startMilliseconds == 2_800)
        #expect(capped[0].endMilliseconds == 4_000)
        #expect(capped[1] == words[1])
    }

    @Test func theLogLineCarriesNoWordsOrCounts() {
        #expect(
            WordTimingLogLine.line(engine: .ultra, milliseconds: 42, failure: nil)
                == "history timing engine=ultra ms=42 ok=1")
        #expect(
            WordTimingLogLine.line(engine: .appleSpeech, milliseconds: 7, failure: "cancelled")
                == "history timing engine=appleSpeech ms=7 ok=0 reason=cancelled")
    }

    @Test func tokenTimingsBecomeRecordingMilliseconds() {
        let words = WordTimingPass.words(
            from: Self.twoWords([]), offsetSeconds: 14, limitSeconds: 22)
        #expect(words.map(\.startMilliseconds) == [16_000])
        #expect(words.map(\.text) == ["alpha"])
    }
}
