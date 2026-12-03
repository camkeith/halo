import AppKit
import HaloUI
import SwiftUI

/// The onboarding window (design.md D9): titlebar only, not resizable, 760 by 520 of content from
/// `HaloTokens.Onboarding`, moved by its background, the plate and the column painting under the transparent
/// titlebar. Closing it keeps Halo running and the step stored (D12).
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    /// The window's identifier, which Try it's key monitor checks (design.md D10).
    static let identifier = NSUserInterfaceItemIdentifier("onboarding")

    /// The live window, rendering the model's state.
    static func makeWindow(model: OnboardingModel) -> NSWindow {
        makeWindow(rootView: OnboardingHost(model: model))
    }

    /// A window showing fixed content; the snapshot fixtures and tests use it directly.
    static func makeWindow(state: OnboardingViewState, actions: OnboardingActions) -> NSWindow {
        makeWindow(rootView: OnboardingView(state: state, actions: actions))
    }

    private static func makeWindow(rootView: some View) -> NSWindow {
        let size = NSSize(width: HaloTokens.Onboarding.windowWidth, height: HaloTokens.Onboarding.windowHeight)
        let hosting = NSHostingController(rootView: rootView)
        // The window keeps its token size: SwiftUI's own sizes would resize it.
        hosting.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = hosting
        window.title = "Set Up Halo"
        window.identifier = identifier
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        // A window created in code is released on close by default, which would break reopening it.
        window.isReleasedWhenClosed = false
        window.setContentSize(size)
        return window
    }

    let window: NSWindow
    private let model: OnboardingModel

    init(model: OnboardingModel) {
        self.model = model
        window = Self.makeWindow(model: model)
        super.init()
        window.delegate = self
        window.center()
    }

    func show() {
        model.windowDidShow()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func close() {
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        model.windowDidClose()
    }
}

/// Renders the model's state; observation re-renders it when the model or the health report changes.
struct OnboardingHost: View {
    let model: OnboardingModel

    var body: some View {
        OnboardingView(state: model.state, actions: model.actions)
    }
}
