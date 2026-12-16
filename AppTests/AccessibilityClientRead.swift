import AppKit

/// A window read the way an accessibility client such as VoiceOver reads it: every description, title and string
/// value, through the AX API on this process (`AXTree`). On macOS 27 an in-process NSAccessibility walk of the views
/// misses SwiftUI's own elements (a reply's value, a Form picker's selection) that a client does get, so a check of
/// what VoiceOver hears reads through the client on every macOS (issue #209).
@MainActor struct AccessibilityClientWindow {
    let window: NSWindow
    private let identifier = "ax-client-" + UUID().uuidString

    /// Tags `window` so the client finds it, and orders it in: the AX tree lists only ordered-in windows, and only
    /// those on the active Space (`withOffSpaceKnownIssue`).
    init(_ window: NSWindow) {
        self.window = window
        window.setAccessibilityIdentifier(identifier)
        if !window.isVisible { window.orderFront(nil) }
    }

    /// The texts of every element in the window, or only of those inside an element whose role and label are
    /// `container`, as `AXNode.path` writes them (for example `AXScrollArea(Conversation)`).
    func texts(inside container: String? = nil) -> [String] {
        AXTree.read(windowIdentifier: identifier)
            .filter { node in container.map { node.path.contains("/" + $0) } ?? true }
            .flatMap(\.textValues)
    }

    func contains(_ text: String, inside container: String? = nil) -> Bool {
        texts(inside: container).contains { $0.contains(text) }
    }
}
