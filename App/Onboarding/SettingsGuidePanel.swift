import AppKit
import HaloPlatform
import HaloUI
import SwiftUI

/// The Settings guide (design.md D7): a small non-activating panel at the top right of the screen that shows the
/// written path to a System Settings pane and the live state, so the user never loses their place. It never
/// covers the center of the screen, where System Settings opens, and closes itself when it stops being useful.
final class SettingsGuidePanel: NSPanel {
    /// What the panel reacts to while it is shown.
    enum Event: Equatable, Sendable {
        case appActivated(bundleID: String?)
        case appTerminated(bundleID: String?)
        /// The onboarding or Diagnostics window became key.
        case haloBecameActive
    }

    nonisolated static let settingsBundleID = "com.apple.systempreferences"

    /// Closes when Halo comes back, when System Settings quits, or when any app other than Halo and System Settings
    /// comes forward, so the panel never floats over unrelated work.
    nonisolated static func shouldClose(event: Event) -> Bool {
        switch event {
        case .appActivated(let id): id != settingsBundleID && id != Bundle.main.bundleIdentifier
        case .appTerminated(let id): id == settingsBundleID
        case .haloBecameActive: true
        }
    }

    /// Room around the guide for its popover shadow (DESIGN.md: 0 8 24 at 14 percent).
    private static let shadowMargin = HaloTokens.Spacing.xl2
    /// The guide's distance from the visible frame's top and trailing edges.
    private static let edgeInset = HaloTokens.Spacing.xl2

    /// The onboarding or Diagnostics window; set after the panel when the window is made later.
    weak var anchorWindow: NSWindow?
    private let hosting: NSHostingView<GuideContent>
    private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    /// The pane the guide is showing, nil while hidden.
    private(set) var pane: SystemSettingsPane?

    /// The panel shows on the screen of `anchorWindow` (the onboarding or Diagnostics window).
    init(anchorWindow: NSWindow?) {
        self.anchorWindow = anchorWindow
        hosting = FirstMouseHostingView(rootView: GuideContent())
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        becomesKeyOnlyIfNeeded = true
        // A panel hides when its app deactivates by default, which is exactly when System Settings comes forward.
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        // The SwiftUI content draws the popover shadow; the window server's shadow would be a second one.
        hasShadow = false
        contentView = hosting
    }

    /// Shows the written path for `pane` with "Waiting for macOS", or `lines` in its place (Allow All Apps on
    /// 27.3). A pane without guide lines shows nothing.
    func show(pane: SystemSettingsPane, regime: PermissionRegime, lines: [String]? = nil) {
        let appName = FileManager.default.displayName(atPath: Bundle.main.bundlePath)
        let lines = lines ?? pane.guideLines(regime: regime, appName: appName)
        guard !lines.isEmpty else { return }
        self.pane = pane
        render(title: Self.title(pane, regime: regime), lines: lines, phase: .waiting)
        if observers.isEmpty { startObserving() }
        orderFrontRegardless()
    }

    /// The Any app mode (add-dictation D12): the step's phase line and Back to Halo, in the same place. The step
    /// shows and hides it, so it does not close when another app comes forward, which is where the user dictates.
    func showAnywhere(_ content: AnywherePanelContent, backToHalo: @escaping @MainActor () -> Void) {
        for observer in observers { observer.center.removeObserver(observer.token) }
        observers = []
        pane = nil
        hosting.rootView = GuideContent(
            anywhere: content, backToHalo: backToHalo, close: { [weak self] in self?.close() })
        place()
        orderFrontRegardless()
    }

    /// Shows "Allowed" and Back to Halo, which brings Halo forward from the user's own click (D5, K17).
    func markAllowed() {
        render(title: hosting.rootView.title, lines: hosting.rootView.lines, phase: .granted)
    }

    override func close() {
        for observer in observers { observer.center.removeObserver(observer.token) }
        observers = []
        pane = nil
        super.close()
    }

    private static func title(_ pane: SystemSettingsPane, regime: PermissionRegime) -> String {
        switch pane {
        case .microphone: "Microphone"
        case .typing: regime.typingListName
        case .inputMonitoring: "Input Monitoring"
        case .keyboard: "Keyboard"
        case .sound: "Sound"
        case .systemAudio: "System Audio Recording"
        case .calendars: "Calendars"
        }
    }

    private func render(title: String, lines: [String], phase: PermissionPhase) {
        hosting.rootView = GuideContent(
            title: title, lines: lines, phase: phase,
            backToHalo: { NSApp.activate() },
            close: { [weak self] in self?.close() })
        place()
    }

    /// The guide's top-right corner sits `edgeInset` inside the visible frame of the anchor window's screen.
    private func place() {
        guard let screen = anchorWindow?.screen ?? NSScreen.main else { return }
        let size = hosting.fittingSize
        let visible = screen.visibleFrame
        let margin = Self.shadowMargin
        let origin = NSPoint(
            x: visible.maxX - Self.edgeInset - size.width + margin,
            y: visible.maxY - Self.edgeInset + margin - size.height)
        setFrame(NSRect(origin: origin, size: size), display: true)
    }

    private func startObserving() {
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.didActivateApplicationNotification) { notification in
            .appActivated(bundleID: Self.bundleID(notification))
        }
        observe(workspace, NSWorkspace.didTerminateApplicationNotification) { notification in
            .appTerminated(bundleID: Self.bundleID(notification))
        }
        let panel = ObjectIdentifier(self)
        observe(NotificationCenter.default, NSWindow.didBecomeKeyNotification) { notification in
            (notification.object as AnyObject?).map(ObjectIdentifier.init) == panel ? nil : .haloBecameActive
        }
    }

    /// The event is read from the notification where it arrives; only the decision runs on the main actor.
    private func observe(
        _ center: NotificationCenter, _ name: Notification.Name, _ event: @escaping @Sendable (Notification) -> Event?
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
            guard let event = event(notification), Self.shouldClose(event: event) else { return }
            MainActor.assumeIsolated { self?.close() }
        }
        observers.append((center, token))
    }

    nonisolated private static func bundleID(_ notification: Notification) -> String? {
        (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
    }
}

/// The guide with room for its popover shadow.
private struct GuideContent: View {
    var title = ""
    var lines: [String] = []
    var phase = PermissionPhase.waiting
    /// The Any app mode's content; nil for a pane's written path.
    var anywhere: AnywherePanelContent?
    var backToHalo: @MainActor () -> Void = {}
    var close: @MainActor () -> Void = {}

    var body: some View {
        Group {
            if let anywhere {
                AnywhereGuideView(content: anywhere, backToHalo: backToHalo)
            } else {
                SettingsGuideView(title: title, lines: lines, phase: phase, backToHalo: backToHalo, close: close)
            }
        }
        // One shadow from the flattened card, so the hallmark chip and buttons inside cast none of their own.
        .compositingGroup()
        .shadow(color: .black.opacity(0.14), radius: 12, x: 0, y: 8)
        .padding(HaloTokens.Spacing.xl2)
    }
}

/// The panel never becomes key on its own, so its buttons take the first click.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
