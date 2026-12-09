import AppKit
import Testing

@testable import HaloUI

@Suite @MainActor struct DatePickerFocusTests {
    @Test func aMenuFocusRequestThatDidNotTakeEffectRestoresThePreviousResponder() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let previous = NSButton(title: "Previous control", target: nil, action: nil)
        let other = NSButton(title: "Other control", target: nil, action: nil)
        let content = try #require(window.contentView)
        content.addSubview(previous)
        content.addSubview(other)
        try #require(window.makeFirstResponder(other))
        try #require(window.firstResponder === other)

        DatePickerPresenter.restorePreviousResponder(
            previous, in: window, focusRequested: true, menuIdentifier: "library-lens-range")

        #expect(window.firstResponder === previous)
    }
}
