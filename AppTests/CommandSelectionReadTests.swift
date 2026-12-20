import AppKit
import ApplicationServices
import Testing

@testable import HaloPlatform

/// add-voice-commands task 2.1: the live client's selection read and select, on a text view in Halo's own window,
/// through the AX API. Needs Accessibility for the test host, so it returns early where that is not granted (CI).
@Suite @MainActor struct CommandSelectionReadTests {
    private static func window(_ text: String) -> (NSWindow, NSTextView) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
        textView.string = text
        window.contentView = textView
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(textView)
        return (window, textView)
    }

    @Test func theLiveClientReadsAndMovesTheSelection() async throws {
        guard AXIsProcessTrusted() else { return }
        let (window, textView) = Self.window("Hello brave world")
        defer { window.close() }
        textView.setSelectedRange(NSRange(location: 6, length: 5))

        let client = LiveAccessibilityClient()
        let focus = await client.focusedTarget(pid: ProcessInfo.processInfo.processIdentifier)
        guard case .focused(let element) = focus, element.role == "AXTextArea" else { return }
        let read = try #require(await client.selection(token: element.token))
        #expect(read.text == "brave" && !read.isTooLong)
        #expect(read.range == 6..<11)
        let bounds = try #require(read.bounds)
        #expect(bounds.width > 0 && bounds.height > 0)

        #expect(await client.select(0..<5, token: element.token))
        #expect(textView.selectedRange() == NSRange(location: 0, length: 5))
        #expect(await client.selection(token: element.token)?.text == "Hello")
        // Selecting changes no text.
        #expect(textView.string == "Hello brave world")

        let unknown = ElementToken(rawValue: .max)
        #expect(await client.selection(token: unknown) == nil)
        #expect(await !client.select(0..<1, token: unknown))
    }

    @Test func aSelectionOverTheLimitIsNotRead() async throws {
        guard AXIsProcessTrusted() else { return }
        let long = String(repeating: "a", count: SelectionRead.maximumBytes + 1)
        let (window, textView) = Self.window(long)
        defer { window.close() }
        textView.setSelectedRange(NSRange(location: 0, length: (long as NSString).length))

        let client = LiveAccessibilityClient()
        let focus = await client.focusedTarget(pid: ProcessInfo.processInfo.processIdentifier)
        guard case .focused(let element) = focus, element.role == "AXTextArea" else { return }
        let read = try #require(await client.selection(token: element.token))
        #expect(read.isTooLong && read.text.isEmpty)
    }
}
