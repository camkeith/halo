// The seams of the speech engine (add-speech-service D1). Each has one live implementation and one test fake; they
// exist so `make test` runs without models.
import FluidAudio
import Foundation
import HaloCore

/// What word boosting did to one transcript (add-personalization D6).
public enum BoostOutcome: Sendable, Equatable {
    /// Rescoring ran; `replacements` may be empty. `milliseconds` is the batch rescoring time, nil on the sliding
    /// window, where FluidAudio rescores each window itself.
    case rescored(replacements: [BoostReplacement], milliseconds: Int?)
    /// A vocabulary was sent but was not applied.
    case skipped(PersonalizationLogLine.BoostSkipReason)
}

/// One open dictation session, on any engine. `boost` is nil when no vocabulary was applied or skipped, and always
/// for Apple.
public protocol TranscriptionSession: Sendable {
    func append(_ samples: [Float]) async
    func finish() async throws -> (text: String, mode: TranscriptionMode, boost: BoostOutcome?)
    func cancel() async
}

/// One batch pass: the text and FluidAudio's token timings, which CTC rescoring needs (add-personalization D6).
public struct ParakeetPass: Sendable {
    public var text: String
    public var tokenTimings: [TokenTiming]

    public init(text: String, tokenTimings: [TokenTiming] = []) {
        self.text = text
        self.tokenTimings = tokenTimings
    }
}

/// A loaded Parakeet model (Ultra or v2) on the CPU and Neural Engine.
public protocol ParakeetRunner: Sendable {
    /// One batch pass over at most 15 s of 16 kHz mono audio.
    func transcribe(_ samples: [Float], language: DictationLanguage) async throws -> ParakeetPass
    /// `boost`, when given, is configured on the window between loading and streaming (add-personalization D6).
    func makeSlidingSession(language: DictationLanguage, boost: (any BoostSession)?) async throws
        -> any SlidingSession
    /// Runs the encoder once so the model is resident on the ANE (D6).
    func prewarm() async throws
}

/// A sliding-window session for audio past 15 s (D5).
public protocol SlidingSession: Sendable {
    func append(_ samples: [Float]) async throws
    /// The final text and the boosting replacements of its windows; nil replacements when the session was opened
    /// without a boost session (add-personalization D6).
    func finish() async throws -> (text: String, boostReplacements: [BoostReplacement]?)
    func cancel() async
}

/// Apple `SpeechTranscriber` (D8).
public protocol SpeechRecognizerBackend: Sendable {
    func installedLanguages() async -> Set<DictationLanguage>
    func makeSession(language: DictationLanguage) async throws -> any TranscriptionSession
    /// A session that also reports word times (add-transcript-player D4), for a `history` timing pass.
    func makeTimedSession(language: DictationLanguage) async throws -> any WordTimedSession
}

extension SpeechRecognizerBackend {
    /// Backends without word ranges cannot serve a timing pass.
    public func makeTimedSession(language: DictationLanguage) async throws -> any WordTimedSession {
        throw SpeechServiceError.noEngine(language)
    }
}

/// Loads a Parakeet model from a verified install directory.
public typealias ParakeetLoader = @Sendable (URL, SpeechEngineID) async throws -> any ParakeetRunner

/// The time source for the residency window (D6); tests inject a manual clock.
public typealias SpeechClock = @Sendable () -> ContinuousClock.Instant

/// Loads the word-boosting model from a verified install directory (add-personalization D6).
public protocol BoostBackend: Sendable {
    func load(from directory: URL) async throws -> any BoostModel
}

/// The loaded word-boosting model: builds one session per dictation vocabulary.
public protocol BoostModel: Sendable {
    func makeSession(terms: [BoostTerm], thresholds: VocabularyBoostingSession.Thresholds) async throws
        -> (any BoostSession)?
}

/// What one batch rescoring changed: the rescored text and its replacements.
public struct BoostRescore: Sendable, Equatable {
    public var text: String
    public var replacements: [BoostReplacement]

    public init(text: String, replacements: [BoostReplacement]) {
        self.text = text
        self.replacements = replacements
    }
}

/// One dictation's built vocabulary.
public protocol BoostSession: Sendable {
    /// The terms the session kept (a term that tokenizes to nothing is dropped).
    var termCount: Int { get }
    /// Rescores a batch pass; nil when nothing was replaced or rescoring failed (boosting never breaks transcription).
    func rescore(text: String, tokenTimings: [TokenTiming], audioSamples: [Float]) async -> BoostRescore?
    /// Configures the same vocabulary on a sliding window, between `loadModels` and `startStreaming`.
    func configure(_ manager: SlidingWindowAsrManager) async throws
}

/// Waits out the 30 ms a batch finish gives a late vocabulary (add-personalization D6); tests inject a gate.
public typealias BoostDeadline = @Sendable () async -> Void
