import Foundation
import HaloCore
import HaloPlatform
import OSLog
import Synchronization
import Testing

@testable import Halo

/// Retry and Transcribe over stored audio (add-dictation-history D9) with a fake speech service; no XPC or model.
@Suite struct DictationRetryTests {
    final class FakeSpeech: Sendable {
        struct State {
            var requests: [SpeechSessionRequest] = []
            var chunks: [Int] = []
            var events: [String] = []
            var finishes = 0
        }

        let state = Mutex(State())
        let finishError: SpeechServiceError?
        /// The first `finish` waits for this stream's first element when set.
        let gate: AsyncStream<Void>?

        init(finishError: SpeechServiceError? = nil, gate: AsyncStream<Void>? = nil) {
            self.finishError = finishError
            self.gate = gate
        }

        var transcriber: DictationTranscriber {
            DictationTranscriber(
                prewarm: { _, _ in },
                begin: { request in
                    self.state.withLock {
                        $0.requests.append(request)
                        $0.events.append("begin")
                    }
                    return request.preferredEngine ?? .ultra
                },
                append: { _, samples in self.state.withLock { $0.chunks.append(samples.count) } },
                finish: { _ in
                    let first = self.state.withLock { state in
                        state.finishes += 1
                        state.events.append("finishing")
                        return state.finishes == 1
                    }
                    if first, let gate = self.gate {
                        for await _ in gate { break }
                    }
                    self.state.withLock { $0.events.append("finished") }
                    if let error = self.finishError { throw error }
                    return Transcript(
                        text: "Again.", engine: .appleSpeech, language: .en, mode: .batch, audioMilliseconds: 1000,
                        decodeMilliseconds: 30)
                },
                cancel: { _ in self.state.withLock { $0.events.append("cancel") } })
        }
    }

    static func retry(_ speech: FakeSpeech, status: SpeechServiceStatus? = nil) -> DictationRetry {
        DictationRetry(speech: speech.transcriber, status: { status })
    }

    @Test func requestsAreHistorySessionsWithTheChosenEngine() async throws {
        let speech = FakeSpeech()
        let result = await Self.retry(speech).transcribe(
            samples: [Float](repeating: 0, count: 16_000), language: .en, engine: .appleSpeech)
        #expect(try result.get().text == "Again.")
        let requests = speech.state.withLock { $0.requests }
        #expect(requests.count == 1)
        #expect(requests.first?.kind == .history)
        #expect(requests.first?.preferredEngine == .appleSpeech)
        #expect(requests.first?.language == .en)
    }

    @Test func samplesArriveInOneSecondChunks() async {
        let speech = FakeSpeech()
        _ = await Self.retry(speech).transcribe(
            samples: [Float](repeating: 0, count: 40_000), language: .en, engine: nil)
        #expect(speech.state.withLock { $0.chunks } == [16_000, 16_000, 8_000])
    }

