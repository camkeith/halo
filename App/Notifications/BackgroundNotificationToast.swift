import AppKit
import HaloUI
import SwiftUI

/// Presents a toast over the current display without taking focus from the frontmost app.
@MainActor final class BackgroundNotificationToast {
    private var panel: ToastPanel?

    /// The display under the pointer. In the top row the pointer stands at the display's `maxY`, which `CGRect.contains`
    /// leaves out: a notice that came then was never shown.
    static func screen(under pointer: CGPoint) -> NSScreen? {
        NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
    }

    @discardableResult func show(_ toast: NotificationToast, id: UUID) -> Bool {
        guard let screen = Self.screen(under: NSEvent.mouseLocation) else {
            dismiss()
            return false
        }
        let visible = screen.visibleFrame
        let inset = HaloTokens.Layout.contentInset
        let availableWidth = visible.width - 2 * inset
        let availableHeight = visible.height - 2 * inset
        guard availableWidth.isFinite, availableWidth >= 180, availableHeight.isFinite, availableHeight > 0 else {
            dismiss()
            return false
        }

        let width = min(360, availableWidth)
        let host = ToastHostingView(rootView: toast.id(id).frame(width: width))
        let height = ceil(host.fittingSize.height)
        guard height.isFinite, height > 0, height <= availableHeight else {
            dismiss()
            return false
        }

        let x = host.userInterfaceLayoutDirection == .rightToLeft ? visible.minX + inset : visible.maxX - inset - width
        let frame = NSRect(x: x, y: visible.minY + inset, width: width, height: height)
        let panel = self.panel ?? ToastPanel()
        self.panel = panel
        panel.contentView = host
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        return true
    }

    func dismiss() {
        panel?.orderOut(nil)
        panel?.contentView = nil
    }
}

private final class ToastPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        // AppKit resets the window level when it starts floating.
        level = .statusBar
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        animationBehavior = .none
        acceptsMouseMovedEvents = true
        sharingType = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }
}

private final class ToastHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
