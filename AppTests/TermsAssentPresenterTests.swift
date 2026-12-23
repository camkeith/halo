import AppKit
import Testing

@testable import Halo

@Suite(.serialized) @MainActor struct TermsAssentPresenterTests {
    private final class Refuses: NSObject, NSApplicationDelegate {
        var asked = 0
        func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
            asked += 1
            return .terminateCancel
        }
    }

    /// Someone who does not agree can quit. AppKit refuses to quit while a sheet is open and never asks the app, so the
    /// sheet's Quit and Quit Halo in the menu did nothing.
    @Test func haloCanQuitWhileTheTermsAreShown() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: 200, y: 200, width: 720, height: 480), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        let sheet = TermsAssentPresenter.present(
            on: window, openTerms: {}, openPrivacy: {}, agree: {}, quit: { NSApp.terminate(nil) })
        defer { window.endSheet(sheet) }
        try await waitUntil { window.attachedSheet === sheet }
        #expect(sheet.frame.width >= 300 && sheet.frame.height >= 150, "\(sheet.frame)")

        // No await between the two assignments, so no other suite sees the stub.
        let refuses = Refuses()
        let delegate = NSApp.delegate
        NSApp.delegate = refuses
        NSApp.terminate(nil)
        NSApp.delegate = delegate
        #expect(refuses.asked == 1)
    }
}
