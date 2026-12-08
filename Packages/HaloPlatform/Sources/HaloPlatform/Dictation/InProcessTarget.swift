import Foundation

/// A text field inside Halo that takes dictation directly: the Ask composer (add-ask D13). Its words go to `insert`,
/// with no AX read, no pasteboard read or write and no key post.
public struct InProcessTarget: Sendable {
    /// Halo itself, for history, cleanup routing and the inserted state.
    public var app: FrontmostApp
    /// Inserts the words at the field's selection (`insertText`).
    public var insert: @MainActor @Sendable (String) -> Void

    public init(app: FrontmostApp, insert: @escaping @MainActor @Sendable (String) -> Void) {
        self.app = app
        self.insert = insert
    }
}

/// What shows a dictation: the floating bar or the island (`system`), or the composer's own live capsule
/// (`composer`, add-ask D13).
public enum DictationPresenter: Sendable, Equatable {
    case system, composer
}
