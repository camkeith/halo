import Foundation
import HaloCore

/// A text field inside Halo that takes dictation directly: the Ask composer (add-ask D13). Its words go to `insert`,
/// with no AX read, no pasteboard read or write and no key post.
public struct InProcessTarget: Sendable {
    /// Stable for the same field and window across provider reads. A different draft target needs a different ID.
    public let id: UUID
    /// Halo itself, for history, cleanup routing and the inserted state.
    public let app: FrontmostApp
    /// Inserts at the field's selection (`insertText`) and returns true only if the field accepted the words.
    /// The marks say where the words came from; none means unknown (add-agent-memory D4).
    public let insert: @MainActor @Sendable (String, [AskInputSpan]) -> Bool

    public init(
        id: UUID, app: FrontmostApp, insert: @escaping @MainActor @Sendable (String, [AskInputSpan]) -> Bool
    ) {
        self.id = id
        self.app = app
        self.insert = insert
    }
}

/// What shows a dictation: the floating bar or the island (`system`), or the composer's own live capsule
/// (`composer`, add-ask D13).
public enum DictationPresenter: Sendable, Equatable {
    case system, composer
}
