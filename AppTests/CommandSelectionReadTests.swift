import AppKit
import ApplicationServices
import Testing

@testable import HaloPlatform

/// add-voice-commands task 2.1: the live client's selection read and select, on a text view in Halo's own window,
/// through the AX API. Needs Accessibility for the test host, so it is skipped (and says so) where that is not granted,
/// as on CI (audit B4).
@Suite(.enabled(if: AXIsProcessTrusted(), "needs Accessibility for the test host"))
@MainActor struct CommandSelectionReadTests {
    /// A key window whose first responder is a text view holding `text`.
    private static func window(_ text: String) async throws -> (NSWindow, NSTextView) {
        let window = NSWindow(
            contentRect: NSRect(x: 200, y: 200, width: 320, height: 200), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
        textView.string = text
        window.contentView = textView
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(textView)
        let deadline = ContinuousClock.now + timingBudget(.seconds(2))
        while !window.isKeyWindow, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        return (window, textView)
    }

    /// The token of the focused element, checked to be this test's text view (another window's would read other text).
    /// Records why when it is not, with the raw AX answers, so a failure says where the read stops.
    private static func focusedToken(_ client: LiveAccessibilityClient, window: NSWindow, text: String) async
        -> ElementToken?
    {
        let focus = await client.focusedTarget(pid: ProcessInfo.processInfo.processIdentifier)
        guard case .focused(let element) = focus, await client.readBack(token: element.token)?.value == text else {
            withOffSpaceKnownIssue(window) {
                Issue.record("not this test's text view: \(focus) key=\(window.isKeyWindow) \(rawAnswers())")
            }
            return nil
        }
        return element.token
    }

    /// The AX error of each attribute the client reads, on the focused element.
    private static func rawAnswers() -> String {
        let app = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        var focused: CFTypeRef?
        let focus = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused)
        guard let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return "focus=\(focus.rawValue)" }
        let element = unsafeDowncast(focused, to: AXUIElement.self)
        return [kAXRoleAttribute, kAXSelectedTextRangeAttribute, kAXSelectedTextAttribute, kAXValueAttribute].map {
            var value: CFTypeRef?
            return "\($0)=\(AXUIElementCopyAttributeValue(element, $0 as CFString, &value).rawValue)"
        }.joined(separator: " ")
    }

    @Test func theLiveClientReadsAndMovesTheSelection() async throws {
        let text = "Hello brave world"
        let (window, textView) = try await Self.window(text)
        defer { window.close() }
        textView.setSelectedRange(NSRange(location: 6, length: 5))

        let client = LiveAccessibilityClient()
        guard let token = await Self.focusedToken(client, window: window, text: text) else { return }
        let read = await client.selection(token: token)
        #expect(read != nil, "\(Self.rawAnswers())")
        #expect(read?.text == "brave" && read?.isTooLong == false)
        #expect(read?.range == 6..<11)
        let bounds = try #require(read?.bounds)
        #expect(bounds.width > 0 && bounds.height > 0)

        #expect(await client.select(0..<5, token: token))
        #expect(textView.selectedRange() == NSRange(location: 0, length: 5))
        #expect(await client.selection(token: token)?.text == "Hello")
        // Selecting changes no text.
        #expect(textView.string == text)

        let unknown = ElementToken(rawValue: .max)
        #expect(await client.selection(token: unknown) == nil)
        #expect(await !client.select(0..<1, token: unknown))
    }

    @Test func aSelectionOverTheLimitIsNotRead() async throws {
        let long = String(repeating: "a", count: SelectionRead.maximumBytes + 1)
        let (window, textView) = try await Self.window(long)
        defer { window.close() }
        textView.setSelectedRange(NSRange(location: 0, length: (long as NSString).length))

        let client = LiveAccessibilityClient()
        guard let token = await Self.focusedToken(client, window: window, text: long) else { return }
        let read = try #require(await client.selection(token: token), "\(Self.rawAnswers())")
        #expect(read.isTooLong && read.text.isEmpty)
        #expect(read.range == 0..<(SelectionRead.maximumBytes + 1))
    }
}
