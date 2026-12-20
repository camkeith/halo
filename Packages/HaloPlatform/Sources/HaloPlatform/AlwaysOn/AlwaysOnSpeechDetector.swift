import Foundation
import HaloCore

/// The speech calls Always-on makes (add-always-on D7). `SpeechServiceClient` conforms; tests pass a fake.
public protocol AlwaysOnSpeech: Sendable {
    func beginSession(_ request: SpeechSessionRequest) async throws -> SpeechEngineID
    func appendAudioForUpdate(sessionID: UUID, samples: [Float]) async throws -> LiveTranscriptUpdate
    func cancelSession(sessionID: UUID) async
}

extension SpeechServiceClient: AlwaysOnSpeech {}

/// The recorder's voice detector over the speech service's `alwaysOn` session (D7): one session per piece, opened in
/// the language Always-on records, read for its speech flags only. Whatever words a reply might carry are dropped
/// here, so no text of a conversation crosses into the recorder before the store transcribes it. A session the
/// service lost (an interruption, a relaunch) throws on the next append, which the recorder reports as
/// `speechUnavailable`; the service itself has no idle timeout for a session.
///
/// Do not wire it into the app before task 4.1: until then the service serves an `alwaysOn` session as a dictation
/// session, which keeps the samples and schedules a transcription. Task 4.3 checks that nothing in App/ uses it.
public struct AlwaysOnSpeechDetector: AlwaysOnDetector {
    private let speech: any AlwaysOnSpeech
    private let language: @Sendable () -> DictationLanguage

    /// `language` is read at each `open()`, so a changed setting takes effect at the next piece.
    public init(speech: any AlwaysOnSpeech, language: @escaping @Sendable () -> DictationLanguage) {
        self.speech = speech
        self.language = language
    }

    /// Throws `SpeechServiceError.noEngine` when nothing serves the language, or the service's error when the voice
    /// detector is missing.
    public func open() async throws -> UUID {
        let id = UUID()
        _ = try await speech.beginSession(SpeechSessionRequest(sessionID: id, language: language(), kind: .alwaysOn))
        return id
    }

    public func flags(_ samples: [Float], session: UUID) async throws -> [Bool] {
        try await speech.appendAudioForUpdate(sessionID: session, samples: samples).speech
    }

    public func close(_ session: UUID) async {
        await speech.cancelSession(sessionID: session)
    }
}
