import Foundation
import HaloCore

/// What history records when a dictation session begins (add-dictation-history D3). The id is the session's id,
/// which is also the dictation's id in the store and `LastTranscript.sessionID`.
public struct DictationHistoryStart: Sendable, Equatable {
    public var id: UUID
    public var startedAt: Date
    public var mode: DictationMode
    public var language: DictationLanguage
    /// The frontmost app at the start; stored encrypted, never logged.
    public var appName: String?
    public var bundleID: String?

    public init(
        id: UUID, startedAt: Date, mode: DictationMode, language: DictationLanguage, appName: String?,
        bundleID: String?
    ) {
        self.id = id
        self.startedAt = startedAt
        self.mode = mode
        self.language = language
        self.appName = appName
        self.bundleID = bundleID
    }
}

/// A session's words as history keeps them (D1, D3). `transcript.text` is the trimmed raw text; the cleanup fields
/// come from `CleanedTranscript.historyFields` (add-dictation-cleanup D11), with `cleanedText` the trimmed text Halo
/// inserts. A nil `cleanedText` means the cleaned text is the raw text. `rawText` is the snapped text before cleanup
/// with its snippets expanded, and `replacements` the changes personalization made, counted on the inserted text
/// (add-personalization D10, D23).
public struct DictationHistoryText: Sendable, Equatable {
    public var transcript: Transcript
    public var cleanedText: String?
    public var cleanupModel: String?
    public var cleanupMilliseconds: Int?
    public var rawText: String?
    public var replacements: [LoggedReplacement]

    public init(
        transcript: Transcript, cleanedText: String? = nil, cleanupModel: String? = nil,
        cleanupMilliseconds: Int? = nil, rawText: String? = nil, replacements: [LoggedReplacement] = []
    ) {
        self.transcript = transcript
        self.cleanedText = cleanedText
        self.cleanupModel = cleanupModel
        self.cleanupMilliseconds = cleanupMilliseconds
        self.rawText = rawText
        self.replacements = replacements
    }
}

/// The controller's hand-off to dictation history (D3). Every closure is synchronous and runs on the main actor: the
/// app's closures only enqueue, so no call waits, locks or touches disk on the hotkey or insertion path.
///
/// Every `began` gets exactly one terminal event: `transcribed` followed by `settled`, or `untranscribed`, or
/// `discarded`. `audio` delivers each captured chunk in order between `began` and that terminal event.
public struct DictationHistorySink: Sendable {
    /// At the top of capture start, before the microphone starts (playback stops here).
    public var willCapture: @MainActor @Sendable () -> Void
    /// Capture started for a session.
    public var began: @MainActor @Sendable (DictationHistoryStart) -> Void
    /// One captured chunk of 16 kHz mono Float32, as it arrives.
    public var audio: @MainActor @Sendable (UUID, [Float]) -> Void
    /// The session's non-empty words, before insertion starts.
    public var transcribed: @MainActor @Sendable (UUID, DictationHistoryText) -> Void
    /// How a transcribed session ended; always follows `transcribed`.
    public var settledWithFieldGroup: @MainActor @Sendable (UUID, DictationOutcome, UUID?) -> Void
    /// Compatibility for sinks and decorators that only consume the outcome.
    public var settled: @MainActor @Sendable (UUID, DictationOutcome) -> Void {
        get { { [settledWithFieldGroup] id, outcome in settledWithFieldGroup(id, outcome, nil) } }
        set { settledWithFieldGroup = { id, outcome, _ in newValue(id, outcome) } }
    }
    /// Transcription failed after audio was journaled: the audio is kept to transcribe later.
    public var untranscribed: @MainActor @Sendable (UUID) -> Void
    /// Nothing to keep: an early Esc, no words, or a failure before any audio.
    public var discarded: @MainActor @Sendable (UUID) -> Void

    public init(
        willCapture: @escaping @MainActor @Sendable () -> Void,
        began: @escaping @MainActor @Sendable (DictationHistoryStart) -> Void,
        audio: @escaping @MainActor @Sendable (UUID, [Float]) -> Void,
        transcribed: @escaping @MainActor @Sendable (UUID, DictationHistoryText) -> Void,
        settled: @escaping @MainActor @Sendable (UUID, DictationOutcome) -> Void,
        untranscribed: @escaping @MainActor @Sendable (UUID) -> Void,
        discarded: @escaping @MainActor @Sendable (UUID) -> Void
    ) {
        self.init(
            willCapture: willCapture, began: began, audio: audio, transcribed: transcribed,
            settledWithFieldGroup: { id, outcome, _ in settled(id, outcome) },
            untranscribed: untranscribed, discarded: discarded)
    }

    public init(
        willCapture: @escaping @MainActor @Sendable () -> Void,
        began: @escaping @MainActor @Sendable (DictationHistoryStart) -> Void,
        audio: @escaping @MainActor @Sendable (UUID, [Float]) -> Void,
        transcribed: @escaping @MainActor @Sendable (UUID, DictationHistoryText) -> Void,
        settledWithFieldGroup: @escaping @MainActor @Sendable (UUID, DictationOutcome, UUID?) -> Void,
        untranscribed: @escaping @MainActor @Sendable (UUID) -> Void,
        discarded: @escaping @MainActor @Sendable (UUID) -> Void
    ) {
        self.willCapture = willCapture
        self.began = began
        self.audio = audio
        self.transcribed = transcribed
        self.settledWithFieldGroup = settledWithFieldGroup
        self.untranscribed = untranscribed
        self.discarded = discarded
    }

    /// Records nothing.
    public static let none = DictationHistorySink(
        willCapture: {}, began: { _ in }, audio: { _, _ in }, transcribed: { _, _ in }, settled: { _, _ in },
        untranscribed: { _ in }, discarded: { _ in })
}
