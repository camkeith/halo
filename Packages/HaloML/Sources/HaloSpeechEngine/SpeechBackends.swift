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
/// for Apple. `speechMilliseconds` is the speech time of the audio (add-speech-timing D1); nil without token
/// timings, and always for Apple (D4).
public protocol TranscriptionSession: Sendable {
    func append(_ samples: [Float]) async
    func finish() async throws -> (
        text: String, mode: TranscriptionMode, boost: BoostOutcome?, speechMilliseconds: Int?
    )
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

    /// The pass's speech time from its token onsets (add-speech-timing D1, D2); nil without timings.
    public var speechMilliseconds: Int? {
        SpeechTime.milliseconds(tokenStarts: tokenTimings.map(\.startTime))
    }
}

/// A loaded Parakeet model (Ultra or v2) on the CPU and Neural Engine.
public protocol ParakeetRunner: Sendable {
    /// One batch pass over at most 15 s of 16 kHz mono audio.
    func transcribe(_ samples: [Float], language: DictationLanguage) async throws -> ParakeetPass
    /// `boost`, when given, is configured on the window between loading and streaming (add-personalization D6).
    func makeSlidingSession(language: DictationLanguage, boost: (any BoostSession)?) async throws
        -> any SlidingSession
    /// One pass with the library defaults (one window up to 15 s, FluidAudio's own 15 s windows with overlap beyond)
    /// that returns each word with its times from the start of `samples` (add-meeting-capture D9, D11).
    func transcribeWords(_ samples: [Float], language: DictationLanguage) async throws -> [TimedWord]
    /// Each piece (at most 15 s, one encoder window) decoded independently, concurrently where the runner can, with
    /// each piece's words timed from the start of that piece (add-meeting-capture D11).
    func transcribePieces(_ pieces: [[Float]], language: DictationLanguage) async throws -> [[TimedWord]]
    /// Runs the encoder once so the model is resident on the ANE (D6).
    func prewarm() async throws
}

extension ParakeetRunner {
    /// One `transcribeWords` call per piece, in order.
    public func transcribePieces(_ pieces: [[Float]], language: DictationLanguage) async throws -> [[TimedWord]] {
        var results: [[TimedWord]] = []
        for piece in pieces { results.append(try await transcribeWords(piece, language: language)) }
        return results
    }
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
    /// The final text and the boosting replacements of its windows; nil replacements when the session was opened
    /// without a boost session (add-personalization D6). `speechMilliseconds` folds every window's token onsets
    /// (add-speech-timing D3); nil when no window had a token.
    func finish() async throws -> (
        text: String, boostReplacements: [BoostReplacement]?, speechMilliseconds: Int?
    )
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

/// A loaded speaker separation model (add-meeting-speakers D1 to D3). Each call is one run over one track.
public protocol SpeakerSeparation: Sendable {
    /// The speaker turns of `samples` (16 kHz mono), in time order, with speakers numbered from 0 in order of first
    /// speech. Every read of the audio waits while `gate` holds, and throws `CancellationError` once it is cancelled.
    /// No voice summary leaves the call (D12).
    func turns(in samples: [Int16], gate: SeparationGate) async throws -> [SpeakerTurn]
}

/// Loads a Parakeet model from a verified install directory.
public typealias ParakeetLoader = @Sendable (URL, SpeechEngineID) async throws -> any ParakeetRunner

/// Loads the speaker separation model from a verified install directory (add-meeting-speakers D2).
public typealias SpeakerSeparationLoader = @Sendable (URL) async throws -> any SpeakerSeparation

/// Loads the voice detector or the echo canceller from a verified install directory.
public typealias VoiceActivityLoader = @Sendable (URL) async throws -> any VoiceActivityDetector
public typealias EchoCancellerLoader = @Sendable (URL) async throws -> any EchoCanceller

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
