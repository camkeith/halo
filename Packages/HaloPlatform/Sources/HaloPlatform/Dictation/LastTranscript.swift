import Foundation
import HaloCore

/// The most recent transcript (add-dictation design.md D9): in memory only, replaced by each new transcript and
/// gone when Halo quits. Paste Last and Copy Last use it. Never logged and never written to disk.
public struct LastTranscript: Sendable, Equatable {
    public var text: String
    public var language: DictationLanguage
    public var time: Date
    /// Kept after Esc (D5): never inserted on its own; Paste Last inserts it.
    public var cancelled: Bool
    /// The dictation session it came from, which is also its id in Dictations (add-dictation-history D7).
    public var sessionID: UUID?

    public init(text: String, language: DictationLanguage, time: Date, cancelled: Bool, sessionID: UUID? = nil) {
        self.text = text
        self.language = language
        self.time = time
        self.cancelled = cancelled
        self.sessionID = sessionID
    }
}
