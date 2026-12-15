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

    /// A window showing fixed content; the snapshot fixtures and tests use it directly. A check's track is drawn
    /// frozen at its first frame, so a still capture shows the segment (add-model-self-test D15).
    static func makeWindow(state: OnboardingViewState, actions: OnboardingActions) -> NSWindow {
        makeWindow(rootView: OnboardingView(state: state, actions: actions).environment(\.checkTrackFrozen, true))
    }

    private static func makeWindow(rootView: some View) -> NSWindow {
        let size = NSSize(width: HaloTokens.Onboarding.windowWidth, height: HaloTokens.Onboarding.windowHeight)
        let window = ToastContentWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let hosting = NSHostingController(rootView: window.contentWithToast(rootView))
        // The window keeps its token size: SwiftUI's own sizes would resize it.
        hosting.sizingOptions = []
        window.contentViewController = hosting
        window.title = "Set Up Halo"
        window.identifier = identifier
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        // A window created in code is released on close by default, which would break reopening it.
        window.isReleasedWhenClosed = false
        // The window has a fixed size, so its disabled zoom button would only sit there unused.
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.setContentSize(size)
        return window
    }

    let window: NSWindow
    private let model: OnboardingModel
    /// Shown and not closed since; minimizing or hiding Halo keeps it open.
    private var isOpen = false
    private var hideObservers: [any NSObjectProtocol] = []

    init(model: OnboardingModel) {
        self.model = model
        window = Self.makeWindow(model: model)
        super.init()
        window.delegate = self
        window.center()
        // Change on the Shortcuts step opens a recorder; it takes focus once drawn, so recording starts at once
        // (add-onboarding-shortcuts D8). KeyboardShortcuts keeps a new recorder from focusing until its next turn.
        model.focusRecorder = { [weak window] in
            Task { @MainActor [weak window] in
                try? await Task.sleep(for: .milliseconds(50))
                guard let window, let field = Self.searchField(in: window.contentView) else { return }
                window.makeFirstResponder(field)
            }
        }
        // Hiding Halo hides the window, so the microphone and the live checks stop with it (design.md D10).
        let center = NotificationCenter.default
        hideObservers = [
            center.addObserver(forName: NSApplication.didHideNotification, object: nil, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.model.windowDidClose() }
            },
            center.addObserver(forName: NSApplication.didUnhideNotification, object: nil, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.resumeIfShowing() }
            },
        ]
    }

    isolated deinit {
        for observer in hideObservers { NotificationCenter.default.removeObserver(observer) }
    }

    func show() {
        isOpen = true
        model.windowDidShow()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func close() {
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        isOpen = false
        model.windowWillClose()
    }

    /// A minimized window is not visible: the microphone, the live checks and the guide stop until it returns.
    func windowDidMiniaturize(_ notification: Notification) {
        model.windowDidClose()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        resumeIfShowing()
    }

    /// The first search field under `view`: the Shortcuts step's open recorder is the window's only one.
    static func searchField(in view: NSView?) -> NSSearchField? {
        guard let view else { return nil }
        if let field = view as? NSSearchField { return field }
        for subview in view.subviews {
            if let field = searchField(in: subview) { return field }
        }
        return nil
    }

    private func resumeIfShowing() {
        guard isOpen, !window.isMiniaturized else { return }
        model.windowDidShow()
    }
}

/// Renders the model's state; observation re-renders it when the model or the health report changes.
struct OnboardingHost: View {
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    let model: OnboardingModel

    var body: some View {
        OnboardingView(state: model.state, actions: model.actions)
            .onChange(of: voiceOverEnabled) { model.refreshVoiceOver() }
    }
}
