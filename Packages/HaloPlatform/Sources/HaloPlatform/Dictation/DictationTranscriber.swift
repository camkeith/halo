import Foundation
import HaloCore

/// The speech service as dictation and onboarding's Try it use it (add-dictation design.md D2); `live` wraps the
/// app's client, tests pass fakes. The client already logs only numbers, never the text.
public struct DictationTranscriber: Sendable {
    public var prewarm: @Sendable (DictationLanguage, SpeechEngineID?) async -> Void
    public var begin: @Sendable (SpeechSessionRequest) async throws -> SpeechEngineID
    public var append: @Sendable (UUID, [Float]) async -> Void
    public var finish: @Sendable (UUID) async throws -> Transcript
    public var cancel: @Sendable (UUID) async -> Void
    /// One way: the session's boost vocabulary (add-personalization D6), sent before `finish`.
    public var setVocabulary: @Sendable (BoostVocabularyRequest) async -> Void

    public init(
        prewarm: @escaping @Sendable (DictationLanguage, SpeechEngineID?) async -> Void,
        begin: @escaping @Sendable (SpeechSessionRequest) async throws -> SpeechEngineID,
        append: @escaping @Sendable (UUID, [Float]) async -> Void,
        finish: @escaping @Sendable (UUID) async throws -> Transcript,
        cancel: @escaping @Sendable (UUID) async -> Void,
        setVocabulary: @escaping @Sendable (BoostVocabularyRequest) async -> Void = { _ in }
    ) {
        self.prewarm = prewarm
        self.begin = begin
        self.append = append
        self.finish = finish
        self.cancel = cancel
        self.setVocabulary = setVocabulary
    }

    public static func live(_ client: SpeechServiceClient) -> DictationTranscriber {
        DictationTranscriber(
            prewarm: { language, preferred in await client.prewarm(language, preferred: preferred) },
            begin: { try await client.beginSession($0) },
            append: { await client.appendAudio(sessionID: $0, samples: $1) },
            finish: { try await client.finishSession(sessionID: $0) },
            cancel: { await client.cancelSession(sessionID: $0) },
            setVocabulary: { await client.setVocabulary($0) })
    }
}
