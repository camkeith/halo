import Foundation
import HaloCore

/// The most recent transcript (add-dictation design.md D9): in memory only, replaced by each new transcript and
/// gone when Halo quits. Paste Last and Copy Last use it. Never logged and never written to disk.
public struct LastTranscript: Sendable, Equatable {
    /// The cleaned text (add-dictation-cleanup D9), what Paste Last inserts.
    public var text: String
    /// The words as spoken, before cleanup, for the menu's "as Spoken" alternates.
    public var rawText: String
    public var language: DictationLanguage
    public var time: Date
    /// Kept after Esc (D5): never inserted on its own; Paste Last inserts it.
    public var cancelled: Bool
    /// The dictation session it came from, which is also its id in Dictations (add-dictation-history D7).
    public var sessionID: UUID?
    /// The engine that transcribed it, which the island's hallmark names (add-model-self-test D16).
    public var engine: SpeechEngineID?

    /// `rawText` defaults to `text` (a transcript that was not cleaned).
    public init(
        text: String, rawText: String? = nil, language: DictationLanguage, time: Date, cancelled: Bool,
        sessionID: UUID? = nil, engine: SpeechEngineID? = nil
    ) {
        self.text = text
        self.rawText = rawText ?? text
        self.language = language
        self.time = time
        self.cancelled = cancelled
        self.sessionID = sessionID
        self.engine = engine
    }
}
