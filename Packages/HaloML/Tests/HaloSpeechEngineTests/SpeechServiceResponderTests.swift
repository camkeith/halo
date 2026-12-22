import Foundation
import HaloCore
import Testing

@testable import HaloSpeechEngine

/// The responder behind a real in-process `NSXPCConnection`, with fake engines (add-speech-service D2, D12).
@Suite(.timeLimit(.minutes(1))) struct SpeechServiceResponderTests {
    /// The fake Ultra's text: the sample count and an order-sensitive checksum of each 160-sample chunk's first sample.
    static func fakeText(_ samples: [Float]) -> String {
        var checksum = 0.0
        for (position, index) in stride(from: 0, to: samples.count, by: 160).enumerated() {
            checksum += Double(position + 1) * Double(samples[index])
        }
        return "\(samples.count) \(Int(checksum))"
    }

    let store: FakeStore
    /// Batch passes have onsets 0.00, 0.40 and 2.00 s (560 ms of speech); sliding windows report 12,340 ms.
    let runner = FakeRunner(
        text: SpeechServiceResponderTests.fakeText, timings: FakeRunner.onsets([0, 0.4, 2.0]),
        slidingSpeechMilliseconds: 12_340)
    let loader: FakeLoader
    let apple = FakeAppleBackend(languages: [.ja])
    /// The boosting model every session's vocabulary is built with; its session rescores to `rescored`.
    let boostModel = FakeBoostModel(session: FakeBoostSession(result: SpeechServiceResponderTests.rescored))
    /// Never opened before tear-down: a batch finish waits for a building vocabulary until it is built.
    let deadline = Gate()
    let cleanupModel = FakeCleanupModel(
        reply: CleanupModelReply(text: "Send it Thursday.", failure: nil, modelMilliseconds: 42))
    let engine: SpeechEngine
    let responder: SpeechServiceResponder
    let delegate: ServiceListenerDelegate
    let listener: NSXPCListener
    let client: SpeechServiceClient

    init() throws {
        store = try FakeStore()
        try store.install(.ultra)
        loader = FakeLoader(runners: [.ultra: runner])
        try store.install(store.voiceSpec)
        let (boostModel, deadline) = (boostModel, deadline)
        engine = SpeechEngine(
            loader: loader.load, apple: apple, root: store.root, specs: store.specs, keepAlive: {},
            voiceSpec: store.voiceSpec, voiceLoader: { @Sendable _ in FakeVoice() },
            boostBackend: FakeBoostBackend(makeModel: { boostModel }), boostSpec: store.boostSpec,
            boostDeadline: { await deadline.wait() })
        responder = SpeechServiceResponder(
            ping: PingResponder(kind: .speech, version: "1", build: "1"), engine: engine, cleanup: cleanupModel)
        delegate = ServiceListenerDelegate(
            responder: responder, makeInterface: { NSXPCInterface(with: HaloSpeechServiceXPC.self) })
        listener = NSXPCListener.anonymous()
        listener.delegate = delegate
        listener.resume()
        client = SpeechServiceClient(endpoint: listener.endpoint)
    }

    private func tearDown() {
        deadline.open()
        listener.invalidate()
        store.remove()
    }

    /// Calls `prepare` until the fake Ultra is ready.
    private func ultraReady() async throws {
        let deadline = ContinuousClock.now + waitLimit(.seconds(10))
        while try await client.prepare().engines[.ultra] != .ready {
            #expect(ContinuousClock.now < deadline, "ultra never became ready")
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func begin(_ language: DictationLanguage) async throws -> (UUID, SpeechEngineID) {
        let id = UUID()
        return (id, try await client.beginSession(SpeechSessionRequest(sessionID: id, language: language)))
    }

    @Test func pingAnswersOnTheSpeechInterfaceAndLoadsNothing() async throws {
        defer { tearDown() }
        let reply = try await ServiceClient(kind: .speech, endpoint: listener.endpoint).ping()
        #expect(reply.kind == .speech)
        try await Task.sleep(for: .milliseconds(50))
        #expect(loader.loads.withLock { $0.isEmpty })
    }

    /// `status` starts no load, and keeps a model that is not installed so, where `prepare` marks it loading again
    /// (QA DIAG-5).
    @Test func statusStartsNoLoad() async throws {
        defer { tearDown() }
        let before = try await client.status()
        #expect(before.engines == [.ultra: .notInstalled, .parakeetV2: .notInstalled])
        try await Task.sleep(for: .milliseconds(50))
        #expect(loader.loads.withLock { $0.isEmpty })

        try await ultraReady()
        // Parakeet v2 is not installed: once its check ends, `status` reads it so on every call.
        let deadline = ContinuousClock.now + waitLimit(.seconds(10))
        while try await client.status().engines[.parakeetV2] != .notInstalled {
            #expect(ContinuousClock.now < deadline, "v2 never settled")
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try await client.status().engines == [.ultra: .ready, .parakeetV2: .notInstalled])
        #expect(try await client.status().isLoading == false)
        #expect(try await client.prepare().engines[.parakeetV2] == .loading)
    }

    @Test func roundTripKeepsEveryChunkInOrder() async throws {
        defer { tearDown() }
        try await ultraReady()
        let (id, engine) = try await begin(.en)
        #expect(engine == .ultra)
        var sent: [Float] = []
        for index in 0..<200 {
            let chunk = [Float](repeating: Float(index), count: 160)
            sent += chunk
            await client.appendAudio(sessionID: id, samples: chunk)
        }
        let transcript = try await client.finishSession(sessionID: id)
        #expect(transcript.text == Self.fakeText(sent))
        #expect(transcript.text.hasPrefix("32000 "))
        #expect(transcript.engine == .ultra)
        #expect(transcript.language == .en)
        #expect(transcript.mode == .batch)
        #expect(transcript.audioMilliseconds == 2_000)
        #expect(transcript.decodeMilliseconds >= 0)
        let finalPriority = runner.calls.withLock { $0.transcribePriorities.last }
        #expect(finalPriority.map { $0 >= .userInitiated } == true)
    }

    @Test func unknownSessionIsNotFound() async throws {
        defer { tearDown() }
        await #expect(throws: SpeechServiceError.sessionNotFound) {
            try await client.finishSession(sessionID: UUID())
        }
    }

    @Test func oddLengthChunkMakesFinishInvalidAudio() async throws {
        defer { tearDown() }
        try await ultraReady()
        let (id, _) = try await begin(.en)
        // The client only sends whole samples; deliver the 6-byte chunk straight to the responder.
        responder.appendAudio(sessionID: id.uuidString, samples: Data(count: 6))
        await #expect(throws: SpeechServiceError.invalidAudio) {
            try await client.finishSession(sessionID: id)
        }
    }

    @Test func secondBeginCancelsTheFirstSession() async throws {
        defer { tearDown() }
        try await ultraReady()
        let (first, _) = try await begin(.en)
        let (second, _) = try await begin(.en)
        await #expect(throws: SpeechServiceError.sessionNotFound) {
            try await client.finishSession(sessionID: first)
        }
        await client.cancelSession(sessionID: second)
    }

    /// Always-on is speech flags only (add-always-on D7): its session answers flags while a dictation runs, and it
    /// never reaches the runner or the scheduler.
    @Test func dictationAndAlwaysOnCanRunTogether() async throws {
        defer { tearDown() }
        try await ultraReady()
        let dictation = UUID()
        let alwaysOn = UUID()
        _ = try await client.beginSession(
            SpeechSessionRequest(sessionID: dictation, language: .en, kind: .dictation))
        _ = try await client.beginSession(
            SpeechSessionRequest(sessionID: alwaysOn, language: .en, kind: .alwaysOn))
        // The fake detector calls a window speech when its first sample is 0.3 or more.
        let second = [Float](repeating: 0.5, count: SpeechAudioFormat.sampleRate)
        let update = try await client.appendAudioForUpdate(sessionID: alwaysOn, samples: second)
        #expect(update.speech == [Bool](repeating: true, count: SpeechAudioFormat.sampleRate / 4_096))
        #expect(update.confirmed.isEmpty)
        #expect(update.volatile.isEmpty)
        #expect(runner.appends.counts.withLock { $0.started } == 0)
        #expect(runner.calls.withLock { $0.slidingSessions.isEmpty })
        // The dictation beside it still transcribes, and the always-on session answers nothing to `finishSession`.
        await client.appendAudio(sessionID: dictation, samples: second)
        let dictationText = try await client.finishSession(sessionID: dictation)
        #expect(dictationText.mode == .batch)
        #expect(dictationText.text == Self.fakeText(second))
        await #expect(throws: SpeechServiceError.sessionNotFound) {
            try await client.finishSession(sessionID: alwaysOn)
        }
        await client.cancelSession(sessionID: alwaysOn)
    }

    /// A second always-on session replaces the first, as each kind has one slot.
    @Test func aSecondAlwaysOnSessionReplacesTheFirst() async throws {
        defer { tearDown() }
        try await ultraReady()
        let first = UUID()
        let second = UUID()
        _ = try await client.beginSession(SpeechSessionRequest(sessionID: first, language: .en, kind: .alwaysOn))
        _ = try await client.beginSession(SpeechSessionRequest(sessionID: second, language: .en, kind: .alwaysOn))
        await #expect(throws: SpeechServiceError.sessionNotFound) {
            _ = try await client.appendAudioForUpdate(
                sessionID: first, samples: [Float](repeating: 0.5, count: 4_096))
        }
        let update = try await client.appendAudioForUpdate(
            sessionID: second, samples: [Float](repeating: 0.5, count: 4_096))
        #expect(update.speech == [true])
        await client.cancelSession(sessionID: second)
    }

    /// Opens `first`, then `second`, sends each one chunk, and finishes both: a new session of one kind never
    /// cancels the open session of the other.
    private func bothFinish(first: SpeechSessionKind, second: SpeechSessionKind) async throws {
        let firstID = UUID()
        let secondID = UUID()
        _ = try await client.beginSession(SpeechSessionRequest(sessionID: firstID, language: .en, kind: first))
        _ = try await client.beginSession(SpeechSessionRequest(sessionID: secondID, language: .en, kind: second))
        let chunk = [Float](repeating: 0.5, count: 1_600)
        await client.appendAudio(sessionID: firstID, samples: chunk)
        await client.appendAudio(sessionID: secondID, samples: chunk)
        let firstText = try await client.finishSession(sessionID: firstID, kind: first)
        let secondText = try await client.finishSession(sessionID: secondID, kind: second)
        #expect(firstText.text == Self.fakeText(chunk))
        #expect(secondText.text == Self.fakeText(chunk))
        #expect(firstText.engine == .ultra)
        #expect(secondText.engine == .ultra)
    }

    @Test func dictationBeginLeavesTheHistorySessionOpen() async throws {
        defer { tearDown() }
        try await ultraReady()
        try await bothFinish(first: .history, second: .dictation)
    }

    @Test func historyBeginLeavesTheDictationSessionOpen() async throws {
        defer { tearDown() }
        try await ultraReady()
        try await bothFinish(first: .dictation, second: .history)
    }

    @Test("status over XPC starts no load") func statusOverXPCStartsNoLoad() async throws {
        defer { tearDown() }
        let status = try await client.status()
        #expect(status.engines[.ultra] == .notInstalled)
        #expect(status.appleLanguages == [.ja])
        try await Task.sleep(for: .milliseconds(50))
        #expect(loader.loads.withLock { $0.isEmpty })
    }

    @Test("selfTest and history sessions stay open together")
    func selfTestAndHistorySessionsStayOpenTogether() async throws {
        defer { tearDown() }
        try await ultraReady()
        try await bothFinish(first: .history, second: .selfTest)
        try await bothFinish(first: .selfTest, second: .history)
    }

    @Test func secondHistoryBeginCancelsTheFirstHistorySession() async throws {
        defer { tearDown() }
        try await ultraReady()
        let first = UUID()
        let second = UUID()
        _ = try await client.beginSession(SpeechSessionRequest(sessionID: first, language: .en, kind: .history))
        _ = try await client.beginSession(SpeechSessionRequest(sessionID: second, language: .en, kind: .history))
        await #expect(throws: SpeechServiceError.sessionNotFound) {
            try await client.finishSession(sessionID: first, kind: .history)
        }
        await client.cancelSession(sessionID: second)
    }

    @Test func emptyAppleSessionReturnsEmptyTextWithoutFinishing() async throws {
        defer { tearDown() }
        let (id, engine) = try await begin(.ja)
        #expect(engine == .appleSpeech)
        let transcript = try await client.finishSession(sessionID: id)
        #expect(transcript.text.isEmpty)
        #expect(transcript.engine == .appleSpeech)
        #expect(transcript.language == .ja)
        let session = try #require(apple.sessions.withLock { $0.first })
        await eventually("apple session cancelled") { session.calls.withLock { $0.cancelled } }
        #expect(session.calls.withLock { $0.finished } == false)
    }

    // MARK: Speech time (add-speech-timing, spec "Transcript carries speech time")

    @Test func batchTranscriptCarriesItsSpeechTime() async throws {
        defer { tearDown() }
        try await ultraReady()
        let (id, _) = try await begin(.en)
        await client.appendAudio(sessionID: id, samples: [Float](repeating: 0.5, count: 16_000))
        let transcript = try await client.finishSession(sessionID: id)
        #expect(transcript.mode == .batch)
        #expect(transcript.speechMilliseconds == 560)
    }

    @Test func unboostedSlidingTranscriptCarriesItsSpeechTime() async throws {
        defer { tearDown() }
        try await ultraReady()
        let (id, _) = try await begin(.en)
        for _ in 0..<16 {
            await client.appendAudio(sessionID: id, samples: [Float](repeating: 0.5, count: 16_000))
        }
        let transcript = try await client.finishSession(sessionID: id)
        #expect(transcript.mode == .slidingWindow)
        #expect(transcript.speechMilliseconds == 12_340)
        #expect(transcript.boostReplacements == nil)
    }

    @Test func appleTranscriptHasNoSpeechTime() async throws {
        defer { tearDown() }
        let (id, engine) = try await begin(.ja)
        #expect(engine == .appleSpeech)
        await client.appendAudio(sessionID: id, samples: [Float](repeating: 0.5, count: 16_000))
        let transcript = try await client.finishSession(sessionID: id)
        #expect(transcript.text == "apple text")
        #expect(transcript.speechMilliseconds == nil)
    }

    @Test func emptySessionHasNoSpeechTime() async throws {
        defer { tearDown() }
        try await ultraReady()
        let (id, _) = try await begin(.en)
        let transcript = try await client.finishSession(sessionID: id)
        #expect(transcript.text.isEmpty)
        #expect(transcript.speechMilliseconds == nil)
    }

    // MARK: Meeting sessions (add-meeting-capture D7)

    private func beginMeeting(
        _ kind: SpeechSessionKind, _ track: MeetingTrack, language: DictationLanguage = .en
    ) async throws -> UUID {
        let id = UUID()
        _ = try await client.beginSession(
            SpeechSessionRequest(sessionID: id, language: language, kind: kind, track: track))
        return id
    }

    @Test func dictationHistoryAndTwoMeetingTracksAreOpenTogether() async throws {
        defer { tearDown() }
        try await ultraReady()
        let me = try await beginMeeting(.meetingLive, .me)
        let others = try await beginMeeting(.meetingLive, .others)
        let dictation = UUID()
        let history = UUID()
        _ = try await client.beginSession(SpeechSessionRequest(sessionID: dictation, language: .en, kind: .dictation))
        _ = try await client.beginSession(SpeechSessionRequest(sessionID: history, language: .en, kind: .history))
        let second = [Float](repeating: 0.5, count: SpeechAudioFormat.sampleRate)
        for _ in 0..<3 {
            let meUpdate = try await client.appendAudioForUpdate(sessionID: me, samples: second)
            let othersUpdate = try await client.appendAudioForUpdate(sessionID: others, samples: second)
            #expect(meUpdate.confirmed.isEmpty && othersUpdate.confirmed.isEmpty)
        }
        let chunk = [Float](repeating: 0.5, count: 1_600)
        await client.appendAudio(sessionID: dictation, samples: chunk)
        await client.appendAudio(sessionID: history, samples: chunk)
        #expect(try await client.finishSession(sessionID: dictation).text == Self.fakeText(chunk))
        #expect(try await client.finishSession(sessionID: history, kind: .history).text == Self.fakeText(chunk))
        let meTranscript = try await client.finishMeetingSession(sessionID: me, kind: .meetingLive)
        let othersTranscript = try await client.finishMeetingSession(sessionID: others, kind: .meetingLive)
        #expect(meTranscript.audioMilliseconds == 3_000)
        #expect(othersTranscript.audioMilliseconds == 3_000)
        #expect(meTranscript.engine == .ultra)
        // Each track's remaining window was decoded in its own meetingLive slot.
        #expect(runner.calls.withLock { $0.wordJobs } == [.meetingLive, .meetingLive])
    }

    @Test func aSecondSessionForOneTrackReplacesOnlyThatTrack() async throws {
        defer { tearDown() }
        try await ultraReady()
        let first = try await beginMeeting(.meetingLive, .me)
        let others = try await beginMeeting(.meetingLive, .others)
        let second = try await beginMeeting(.meetingLive, .me)
        await #expect(throws: SpeechServiceError.sessionNotFound) {
            try await client.appendAudioForUpdate(sessionID: first, samples: [0])
        }
        _ = try await client.appendAudioForUpdate(sessionID: others, samples: [0])
        _ = try await client.appendAudioForUpdate(sessionID: second, samples: [0])
        await client.cancelSession(sessionID: others)
        await client.cancelSession(sessionID: second)
    }

    @Test func aRepassRoundTripsThroughTheService() async throws {
        defer { tearDown() }
        try await ultraReady()
        let id = try await beginMeeting(.meetingRepass, .others)
        let second = [Float](repeating: 0.5, count: SpeechAudioFormat.sampleRate)
        for _ in 0..<4 { await client.appendAudio(sessionID: id, samples: second) }
        let transcript = try await client.finishMeetingSession(sessionID: id, kind: .meetingRepass)
        #expect(transcript.audioMilliseconds == 4_000)
        #expect(runner.calls.withLock { $0.wordInputs.map(\.count) } == [4 * SpeechAudioFormat.sampleRate])
        #expect(runner.calls.withLock { $0.wordJobs } == [.meetingRepass])
    }

    @Test func aMeetingInALanguageWithNoEngineFailsToStart() async throws {
        defer { tearDown() }
        try await ultraReady()
        await #expect(throws: SpeechServiceError.noEngine(.zh)) {
            try await client.beginSession(
                SpeechSessionRequest(sessionID: UUID(), language: .zh, kind: .meetingLive, track: .me))
        }
    }

    @Test func aFailedLiveBeginReleasesThePostClassWithoutACancel() async throws {
        defer { tearDown() }
        try await ultraReady()
        let failed = UUID()
        await #expect(throws: SpeechServiceError.noEngine(.zh)) {
            try await client.beginSession(
                SpeechSessionRequest(sessionID: failed, language: .zh, kind: .meetingLive, track: .me))
        }
        #expect(engine.blockingSessions == 0)
        await #expect(throws: SpeechServiceError.sessionNotFound) {
            try await client.appendAudioForUpdate(sessionID: failed, samples: [0])
        }
        // The app never cancels the failed session; a post pass still runs.
        let repass = try await beginMeeting(.meetingRepass, .others)
        await client.appendAudio(sessionID: repass, samples: [Float](repeating: 0.5, count: 16_000))
        _ = try await client.finishMeetingSession(sessionID: repass, kind: .meetingRepass)
        #expect(runner.calls.withLock { $0.wordJobs } == [.meetingRepass])
    }

    /// D8, finals before P3: a repass block that waited while a dictation was open must not take the ANE between the
    /// dictation's finish and its final pass, so the final runs first (the user stops a meeting and dictates at once).
    @Test func aDictationFinishRunsItsFinalBeforeAWaitingRepassBlock() async throws {
        defer { tearDown() }
        try await ultraReady()
        let before = runner.calls.withLock { $0.jobOrder.count }
        let passes: @Sendable (FakeRunner.Calls) -> [AneJobKind?] = { calls in
            calls.jobOrder.dropFirst(before).filter { $0 == .dictationFinal || $0 == .meetingRepass }
        }
        let dictation = UUID()
        _ = try await client.beginSession(SpeechSessionRequest(sessionID: dictation, language: .en, kind: .dictation))
        let chunk = [Float](repeating: 0.5, count: 1_600)
        await client.appendAudio(sessionID: dictation, samples: chunk)
        let repass = try await beginMeeting(.meetingRepass, .others)
        await client.appendAudio(sessionID: repass, samples: [Float](repeating: 0.5, count: 16_000))
        let client = client
        let repassDone = Task { try await client.finishMeetingSession(sessionID: repass, kind: .meetingRepass) }
        // The repass block is queued behind the open dictation (P3 blocked).
        try await Task.sleep(for: .milliseconds(200))
        #expect(runner.calls.withLock { passes($0) }.isEmpty)
        #expect(try await client.finishSession(sessionID: dictation).text == Self.fakeText(chunk))
        _ = try await repassDone.value
        #expect(runner.calls.withLock { passes($0) } == [.dictationFinal, .meetingRepass])
        #expect(engine.blockingSessions == 0)
    }

    @Test func meetingCallsOnAnUnknownSessionAreNotFound() async throws {
        defer { tearDown() }
        await #expect(throws: SpeechServiceError.sessionNotFound) {
            try await client.appendAudioForUpdate(sessionID: UUID(), samples: [0])
        }
        await #expect(throws: MeetingPassFailure(error: .sessionNotFound, stoppedMilliseconds: 0)) {
            try await client.finishMeetingSession(sessionID: UUID(), kind: .meetingRepass)
        }
    }

    // MARK: Word boosting (add-personalization D6)

    static let rescored = BoostRescore(
        text: "send it to szaphir", replacements: [BoostReplacement(original: "safeer", replacement: "szaphir")])

    /// Enables boosting and polls `prepare` until the fake model is ready.
    private func boostingReady() async throws {
        try store.installBoost()
        await client.prepareBoosting(enabled: true)
        let deadline = ContinuousClock.now + waitLimit(.seconds(10))
        while try await client.prepare().boosting != .ready {
            #expect(ContinuousClock.now < deadline, "boosting never became ready")
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func vocabularySetBeforeFinishYieldsTheBoostReplacements() async throws {
        defer { tearDown() }
        try await ultraReady()
        try await boostingReady()
        let (id, _) = try await begin(.en)
        let terms = [BoostTerm(text: "szaphir", aliases: ["safeer"])]
        await client.setVocabulary(BoostVocabularyRequest(sessionID: id, terms: terms))
        await client.appendAudio(sessionID: id, samples: [Float](repeating: 0.5, count: 1_600))
        let transcript = try await client.finishSession(sessionID: id)
        #expect(transcript.text == "send it to szaphir")
        #expect(transcript.boostReplacements == Self.rescored.replacements)
        #expect(boostModel.builds.withLock { $0.map(\.terms) } == [terms])
    }

    @Test func sessionWithoutAVocabularyHasNoBoostReplacements() async throws {
        defer { tearDown() }
        try await ultraReady()
        try await boostingReady()
        let (id, _) = try await begin(.en)
        await client.appendAudio(sessionID: id, samples: [Float](repeating: 0.5, count: 1_600))
        let transcript = try await client.finishSession(sessionID: id)
        #expect(transcript.boostReplacements == nil)
        #expect(boostModel.builds.withLock { $0.isEmpty })
    }

    @Test func germanSessionNeverBuildsABoostSession() async throws {
        defer { tearDown() }
        try await ultraReady()
        try await boostingReady()
        let (id, engine) = try await begin(.de)
        #expect(engine == .ultra)
        await client.setVocabulary(BoostVocabularyRequest(sessionID: id, terms: [BoostTerm(text: "szaphir")]))
        await client.appendAudio(sessionID: id, samples: [Float](repeating: 0.5, count: 1_600))
        let transcript = try await client.finishSession(sessionID: id)
        #expect(transcript.boostReplacements == nil)
        #expect(transcript.text == Self.fakeText([Float](repeating: 0.5, count: 1_600)))
        #expect(boostModel.builds.withLock { $0.isEmpty })
    }

    @Test func vocabularyForAnUnknownSessionIsIgnored() async throws {
        defer { tearDown() }
        try await boostingReady()
        await client.setVocabulary(BoostVocabularyRequest(sessionID: UUID(), terms: [BoostTerm(text: "szaphir")]))
        _ = try await client.prepare()
        #expect(boostModel.builds.withLock { $0.isEmpty })
    }

    @Test func disablingBoostingUnloadsTheModel() async throws {
        defer { tearDown() }
        try await boostingReady()
        await client.prepareBoosting(enabled: false)
        let deadline = ContinuousClock.now + waitLimit(.seconds(10))
        while try await client.prepare().boosting != .notInstalled {
            #expect(ContinuousClock.now < deadline, "boosting never unloaded")
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: Cleanup (add-dictation-cleanup D7)

    @Test func cleanupRequestGetsTheModelsReply() async throws {
        defer { tearDown() }
        let request = CleanupModelRequest(
            text: "send it thursday", control: CleanupControl(style: .casual, lists: false, email: true),
            deadlineMilliseconds: 250)
        let reply = try await client.cleanup(request)
        #expect(reply == CleanupModelReply(text: "Send it Thursday.", failure: nil, modelMilliseconds: 42))
        #expect(cleanupModel.requests.withLock { $0 } == [request])
    }

    @Test func malformedCleanupRequestIsModelFailed() async throws {
        defer { tearDown() }
        let data = await withCheckedContinuation { continuation in
            responder.cleanup(Data("not json".utf8)) { continuation.resume(returning: $0) }
        }
        let reply = try CleanupModelReply(jsonData: data)
        #expect(reply.failure == .modelFailed)
        #expect(reply.text == nil)
        #expect(cleanupModel.requests.withLock { $0.isEmpty })
    }

    @Test func cleanupLineHasCodesAndMillisecondsOnly() {
        let deadline = CleanupModelReply(text: nil, failure: .deadline, modelMilliseconds: nil)
        #expect(
            SpeechServiceResponder.cleanupLine(reply: deadline, threads: 8)
                == "cleanup model result=deadline modelMs=none threads=8")
        let text = "Send the quarterly numbers to Priya"
        let ok = CleanupModelReply(text: text, failure: nil, modelMilliseconds: 42)
        let line = SpeechServiceResponder.cleanupLine(reply: ok, threads: 8)
        #expect(line == "cleanup model result=ok modelMs=42 threads=8")
        for word in text.split(separator: " ") where word.count > 2 {
            #expect(!line.contains(word))
        }
        #expect(!line.contains(String(text.count)))
    }
}
