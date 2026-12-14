import AppKit
import HaloUI

final class QuickAskPanel: NSPanel {
    var onOpenInHalo: () -> Void = {}
    var onHide: () -> Void = {}
    var onNewChat: () -> Void = {}
    /// ⌘. stops the reply writing in this chat; ⇧⌘A opens Attach Files… for the composer.
    var onStop: () -> Bool = { false }
    var onAttach: () -> Void = {}
    var copyAnswerAction: () -> (() -> Void)? = { nil }

    init() {
        super.init(
            contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered, defer: false)
        title = "Quick Ask"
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

    @objc func copyAskAnswer(_ sender: Any?) { copyAnswerAction()?() }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(copyAskAnswer(_:)) { return copyAnswerAction() != nil }
        return super.validateMenuItem(menuItem)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers == [.shift, .command],
            event.charactersIgnoringModifiers?.lowercased() == LibraryShortcuts.copyAnswer.key
        {
            guard let copy = copyAnswerAction() else { return false }
            copy()
            return true
        }
        if modifiers == [.shift, .command], event.charactersIgnoringModifiers?.lowercased() == "a" {
            onAttach()
            return true
        }
        if modifiers == [.option, .command],
            event.charactersIgnoringModifiers?.lowercased() == LibraryShortcuts.newAskChat.key
        {
            onNewChat()
            return true
        }
        if modifiers == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "j":
                onOpenInHalo()
                return true
            case "w":
                onHide()
                return true
            case ".":
                return onStop()
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}
