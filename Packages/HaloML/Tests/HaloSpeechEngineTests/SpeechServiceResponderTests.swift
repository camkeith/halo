import Foundation
import HaloCore
import HaloSpeechEngine
import Testing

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
    let runner = FakeRunner(text: SpeechServiceResponderTests.fakeText)
    let loader: FakeLoader
    let apple = FakeAppleBackend(languages: [.ja])
    let cleanupModel = FakeCleanupModel(
        reply: CleanupModelReply(text: "Send it Thursday.", failure: nil, modelMilliseconds: 42))
    let responder: SpeechServiceResponder
    let delegate: ServiceListenerDelegate
    let listener: NSXPCListener
    let client: SpeechServiceClient

    init() throws {
        store = try FakeStore()
        try store.install(.ultra)
        loader = FakeLoader(runners: [.ultra: runner])
        let engine = SpeechEngine(
            loader: loader.load, apple: apple, root: store.root, specs: store.specs, keepAlive: {})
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
        listener.invalidate()
        store.remove()
    }

    /// Calls `prepare` until the fake Ultra is ready.
    private func ultraReady() async throws {
        let deadline = ContinuousClock.now + .seconds(10)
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

    @Test func dictationAndAlwaysOnCanRunTogether() async throws {
        let gate = Gate()
        defer {
            gate.open()
            runner.appends.gate.withLock { $0 = nil }
            tearDown()
        }
        try await ultraReady()
        runner.appends.gate.withLock { $0 = gate }
        let dictation = UUID()
        let alwaysOn = UUID()
        _ = try await client.beginSession(
            SpeechSessionRequest(sessionID: dictation, language: .en, kind: .dictation))
        _ = try await client.beginSession(
            SpeechSessionRequest(sessionID: alwaysOn, language: .en, kind: .alwaysOn))
        // One sample past the 15 s batch limit (240,000), so each session opens a sliding window
        // and the append is the call that would otherwise run streamAudio outside the scheduler.
        let chunk = [Float](repeating: 0.25, count: 240_001)
        let observed = runner
        await client.appendAudio(sessionID: alwaysOn, samples: chunk)
        await eventually("always-on append is inside the scheduler") {
            observed.appends.counts.withLock { $0.started } == 1
        }
        await client.appendAudio(sessionID: dictation, samples: chunk)
        await eventually("dictation promoted while the always-on append still holds the runner") {
            observed.calls.withLock { $0.slidingSessions.count } == 2
        }
        try await Task.sleep(for: .milliseconds(100))
        let whileBlocked = runner.appends.counts.withLock { $0 }
        #expect(whileBlocked.started == 1)
        #expect(whileBlocked.current == 1)
        #expect(whileBlocked.max == 1)
        gate.open()
        let dictationText = try await client.finishSession(sessionID: dictation)
        let alwaysOnText = try await client.finishSession(sessionID: alwaysOn)
        #expect(dictationText.mode == .slidingWindow)
        #expect(alwaysOnText.mode == .slidingWindow)
        #expect(dictationText.text == "sliding 240001")
        #expect(alwaysOnText.text == "sliding 240001")
        let after = runner.appends.counts.withLock { $0 }
        #expect(after.started == 2)
        #expect(after.max == 1)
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
