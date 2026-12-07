import Foundation

/// The Settings panes' Undo (add-personalization D16): each committed change set is one action on the window's undo
/// manager, named per message key apart from the journal's past-tense text, so Edit › Undo reads "Undo Add Word".
@MainActor enum PaneUndo {
    static let names: [String: String] = [
        "added-word": "Add Word",
        "edited-word": "Edit Word",
        "starred-word": "Star Word",
        "removed-word": "Remove Word",
        "imported-words": "Import Words",
        "cleared-learned-words": "Clear Learned Words",
        "deleted-all-words": "Delete All Words",
        "learned-words": "Learn Words",
        "added-snippet": "Add Snippet",
        "edited-snippet": "Edit Snippet",
        "removed-snippet": "Remove Snippet",
        "imported-snippets": "Import Snippets",
    ]

    /// Registers `undo` for one change set as its own group, so it is one Undo whatever else the event did.
    static func register(
        _ undoManager: UndoManager?, messageKey: String, undo: @escaping @MainActor () -> Void
    ) {
        guard let undoManager else { return }
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: Target.shared) { _ in
            MainActor.assumeIsolated { undo() }
        }
        undoManager.setActionName(names[messageKey] ?? "")
        undoManager.endUndoGrouping()
    }

    /// The undo manager's target: actions are closures, so one shared object serves every registration.
    private final class Target: NSObject, Sendable {
        static let shared = Target()
    }
}
