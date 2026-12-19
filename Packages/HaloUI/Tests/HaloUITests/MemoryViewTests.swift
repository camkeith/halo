import AppKit
import HaloCore
import SwiftUI
import Testing

@testable import HaloUI

/// The Memory section's views (add-agent-memory D6, D7): what VoiceOver says, and what the keyboard can do.
@Suite(.serialized) @MainActor struct MemoryViewTests {
    // Takes key equivalents without ordering a test window onscreen.
    private final class TestWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    private func press(_ characters: String, _ keyCode: UInt16, in view: some View) throws {
        let window = TestWindow(contentViewController: NSHostingController(rootView: view))
        window.isReleasedWhenClosed = false
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
        _ = window.performKeyEquivalent(with: event)
    }

    @Test func aRowIsReadWithItsDateAndItsNote() {
        let row = MemoryListState.Row(
            id: "1", words: "The venue holds 80 people.", line: "From a call, November 3.",
            note: "Its call is in Trash, so Ask does not use it.", isGrey: true)
        #expect(
            row.accessibilityLabel
                == "The venue holds 80 people. From a call, November 3. Its call is in Trash, so Ask does not use it.")
    }

    /// Escape cancels. Return must not forget.
    @Test func theKeyboardNeverForgetsByAccident() throws {
        var cancelled = 0
        var forgotten = 0
        let sheet = MemoryForgetSheet(
            state: MemoryForgetState(
                title: "Forget “Jon leads Harbor”?", intro: [], lines: [.init("This cannot be undone.")]),
            erasesDictation: .constant(false), open: { _ in }, cancel: { cancelled += 1 },
            confirm: { forgotten += 1 })
        try press("\r", 36, in: sheet)
        #expect(forgotten == 0)
        let before = cancelled
        try press("\u{1B}", 53, in: sheet)
        #expect(cancelled == before + 1 && forgotten == 0)
    }

    @Test func returnSavesAndEscapeClosesTheEditor() async throws {
        var saved: [String] = []
        var closed = 0
        func editor(_ words: String) -> MemoryEditorSheet {
            MemoryEditorSheet(
                title: "Edit Memory", input: AskInput(words), caption: "", kind: .fact,
                save: { input, _ in
                    saved.append(input.text)
                    return .saved
                }, close: { closed += 1 })
        }
        try press("\r", 36, in: editor(" "))
        try await Task.sleep(for: .milliseconds(50))
        #expect(saved.isEmpty, "nothing to save")
        try press("\r", 36, in: editor("Jon leads Harbor"))
        let deadline = ContinuousClock.now + waitLimit(.seconds(2))
        while closed == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(saved == ["Jon leads Harbor"] && closed == 1)
        try press("\u{1B}", 53, in: editor("Jon leads Harbor"))
        #expect(saved.count == 1 && closed == 2)
    }
}
