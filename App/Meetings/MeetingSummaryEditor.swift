import Foundation
import HaloCore
import HaloData
import HaloUI

/// The store calls that change a written summary. `LocalStore` conforms; tests open a temporary one.
nonisolated protocol MeetingSummaryEditing: Sendable {
    func editMeetingSummaryLine(id: String, _ edit: MeetingSummaryEdit, at time: Date) async throws -> String?
    func undoChangeSet(id: String, at time: Date) async throws -> UndoResult
}

extension LocalStore: MeetingSummaryEditing {}

/// Edits from the Summary tab and from Action items. Both write the same line through the change journal, so one
/// Undo in the window reverts it wherever it was made. It lives as long as the window, so an Undo still works after
/// the page that made the edit closed.
@MainActor final class MeetingSummaryEditor {
    private let store: any MeetingSummaryEditing
    private let undoManager: @MainActor () -> UndoManager?
    private let now: @MainActor () -> Date

    init(
        store: any MeetingSummaryEditing, undoManager: @escaping @MainActor () -> UndoManager?,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.store = store
        self.undoManager = undoManager
        self.now = now
    }

    /// Writes an edit; false when `action` is not one.
    @discardableResult func apply(_ action: MeetingSummaryAction) async -> Bool {
        let (lines, edit, name): ([String], MeetingSummaryEdit, String)
        switch action {
        case .edit(let id, let text): (lines, edit, name) = ([id], .text(text), "Edit Summary")
        case .setOwner(let id, let owner): (lines, edit, name) = ([id], .owner(owner), "Change Owner")
        case .setDueDay(let id, let day): (lines, edit, name) = ([id], .dueDay(day), "Change Due Date")
        case .setStatus(let id, let status):
            (lines, edit, name) = (
                [id], .status(ActionItemStatus(rawValue: status.rawValue) ?? .open),
                status == .done ? "Complete Action Item" : "Change Status"
            )
        case .remove(let id): (lines, edit, name) = ([id], .remove, "Remove Summary Line")
        case .add(let ids): (lines, edit, name) = (ids, .status(.open), ids.count == 1 ? "Add Action Item" : "Add All")
        case .dismiss(let id): (lines, edit, name) = ([id], .status(.dismissed), "Dismiss Suggestion")
        case .summarize, .cancel, .openModels, .play, .exportMarkdown, .exportPDF: return false
        }
        var sets: [String] = []
        do {
            for line in lines {
                if let set = try await store.editMeetingSummaryLine(id: line, edit, at: now()) { sets.append(set) }
            }
        } catch {
            HaloLog.app.notice("meeting summary edit failed")
        }
        guard !sets.isEmpty else { return true }
        // One Undo takes back everything one click did.
        undoManager()?.beginUndoGrouping()
        for set in sets { registerUndo(set, name: name) }
        undoManager()?.endUndoGrouping()
        return true
    }

    /// Undo reverts the change set; the revert is itself a change set, which Redo reverts in turn.
    func registerUndo(_ changeSet: String, name: String) {
        undoManager()?.registerUndo(withTarget: self) { editor in
            MainActor.assumeIsolated {
                // Registered now, while the manager is undoing, so it lands on the other stack.
                let reverse = Reverse()
                editor.registerReverse(reverse, name: name)
                reverse.work = Task { await editor.revert(changeSet) }
            }
        }
        undoManager()?.setActionName(name)
    }

    /// The change set an Undo in progress will record.
    private final class Reverse {
        var work: Task<String?, Never>?
    }

    private func registerReverse(_ reverse: Reverse, name: String) {
        undoManager()?.registerUndo(withTarget: self) { editor in
            MainActor.assumeIsolated {
                let next = Reverse()
                editor.registerReverse(next, name: name)
                next.work = Task {
                    guard let set = await reverse.work?.value else { return nil }
                    return await editor.revert(set)
                }
            }
        }
        undoManager()?.setActionName(name)
    }

    private func revert(_ changeSet: String) async -> String? {
        // A redaction or a deletion since then removed the words, and with them the Undo.
        try? await store.undoChangeSet(id: changeSet, at: now()).recordedChangeSetID
    }
}
