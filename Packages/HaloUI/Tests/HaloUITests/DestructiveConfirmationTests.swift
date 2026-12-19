import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// Halo's own destructive confirmation (issues #119 and #177): Escape cancels and changes nothing, and the destructive
/// button acts once. `Scripts/design-contrast` checks its label's contrast.
@Suite(.serialized) @MainActor struct DestructiveConfirmationTests {
    private final class Counts {
        var cancelled = 0
        var confirmed = 0
    }

    // Takes key equivalents without ordering a test window onscreen.
    private final class TestWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    private func host(_ counts: Counts, alternative: (title: String, action: @MainActor () -> Void)? = nil) -> NSWindow
    {
        let view = HaloDestructiveConfirmation(
            title: "Delete this dictation?", message: "Its text is removed.", confirmTitle: "Delete",
            cancel: { counts.cancelled += 1 }, confirm: { counts.confirmed += 1 },
            alternative: alternative)
        let window = TestWindow(contentViewController: NSHostingController(rootView: view))
        window.isReleasedWhenClosed = false
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    private func press(_ characters: String, keyCode: UInt16, in window: NSWindow) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
        _ = window.performKeyEquivalent(with: event)
    }

    @Test func escapeCancelsOnceAndNeverConfirms() async throws {
        let counts = Counts()
        let window = host(counts)
        defer { window.close() }
        try press("\u{1B}", keyCode: 53, in: window)
        let deadline = ContinuousClock.now + waitLimit(.seconds(2))
        while counts.cancelled == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(counts.cancelled == 1)
        try press("\u{1B}", keyCode: 53, in: window)
        #expect(counts.cancelled == 1)
        #expect(counts.confirmed == 0)
    }

    @Test func theDestructiveButtonActsOnce() throws {
        let counts = Counts()
        let window = host(counts)
        defer { window.close() }
        let app = NSApplication.shared
        app.setValue(true, forKey: "accessibilityEnabled")
        app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
        defer {
            app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false))
            app.setValue(false, forKey: "accessibilityEnabled")
        }
        window.contentView?.layoutSubtreeIfNeeded()
        let content = try #require(window.contentView)
        let delete = try #require(button("Delete", in: content, depth: 0))
        _ = delete.perform(NSSelectorFromString("accessibilityPerformPress"))
        _ = delete.perform(NSSelectorFromString("accessibilityPerformPress"))
        #expect(counts.confirmed == 1)
        #expect(counts.cancelled == 0)
    }

    /// Delete All Chats (add-ask D45): the choice with an Undo sits beside Cancel, and takes the one action.
    @Test func theAlternativeActsInsteadOfTheDestructiveButton() throws {
        let counts = Counts()
        var moved = 0
        let window = host(counts, alternative: ("Move to Trash", { moved += 1 }))
        defer { window.close() }
        let app = NSApplication.shared
        app.setValue(true, forKey: "accessibilityEnabled")
        app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
        defer {
            app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false))
            app.setValue(false, forKey: "accessibilityEnabled")
        }
        window.contentView?.layoutSubtreeIfNeeded()
        let content = try #require(window.contentView)
        let erase = try #require(button("Delete", in: content, depth: 0))
        let trash = try #require(button("Move to Trash", in: content, depth: 0))
        _ = trash.perform(NSSelectorFromString("accessibilityPerformPress"))
        _ = erase.perform(NSSelectorFromString("accessibilityPerformPress"))
        #expect(moved == 1)
        #expect(counts.confirmed == 0 && counts.cancelled == 0)
    }

    private func button(_ label: String, in element: NSObject, depth: Int) -> NSObject? {
        func attribute(_ name: String) -> Any? {
            let selector = NSSelectorFromString(name)
            return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
        }
        if attribute("accessibilityRole") as? String == NSAccessibility.Role.button.rawValue,
            attribute("accessibilityLabel") as? String == label || attribute("accessibilityTitle") as? String == label
        {
            return element
        }
        guard depth < 40 else { return nil }
        for case let child as NSObject in attribute("accessibilityChildren") as? [Any] ?? [] {
            if let found = button(label, in: child, depth: depth + 1) { return found }
        }
        return nil
    }
}
