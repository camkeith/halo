import Foundation
import HaloCore

// The published dictation types (add-dictation design.md D10). The floating bar (row 8) and
// the notch island (row 22) render `DictationState`; DictationGuard (row 13) subscribes to
// `DictationSignal`. Nothing here carries transcript text.

/// How a session listens.
public enum DictationMode: String, Sendable { case pushToTalk, toggle, handsFree }

/// Whether the inserted text was read back from the target.
public enum InsertionVerification: String, Sendable { case verified, unverified }

/// Why the words went to the clipboard instead of the field.
public enum CopyReason: String, Sendable { case typingOff, appNotAllowed, noTextField, couldNotType }

/// Why the words wait for Paste Last only.
public enum HoldReason: String, Sendable {
    case focusChanged, pausedTooLong, secureField, interrupted, pasteboardRejected
    /// Halo was quitting when the words' turn came (add-voice-commands round 7).
    case quitting
}

/// How a dictation failed to reach the field.
public enum DictationFailure: Sendable, Equatable {
    /// The words are on the clipboard.
    case copiedInstead(CopyReason, appName: String?)
    /// The words wait for Paste Last only.
    case notInserted(HoldReason, appName: String?)
    case microphoneUnavailable, noSpeechEngine, transcriptionFailed, nothingHeard
}

/// The one observable dictation state, on the main actor.
public enum DictationState: Sendable, Equatable {
    case idle
    case listening(DictationMode, sessionID: UUID)
    case paused(DictationMode, sessionID: UUID)
    case finalizing(sessionID: UUID)
    case inserted(InsertionVerification, appName: String?)
    case failed(DictationFailure)
}

/// How one session ended.
public enum DictationOutcome: Sendable, Equatable {
    case inserted(InsertionVerification)
    case failed(DictationFailure)
    case cancelled, discarded
    /// A voice command's words were handed over: nothing was inserted and nothing is shown (add-voice-commands D2).
    case command
}

/// The recognized words of a voice command, for the app to run (add-voice-commands D2). In memory only, never logged.
public struct CommandUtterance: Sendable, Equatable {
    public var sessionID: UUID
    public var words: String
    public var language: DictationLanguage

    public init(sessionID: UUID, words: String, language: DictationLanguage) {
        self.sessionID = sessionID
        self.words = words
        self.language = language
    }
}

/// Every `keyDown` is followed by exactly one `settled` for the same session id, except that a dictation cancelled with
/// Esc and then refused at a password field settles twice: `cancelled`, then `notInserted(.secureField)`, which
/// replaces it (fix-secure-field-history D1, D15).
public enum DictationSignal: Sendable, Equatable {
    case keyDown(sessionID: UUID, uptimeNanoseconds: UInt64)
    /// `cleanupModel` is the model whose output was inserted (`CleanedTranscript.modelID`), nil for rules or none
    /// (add-dictation-cleanup D15, the Any app step's hallmark).
    case settled(
        sessionID: UUID, outcome: DictationOutcome, endToInsertMilliseconds: Int?, engine: SpeechEngineID?,
        cleanupModel: String? = nil)
}