    @Test func twoRetriesRunOneAfterTheOther() async {
        let (gate, open) = AsyncStream<Void>.makeStream()
        let speech = FakeSpeech(gate: gate)
        let retry = Self.retry(speech)
        let samples = [Float](repeating: 0, count: 16_000)
        let first = Task { await retry.transcribe(samples: samples, language: .en, engine: nil) }
        while speech.state.withLock({ $0.events }) != ["begin", "finishing"] { await Task.yield() }
        let second = Task { await retry.transcribe(samples: samples, language: .en, engine: nil) }
        for _ in 0..<200 { await Task.yield() }
        #expect(speech.state.withLock { $0.events } == ["begin", "finishing"])
        open.yield()
        _ = await first.value
        _ = await second.value
        #expect(
            speech.state.withLock { $0.events } == [
                "begin", "finishing", "finished", "begin", "finishing", "finished",
            ])
    }

    @Test func englishWithUltraAndAppleReadyOffersAppleWhenUltraIsCurrent() async {
        let status = SpeechServiceStatus(engines: [.ultra: .ready], appleLanguages: [.en])
        let options = await Self.retry(FakeSpeech(), status: status).retryOptions(language: .en, current: .ultra)
        #expect(options == [.appleSpeech])
    }

    @Test func onlyUltraReadyOffersNothingWhenUltraIsCurrent() async {
        let status = SpeechServiceStatus(engines: [.ultra: .ready, .parakeetV2: .notInstalled], appleLanguages: [])
        let options = await Self.retry(FakeSpeech(), status: status).retryOptions(language: .en, current: .ultra)
        #expect(options.isEmpty)
        #expect(await Self.retry(FakeSpeech()).retryOptions(language: .en, current: .ultra).isEmpty)
    }

    /// `prepare()` restarts missing and failed model loads, so a settled status is asked for once, not per list load.
    @Test func aSettledStatusIsAskedForOnce() async {
        let asked = Mutex(0)
        let loading = Mutex(true)
        let latest = LatestSpeechStatus()
        let retry = DictationRetry(
            speech: FakeSpeech().transcriber, latest: latest,
            status: {
                asked.withLock { $0 += 1 }
                let status = SpeechServiceStatus(
                    engines: [.ultra: loading.withLock { $0 } ? .loading : .ready], appleLanguages: [.en])
                await latest.note(status)
                return status
            },
            route: { SpeechRoute(language: $0, choice: nil, status: latest.value, checks: [:]) })
        _ = await retry.retryOptions(language: .en, current: .ultra)
        _ = await retry.retryOptions(language: .en, current: .ultra)
        #expect(asked.withLock { $0 } == 2)
        #expect(await retry.engineMayArrive())
        loading.withLock { $0 = false }
        _ = await retry.retryOptions(language: .en, current: .ultra)
        _ = await retry.retryOptions(language: .en, current: .ultra)
        #expect(await retry.automaticEngine(for: .en) == .ultra)
        #expect(asked.withLock { $0 } == 3)
        #expect(!(await retry.engineMayArrive()))
        // A status another reader asked for replaces it without asking.
        await latest.note(SpeechServiceStatus(engines: [.ultra: .notInstalled], appleLanguages: []))
        #expect(await retry.automaticEngine(for: .en) == nil)
        #expect(asked.withLock { $0 } == 3)
    }

    /// The engine a pass with no pick asks for, and the language its session has (add-model-self-test D9).
    private func asked(
        _ language: DictationLanguage, checks: [SpeechEngineID: SpeechEngineCheck], choice: SpeechEngineID? = nil,
        status: SpeechServiceStatus
    ) async -> SpeechEngineID? {
        let speech = FakeSpeech()
        let retry = DictationRetry(speech: speech.transcriber, checks: checks, choice: choice, status: { status })
        _ = await retry.automaticEngine(for: language)
        let result = await retry.transcribe(samples: [0, 0], language: language, engine: nil)
        #expect((try? result.get()) != nil)
        let request = speech.state.withLock { $0.requests.first }
        #expect(request?.language == language)
        return request?.preferredEngine
    }

    /// Recovery, Transcribe and the notice's Retry go around a failed check as dictation does, for the dictation's own
    /// language.
    @Test func aPassWithNoPickUsesDictationsEngine() async {
        let status = SpeechServiceStatus(
            engines: [.ultra: .ready, .parakeetV2: .ready], appleLanguages: [.en, .de])
        let failed: [SpeechEngineID: SpeechEngineCheck] = [
            .ultra: .failed(.transcriptMismatch), .parakeetV2: .passed,
        ]
        #expect(await asked(.en, checks: failed, status: status) == .parakeetV2)
        #expect(await asked(.de, checks: failed, status: status) == .appleSpeech)
        #expect(await asked(.en, checks: [.ultra: .passed, .parakeetV2: .passed], status: status) == nil)
        #expect(await asked(.en, checks: failed, choice: .appleSpeech, status: status) == .appleSpeech)
        #expect(await asked(.de, checks: [.ultra: .passed], choice: .parakeetV2, status: status) == nil)
    }

    /// With no pick, the engine the service really starts is fine: the asked one may have stopped serving since.
    @Test func aPassWithNoPickTakesTheEngineTheServiceStarts() async throws {
        let speech = FakeSpeech()
        let fake = speech.transcriber
        let retry = DictationRetry(
            speech: DictationTranscriber(
                prewarm: fake.prewarm, begin: { _ in .ultra }, append: fake.append, finish: fake.finish,
                cancel: fake.cancel),
            checks: [.ultra: .failed(.transcriptMismatch), .parakeetV2: .passed],
            status: { SpeechServiceStatus(engines: [.ultra: .ready, .parakeetV2: .ready], appleLanguages: []) })
        _ = await retry.automaticEngine(for: .en)
        let result = await retry.transcribe(samples: [0, 0], language: .en, engine: nil)
        #expect(try result.get().text == "Again.")
        #expect(!speech.state.withLock { $0.events }.contains("cancel"))
    }

    @Test func aFallbackToAnotherEngineIsNotARetry() async {
        let speech = FakeSpeech()
        let retry = DictationRetry(
            speech: DictationTranscriber(
                prewarm: { _, _ in }, begin: { _ in .ultra }, append: { _, _ in },
                finish: { _ in throw SpeechServiceError.sessionNotFound },
                cancel: { _ in speech.state.withLock { $0.events.append("cancel") } }),
            status: { nil })
        let result = await retry.transcribe(samples: [0, 0], language: .en, engine: .parakeetV2)
        #expect(result == .failure(.engineUnavailable))
        #expect(speech.state.withLock { $0.events } == ["cancel"])
    }

    @Test func aClientFailureReturnsItsCodeAndLogsIt() async throws {
        let start = Date()
        let speech = FakeSpeech(finishError: .engineFailed(description: "unloaded"))
        let result = await Self.retry(speech).transcribe(
            samples: [Float](repeating: 0, count: 16_000), language: .en, engine: .parakeetV2)
        #expect(result == .failure(.engineFailed))
        #expect(
            await Self.retry(FakeSpeech()).transcribe(samples: [], language: .en, engine: nil) == .failure(.noAudio))

        let expected = "history retry engine=parakeetV2 ok=0 reason=engineFailed"
        let logStore = try OSLogStore(scope: .currentProcessIdentifier)
        let deadline = ContinuousClock.now + timingBudget(.seconds(5))
        var found = false
        while !found, ContinuousClock.now < deadline {
            let entries = try logStore.getEntries(
                at: logStore.position(date: start),
                matching: NSPredicate(format: "subsystem == %@", HaloLog.subsystem))
            found = entries.contains { ($0 as? OSLogEntryLog)?.composedMessage == expected }
            if !found { try await Task.sleep(for: .milliseconds(50)) }
        }
        #expect(found)
    }
}
