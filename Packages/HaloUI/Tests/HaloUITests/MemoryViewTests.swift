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

    /// The word lists miss things, and the page is where the owner can see it (D2). It promises a refusal only for secrets.
    @Test func thePageSaysThatARefusalCanMissOne() {
        #expect(MemoryListState.about.hasSuffix("asks before it keeps a private fact. It can miss one."))
    }

    /// Escape cancels. Return must not forget.
    @Test func theKeyboardNeverForgetsByAccident() throws {
        var cancelled = 0
        var forgotten = 0
        let sheet = MemoryForgetSheet(
            state: MemoryForgetState(
                title: "Forget “Jon leads Harbor”?", end: "This can’t be undone."),
            chosen: .constant([]), open: { _ in }, cancel: { cancelled += 1 },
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

    /// The Return that saved may be pressed twice. It must not answer a question that nobody has read yet.
    @Test(arguments: [MemorySaveStep.asksChange, .asksReplace("Jon sits on floor 2")])
    func returnAnswersNoQuestion(_ step: MemorySaveStep) async throws {
        var answers: [String] = []
        func sheet(isWrong: Bool? = nil) -> MemoryEditorSheet {
            MemoryEditorSheet(
                title: "Edit Memory", input: "Jon sits on floor 3", caption: "", step: step, isWrong: isWrong,
                save: { _, _ in .saved },
                change: { _, _, change in
                    answers.append(change == .wrong ? "wrong" : "changed")
                    return nil
                },
                replace: { answers.append("replace") }, keepBoth: { answers.append("keep both") },
                close: { answers.append("close") })
        }
        func wait(for expected: [String]) async throws {
            let deadline = ContinuousClock.now + waitLimit(.seconds(2))
            while answers.count < expected.count, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(answers == expected)
        }
        try press("\r", 36, in: sheet())
        try await Task.sleep(for: .milliseconds(100))
        #expect(answers.isEmpty)
        if step == .asksChange {
            // With an answer picked, Return saves it.
            try press("\r", 36, in: sheet(isWrong: true))
            try await wait(for: ["wrong", "close"])
        } else {
            // Escape is the answer that changes nothing, and it is kept.
            try press("\u{1B}", 53, in: sheet())
            try await wait(for: ["keep both", "close"])
        }
    }
}
