import AppKit
import HaloUI
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite struct WindowNotificationToastTests {
    @Test func replacingNoticeResizesAboveHostedContentWithoutMovingFocus() throws {
        let controller = NSHostingController(rootView: Color.clear.frame(minWidth: 720, minHeight: 480))
        let window = NSWindow(
            contentRect: .zero, styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.contentViewController = controller
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 720, height: 480))
        defer { window.close() }
        let content = try #require(window.contentView)
        let container = try #require(content.superview)
        let editor = NSTextField(string: "Current draft")
        content.addSubview(editor)
        try #require(window.makeFirstResponder(editor))
        let responder = window.firstResponder
        let host = WindowNotificationToast()
        defer { host.dismiss() }
        let originalViews = Set((container.subviews + content.subviews).map(ObjectIdentifier.init))

        func positionedHeight(_ view: NSView) -> CGFloat {
            container.layoutSubtreeIfNeeded()
            let safe = content.convert(content.safeAreaRect, to: nil)
            let frame = view.convert(view.bounds, to: nil)
            let inset = HaloTokens.Layout.contentInset
            #expect(abs(frame.width - 360) < 0.5)
            #expect(abs(frame.maxX - (safe.maxX - inset)) < 0.5)
            #expect(abs(frame.minY - (safe.minY + inset)) < 0.5)
            #expect(frame.height > 0 && frame.maxY <= safe.maxY)
            return frame.height
        }

        try #require(
            host.show(NotificationToast(message: "Recovered a dictation.", onDismiss: {}), id: UUID(), in: window))
        let mounted = try #require(
            (container.subviews + content.subviews).first { !originalViews.contains(ObjectIdentifier($0)) })
        let shortHeight = positionedHeight(mounted)
        #expect(window.firstResponder === responder)

        let detail = Array(
            repeating: "The draft and original audio are available in your Dictations library.", count: 4
        ).joined(separator: " ")
        try #require(
            host.show(
                NotificationToast(message: "Recovered a dictation.", detail: detail, onDismiss: {}), id: UUID(),
                in: window))
        #expect(mounted.window === window)
        #expect(positionedHeight(mounted) > shortHeight)
        #expect(window.contentViewController === controller)
        #expect(window.firstResponder === responder)

        let oversized = String(repeating: "Unusually long external device name ", count: 200)
        let actionToast = NotificationToast(
            message: oversized, detail: oversized, actionTitle: "Choose a microphone", onAction: {}, onDismiss: {})
        try #require(host.show(actionToast, id: UUID(), in: window))
        #expect(positionedHeight(mounted) <= 220)
        let narrowHost = NSHostingView(rootView: actionToast.frame(width: 180))
        #expect(narrowHost.fittingSize.height <= 220)

        host.dismiss()
        #expect(mounted.superview == nil)
        #expect(window.contentView === content)
        #expect(window.firstResponder === responder)
    }
}
