import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// The owner seam as Dictations uses it (add-library-views D3, D18; add-dictation-history D10): the owner's view is
/// the Dictations section root, the library's search results replace it while a query is active, as in every
/// section, and a pushed dictation is the owner's item view. Other sections keep the built-in views.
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

    private func identifiers(_ state: LibraryWindowState) -> Set<String> {
        let owner: @MainActor (LibraryItemRef) -> AnyView? = { ref in
            switch ref {
            case .section(.dictations): AnyView(Marker(name: "seam-root"))
            case .item(.dictation, _): AnyView(Marker(name: "seam-item"))
            default: nil
            }
        }
        let controller = NSHostingController(rootView: MainWindowView(state: .constant(state), ownerView: owner))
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

    @Test func dictationsRootIsTheOwnersView() {
        #expect(identifiers(LibraryWindowState(destination: .section(.dictations))) == ["seam-root"])
    }

    @Test func searchResultsReplaceTheOwnersRootWhileAQueryIsActive() {
        var state = LibraryWindowState(destination: .section(.dictations))
        state.lens.query = "garden"
        #expect(identifiers(state).isEmpty)
    }

    @Test func homeKeepsTheBuiltInViews() {
        #expect(identifiers(LibraryWindowState()).isEmpty)
    }
}
