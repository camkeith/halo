import AppKit
import HaloUI
import SwiftUI

/// The meeting's window while `add-library-views`' seam is not on the branch (add-meeting-capture D16): one titled
/// window per meeting, first open 860 by 640, minimum 720 by 480, a unified toolbar with the page's menu, and the
/// page's `ground` under the toolbar. Option-Cmd-P pauses or resumes while it is key (the page's Pause button).
@MainActor final class MeetingWindowController: NSObject, NSWindowDelegate {
    static let firstSize = NSSize(width: 860, height: 640)
    static let minimumSize = NSSize(width: 720, height: 480)

    let model: MeetingPageModel
    let window: NSWindow
    /// The window closed; its owner forgets it.
    var onClose: (@MainActor () -> Void)?

    init(model: MeetingPageModel) {
        self.model = model
        window = Self.makeWindow(MeetingPageHost(model: model))
        super.init()
        window.delegate = self
        model.undoManager = window.undoManager
        model.onDeleted = { [weak self] in self?.window.close() }
    }

    /// A window over a fixed page, for snapshot entries and tests.
    static func makeWindow(state: MeetingViewState, dialog: MeetingViewDialog? = nil) -> NSWindow {
        makeWindow(MeetingView(state: state, actions: MeetingViewActions(), dialog: dialog))
    }

    private static func makeWindow<Content: View>(_ root: Content) -> NSWindow {
        let hosting = NSHostingController(rootView: root)
        // Bridges the page's title and toolbar menu to the window.
        hosting.sceneBridgingOptions = .all
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: firstSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.toolbarStyle = .unified
        window.contentViewController = hosting
        // A window created in code is released on close by default, which would break reopening it.
        window.isReleasedWhenClosed = false
        window.setContentSize(firstSize)
        window.contentMinSize = minimumSize
        window.center()
        return window
    }

    func show() {
        model.start()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        model.stop()
        onClose?()
    }
}

/// One window per meeting: Open note, Open Meeting, the notices' Open and the library rows all come here.
@MainActor final class MeetingWindows {
    private let context: MeetingPageContext
    private(set) var controllers: [String: MeetingWindowController] = [:]

    init(context: MeetingPageContext) {
        self.context = context
    }

    /// Brings meeting `id`'s window to the front, opening it the first time.
    @discardableResult
    func show(_ id: String) -> MeetingWindowController {
        if let controller = controllers[id] {
            controller.show()
            return controller
        }
        let controller = MeetingWindowController(model: MeetingPageModel(id: id, context: context))
        controller.onClose = { [weak self] in self?.controllers[id] = nil }
        controllers[id] = controller
        controller.show()
        return controller
    }

    /// Reads every open page again (a rename, a restore or the library changed).
    func refreshAll() {
        for controller in controllers.values {
            Task { await controller.model.refresh() }
        }
    }
}

private struct MeetingPageHost: View {
    let model: MeetingPageModel

    var body: some View {
        if let state = model.state {
            MeetingView(state: state, actions: model.actions)
        } else {
            // Before the first read: the page's ground, so the window never shows a band.
            Color.clear
                .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
                .accessibilityHidden(true)
        }
    }
}
