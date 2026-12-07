import AppKit
import HaloUI
import Observation
import SwiftUI

/// The main window: SwiftUI content in an AppKit-owned window (design.md D4).
final class MainWindowController {
    let window: NSWindow
    private let model: LibraryWindowModel

    /// The window shows `model`'s state; its Undo and Redo go through this window's undo manager (D12).
    init(model: LibraryWindowModel) {
        self.model = model
        let window = Self.makeHosting(
            MainWindowHost(model: model, actions: model.makeActions(), ownerView: LibraryOwnerViews.make()))
        // After the content and size are set, so a saved frame replaces the centered default one.
        window.center()
        window.setFrameAutosaveName("HaloMainWindow")
        self.window = window
        model.undoManager = { [weak window] in window?.undoManager }
    }

    /// The main window without a saved frame and with an empty library snapshot. The snapshot tool and tests use
    /// it directly, so they never open the real library (fix-main-window-chrome D4).
    static func makeWindow() -> NSWindow {
        makeHosting(FixedWindowHost(initial: LibraryWindowState()))
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
    }

    /// A menu command for this window (D14); the caller has shown it.
    func perform(_ command: LibraryMenuCommand) {
        model.perform(command)
    }

    private static func makeHosting<Content: View>(_ root: Content) -> NSWindow {
        let hosting = NSHostingController(rootView: root)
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
        // NavigationSplitView does not pass the detail's ideal width on to the window, so the first-launch
        // size comes from tokens (design.md R17). Set after the content, which resizes the window to SwiftUI's
        // ideal size. The minimum size comes from MainWindowView's minimum frame: the hosting controller
        // overwrites contentMinSize with SwiftUI's minimum after layout.
        window.setContentSize(
            NSSize(width: HaloTokens.Layout.mainWindowWidthIdeal, height: HaloTokens.Layout.mainWindowHeightIdeal)
        )
        return window
    }
}

private struct MainWindowHost: View {
    @Bindable var model: LibraryWindowModel
    let actions: LibraryActions
    let ownerView: @MainActor (LibraryItemRef) -> AnyView?

    var body: some View {
        MainWindowView(state: $model.state, actions: actions, ownerView: ownerView)
    }
}

/// A window that never opens the library: the empty shipping state, navigable in place.
private struct FixedWindowHost: View {
    @State var initial: LibraryWindowState

    var body: some View {
        MainWindowView(state: $initial)
    }
}
