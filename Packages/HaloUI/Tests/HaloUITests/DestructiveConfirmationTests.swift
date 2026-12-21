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
        var kept = 0
        var isRead = false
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

    /// Memories that go with a call (add-agent-memory D6): nothing can be deleted before the question says so, and an
    /// unticked box keeps them first. When that fails, nothing is deleted.
    @Test(arguments: [true, false], ["Delete", "Move to Trash"])
    func whatElseGoesIsReadFirstAndKeptWhenUnticked(canKeep: Bool, way: String) async throws {
        let counts = Counts()
        let extra = DeletionExtra(
            load: {
                while !counts.isRead { try? await Task.sleep(for: .milliseconds(10)) }
                return .init(text: "2 memories came only from this call.", box: "Delete them too")
            },
            keep: {
                counts.kept += 1
                return canKeep
            })
        let trash: (title: String, action: @MainActor () -> Void) = (way, { counts.confirmed += 1 })
        let alternative = way == "Delete" ? nil : trash
        let view = HaloDestructiveConfirmation(
            title: "Delete this call?", message: "It is removed.", confirmTitle: "Delete",
            cancel: { counts.cancelled += 1 }, confirm: { counts.confirmed += 1 },
            alternative: alternative, extra: extra)
        let window = TestWindow(contentViewController: NSHostingController(rootView: view))
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(NSPoint(x: -4_000, y: -4_000))
        window.orderFront(nil)
        defer { window.close() }
        let app = NSApplication.shared
        app.setValue(true, forKey: "accessibilityEnabled")
        app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
        defer {
            app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false))
            app.setValue(false, forKey: "accessibilityEnabled")
        }
        func settle(_ done: () -> Bool) async throws {
            let deadline = ContinuousClock.now + waitLimit(.seconds(3))
            while !done(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        }
        func press(_ label: String, _ role: NSAccessibility.Role = .button) throws {
            window.contentView?.layoutSubtreeIfNeeded()
            let content = try #require(window.contentView)
            let found = try #require(button(label, in: content, depth: 0, role: role))
            _ = found.perform(NSSelectorFromString("accessibilityPerformPress"))
        }
        try press(way)
        #expect(counts.confirmed == 0, "the question is not complete yet")
        counts.isRead = true
        try await settle {
            window.contentView.flatMap { button("Delete them too", in: $0, depth: 0, role: .checkBox) } != nil
        }
        try press("Delete them too", .checkBox)
        try press(way)
        try await settle { canKeep ? counts.confirmed == 1 : counts.kept == 1 }
        #expect(counts.kept == 1 && counts.confirmed == (canKeep ? 1 : 0) && counts.cancelled == 0)
    }

    private func button(
        _ label: String, in element: NSObject, depth: Int, role: NSAccessibility.Role = .button
    ) -> NSObject? {
        func attribute(_ name: String) -> Any? {
            let selector = NSSelectorFromString(name)
            return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
        }
        if attribute("accessibilityRole") as? String == role.rawValue,
            attribute("accessibilityLabel") as? String == label || attribute("accessibilityTitle") as? String == label
        {
            return element
        }
        guard depth < 40 else { return nil }
        for case let child as NSObject in attribute("accessibilityChildren") as? [Any] ?? [] {
            if let found = button(label, in: child, depth: depth + 1, role: role) { return found }
        }
        return nil
    }
}
