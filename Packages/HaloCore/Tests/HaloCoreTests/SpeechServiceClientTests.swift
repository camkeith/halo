import Foundation
import Testing
import os

@testable import HaloCore

/// Answers the speech interface from fixed data and records what arrives.
private final class RecordingSpeechResponder: NSObject, HaloSpeechServiceXPC, Sendable {
    struct Record {
        var prepares = 0
        var prewarms: [String] = []
        var chunkFirstSamples: [Float] = []
        var cancelled: [String] = []
        var vocabularies: [Data] = []
        var boostingPrepares: [Bool] = []
        var finishes: [String] = []
    }

    static let transcript = Transcript(
        text: "fake", engine: .ultra, language: .en, mode: .batch, audioMilliseconds: 2_000, decodeMilliseconds: 40)
    static let status = SpeechServiceStatus(
        engines: [.ultra: .ready, .parakeetV2: .notInstalled], appleLanguages: [.en])

    let record = OSAllocatedUnfairLock(initialState: Record())

    func ping(withReply reply: @escaping @Sendable (Data) -> Void) {
        reply((try? PingReply(kind: .speech, version: "1", build: "1", processID: getpid()).jsonData()) ?? Data())
    }

    func prepare(withReply reply: @escaping @Sendable (Data) -> Void) {
        record.withLock { $0.prepares += 1 }
        reply((try? Self.status.jsonData()) ?? Data())
    }

    func prewarm(language: String, preferredEngine: String) {
        record.withLock { $0.prewarms.append(language) }
    }

    func beginSession(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        let outcome: SessionStartOutcome =
            switch (try? SpeechSessionRequest(jsonData: request))?.language {
            case .ja: .failed(.noEngine(.ja))
            case .some: .started(.ultra)
            case nil: .failed(.engineFailed(description: "bad request"))
            }
        reply((try? outcome.jsonData()) ?? Data())
    }

    func appendAudio(sessionID: String, samples: Data) {
        guard let first = (try? SpeechAudioFormat.samples(from: samples))?.first else { return }
        record.withLock { $0.chunkFirstSamples.append(first) }
    }

    func finishSession(sessionID: String, withReply reply: @escaping @Sendable (Data) -> Void) {
        record.withLock { $0.finishes.append(sessionID) }
        let outcome: TranscriptionOutcome =
            sessionID == SpeechServiceClientTests.unknownSession.uuidString
            ? .failed(.sessionNotFound) : .transcribed(Self.transcript)
        reply((try? outcome.jsonData()) ?? Data())
    }

    func cancelSession(sessionID: String) {
        record.withLock { $0.cancelled.append(sessionID) }
    }

    func setVocabulary(_ request: Data) {
        record.withLock { $0.vocabularies.append(request) }
    }

    func prepareBoosting(enabled: Bool) {
        record.withLock { $0.boostingPrepares.append(enabled) }
    }

    /// Echoes the request's text upper-cased, so the test sees the request arrive and the reply decode.
    func cleanup(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        let text = (try? CleanupModelRequest(jsonData: request))?.text.uppercased()
        let answer = CleanupModelReply(
            text: text, failure: text == nil ? .modelFailed : nil, modelMilliseconds: text == nil ? nil : 7)
        reply((try? answer.jsonData()) ?? Data())
    }
}

extension SpeechServiceClient {
    /// What the interruption handler does: counts the interruption, then delivers the hop.
    fileprivate func interrupt() {
        connectionInterrupted(count: countInterruption())
    }
}

