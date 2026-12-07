// The seams of the speech engine (add-speech-service D1). Each has one live implementation and one test fake; they
// exist so `make test` runs without models.
import Foundation
import HaloCore

/// One open dictation session, on any engine.
public protocol TranscriptionSession: Sendable {
    func append(_ samples: [Float]) async
    func finish() async throws -> (text: String, mode: TranscriptionMode)
    func cancel() async
}

/// A loaded Parakeet model (Ultra or v2) on the CPU and Neural Engine.
public protocol ParakeetRunner: Sendable {
    /// One batch pass over at most 15 s of 16 kHz mono audio.
    func transcribe(_ samples: [Float], language: DictationLanguage) async throws -> String
    func makeSlidingSession(language: DictationLanguage) async throws -> any SlidingSession
    /// One pass with the library defaults (one window up to 15 s, FluidAudio's own 15 s windows with overlap beyond)
    /// that returns each word with its times from the start of `samples` (add-meeting-capture D9, D11).
    func transcribeWords(_ samples: [Float], language: DictationLanguage) async throws -> [TimedWord]
    /// Runs the encoder once so the model is resident on the ANE (D6).
    func prewarm() async throws
}

/// One recognized word and its times in milliseconds from the start of the decoded audio.
public struct TimedWord: Sendable, Equatable {
    public var text: String
    public var startMilliseconds: Int
    public var endMilliseconds: Int

    public init(text: String, startMilliseconds: Int, endMilliseconds: Int) {
        self.text = text
        self.startMilliseconds = startMilliseconds
        self.endMilliseconds = endMilliseconds
    }
}

/// A sliding-window session for audio past 15 s (D5).
public protocol SlidingSession: Sendable {
    func append(_ samples: [Float]) async throws
    func finish() async throws -> String
    func cancel() async
}

/// Apple `SpeechTranscriber` (D8).
public protocol SpeechRecognizerBackend: Sendable {
    func installedLanguages() async -> Set<DictationLanguage>
    func makeSession(language: DictationLanguage) async throws -> any TranscriptionSession
}

/// A loaded voice detector (Silero VAD, add-meeting-capture D10). Each session opens its own stream.
public protocol VoiceActivityDetector: Sendable {
    func makeStream() async -> any VoiceActivityStream
}

/// One session's detector state: classifies contiguous 4,096-sample windows in order.
public protocol VoiceActivityStream: Sendable {
    /// True when the window holds speech.
    func isSpeech(_ window: [Float]) async throws -> Bool
}

/// A loaded echo canceller (LocalVQE, add-meeting-capture D10). Each speaker span opens its own stream.
public protocol EchoCanceller: Sendable {
    func makeStream() async throws -> any EchoStream
}

/// One speaker span's canceller state. Output is sample-aligned with the input; `flush()` returns the rest, so the
/// total output length equals the total input length.
public protocol EchoStream: Sendable {
    func enhance(mic: [Float], reference: [Float]) async throws -> [Float]
    func flush() async throws -> [Float]
}

/// Loads a Parakeet model from a verified install directory.
public typealias ParakeetLoader = @Sendable (URL, SpeechEngineID) async throws -> any ParakeetRunner

/// Loads the voice detector or the echo canceller from a verified install directory.
public typealias VoiceActivityLoader = @Sendable (URL) async throws -> any VoiceActivityDetector
public typealias EchoCancellerLoader = @Sendable (URL) async throws -> any EchoCanceller

/// The time source for the residency window (D6); tests inject a manual clock.
public typealias SpeechClock = @Sendable () -> ContinuousClock.Instant
