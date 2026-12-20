import AppKit
import HaloData
import HaloUI
import SwiftUI

/// A lease belongs to one mounted owner. Releasing a withdrawal gives the new owner a different lease.
final class GraphPresentationAccess {
    let fence: GraphPresentationFence
    let id: UUID
    weak var ownerWindow: NSWindow?
    private var attached = true

    init(fence: GraphPresentationFence, id: UUID) {
        self.fence = fence
        self.id = id
    }

    var isCurrent: Bool { attached && fence.presentationID == id }

    fileprivate func retire() { attached = false }
}

extension EnvironmentValues {
    @Entry var graphPresentationAccess: GraphPresentationAccess?
    /// Holds People and Inbox reads while a dictation is being finished, as the canvas holds its own.
    @Entry var graphAdmission: GraphCanvasAdmission?
}

/// The store can revoke the native subtree synchronously, independently of SwiftUI reconciliation.
struct GraphProtectedPresentation: NSViewRepresentable {
    let fence: GraphPresentationFence
    let content: () -> AnyView

    func makeNSView(context: Context) -> GraphProtectedHost {
        GraphProtectedHost(fence: fence, content: content)
    }

    func updateNSView(_ view: GraphProtectedHost, context: Context) {
        view.update(content)
    }

    static func dismantleNSView(_ view: GraphProtectedHost, coordinator: ()) {
        view.dismantle()
    }
}

final class GraphProtectedHost: NSView {
    private let fence: GraphPresentationFence
    private var content: () -> AnyView
    private var observation: UUID?
    private var hosting: NSHostingView<AnyView>?
    private var access: GraphPresentationAccess?

    init(fence: GraphPresentationFence, content: @escaping () -> AnyView) {
        self.fence = fence
        self.content = content
        super.init(frame: .zero)
        observation = fence.observe { [weak self] id in self?.replace(id) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func update(_ content: @escaping () -> AnyView) {
        self.content = content
        if let access, access.isCurrent { hosting?.rootView = root(access) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window { access?.ownerWindow = window }
    }

    func dismantle() {
        if let observation { fence.removeObserver(observation) }
        observation = nil
        retire()
    }

    private func replace(_ id: UUID?) {
        retire()
        guard let id else { return }
        let access = GraphPresentationAccess(fence: fence, id: id)
        access.ownerWindow = window
        let view = NSHostingView(rootView: root(access))
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        view.sizingOptions = []
        addSubview(view)
        hosting = view
        self.access = access
    }

    private func root(_ access: GraphPresentationAccess) -> AnyView {
        AnyView(
            content()
                .environment(\.graphPresentationAccess, access)
                .frame(maxWidth: .infinity, maxHeight: .infinity))
    }

    private func retire() {
        access?.retire()
        access = nil
        guard let hosting else { return }
        hosting.isHidden = true
        if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: hosting) {
            window?.makeFirstResponder(nil)
        }
        Self.clearNativeContent(in: hosting)
        hosting.rootView = AnyView(EmptyView())
        hosting.removeFromSuperview()
        self.hosting = nil
    }

    private static func clearNativeContent(in view: NSView) {
        if let canvas = view as? GraphCanvasView { canvas.retire() }
        if let editor = view as? HaloTextView {
            editor.setSelectedRange(NSRange(location: 0, length: 0))
            editor.string = ""
            editor.setAccessibilityLabel(nil)
        }
        for child in view.subviews { clearNativeContent(in: child) }
    }
}

/// Graph-owned sheets and popovers can have their own AppKit window.
struct GraphProtectedTransient: NSViewRepresentable {
    @Environment(\.graphPresentationAccess) private var access

    func makeNSView(context: Context) -> GraphTransientAnchor {
        GraphTransientAnchor(access: access)
    }

    func updateNSView(_ view: GraphTransientAnchor, context: Context) {}

    static func dismantleNSView(_ view: GraphTransientAnchor, coordinator: ()) { view.stop() }
}

final class GraphTransientAnchor: NSView {
    private let access: GraphPresentationAccess?
    private var observation: UUID?

    init(access: GraphPresentationAccess?) {
        self.access = access
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard let current = window, let access else { return }
        let token = access.fence.observe { [weak self] id in
            guard let window = self?.window, let owner = access.ownerWindow,
                window !== owner, id != access.id
            else { return }
            window.makeFirstResponder(nil)
            window.orderOut(nil)
            if let parent = window.sheetParent {
                parent.endSheet(window, returnCode: .cancel)
            }
        }
        if window === current {
            observation = token
        } else {
            access.fence.removeObserver(token)
        }
    }

    func stop() {
        if let observation { access?.fence.removeObserver(observation) }
        observation = nil
    }
}