@Suite(.timeLimit(.minutes(1))) struct SpeechServiceClientTests {
    static let unknownSession = UUID()

    private static func serve(_ responder: RecordingSpeechResponder) -> (ServiceListenerDelegate, NSXPCListener) {
        let delegate = ServiceListenerDelegate(
            responder: responder, makeInterface: { NSXPCInterface(with: HaloSpeechServiceXPC.self) })
        return (delegate, startListener(delegate))
    }

    @Test func repliesDecodeToTheirTypes() async throws {
        let responder = RecordingSpeechResponder()
        let (delegate, listener) = Self.serve(responder)
        defer { listener.invalidate() }
        let client = SpeechServiceClient(endpoint: listener.endpoint)
        let session = UUID()

        #expect(try await client.prepare() == RecordingSpeechResponder.status)
        await client.prewarm(.de)
        #expect(try await client.beginSession(SpeechSessionRequest(sessionID: session, language: .en)) == .ultra)
        #expect(try await client.finishSession(sessionID: session) == RecordingSpeechResponder.transcript)
        await client.cancelSession(sessionID: session)
        _ = try await client.prepare()
        let control = CleanupControl(style: .standard, lists: false, email: false)
        #expect(
            try await client.cleanup(CleanupModelRequest(text: "send it", control: control, deadlineMilliseconds: 250))
                == CleanupModelReply(text: "SEND IT", failure: nil, modelMilliseconds: 7))

        let record = responder.record.withLock { $0 }
        #expect(record.prewarms == ["de"])
        #expect(record.cancelled == [session.uuidString])
        withExtendedLifetime(delegate) {}
    }

    @Test func boostCallsArriveOneWay() async throws {
        let responder = RecordingSpeechResponder()
        let (delegate, listener) = Self.serve(responder)
        defer { listener.invalidate() }
        let client = SpeechServiceClient(endpoint: listener.endpoint)
        let session = UUID()
        let request = BoostVocabularyRequest(
            sessionID: session, terms: [BoostTerm(text: "pgvector", aliases: ["pee gee vector"])])

        await client.prepareBoosting(enabled: true)
        _ = try await client.beginSession(SpeechSessionRequest(sessionID: session, language: .en))
        await client.setVocabulary(request)
        // A later round trip on the same connection is delivered after the one-way messages.
        _ = try await client.finishSession(sessionID: session)

        let record = responder.record.withLock { $0 }
        #expect(record.boostingPrepares == [true])
        #expect(record.vocabularies.count == 1)
        let received = try record.vocabularies.first.map(BoostVocabularyRequest.init(jsonData:))
        #expect(received == request)
        #expect(received?.terms == request.terms)
        withExtendedLifetime(delegate) {}
    }

    @Test func appendsArriveInOrder() async throws {
        let responder = RecordingSpeechResponder()
        let (delegate, listener) = Self.serve(responder)
        defer { listener.invalidate() }
        let client = SpeechServiceClient(endpoint: listener.endpoint)
        let session = UUID()

        _ = try await client.beginSession(SpeechSessionRequest(sessionID: session, language: .en))
        for index in 0..<200 {
            var chunk = [Float](repeating: 0, count: 160)
            chunk[0] = Float(index)
            await client.appendAudio(sessionID: session, samples: chunk)
        }
        _ = try await client.finishSession(sessionID: session)

        #expect(responder.record.withLock { $0.chunkFirstSamples } == (0..<200).map(Float.init))
        withExtendedLifetime(delegate) {}
    }

    @Test func historyFinishSkipsTheDictationLatencyInterval() async throws {
        let (delegate, listener) = Self.serve(RecordingSpeechResponder())
        defer { listener.invalidate() }
        let intervals = OSAllocatedUnfairLock(initialState: [String]())
        let client = SpeechServiceClient(
            endpoint: listener.endpoint,
            latencyInterval: { name in
                { intervals.withLock { $0.append("\(name)") } }
            })

        let history = UUID()
        _ = try await client.beginSession(SpeechSessionRequest(sessionID: history, language: .en, kind: .history))
        let transcript = try await client.finishSession(sessionID: history, kind: .history)
        #expect(transcript == RecordingSpeechResponder.transcript)
        #expect(intervals.withLock { $0 }.isEmpty)

        let dictation = UUID()
        _ = try await client.beginSession(SpeechSessionRequest(sessionID: dictation, language: .en))
        _ = try await client.finishSession(sessionID: dictation)
        #expect(intervals.withLock { $0 } == ["endOfSpeechToText"])
        withExtendedLifetime(delegate) {}
    }

    @Test func serviceErrorsAreThrownAsIs() async throws {
        let (delegate, listener) = Self.serve(RecordingSpeechResponder())
        defer { listener.invalidate() }
        let client = SpeechServiceClient(endpoint: listener.endpoint)

        await #expect(throws: SpeechServiceError.noEngine(.ja)) {
            try await client.beginSession(SpeechSessionRequest(sessionID: UUID(), language: .ja))
        }
        await #expect(throws: SpeechServiceError.sessionNotFound) {
            try await client.finishSession(sessionID: Self.unknownSession)
        }
        withExtendedLifetime(delegate) {}
    }

    @Test func invalidatedListenerFailsOnceWithConnectionFailed() async {
        let (delegate, listener) = Self.serve(RecordingSpeechResponder())
        listener.invalidate()

        let error = await #expect(throws: ServiceClientError.self) {
            try await SpeechServiceClient(endpoint: listener.endpoint).finishSession(sessionID: UUID())
        }

        guard case .connectionFailed = error else {
            Issue.record("expected connectionFailed, got \(String(describing: error))")
            return
        }
        withExtendedLifetime(delegate) {}
    }

    @Test func interruptionSendsPrepareAgain() async throws {
        let responder = RecordingSpeechResponder()
        let (delegate, listener) = Self.serve(responder)
        defer { listener.invalidate() }
        let client = SpeechServiceClient(endpoint: listener.endpoint)

        _ = try await client.beginSession(SpeechSessionRequest(sessionID: UUID(), language: .en))
        #expect(await client.hasInterruptionHandler)
        #expect(responder.record.withLock { $0.prepares } == 0)

        await client.interrupt()
        // A later round trip on the same connection is delivered after the one-way prepare.
        _ = try await client.beginSession(SpeechSessionRequest(sessionID: UUID(), language: .en))

        #expect(responder.record.withLock { $0.prepares } == 1)
        withExtendedLifetime(delegate) {}
    }

    /// add-personalization D6: a relaunched service is asked to load the boosting model again while it was enabled,
    /// and not after it was disabled.
    @Test func interruptionPreparesBoostingAgainWhileEnabled() async throws {
        let responder = RecordingSpeechResponder()
        let (delegate, listener) = Self.serve(responder)
        defer { listener.invalidate() }
        let client = SpeechServiceClient(endpoint: listener.endpoint)

        await client.prepareBoosting(enabled: true)
        await client.interrupt()
        _ = try await client.beginSession(SpeechSessionRequest(sessionID: UUID(), language: .en))
        #expect(responder.record.withLock { $0.boostingPrepares } == [true, true])

        await client.prepareBoosting(enabled: false)
        await client.interrupt()
        _ = try await client.beginSession(SpeechSessionRequest(sessionID: UUID(), language: .en))
        #expect(responder.record.withLock { $0.boostingPrepares } == [true, true, false])
        withExtendedLifetime(delegate) {}
    }

    /// QA RES-4: a session open when the service crashed is gone with it. Its finish fails at once instead of waiting
    /// for the relaunched service to load its models and answer `sessionNotFound`, and its audio is not sent there.
    @Test func interruptionFailsTheOpenSessionsFast() async throws {
        let responder = RecordingSpeechResponder()
        let (delegate, listener) = Self.serve(responder)
        defer { listener.invalidate() }
        let client = SpeechServiceClient(endpoint: listener.endpoint)
        let lost = UUID()
        let later = UUID()

        _ = try await client.beginSession(SpeechSessionRequest(sessionID: lost, language: .en))
        await client.interrupt()
        await client.appendAudio(sessionID: lost, samples: [0.5])
        await #expect(throws: SpeechServiceError.sessionNotFound) {
            _ = try await client.finishSession(sessionID: lost)
        }

        // A session begun after the interruption is served as usual.
        _ = try await client.beginSession(SpeechSessionRequest(sessionID: later, language: .en))
        await client.appendAudio(sessionID: later, samples: [0.25])
        #expect(try await client.finishSession(sessionID: later) == RecordingSpeechResponder.transcript)

        let record = responder.record.withLock { $0 }
        #expect(record.finishes == [later.uuidString])
        #expect(record.chunkFirstSamples == [0.25])
        withExtendedLifetime(delegate) {}
    }

    /// QA RES-4: the interruption's hop to the actor can run after the relaunched service accepted a new session.
    /// Only the session the dead service accepted is marked lost; the new one is served as usual.
    @Test func aSessionBegunBeforeTheInterruptionHopIsNotLost() async throws {
        let responder = RecordingSpeechResponder()
        let (delegate, listener) = Self.serve(responder)
        defer { listener.invalidate() }
        let client = SpeechServiceClient(endpoint: listener.endpoint)
        let lost = UUID()
        let relaunched = UUID()

        _ = try await client.beginSession(SpeechSessionRequest(sessionID: lost, language: .en))
        // The handler counts the interruption on the connection's queue; its hop has not reached the actor yet.
        let count = client.countInterruption()
        _ = try await client.beginSession(SpeechSessionRequest(sessionID: relaunched, language: .en))
        await client.connectionInterrupted(count: count)

        await client.appendAudio(sessionID: relaunched, samples: [0.75])
        #expect(try await client.finishSession(sessionID: relaunched) == RecordingSpeechResponder.transcript)
        await #expect(throws: SpeechServiceError.sessionNotFound) {
            _ = try await client.finishSession(sessionID: lost)
        }

        let record = responder.record.withLock { $0 }
        #expect(record.finishes == [relaunched.uuidString])
        #expect(record.chunkFirstSamples == [0.75])
        withExtendedLifetime(delegate) {}
    }

    /// #175: the interrupted service's `.started` reply was read under the old count, then the interruption's hop ran
    /// on the actor before `beginSession` resumed to record the session, so the hop found nothing to mark. The
    /// session is marked lost when it is recorded under a count lower than the current one.
    @Test func aSessionRecordedAfterItsInterruptionHopIsLost() async throws {
        let responder = RecordingSpeechResponder()
        let (delegate, listener) = Self.serve(responder)
        defer { listener.invalidate() }
        let client = SpeechServiceClient(endpoint: listener.endpoint)
        let lost = UUID()
        let later = UUID()

        // The reply is read under the current count (no interruption yet).
        let acceptedUnder = 0
        // The service dies: the handler counts the interruption and its hop reaches the actor first.
        await client.interrupt()
        // Then `beginSession` resumes and records the session.
        await client.sessionAccepted(lost, under: acceptedUnder)

        await client.appendAudio(sessionID: lost, samples: [0.5])
        await #expect(throws: SpeechServiceError.sessionNotFound) {
            _ = try await client.finishSession(sessionID: lost)
        }

        // A session the relaunched service accepts is served as usual.
        _ = try await client.beginSession(SpeechSessionRequest(sessionID: later, language: .en))
        await client.appendAudio(sessionID: later, samples: [0.25])
        #expect(try await client.finishSession(sessionID: later) == RecordingSpeechResponder.transcript)

        let record = responder.record.withLock { $0 }
        #expect(record.finishes == [later.uuidString])
        #expect(record.chunkFirstSamples == [0.25])
        withExtendedLifetime(delegate) {}
    }
}
