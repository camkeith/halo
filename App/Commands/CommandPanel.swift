import AppKit
import HaloUI

/// The window of the voice command panel (add-voice-commands D6): like Quick Ask it takes the keyboard without
/// activating Halo. It reads its keys itself, so Return means the same wherever the focus is, except in the command's
/// own field.
final class CommandPanel: NSPanel {
    /// Return outside the command's field; true when it was used.
    var onReturn: () -> Void = {}
    /// Return in the command's field.
    var onRunAgain: () -> Void = {}
    var onEscape: () -> Void = {}
    var onStop: () -> Void = {}
    var onCopy: () -> Void = {}

    init() {
        super.init(
            contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered, defer: false)
        title = "Voice Command"
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        isMovableByWindowBackground = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// The command's field has the focus. The result's text can have it too, but it is never editable.
    var isEditingCommand: Bool { (firstResponder as? NSTextView)?.isEditable == true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handle(event) { return }
        super.sendEvent(event)
    }

    private func handle(_ event: NSEvent) -> Bool {
        // An input method uses Return and Esc for the word it is composing.
        if (firstResponder as? any NSTextInputClient)?.hasMarkedText() == true { return false }
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        switch event.charactersIgnoringModifiers {
        case "\r", "\u{3}":
            // A key held down since the last Return is not a second one.
            guard !event.isARepeat else { return true }
            if isEditingCommand { onRunAgain() } else { onReturn() }
            return true
        case "\u{1B}":
            onEscape()
            return true
        default: return !isEditingCommand && scroll(event)
        }
    }

    /// A long result scrolls from the keyboard, wherever the focus is.
    private func scroll(_ event: NSEvent) -> Bool {
        guard let view = Self.scrollView(in: contentView), let document = view.documentView else { return false }
        let page = view.contentView.bounds.height - view.verticalPageScroll
        let distance: CGFloat
        switch event.specialKey {
        case .upArrow: distance = -2 * view.verticalLineScroll
        case .downArrow: distance = 2 * view.verticalLineScroll
        case .pageUp: distance = -page
        case .pageDown: distance = page
        case .home: distance = -document.bounds.height
        case .end: distance = document.bounds.height
        default: return false
        }
        let end = max(0, document.bounds.height - view.contentView.bounds.height)
        let y = min(max(0, view.contentView.bounds.origin.y + distance), end)
        view.contentView.scroll(to: NSPoint(x: view.contentView.bounds.origin.x, y: y))
        view.reflectScrolledClipView(view.contentView)
        return true
    }

    private static func scrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews { if let scroll = scrollView(in: child) { return scroll } }
        return nil
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "w": onEscape()
        case ".": onStop()
        case "c":
            // Selected words in the field or the result copy themselves.
            if let text = firstResponder as? NSTextView, text.selectedRange().length > 0 {
                return super.performKeyEquivalent(with: event)
            }
            onCopy()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}
