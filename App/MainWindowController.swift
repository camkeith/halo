import AppKit
import HaloUI
import Observation
import SwiftUI

/// The main window: SwiftUI content in an AppKit-owned window (design.md D4).
final class MainWindowController {
    private let window: NSWindow
    private let live: LibraryLive

    /// `actions` carries the store and Settings work the window asks for. Until `LibraryWindowModel` (task 10.1)
    /// owns the state, this controller holds it and the App replaces its snapshot.
    init(actions: LibraryActions) {
        let live = LibraryLive()
        self.live = live
        let window = Self.makeHosting(MainWindowHost(live: live, actions: actions))
        // After the content and size are set, so a saved frame replaces the centered default one.
        window.center()
        window.setFrameAutosaveName("HaloMainWindow")
        self.window = window
    }

    /// The main window without a saved frame and with an empty library snapshot. The snapshot tool and tests use
    /// it directly, so they never open the real library (fix-main-window-chrome D4).
    static func makeWindow() -> NSWindow {
        makeHosting(FixedWindowHost(initial: LibraryWindowState()))
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
    }

    /// Replaces the list the open window shows. An empty snapshot is the state before a store has answered.
    func apply(_ snapshot: LibrarySnapshot) {
        live.state.snapshot = snapshot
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

/// The live window's state. Its snapshot starts empty; the app replaces it when a store is open.
@Observable private final class LibraryLive {
    var state = LibraryWindowState()
}

private struct MainWindowHost: View {
    @Bindable var live: LibraryLive
    let actions: LibraryActions

    var body: some View {
        MainWindowView(state: $live.state, actions: actions)
    }
}

/// A window that never opens the library: the empty shipping state, navigable in place.
private struct FixedWindowHost: View {
    @State var initial: LibraryWindowState

    var body: some View {
        MainWindowView(state: $initial)
    }
}
