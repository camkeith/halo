import AppKit
import HaloUI
import SwiftUI

/// The main window: SwiftUI content in an AppKit-owned window (design.md D4).
final class MainWindowController {
    private let window: NSWindow

    init() {
        let hosting = NSHostingController(rootView: MainWindowView())
        // Bridges the navigation title and toolbar, including the sidebar toggle, to the window.
        hosting.sceneBridgingOptions = .all
        // The window must exist before the hosting controller is assigned; NSWindow(contentViewController:)
        // leaves the title "Untitled" and the window without a toolbar.
        let window = NSWindow(
            contentRect: .zero,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = hosting
        // A window created in code is released on close by default, which would break reopening it.
        window.isReleasedWhenClosed = false
        // After the content is set, so a saved frame replaces the centered one.
        window.center()
        window.setFrameAutosaveName("HaloMainWindow")
        self.window = window
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
    }
}
