import AppKit
import HaloUI

final class QuickAskPanel: NSPanel {
    var onOpenInHalo: () -> Void = {}
    var onHide: () -> Void = {}
    var onNewChat: () -> Void = {}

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

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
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
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}
