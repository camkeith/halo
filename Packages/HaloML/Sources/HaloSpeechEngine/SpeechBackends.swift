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
    /// Runs the encoder once so the model is resident on the ANE (D6).
    func prewarm() async throws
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

/// Loads a Parakeet model from a verified install directory.
public typealias ParakeetLoader = @Sendable (URL, SpeechEngineID) async throws -> any ParakeetRunner

/// The time source for the residency window (D6); tests inject a manual clock.
public typealias SpeechClock = @Sendable () -> ContinuousClock.Instant
