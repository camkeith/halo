import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// The Dictations seam (add-dictation-history D10, R6): with the section on Dictations and columns given, the window
/// hosts them; on any other section it does not.
@Suite @MainActor struct MainWindowSeamTests {
    private struct Marker: NSViewRepresentable {
        let name: String

        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            view.identifier = NSUserInterfaceItemIdentifier(name)
            return view
        }

        func updateNSView(_ view: NSView, context: Context) {}
    }

    private func identifiers(section: LibrarySection, whole: Bool = false) -> Set<String> {
        let columns = DictationsColumns(
            content: { Marker(name: "seam-content") }, detail: { Marker(name: "seam-detail") },
            whole: { whole ? AnyView(Marker(name: "seam-whole")) : nil })
        let controller = NSHostingController(
            rootView: MainWindowView(section: .constant(section), dictations: columns))
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1050, height: 680))
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        defer { window.close() }
        var found: Set<String> = []
        func walk(_ view: NSView) {
            if let id = view.identifier?.rawValue, id.hasPrefix("seam-") { found.insert(id) }
            view.subviews.forEach(walk)
        }
        if let root = window.contentView { walk(root) }
        return found
    }

    @Test func dictationsHostsBothColumns() {
        #expect(identifiers(section: .dictations) == ["seam-content", "seam-detail"])
    }

    /// With no list to show, the section is one view beside the sidebar: no empty detail column.
    @Test func aWholeSectionStateReplacesBothColumns() {
        #expect(identifiers(section: .dictations, whole: true) == ["seam-whole"])
    }

    @Test func otherSectionsHostNeither() {
        #expect(identifiers(section: .home).isEmpty)
        #expect(identifiers(section: .notes).isEmpty)
    }
}
