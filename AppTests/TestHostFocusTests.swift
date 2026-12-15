import AppKit
import SwiftUI
import Testing

@testable import Halo

/// The test host's own focus (fix-key-window-tests, #190): these fail where `TestHostFocus` did not run, whichever app
/// is frontmost.
@Suite(.serialized) @MainActor struct TestHostFocusTests {
    @Test func aWindowIsKeyWhicheverAppIsFrontmost() async throws {
        let window = fixture()
        defer { window.close() }
        #expect(NSApp.isActive)
        #expect(window.isKeyWindow && NSApp.keyWindow === window)
        #expect(window.isOnActiveSpace)
    }

    @Test func anotherAppComingForwardLeavesTheKeyWindow() async throws {
        let window = fixture()
        defer { window.close() }
        let deactivated = NSEvent.EventSubtype.applicationDeactivated.rawValue
        NSApp.postEvent(TestHostFocus.event(.appKitDefined, subtype: deactivated), atStart: false)
        // Events are handled in order, so the deactivation is behind this one.
        var reached = false
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .applicationDefined) { event in
            reached = true
            return event
        }
        defer { monitor.map(NSEvent.removeMonitor) }
        NSApp.postEvent(TestHostFocus.event(.applicationDefined), atStart: false)
        try #require(await eventually { reached })
        #expect(NSApp.isActive && window.isKeyWindow && NSApp.keyWindow === window)
    }

    @Test func aPopoverTakesTheKeyboardAndGivesItBack() async throws {
        let window = fixture()
        defer { window.close() }
        let anchor = try #require(window.contentView)
        let popover = NSPopover()
        popover.animates = false
        let controller = NSViewController()
        let field = NSTextField(frame: NSRect(x: 10, y: 10, width: 120, height: 24))
        controller.view = NSView(frame: NSRect(x: 0, y: 0, width: 140, height: 44))
        controller.view.addSubview(field)
        popover.contentViewController = controller
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        let child = try #require(controller.view.window)
        child.makeFirstResponder(field)
        try #require(await eventually { child.isKeyWindow && field.currentEditor() != nil })
        popover.close()
        #expect(await eventually { !child.isVisible && window.isKeyWindow })
    }

    /// Quick Ask and the attachment preview make nonactivating panels key; AppKit then resigns active without an
    /// event, and every later suite lost its key window.
    @Test func aKeyNonactivatingPanelLeavesTheHostActive() async throws {
        final class Panel: NSPanel {
            override var canBecomeKey: Bool { true }
        }
        let panel = Panel(
            contentRect: NSRect(x: 240, y: 240, width: 200, height: 120),
            styleMask: [.nonactivatingPanel, .titled, .utilityWindow], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.makeKeyAndOrderFront(nil)
        try #require(await eventually { panel.isKeyWindow })
        panel.close()
        try #require(await eventually { NSApp.isActive })
        let window = fixture()
        defer { window.close() }
        #expect(window.isKeyWindow && NSApp.keyWindow === window)
    }

    private func fixture() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 200, y: 200, width: 320, height: 200), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView()
        window.makeKeyAndOrderFront(nil)
        return window
    }
}
