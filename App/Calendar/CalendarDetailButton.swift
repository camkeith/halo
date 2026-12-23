import AppKit
import HaloUI
import SwiftUI

/// One action in a popover or the Day ledger (add-calendar-views D12, D13): the graphite primary that Return performs,
/// or a plain button with the hover fill step. An AppKit button, so the popover's own key handler reaches it.
struct CalendarDetailActionButton: View {
    let title: String
    let help: String
    var isPrimary = false
    var copySymbol: String?
    var focusOnMount = false
    /// Show More and "and 7 more": no key and no Event menu item reaches them, so Tab does in both keyboard modes.
    var isDisclosure = false
    /// A URL: leading, and cut in the middle when it is wider than the column, with all of it in the tooltip.
    var isLink = false
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        CalendarDetailNativeButton(
            title: title, help: help, isPrimary: isPrimary, copySymbol: copySymbol, focusOnMount: focusOnMount,
            isDisclosure: isDisclosure, isLink: isLink, action: action
        )
        .modifier(CalendarRowHover(reduceMotion: reduceMotion, isSelected: isPrimary))
    }
}

private struct CalendarDetailNativeButton: NSViewRepresentable {
    let title: String
    let help: String
    let isPrimary: Bool
    let copySymbol: String?
    let focusOnMount: Bool
    let isDisclosure: Bool
    let isLink: Bool
    let action: () -> Void

    func makeNSView(context: Context) -> CalendarDetailButton {
        let button = CalendarDetailButton(
            title: title, target: context.coordinator, action: #selector(Coordinator.press))
        button.focusOnMount = focusOnMount
        button.controlSize = .small
        return button
    }

    func updateNSView(_ button: CalendarDetailButton, context: Context) {
        button.title = title
        button.isDisclosure = isDisclosure
        button.isBordered = isPrimary
        button.bezelColor = isPrimary ? HaloTokens.Color.graphite.nsColor : nil
        // A borderless title takes the system's secondary color, which reads as disabled (3.95:1 in light).
        button.contentTintColor = isPrimary || copySymbol != nil ? nil : HaloTokens.Color.ink.nsColor
        button.keyEquivalent = isPrimary ? "\r" : ""
        button.copies = copySymbol != nil
        if let copySymbol {
            button.image = NSImage(systemSymbolName: copySymbol, accessibilityDescription: title)
            button.imagePosition = .imageOnly
            button.keyEquivalent = "c"
            button.keyEquivalentModifierMask = .command
            button.setAccessibilityLabel(title)
        }
        if isLink {
            button.alignment = .left
            button.lineBreakMode = .byTruncatingMiddle
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        button.toolTip = isLink ? "\(title)\n\(help)" : help
        button.setAccessibilityHelp(help)
        context.coordinator.action = action
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject {
        var action: (() -> Void)?
        @objc func press() { action?() }
    }
}

final class CalendarDetailButton: NSButton {
    var isDisclosure = false
    var focusOnMount = false
    /// Its ⌘C yields to a text selection, and to other windows.
    var copies = false

    /// A click acts without taking focus from the popover's root, so the arrows and Return keep their meaning.
    override var acceptsFirstResponder: Bool { isEnabled && NSApp.currentEvent?.type != .leftMouseDown }

    /// Outside a popover's own Tab order, the system's Keyboard navigation setting decides.
    override var canBecomeKeyView: Bool {
        (isDisclosure || NSApp.isFullKeyboardAccessEnabled) && super.canBecomeKeyView
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard focusOnMount, let window else { return }
        focusOnMount = !window.makeFirstResponder(self)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if copies {
            guard event.windowNumber == window?.windowNumber else { return false }
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "c",
                let text = window?.firstResponder as? NSTextView, text.selectedRange().length > 0
            {
                return false
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}
