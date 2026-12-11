import AppKit
import HaloUI
import Testing

@testable import Halo

@MainActor @Suite struct WindowNotificationToastTests {
    @Test func replacingNoticeKeepsTheContentAndFirstResponder() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled],
            backing: .buffered, defer: false)
        defer { window.close() }
        let content = try #require(window.contentView)
        let editor = NSTextField(string: "Current draft")
        content.addSubview(editor)
        try #require(window.makeFirstResponder(editor))
        let responder = window.firstResponder
        let host = WindowNotificationToast()
        defer { host.dismiss() }
        let initialSubviews = content.subviews.count

        try #require(
            host.show(NotificationToast(message: "Recovered a dictation.", onDismiss: {}), id: UUID(), in: window))
        let mounted = try #require(content.subviews.last)
        #expect(content.subviews.count == initialSubviews + 1)
        #expect(window.firstResponder === responder)

        try #require(
            host.show(NotificationToast(message: "Dictionary updated.", onDismiss: {}), id: UUID(), in: window))
        #expect(content.subviews.count == initialSubviews + 1)
        #expect(content.subviews.last === mounted)
        #expect(window.firstResponder === responder)

        host.dismiss()
        #expect(content.subviews.count == initialSubviews)
        #expect(window.contentView === content)
        #expect(window.firstResponder === responder)
    }
}
