import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// The main window's columns stay inside it. The split view asks each column for its minimum height, measured at a very
/// narrow width; a taller column makes the content taller than the window, which pushes the sidebar's footer and the end
/// of the list off it. The window is never shown.
@Suite @MainActor struct MainWindowHeightTests {
    @Test func homeWithTheTeachOfferKeepsTheFooterInTheWindow() throws {
        let columns = try columns(offer: true)
        #expect(columns.split.minY >= -0.5 && columns.split.maxY <= columns.height + 0.5, "\(columns)")
        // The footer is the sidebar's last line, under its list: the list ends where it does without the offer.
        #expect(columns.list.minY > 0, "\(columns)")
        #expect(abs(columns.list.minY - (try self.columns(offer: false)).list.minY) <= 0.5, "\(columns)")
    }

    private struct Columns: CustomStringConvertible {
        let split: CGRect
        let list: CGRect
        let height: CGFloat
        var description: String { "split \(split), sidebar list \(list), window content \(height)" }
    }

    /// The split view and the sidebar's list in a window at its default size, in window coordinates.
    private func columns(offer: Bool) throws -> Columns {
        let now = LibraryTestSupport.now
        let dictations = [
            LibraryItem(
                id: "d1", title: "Dictation", createdAt: now.addingTimeInterval(-30), preview: "Send it",
                hasCopyText: true)
        ]
        var state = LibraryWindowState(
            registry: LibraryTestSupport.fixtureRegistry, snapshot: LibrarySnapshot(dictations: dictations),
            calendar: LibraryTestSupport.calendar("America/Los_Angeles"), fixedNow: now)
        state.offersWordCalibration = offer
        #expect(state.mode == .timeline && state.homeHeader != nil)
        let window = NSWindow(
            contentRect: .zero, styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let hosting = NSHostingController(rootView: MainWindowView(state: .constant(state)))
        hosting.sceneBridgingOptions = .all
        window.contentViewController = hosting
        let layout = HaloTokens.Layout.self
        window.setContentSize(NSSize(width: layout.mainWindowWidthIdeal, height: layout.mainWindowHeightIdeal))
        let content = try #require(window.contentView)
        for _ in 0..<5 {
            content.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        let split = try #require(content.first(NSSplitView.self))
        let list = try #require(split.arrangedSubviews.first?.first(NSScrollView.self))
        return Columns(
            split: split.convert(split.bounds, to: nil), list: list.convert(list.bounds, to: nil),
            height: layout.mainWindowHeightIdeal)
    }
}

extension NSView {
    fileprivate func first<View: NSView>(_ type: View.Type) -> View? {
        for view in subviews {
            if let found = view as? View ?? view.first(type) { return found }
        }
        return nil
    }
}
