import AppKit
import HaloUI
import Observation
import SwiftUI

/// A Halo content window with a toast layer in its view tree.
@MainActor final class ToastContentWindow: NSWindow {
    @Observable final class Presentation {
        struct Item {
            let card: AnyView
            let id: UUID
        }

        fileprivate(set) var item: Item?
    }

    let toastPresentation = Presentation()
    var appearanceObservation: NSKeyValueObservation?
    /// The window opens with no text being edited. AppKit gives a window's first focus to its first field, which in a note
    /// is the title with its text selected, where a stray key would replace it.
    var opensWithoutEditing = false

    override func makeKeyAndOrderFront(_ sender: Any?) {
        let unfocused = firstResponder === self
        super.makeKeyAndOrderFront(sender)
        if opensWithoutEditing, unfocused, (firstResponder as? NSTextView)?.isFieldEditor == true {
            makeFirstResponder(nil)
        }
    }

    func contentWithToast<Content: View>(_ content: Content, isSelected: @escaping () -> Bool = { true }) -> some View {
        ToastWindowContent(content: content, presentation: toastPresentation, isSelected: isSelected)
    }
}

private struct ToastWindowContent<Content: View>: View {
    let content: Content
    let presentation: ToastContentWindow.Presentation
    let isSelected: () -> Bool

    var body: some View {
        content.overlay(alignment: .bottomTrailing) {
            if isSelected(), let item = presentation.item {
                item.card.id(item.id)
                    .padding(HaloTokens.Layout.contentInset)
            }
        }
    }
}

/// Moves the card between owned windows while leaving their controllers and responders in place.
@MainActor final class WindowNotificationToast {
    private weak var window: ToastContentWindow?
    private var id: UUID?

    @discardableResult func show(_ toast: some View, id: UUID, in window: NSWindow) -> Bool {
        guard let target = window as? ToastContentWindow else { return false }
        if self.window !== target { dismiss() }
        self.window = target
        self.id = id
        target.toastPresentation.item = .init(card: AnyView(toast), id: id)
        return true
    }

    func dismiss() {
        if let window, window.toastPresentation.item?.id == id {
            window.toastPresentation.item = nil
        }
        window = nil
        id = nil
    }
}
