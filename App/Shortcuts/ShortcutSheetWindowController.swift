import AppKit
import HaloUI
import Observation
import SwiftUI

/// Help › Keyboard Shortcuts (add-onboarding-shortcuts D12): one window listing the user's actual keys from the
/// shortcut sheet, 480 pt wide and content-sized up to 640 pt, then scrolling. Its scroll view owns the window and
/// paints `ground` under the titlebar, with no band or separator, and the content inside the safe area. Showing it
/// again brings the same window forward.
@MainActor
final class ShortcutSheetWindowController {
    static let title = "Keyboard Shortcuts"
    static let width: CGFloat = 480
    static let maxHeight: CGFloat = 640
    /// The Settings pane Change Shortcuts… opens.
    static let settingsTab = "Dictation"

    /// The sheet the open window draws; replaced on every rebuild.
    @MainActor @Observable final class Content {
        var sheet: ShortcutSheet

        init(_ sheet: ShortcutSheet) { self.sheet = sheet }
    }

    private let makeSheet: @MainActor () -> ShortcutSheet
    private let showSettings: @MainActor (String) -> Void
    private let content: Content
    /// Whether an observation of the sheet's settings is registered, so a rebuild never registers a second one.
    private var observing = false
    private(set) var window: NSWindow?

    /// `makeSheet` builds the sheet from the stored settings and the recorded shortcuts; `showSettings` opens
    /// Settings on a pane by its label.
    init(makeSheet: @escaping @MainActor () -> ShortcutSheet, showSettings: @escaping @MainActor (String) -> Void) {
        self.makeSheet = makeSheet
        self.showSettings = showSettings
        content = Content(makeSheet())
    }

    /// What the window shows now.
    var sheet: ShortcutSheet { content.sheet }

    func show() {
        let window = window ?? makeLiveWindow()
        rebuild()
        Self.fit(window, sheet: content.sheet)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// A recorder saved a chord. Recorded chords are not observable (KeyboardShortcuts 3.1.0 keeps its change
    /// notification internal), so every recorder's `onChange` reaches this through `AppDelegate.shortcutsDidChange()`.
    func shortcutsDidChange() {
        rebuild()
    }

    /// Change Shortcuts…: Settings on the Dictation pane.
    func changeShortcuts() {
        showSettings(Self.settingsTab)
    }

    /// Builds the sheet again and, once, observes the settings it reads, so a changed setting rebuilds it too.
    private func rebuild() {
        guard !observing else {
            content.sheet = makeSheet()
            return
        }
        observing = true
        content.sheet = withObservationTracking {
            makeSheet()
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.observing = false
                self?.rebuild()
            }
        }
    }

    private func makeLiveWindow() -> NSWindow {
        let window = Self.makeWindow(
            rootView: ShortcutSheetWindowView(content: content, change: { [weak self] in self?.changeShortcuts() }))
        Self.fit(window, sheet: content.sheet)
        window.center()
        self.window = window
        return window
    }

    /// A window showing a fixed sheet; the snapshot fixtures use it.
    static func makeWindow(sheet: ShortcutSheet) -> NSWindow {
        let window = makeWindow(rootView: ShortcutSheetWindowView(content: Content(sheet), change: {}))
        fit(window, sheet: sheet)
        return window
    }

    private static func makeWindow(rootView: some View) -> NSWindow {
        let size = NSSize(width: width, height: maxHeight)
        let hosting = NSHostingController(rootView: rootView)
        // The window keeps the size `fit` gives it; SwiftUI would measure below the titlebar.
        hosting.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.contentViewController = hosting
        window.title = title
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        // A window created in code is released on close by default, which would break reopening it.
        window.isReleasedWhenClosed = false
        window.setContentSize(size)
        return window
    }

    /// Sizes the window to its content below the titlebar, up to `maxHeight`, keeping its top edge in place.
    private static func fit(_ window: NSWindow, sheet: ShortcutSheet) {
        let measure = NSHostingView(rootView: ShortcutSheetWindowView.padded(sheet: sheet).frame(width: width))
        let titlebar = window.frame.height - window.contentLayoutRect.height
        let height = min(maxHeight, (measure.fittingSize.height + titlebar).rounded(.up))
        var frame = window.frame
        guard abs(frame.height - height) > 0.5 else { return }
        frame.origin.y += frame.height - height
        frame.size = NSSize(width: width, height: height)
        window.setFrame(frame, display: window.isVisible)
    }
}

/// The window's view: a scroll view that fills the window and paints `ground` under the titlebar, holding the
/// sheet inside the safe area with the window's insets.
private struct ShortcutSheetWindowView: View {
    let content: ShortcutSheetWindowController.Content
    let change: () -> Void

    static func padded(sheet: ShortcutSheet, change: @escaping () -> Void = {}) -> some View {
        ShortcutSheetView(sheet: sheet, change: change)
            .padding(.horizontal, HaloTokens.Spacing.xl3)
            .padding(.top, HaloTokens.Spacing.lg)
            .padding(.bottom, HaloTokens.Spacing.xl2)
    }

    var body: some View {
        ScrollView {
            Self.padded(sheet: content.sheet, change: change)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
    }
}
