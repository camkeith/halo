import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloSpeechEngine

/// Live meeting captions with a fake decoder (add-meeting-capture D8, D9, D10): window geometry, the scheduler slot,
/// VAD-only sessions, gating and the engine's routing.
@Suite(.timeLimit(.minutes(1))) struct MeetingSessionTests {
    static let second = SpeechAudioFormat.sampleRate

    /// Appends `seconds` one-second pieces of `value` and returns every update.
    static func feed(
        _ session: MeetingSession, seconds: Int, value: @Sendable (Int) -> Float = { _ in 0.5 }
    ) async -> [LiveTranscriptUpdate] {
        var updates: [LiveTranscriptUpdate] = []
        for index in 0..<seconds {
            updates.append(await session.append([Float](repeating: value(index), count: second)))
        }
        return updates
    }

    static func session(
        _ runner: FakeRunner?, voice: FakeVoice? = nil, scheduler: AneScheduler = AneScheduler()
    ) async -> MeetingSession {
        var gate: VoiceGate?
        if let voice { gate = VoiceGate(stream: await voice.makeStream()) }
        return MeetingSession(runner: runner, scheduler: scheduler, engine: .ultra, language: .en, voice: gate)
    }

    @Test func captionsArrive() async throws {
        // Window-relative words: two in the first window's center, one in its right context.
        let runner = FakeRunner(words: { call, _ in
            call == 0
                ? [
                    TimedWord(text: "hello", startMilliseconds: 1_000, endMilliseconds: 1_400),
                    TimedWord(text: "everyone", startMilliseconds: 1_500, endMilliseconds: 2_100),
                    TimedWord(text: "later", startMilliseconds: 11_500, endMilliseconds: 11_900),
                ] : []
        })
        let session = await Self.session(runner)
        let updates = await Self.feed(session, seconds: 13)
        #expect(updates.prefix(12).allSatisfy { $0.confirmed.isEmpty && $0.volatile.isEmpty })
        let update = try #require(updates.last)
        #expect(
            update.confirmed == [
                LiveTranscriptSegment(startMilliseconds: 1_000, endMilliseconds: 2_100, text: "hello everyone")
            ])
        #expect(update.confirmed.allSatisfy { $0.startMilliseconds >= 0 && $0.endMilliseconds <= 11_000 })
        #expect(update.volatile == "later")
        // The first window has no left context: 11 s center plus 2 s right context.
        #expect(runner.calls.withLock { $0.wordInputs.map(\.count) } == [13 * Self.second])
        let next = await session.append([Float](repeating: 0.5, count: Self.second))
        #expect(next.confirmed.isEmpty)
        #expect(next.volatile == "later")
    }

    @Test func laterWindowsCarryLeftContextAndSessionTimes() async throws {
        let runner = FakeRunner(words: { call, _ in
            call == 1 ? [TimedWord(text: "second.", startMilliseconds: 2_500, endMilliseconds: 3_000)] : []
        })
        let session = await Self.session(runner)
        let updates = await Self.feed(session, seconds: 24)
        // The second window is [9 s, 24 s): 2 s left, 11 s center from 11 s, 2 s right.
        #expect(runner.calls.withLock { $0.wordInputs.map(\.count) } == [13 * Self.second, 15 * Self.second])
        #expect(
            updates.last?.confirmed == [
                LiveTranscriptSegment(startMilliseconds: 11_500, endMilliseconds: 12_000, text: "second.")
            ])
    }

    @Test func decodeInsideTheSlot() async throws {
        let runner = FakeRunner(words: { _, _ in [TimedWord(text: "x", startMilliseconds: 100, endMilliseconds: 200)] })
        let session = await Self.session(runner)
        _ = await Self.feed(session, seconds: 30)
        _ = await session.finish()
        let jobs = runner.calls.withLock { $0.wordJobs }
        #expect(jobs.count == 3)
        #expect(jobs.allSatisfy { $0 == .meetingLive })
    }

    @Test func finishDecodesTheRemainingWindow() async throws {
        let runner = FakeRunner(words: { _, samples in
            [TimedWord(text: "tail", startMilliseconds: 500, endMilliseconds: samples.count * 1_000 / 16_000)]
        })
        let session = await Self.session(runner)
        _ = await Self.feed(session, seconds: 5)
        let outcome = await session.finish()
        guard case .transcribed(let transcript) = outcome else {
            Issue.record("finish failed: \(outcome)")
            return
        }
        #expect(
            transcript.segments == [
                LiveTranscriptSegment(startMilliseconds: 500, endMilliseconds: 5_000, text: "tail")
            ])
        #expect(transcript.audioMilliseconds == 5_000)
        #expect(transcript.engine == .ultra)
    }

    @Test func aVoiceOnlySessionReturnsFlagsAndNoSegments() async throws {
        let voice = FakeVoice()
        let session = await Self.session(nil, voice: voice)
        let updates = await Self.feed(session, seconds: 14) { $0.isMultiple(of: 2) ? 0.5 : 0.1 }
        #expect(updates.allSatisfy { $0.confirmed.isEmpty && $0.volatile.isEmpty })
        #expect(updates.flatMap(\.speech).count == 14 * Self.second / 4_096)
        #expect(updates.flatMap(\.speech).contains(true))
        #expect(updates.flatMap(\.speech).contains(false))
        guard case .transcribed(let transcript) = await session.finish() else {
            Issue.record("finish failed")
            return
        }
        #expect(transcript.segments.isEmpty)
    }

    @Test func aGatedSessionDecodesOnlySpeechWindows() async throws {
        let runner = FakeRunner(words: { _, _ in
            [TimedWord(text: "kept", startMilliseconds: 0, endMilliseconds: 300)]
        })
        let session = await Self.session(runner, voice: FakeVoice())
        await session.setGate(true)
        // Speech (0.5) on even seconds, quiet leakage (0.1) on odd ones.
        let updates = await Self.feed(session, seconds: 14) { $0.isMultiple(of: 2) ? 0.5 : 0.1 }
        let window = try #require(runner.calls.withLock { $0.wordInputs.first })
        #expect(window.count == 13 * Self.second)
        // A window the fake detector calls leakage (first sample 0.1) reaches the decoder as silence.
        for start in stride(from: 0, to: window.count - 4_096, by: 4_096) {
            let first = window[start]
            #expect(first == 0 || first == 0.5, "leakage window at \(start) reached the decoder")
            if first == 0 { #expect(window[start..<start + 4_096].allSatisfy { $0 == 0 }) }
        }
        #expect(window.contains(0.5))
        #expect(updates.flatMap(\.confirmed).allSatisfy { $0.gated })
        #expect(!updates.flatMap(\.confirmed).isEmpty)
    }

    @Test(arguments: [true, false])
    func aGatedLiveTailReachesTheDecoderOnlyIfItIsSpeech(speech: Bool) async throws {
        let runner = FakeRunner()
        let voice = FakeVoice()
        let session = await Self.session(runner, voice: voice)
        await session.setGate(true)
        let full = [Float](repeating: 0.5, count: VoiceGate.windowSamples)
        let tail = [Float](repeating: speech ? 0.5 : 0.1, count: 1_024)
        let update = await session.append(full + tail)
        #expect(update.speech == [true])
        guard case .transcribed(let transcript) = await session.finish() else {
            Issue.record("finish failed")
            return
        }
        let inputs = runner.calls.withLock { $0.wordInputs }
        #expect(inputs == [full + (speech ? tail : [Float](repeating: 0, count: tail.count))])
        #expect(transcript.audioMilliseconds == 320)
        #expect(voice.counts.withLock { $0.windows } == 2)
    }

    @Test func anUngatedSessionDecodesEverySample() async throws {
        let runner = FakeRunner()
        let session = await Self.session(runner, voice: FakeVoice())
        _ = await Self.feed(session, seconds: 14) { $0.isMultiple(of: 2) ? 0.5 : 0.1 }
        let window = try #require(runner.calls.withLock { $0.wordInputs.first })
        #expect(!window.contains(0))
    }

    @Test func noSlidingWindowManagerInMeetingSources() throws {
        let source = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/HaloSpeechEngine/MeetingSession.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        #expect(!text.contains("SlidingWindowAsrManager"))
    }

    // MARK: Engine routing

    /// An engine over a fake store with Ultra ready and `apple` languages installed.
    static func engine(
        store: FakeStore, runner: FakeRunner, apple: Set<DictationLanguage> = [],
        voice: MeetingModelLoader<any VoiceActivityDetector>? = nil,
        echo: MeetingModelLoader<any EchoCanceller>? = nil
    ) async throws -> SpeechEngine {
        try store.install(.ultra)
        let loader = FakeLoader(runners: [.ultra: runner])
        let voiceLoader: VoiceActivityLoader = voice?.load ?? { @Sendable _ in FakeVoice() }
        let echoLoader: EchoCancellerLoader = echo?.load ?? { @Sendable _ in FakeEcho() }
        let engine = SpeechEngine(
            loader: loader.load, apple: FakeAppleBackend(languages: apple), root: store.root, specs: store.specs,
            keepAlive: {}, voiceSpec: store.voiceSpec, echoSpec: store.echoSpec, voiceLoader: voiceLoader,
            echoLoader: echoLoader)
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while await engine.prepare().engines[.ultra] != .ready {
            guard ContinuousClock.now < deadline else { throw FakeError() }
            try await Task.sleep(for: .milliseconds(5))
        }
        return engine
    }

    static func request(
        _ kind: SpeechSessionKind, _ language: DictationLanguage, track: MeetingTrack = .others
    ) -> SpeechSessionRequest {
        SpeechSessionRequest(sessionID: UUID(), language: language, kind: kind, track: track)
    }

    @Test func aLanguageWithNoEngineFailsWithNoEngine() async throws {
        let store = try FakeStore()
        defer { store.remove() }
        let engine = try await Self.engine(store: store, runner: FakeRunner())
        let opened = await engine.beginMeetingSession(Self.request(.meetingLive, .ja))
        guard case .failure(let error) = opened else {
            Issue.record("a Japanese session opened with no Apple asset")
            return
        }
        #expect(error == .noEngine(.ja))
    }

    @Test func anAppleOnlyLanguageOpensAVoiceOnlySession() async throws {
        let store = try FakeStore()
        defer { store.remove() }
        try store.install(store.voiceSpec)
        let runner = FakeRunner()
        let engine = try await Self.engine(store: store, runner: runner, apple: [.ja])
        guard case .success((let id, let session)) = await engine.beginMeetingSession(Self.request(.meetingLive, .ja))
        else {
            Issue.record("the Japanese session did not open")
            return
        }
        #expect(id == .appleSpeech)
        var flags: [Bool] = []
        for _ in 0..<20 {
            let update = await session.append([Float](repeating: 0.5, count: Self.second))
            #expect(update.confirmed.isEmpty)
            flags += update.speech
        }
        #expect(flags.count == 20 * Self.second / 4_096)
        #expect(runner.calls.withLock { $0.wordInputs.isEmpty })
    }

    /// Always-on asks for speech flags all day, so it must never hold the P3 class that keeps a post pass waiting
    /// (add-always-on D7).
    @Test func anAlwaysOnSessionDoesNotBlockPostJobs() async throws {
        let store = try FakeStore()
        defer { store.remove() }
        let engine = try await Self.engine(store: store, runner: FakeRunner())
        engine.sessionOpened(.alwaysOn)
        #expect(engine.blockingSessions == 0)
        engine.sessionOpened(.meetingLive)
        #expect(engine.blockingSessions == 1)
        engine.sessionClosed(.meetingLive)
        engine.sessionClosed(.alwaysOn)
        #expect(engine.blockingSessions == 0)
    }

    /// Without the voice detector an always-on session would answer no flags, so the recorder would keep a quiet room
    /// (D7). It fails instead.
    @Test func anAlwaysOnSessionNeedsTheVoiceDetector() async throws {
        let store = try FakeStore()
        defer { store.remove() }
        let engine = try await Self.engine(store: store, runner: FakeRunner())
        let opened = await engine.beginMeetingSession(
            SpeechSessionRequest(sessionID: UUID(), language: .en, kind: .alwaysOn))
        guard case .failure(let error) = opened else {
            Issue.record("an always-on session opened with no voice detector")
            return
        }
        #expect(error == .engineFailed(description: "no voice detector"))
    }

    /// A language nothing can serve must not be recorded at all (D7).
    @Test func anAlwaysOnSessionWithNoEngineFails() async throws {
        let store = try FakeStore()
        defer { store.remove() }
        try store.install(store.voiceSpec)
        let engine = try await Self.engine(store: store, runner: FakeRunner())
        let opened = await engine.beginMeetingSession(
            SpeechSessionRequest(sessionID: UUID(), language: .ja, kind: .alwaysOn))
        guard case .failure(let error) = opened else {
            Issue.record("a Japanese always-on session opened with no Apple asset")
            return
        }
        #expect(error == .noEngine(.ja))
    }

    /// An hour of room sound answers flags, decodes nothing, and leaves the session holding no samples (D7).
    @Test func anAlwaysOnSessionKeepsNoSamples() async throws {
        let store = try FakeStore()
        defer { store.remove() }
        try store.install(store.voiceSpec)
        let runner = FakeRunner()
        let voice = FakeVoice()
        let engine = try await Self.engine(
            store: store, runner: runner, voice: MeetingModelLoader<any VoiceActivityDetector>(voice))
        guard
            case .success((let id, let handling)) = await engine.beginMeetingSession(
                SpeechSessionRequest(sessionID: UUID(), language: .en, kind: .alwaysOn))
        else {
            Issue.record("the always-on session did not open")
            return
        }
        #expect(id == .ultra)
        let session = try #require(handling as? MeetingSession)
        var flags: [Bool] = []
        for _ in 0..<3_600 { flags += await session.append([Float](repeating: 0.5, count: Self.second)).speech }
        #expect(flags.count == 3_600 * Self.second / 4_096)
        #expect(flags.allSatisfy { $0 })
        #expect(await session.heldSamples == 0)
        // No window was ever decoded: no runner call and no scheduler job.
        #expect(runner.calls.withLock { $0.wordInputs.isEmpty })
        #expect(runner.calls.withLock { $0.slidingSessions.isEmpty })
        guard case .transcribed(let transcript) = await session.finish() else {
            Issue.record("the session did not answer a transcript")
            return
        }
        #expect(transcript.segments.isEmpty)
        #expect(transcript.audioMilliseconds == 3_600_000)
    }

    @Test func aDroppedConnectionReleasesItsBlockingSessions() async throws {
        let store = try FakeStore()
        defer { store.remove() }
        let engine = try await Self.engine(store: store, runner: FakeRunner())
        var responder: SpeechServiceResponder? = SpeechServiceResponder(
            ping: PingResponder(kind: .speech, version: "1", build: "1"), engine: engine)
        for request in [
            SpeechSessionRequest(sessionID: UUID(), language: .en, kind: .dictation),
            Self.request(.meetingLive, .en, track: .me), Self.request(.meetingLive, .en, track: .others),
            Self.request(.meetingRepass, .en),
            SpeechSessionRequest(sessionID: UUID(), language: .en, kind: .alwaysOn),
        ] {
            responder?.beginSession(try request.jsonData()) { _ in }
        }
        #expect(engine.blockingSessions == 3)
        responder = nil
        #expect(engine.blockingSessions == 0)
    }

    @Test func anUltraLanguageOpensACaptionSession() async throws {
        let store = try FakeStore()
        defer { store.remove() }
        let runner = FakeRunner(words: { _, _ in [TimedWord(text: "hi", startMilliseconds: 0, endMilliseconds: 100)] })
        let engine = try await Self.engine(store: store, runner: runner)
        guard case .success((let id, let session)) = await engine.beginMeetingSession(Self.request(.meetingLive, .en))
        else {
            Issue.record("the English session did not open")
            return
        }
        #expect(id == .ultra)
        var confirmed: [LiveTranscriptSegment] = []
        for _ in 0..<13 { confirmed += await session.append([Float](repeating: 0.5, count: Self.second)).confirmed }
        #expect(confirmed.map(\.text) == ["hi"])
    }
}
