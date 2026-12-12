import AppKit
import HaloUI
import Observation

/// Reads only the current singleton's authoritative shown words, never the grid's summary preview.
typealias CalendarDictationTextReader = @Sendable (String) async throws -> String?

/// Owned by one mounted dictation details view. Tests retain it to observe late completions without querying AX.
@MainActor @Observable final class CalendarDictationExcerptState {
    var text: String?
}
