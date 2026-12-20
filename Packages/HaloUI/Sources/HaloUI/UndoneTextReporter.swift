import AppKit

/// Tells every TextKit 2 text view in the app when Undo or Redo changed its text.
///
/// macOS 27.3 changes such a view's text on Undo and Redo without `didChangeText`, so whatever follows the text (a
/// binding, a note's save, SwiftUI's `TextField` and `TextEditor`) kept the text from before. This calls it for them once
/// per Undo, before `undo()` returns, and only where AppKit did not. Started once, in `main.swift`.
@MainActor public final class UndoneTextReporter: NSObject {
    /// What one Undo changed in a text: the range in the new text, and how much longer the text is.
    struct Change {
        let storage: NSTextStorage
        var range: NSRange
        var delta: Int

        /// Adds a later edit, whose range is in the text after it.
        mutating func add(_ later: NSRange, delta laterDelta: Int) {
            let start = min(range.location, later.location)
            let end = max(NSMaxRange(range) + laterDelta, NSMaxRange(later))
            range = NSRange(location: start, length: end - start)
            delta += laterDelta
        }
    }

    private static let shared = UndoneTextReporter()
    private var isStarted = false
    /// The manager that undoes or redoes now.
    private var manager: UndoManager?
    private var changes: [Change] = []

    public static func start() {
        guard !shared.isStarted else { return }
        shared.isStarted = true
        for name in [Notification.Name.NSUndoManagerWillUndoChange, .NSUndoManagerWillRedoChange] {
            shared.observe(name, #selector(willChange(_:)))
        }
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            shared.observe(name, #selector(didChange(_:)))
        }
    }

    private func observe(_ name: Notification.Name, _ selector: Selector) {
        NotificationCenter.default.addObserver(self, selector: selector, name: name, object: nil)
    }

    // Any thread may have an undo manager or a text storage; only the main thread's belong to text views.

    @objc nonisolated private func willChange(_ notification: Notification) {
        guard Thread.isMainThread, let manager = notification.object as? UndoManager else { return }
        MainActor.assumeIsolated {
            guard self.manager == nil else { return }
            self.manager = manager
            changes = []
            observe(NSTextStorage.didProcessEditingNotification, #selector(textWasEdited(_:)))
            observe(NSText.didChangeNotification, #selector(textWasReported(_:)))
        }
    }

    @objc nonisolated private func textWasEdited(_ notification: Notification) {
        guard Thread.isMainThread, let edited = notification.object as? NSTextStorage else { return }
        nonisolated(unsafe) let storage = edited
        MainActor.assumeIsolated {
            guard storage.editedMask.contains(.editedCharacters) else { return }
            if let index = changes.firstIndex(where: { $0.storage === storage }) {
                changes[index].add(storage.editedRange, delta: storage.changeInLength)
            } else {
                changes.append(Change(storage: storage, range: storage.editedRange, delta: storage.changeInLength))
            }
        }
    }

    /// AppKit reported this text itself: TextKit 1, and any macOS that does it for TextKit 2.
    @objc nonisolated private func textWasReported(_ notification: Notification) {
        guard Thread.isMainThread, let view = notification.object as? NSTextView else { return }
        MainActor.assumeIsolated { changes.removeAll { $0.storage === view.textStorage } }
    }

    @objc nonisolated private func didChange(_ notification: Notification) {
        guard Thread.isMainThread, let manager = notification.object as? UndoManager else { return }
        MainActor.assumeIsolated {
            guard self.manager === manager else { return }
            self.manager = nil
            for name in [NSTextStorage.didProcessEditingNotification, NSText.didChangeNotification] {
                NotificationCenter.default.removeObserver(self, name: name, object: nil)
            }
            let changes = self.changes
            self.changes = []
            for change in changes {
                let content = change.storage.textStorageObserver as? NSTextContentStorage
                for view in (content?.textLayoutManagers ?? []).compactMap({ $0.textContainer?.textView }) {
                    (view as? HaloTextView)?.willReportUndo(of: change.range, changeInLength: change.delta)
                    view.didChangeText()
                }
            }
        }
    }
}
