import AppKit
import SwiftUI

/// The field of the palette and the switcher, in AppKit. SwiftUI has its own idea of who has the keyboard, and on a busy
/// Mac that could stay with the list behind: the field opened without the keyboard, or it took letters while Up, Down,
/// Return and Escape did nothing. Here the window and its field editor decide both.
struct CommandOverlayField: NSViewRepresentable {
    let text: String
    let prompt: String
    let label: String
    /// The overlay is closing after a click, so the field no longer asks for the keyboard.
    let isDone: Bool
    let change: @MainActor (String) -> Void
    let send: @MainActor (CommandOverlayState.Key) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> CommandOverlayTextField {
        let field = CommandOverlayTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 15)
        field.textColor = HaloTokens.Color.ink.nsColor
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: CommandOverlayTextField, context: Context) {
        context.coordinator.view = self
        if isDone { field.isUsed = true }
        if field.stringValue != text { field.stringValue = text }
        field.placeholderAttributedString = NSAttributedString(
            string: prompt,
            attributes: [
                .font: NSFont.systemFont(ofSize: 15), .foregroundColor: HaloTokens.Color.ink3.nsColor,
            ])
        field.setAccessibilityLabel(label)
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var view: CommandOverlayField

        init(_ view: CommandOverlayField) { self.view = view }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? CommandOverlayTextField else { return }
            field.isUsed = true
            view.change(field.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            let key: CommandOverlayState.Key
            switch selector {
            case #selector(NSResponder.moveUp(_:)): key = .up
            case #selector(NSResponder.moveDown(_:)): key = .down
            case #selector(NSResponder.insertNewline(_:)): key = .returnKey
            case #selector(NSResponder.cancelOperation(_:)): key = .escape
            default: return false
            }
            (control as? CommandOverlayTextField)?.isUsed = true
            view.send(key)
            return true
        }
    }
}

/// Takes the keyboard when it comes into the window and gives it back to the view that had it.
final class CommandOverlayTextField: NSTextField {
    /// Set by the first key or a click on a row. From then on the field never asks for the keyboard again: a command may have given it to
    /// a note or to the search field.
    var isUsed = false
    private weak var previous: NSView?
    private var asking: Task<Void, Never>?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        asking?.cancel()
        guard let window else { return }
        previous = Self.owner(of: window.firstResponder)
        // SwiftUI may still settle an earlier change of focus and take the keyboard back, so ask for one second.
        asking = Task { [weak self] in
            for _ in 0..<20 {
                guard let self, !Task.isCancelled, !isUsed, let window = self.window else { return }
                if currentEditor() == nil { window.makeFirstResponder(self) }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow == nil, let window, let previous else { return }
        // After this update, and only if nothing else took the keyboard meanwhile.
        Task { [weak window, weak previous] in
            guard let window, window.firstResponder === window, let previous, previous.window === window else { return }
            window.makeFirstResponder(previous)
        }
    }

    /// The view behind a responder: a field for its editor, and what the other overlay took the keyboard from.
    private static func owner(of responder: NSResponder?) -> NSView? {
        var view = responder as? NSView
        if let editor = view as? NSTextView, editor.isFieldEditor { view = editor.delegate as? NSView }
        if let field = view as? CommandOverlayTextField { return field.previous }
        return view
    }
}
