import Foundation
import HaloData

/// The Settings panes' Undo (add-personalization D16): each committed change set is one action on the window's undo
/// manager, named by `ChangeMessage.undoName(forKey:)` apart from the journal's past-tense text, so Edit › Undo reads
/// "Undo Add Word".
@MainActor enum PaneUndo {
    /// Registers `undo` for one change set as its own group, so it is one Undo whatever else the event did.
    static func register(
        _ undoManager: UndoManager?, messageKey: String, undo: @escaping @MainActor () -> Void
    ) {
        guard let undoManager else { return }
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: Target.shared) { _ in
            MainActor.assumeIsolated { undo() }
        }
        undoManager.setActionName(ChangeMessage.undoName(forKey: messageKey) ?? "")
        undoManager.endUndoGrouping()
    }

    /// The undo manager's target: actions are closures, so one shared object serves every registration.
    private final class Target: NSObject, Sendable {
        static let shared = Target()
    }
}
