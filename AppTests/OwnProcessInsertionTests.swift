import AppKit
import ApplicationServices
import Testing

@testable import HaloPlatform

/// QA round 1 F1: an AX write to Halo's own text view from the AX queue ran AppKit off the main thread and trapped
/// (`_dispatch_assert_queue_fail` under `NSTextInputContext invalidateCharacterCoordinates`). The live client sends
/// calls on Halo's own elements to the main thread. Needs Accessibility for the test host, so it returns early on CI.
@Suite @MainActor struct OwnProcessInsertionTests {
    @Test func theLiveClientWritesIntoHalosOwnFocusedTextView() async throws {
        guard AXIsProcessTrusted() else { return }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
        window.contentView = textView
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(textView)
        defer { window.close() }

        let client = LiveAccessibilityClient()
        let focus = await client.focusedTarget(pid: ProcessInfo.processInfo.processIdentifier)
        guard case .focused(let element) = focus, element.role == "AXTextArea" else { return }
        #expect(await client.write("halo own field", to: element.token))
        #expect(textView.string == "halo own field")
        #expect(await client.readBack(token: element.token)?.value == "halo own field")
    }
}
