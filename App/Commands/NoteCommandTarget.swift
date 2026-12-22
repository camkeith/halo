import AppKit
import HaloCore
import HaloData
import HaloUI

/// The note a voice command read, and where its result goes (add-voice-commands D5, D9). It holds the text the command
/// works on and lives only as long as the panel.
@MainActor final class NoteCommandTarget {
    /// What had the keyboard when the command began.
    enum Capture {
        case note(NoteCommandTarget)
        /// A note that takes no text now: the Reading view, or a library that cannot save yet.
        case reading, readOnly
        case elsewhere
    }

    enum Outcome: Equatable {
        case applied
        /// The selected text is not what the command read.
        case textChanged
        /// The note is closed, in Trash, behind another view or read-only.
        case unavailable
        /// The panel closed while the note was busy.
        case dropped
    }

    static let actionName = "Voice Command"

    let noteID: String
    let kind: CommandJob.Kind
    let source: String
    /// The parts of `source` that came from outside (third-party and mixed runs), as UTF-16 offsets into it.
    let outside: [Range<Int>]
    /// The selection or the caret on the screen; the panel opens beside it.
    let anchor: CGRect
    private let selection: NSRange
    private weak var view: HaloTextView?
    private let coordinator: NotesCoordinator

    var window: NSWindow? { view?.window }

    static func capture(
        _ responder: NSResponder?, coordinator: NotesCoordinator?
    ) -> Capture {
        guard let view = responder as? HaloTextView, let coordinator else { return .elsewhere }
        guard view.readingRenderer == nil else { return .reading }
        // A view that another view of the note left behind gets its session back first.
        view.willInteract?()
        guard let session = coordinator.session(for: view) else { return .elsewhere }
        guard view.isEditable || view.isBusy else { return .readOnly }
        return .note(NoteCommandTarget(view: view, noteID: session.noteID, coordinator: coordinator))
    }

    private init(view: HaloTextView, noteID: String, coordinator: NotesCoordinator) {
        self.view = view
        self.noteID = noteID
        self.coordinator = coordinator
        // A native copy: the view's string follows its storage.
        var text = view.string
        text.makeContiguousUTF8()
        let range = view.selectedRange()
        let selected = (text as NSString).substring(with: range)
        // Nothing but spaces is no text to change.
        let scope: NSRange
        if selected.allSatisfy(\.isWhitespace) {
            kind = .write
            source = text
            selection = NSRange(location: NSMaxRange(range), length: 0)
            scope = NSRange(location: 0, length: (text as NSString).length)
        } else {
            kind = .change
            source = selected
            selection = range
            scope = range
        }
        outside = Self.outside(view.taintRuns, in: scope)
        anchor = Self.anchor(of: range, in: view)
    }

    /// Writes `text` over the selection, or at the cursor, as one edit that one Undo reverses. The note is saved
    /// first; from the checks to the edit nothing is awaited, so no typing can slip in between.
    func apply(_ text: String, isWanted: @MainActor () -> Bool) async -> Outcome {
        guard let view else { return .unavailable }
        view.willInteract?()
        repeat {
            await view.waitUntilNotBusy()
            guard isWanted() else { return .dropped }
            // The note keeps its own warning when this fails.
            await coordinator.session(for: view)?.flush()
            guard let record = try? await coordinator.store.noteRecord(id: noteID), !record.isTrashed else {
                return isWanted() ? .unavailable : .dropped
            }
            guard isWanted() else { return .dropped }
        } while view.isBusy
        guard view.window != nil, view.isEditable, view.readingRenderer == nil, coordinator.canWriteNotes(),
            coordinator.session(noteID: noteID)?.view === view
        else { return .unavailable }
        if view.hasMarkedText() { view.unmarkText() }

        let note = view.string as NSString
        let range: NSRange
        let replacement: String
        let label: EditorTaint
        switch kind {
        case .change:
            guard NSMaxRange(selection) <= note.length,
                (note.substring(with: selection) as NSString).isEqual(to: source)
            else { return .textChanged }
            (range, replacement) = (selection, text)
            label = Self.label(of: view.taintRuns, in: selection)
        case .write:
            let caret = note.isEqual(to: source) ? selection.location : NSMaxRange(view.selectedRange())
            let place = CommandPlacement.insertion(text, at: caret, in: note as String)
            range = NSRange(location: place.range.lowerBound, length: place.range.count)
            replacement = place.text
            label = Self.label(of: view.taintRuns, in: NSRange(location: 0, length: note.length))
        }
        return insert(replacement, over: range, label: label, in: view) ? .applied : .unavailable
    }

    /// As `HaloTextView` groups a dictation: typing right before or after is not part of the Undo.
    private func insert(_ text: String, over range: NSRange, label: EditorTaint, in view: HaloTextView) -> Bool {
        let before = view.selectedRanges
        view.breakUndoCoalescing()
        let grouped = (view.undoManager?.groupingLevel ?? 1) == 0
        if grouped { view.undoManager?.beginUndoGrouping() }
        view.setSelectedRange(range)
        let inserted = view.insert(
            text, runs: [EditorTaintRun(start: 0, end: text.utf16.count, label: label)], actionName: Self.actionName)
        if grouped { view.undoManager?.endUndoGrouping() }
        view.breakUndoCoalescing()
        if inserted {
            view.scrollRangeToVisible(view.selectedRange())
        } else {
            view.selectedRanges = before
        }
        return inserted
    }

    /// The keyboard goes back to the note.
    func focus() {
        guard let view, let window = view.window else { return }
        window.makeFirstResponder(view)
        if NSApp.isActive { window.makeKey() }
    }

    /// The runs that are not first-party, cut to `scope` and counted from its start.
    static func outside(_ runs: [EditorTaintRun], in scope: NSRange) -> [Range<Int>] {
        runs.compactMap { run in
            guard run.label != .firstParty else { return nil }
            let start = max(run.start, scope.location)
            let end = min(run.end, NSMaxRange(scope))
            return start < end ? (start - scope.location)..<(end - scope.location) : nil
        }
    }

    /// Written by a model, so never first-party; text from outside Halo stays marked as that.
    private static func label(of runs: [EditorTaintRun], in range: NSRange) -> EditorTaint {
        runs.contains { $0.label == .thirdParty && $0.start < NSMaxRange(range) && $0.end > range.location }
            ? .thirdParty : .mixed
    }

    /// The selection from its first line to its last, as far as it shows.
    private static func anchor(of range: NSRange, in view: HaloTextView) -> CGRect {
        guard let window = view.window else { return .zero }
        let end = NSRange(location: NSMaxRange(range), length: 0)
        let rect = view.firstRect(forCharacterRange: range, actualRange: nil)
            .union(view.firstRect(forCharacterRange: end, actualRange: nil))
        let visible = window.convertToScreen(view.convert(view.visibleRect, to: nil))
        let shown = rect.intersection(visible)
        return shown.isNull ? visible : shown
    }
}
