import HaloCore

/// Every Always-on log line the App writes, built from codes and counts only (add-always-on D11, task 5.10). No
/// builder takes a string, so no word, title, device name or language can reach a log through it.
nonisolated enum AlwaysOnLogLine {
    /// What changed the state.
    enum Source: String, Sendable, CaseIterable {
        case menu, bar, shortcut, settings, notch
        /// `restore()` at launch.
        case launch
        /// A reason the Mac set or cleared.
        case automatic
        /// The recorder could not go on.
        case recorder
    }

    /// Why an Always-on operation failed.
    enum Failure: String, Sendable, CaseIterable {
        /// The microphone could not start.
        case start
        /// The library refused a write.
        case journal
        /// The voice detector or the speech service was lost.
        case speech
        /// The library refused a retention sweep, or could not count what one would erase.
        case retention
        /// The library refused Delete All or Erase Immediately.
        case deleteAll
        /// The library could not say which conversations wait for a transcript, or drop one without words.
        case transcript
    }

    static func state(_ state: AlwaysOnState, source: Source) -> String {
        "alwaysOn state=\(state.code) reasons=\(state.reasonCodes.joined(separator: ",")) source=\(source.rawValue)"
    }

    static func piece(seconds: Int) -> String { "alwaysOn piece seconds=\(seconds)" }

    static func conversation(seconds: Int) -> String { "alwaysOn conversation seconds=\(seconds)" }

    /// A conversation's transcript was written. Whether it has any words, never how many.
    static func transcript(words: Bool) -> String { "alwaysOn conversation words=\(words ? 1 : 0)" }

    static func retention(_ result: AlwaysOnRetentionResult) -> String {
        "alwaysOn retention conversations=\(result.conversations) audio=\(result.audio)"
    }

    static func failed(_ failure: Failure) -> String { "alwaysOn failed reason=\(failure.rawValue)" }

    /// Quit's bound passed before the store answered (D6.8, Quit).
    static let drainTimedOut = "alwaysOn drain timedOut=1"
}
