import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloPlatform

/// The detector over the speech service's `alwaysOn` session (add-always-on D7), with a fake service.
@Suite struct AlwaysOnSpeechDetectorTests {
    final class FakeSpeech: AlwaysOnSpeech {
        struct State {
            var requests: [SpeechSessionRequest] = []
            var appended: [UUID: Int] = [:]
            var cancelled: [UUID] = []
            var beginError: SpeechServiceError?
            var appendError: SpeechServiceError?
            var reply = LiveTranscriptUpdate(confirmed: [], volatile: "", speech: [])
        }

        let state = Mutex(State())

        func beginSession(_ request: SpeechSessionRequest) async throws -> SpeechEngineID {
            try state.withLock { state in
                if let error = state.beginError { throw error }
                state.requests.append(request)
                return .ultra
            }
        }

        func appendAudioForUpdate(sessionID: UUID, samples: [Float]) async throws -> LiveTranscriptUpdate {
            try state.withLock { state in
                if let error = state.appendError { throw error }
                state.appended[sessionID, default: 0] += samples.count
                return state.reply
            }
        }

        func cancelSession(sessionID: UUID) async {
            state.withLock { $0.cancelled.append(sessionID) }
        }
    }

    final class LanguageSetting: Sendable {
        let value = Mutex(DictationLanguage.en)
    }

    @Test func opensAnAlwaysOnSessionInTheCurrentLanguage() async throws {
        let speech = FakeSpeech()
        let language = LanguageSetting()
        let detector = AlwaysOnSpeechDetector(speech: speech, language: { language.value.withLock { $0 } })
        let first = try await detector.open()
        language.value.withLock { $0 = .de }
        let second = try await detector.open()
        let requests = speech.state.withLock { $0.requests }
        #expect(requests.map(\.sessionID) == [first, second])
        #expect(requests.map(\.kind) == [.alwaysOn, .alwaysOn])
        #expect(requests.map(\.language) == [.en, .de])
        #expect(requests.allSatisfy { $0.preferredEngine == nil && $0.track == nil && !$0.wordTimes })
        #expect(first != second)
    }

    @Test func noEngineIsThrown() async {
        let speech = FakeSpeech()
        speech.state.withLock { $0.beginError = .noEngine(.ja) }
        let detector = AlwaysOnSpeechDetector(speech: speech, language: { .ja })
        await #expect(throws: SpeechServiceError.noEngine(.ja)) { try await detector.open() }
    }

    /// Only the flags come back: words in a reply never reach the recorder.
    @Test func onlyTheFlagsAreRead() async throws {
        let speech = FakeSpeech()
        speech.state.withLock {
            $0.reply = LiveTranscriptUpdate(
                confirmed: [LiveTranscriptSegment(startMilliseconds: 0, endMilliseconds: 300, text: "Jon")],
                volatile: "Cameron", speech: [false, true, true])
        }
        let detector = AlwaysOnSpeechDetector(speech: speech, language: { .en })
        let session = try await detector.open()
        let flags = try await detector.flags([Float](repeating: 0.1, count: 16_000), session: session)
        #expect(flags == [false, true, true])
        #expect(speech.state.withLock { $0.appended[session] } == 16_000)
    }

    @Test func aLostSessionThrows() async throws {
        let speech = FakeSpeech()
        let detector = AlwaysOnSpeechDetector(speech: speech, language: { .en })
        let session = try await detector.open()
        speech.state.withLock { $0.appendError = .sessionNotFound }
        await #expect(throws: SpeechServiceError.sessionNotFound) {
            _ = try await detector.flags([0], session: session)
        }
    }

    @Test func closeCancelsTheSession() async throws {
        let speech = FakeSpeech()
        let detector = AlwaysOnSpeechDetector(speech: speech, language: { .en })
        let session = try await detector.open()
        await detector.close(session)
        #expect(speech.state.withLock { $0.cancelled } == [session])
    }

    /// The recorder over this detector: a word makes a piece, a lost session reports `speechUnavailable`.
    @Test func theRecorderRunsOverIt() async throws {
        let speech = FakeSpeech()
        var rig = AlwaysOnRecorderTests.Rig(detector: AlwaysOnSpeechDetector(speech: speech, language: { .en }))
        rig.tape.quiet(10)
        rig.tape.speech(5)
        speech.state.withLock {
            $0.reply = LiveTranscriptUpdate(confirmed: [], volatile: "", speech: [true, true, true, true])
        }
        try await rig.recorder.start()
        await rig.play(0..<13)
        #expect(await rig.sink.shape.prefix(2) == [.conversation(AlwaysOnRecorderTests.host(8)), .piece(0)])
        speech.state.withLock { $0.appendError = .sessionNotFound }
        await rig.play(13..<15)
        #expect(await rig.eventsSoFar().last == .speechUnavailable)
        // The detector's loop closes the session after the recorder stopped.
        for _ in 0..<200 where speech.state.withLock({ $0.cancelled.isEmpty }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(speech.state.withLock { $0.cancelled.count } == 1)
    }
}
