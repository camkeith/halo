import AppKit
import HaloUI
import SwiftUI

/// Mounts a toast without replacing the window's content, delegate, or responder chain.
@MainActor final class WindowNotificationToast {
    private var hostingView: NSHostingView<AnyView>?
    private weak var anchoredContent: NSView?

    @discardableResult func show(_ toast: NotificationToast, id: UUID, in window: NSWindow) -> Bool {
        guard let content = window.contentView, let container = content.superview else { return false }
        let view = AnyView(toast.id(id))
        if let hostingView, hostingView.superview === container, anchoredContent === content {
            hostingView.rootView = view
            return true
        }

        dismiss()
        let host = NSHostingView(rootView: view)
        host.translatesAutoresizingMaskIntoConstraints = false
        host.safeAreaRegions = []
        // AppKit lays out this sibling even when SwiftUI owns the window's content view.
        container.addSubview(host, positioned: .above, relativeTo: content)
        let layout = content.safeAreaLayoutGuide
        let inset = HaloTokens.Layout.contentInset
        let preferredWidth = host.widthAnchor.constraint(equalToConstant: 360)
        preferredWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            preferredWidth,
            host.widthAnchor.constraint(lessThanOrEqualTo: layout.widthAnchor, constant: -2 * inset),
            host.trailingAnchor.constraint(equalTo: layout.trailingAnchor, constant: -inset),
            host.bottomAnchor.constraint(equalTo: layout.bottomAnchor, constant: -inset),
        ])
        hostingView = host
        anchoredContent = content
        return true
    }

    func dismiss() {
        hostingView?.removeFromSuperview()
        hostingView = nil
        anchoredContent = nil
    }
}
