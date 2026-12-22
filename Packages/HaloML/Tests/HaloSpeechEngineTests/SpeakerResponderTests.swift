import Foundation
import HaloCore
import Testing

@testable import HaloSpeechEngine

/// A finishing meeting pass stays reachable for `cancelSession` while it separates speakers (add-meeting-speakers D4).
@Suite(.timeLimit(.minutes(1))) struct SpeakerResponderTests {
    let store: FakeStore
    let runner = FakeRunner(words: { call, _ in
        call == 0 ? [TimedWord(text: "Hello.", startMilliseconds: 0, endMilliseconds: 400)] : []
    })
    let separation: FakeSeparation
    let engine: SpeechEngine
    let responder: SpeechServiceResponder
    let delegate: ServiceListenerDelegate
    let listener: NSXPCListener
    let client: SpeechServiceClient

    init() throws {
        try self.init(waitsForCancel: true)
    }

    init(waitsForCancel: Bool) throws {
        store = try FakeStore()
        try store.install(.ultra)
        try store.install(store.separationSpec)
        let separation = FakeSeparation(waitsForCancel: waitsForCancel) { _ in
            [SpeakerTurn(speaker: 0, start: 0, end: 500)]
        }
        self.separation = separation
        engine = SpeechEngine(
            loader: FakeLoader(runners: [.ultra: runner]).load, apple: FakeAppleBackend(languages: []),
            root: store.root, specs: store.specs, keepAlive: {}, separationSpec: store.separationSpec,
            separationLoader: { _ in separation })
        responder = SpeechServiceResponder(
            ping: PingResponder(kind: .speech, version: "1", build: "1"), engine: engine)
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

    private func repass(separate: Bool?) async throws -> UUID {
        let deadline = ContinuousClock.now + waitLimit(.seconds(10))
        while try await client.prepare().engines[.ultra] != .ready {
            #expect(ContinuousClock.now < deadline, "ultra never became ready")
            try await Task.sleep(for: .milliseconds(10))
        }
        let id = UUID()
        _ = try await client.beginSession(
            SpeechSessionRequest(
                sessionID: id, language: .en, kind: .meetingRepass, track: .others, separateSpeakers: separate))
        await client.appendAudio(sessionID: id, samples: [Float](repeating: 0.25, count: SpeechAudioFormat.sampleRate))
        return id
    }

    @Test func aCancelDuringTheFinishEndsTheSeparatorAndStillReplies() async throws {
        defer { tearDown() }
        let id = try await repass(separate: true)
        let client = client
        let finishing = Task { try await client.finishMeetingSession(sessionID: id, kind: .meetingRepass) }
        let separation = separation
        await eventually("the separator is running") { !separation.calls.withLock { $0.sampleCounts.isEmpty } }
        await client.cancelSession(sessionID: id)
        await #expect(throws: MeetingPassFailure.self) { try await finishing.value }
        #expect(separation.calls.withLock { $0.sawCancel && $0.ended })
        // The session is gone once it replied: another cancel or finish finds nothing.
        await #expect(throws: MeetingPassFailure.self) {
            try await client.finishMeetingSession(sessionID: id, kind: .meetingRepass)
        }
    }

    @Test func separationRunsOnlyWhenAsked() async throws {
        defer { tearDown() }
        let plain = try await repass(separate: nil)
        let transcript = try await client.finishMeetingSession(sessionID: plain, kind: .meetingRepass)
        #expect(transcript.speakers == nil)
        #expect(separation.calls.withLock { $0.sampleCounts }.isEmpty)
    }
}

/// The same with a separator that answers: the reply carries speakers and segment indexes, never a voice summary.
@Suite(.timeLimit(.minutes(1))) struct SpeakerReplyTests {
    @Test func aSeparatedReplyCarriesOnlyIndexesAndSpeechTime() async throws {
        let suite = try SpeakerResponderTests(waitsForCancel: false)
        defer {
            suite.listener.invalidate()
            suite.store.remove()
        }
        let deadline = ContinuousClock.now + waitLimit(.seconds(10))
        while try await suite.client.prepare().engines[.ultra] != .ready {
            #expect(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(10))
        }
        let id = UUID()
        _ = try await suite.client.beginSession(
            SpeechSessionRequest(
                sessionID: id, language: .en, kind: .meetingRepass, track: .others, separateSpeakers: true))
        await suite.client.appendAudio(
            sessionID: id, samples: [Float](repeating: 0.25, count: SpeechAudioFormat.sampleRate))
        let transcript = try await suite.client.finishMeetingSession(sessionID: id, kind: .meetingRepass)
        #expect(transcript.speakers == [SeparatedSpeaker(speechMilliseconds: 500)])
        #expect(transcript.segments.map(\.speaker) == [0])
        let json = try String(decoding: MeetingTranscriptOutcome.transcribed(transcript).jsonData(), as: UTF8.self)
        #expect(!json.contains("embedding"))
    }
}
