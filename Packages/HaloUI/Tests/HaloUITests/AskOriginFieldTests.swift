import AppKit
import HaloCore
import Testing

@testable import HaloUI

/// Where each part of a message came from, as the composer's field sees it (add-agent-memory D4). In a window of its
/// own that is never shown, with a private pasteboard.
@Suite(.serialized) @MainActor struct AskOriginFieldTests {
    @MainActor private final class Rig {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered,
            defer: true)
        let view = AskComposerFieldView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
        var field: AskComposerTextView { view.textView }

        init() {
            window.isReleasedWhenClosed = false
            window.contentView?.addSubview(view)
            field.pasteboard = NSPasteboard.withUniqueName()
            field.isAutomaticQuoteSubstitutionEnabled = false
            field.isAutomaticDashSubstitutionEnabled = false
            field.isAutomaticTextReplacementEnabled = false
            field.isAutomaticSpellingCorrectionEnabled = false
            window.makeFirstResponder(field)
        }

        isolated deinit { field.pasteboard.releaseGlobally() }

        func press(
            _ characters: String, code: UInt16 = 0, _ modifiers: NSEvent.ModifierFlags = [], plain: String? = nil
        ) {
            guard
                let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: plain ?? characters, isARepeat: false, keyCode: code)
            else { return }
            field.keyDown(with: event)
        }

        func type(_ text: String) { for character in text { press(String(character)) } }

        func paste(_ text: String) {
            field.pasteboard.clearContents()
            field.pasteboard.setString(text, forType: .string)
            field.paste(nil)
        }

        /// The text with each part's mark: t typed, d dictated, o outside, ? unknown.
        var marks: String {
            var marks = Array(repeating: "?", count: field.string.utf16.count)
            for span in field.origins {
                for index in span.range { marks[index] = String(span.origin.rawValue.prefix(1)) }
            }
            return marks.joined()
        }
    }

    @Test func keysAreTyped() {
        let rig = Rig()
        rig.type("Hi J")
        rig.press("\r", code: 36, .shift)
        rig.press("É", .option)
        #expect(rig.field.string == "Hi J\nÉ")
        #expect(rig.marks == "tttttt")
        rig.press("\u{7f}", code: 51)
        #expect(rig.field.string == "Hi J\n")
        #expect(rig.marks == "ttttt")
    }

    @Test func aPasteIsFromOutsideAndTypingInsideItSplitsIt() {
        let rig = Rig()
        rig.type("ab")
        rig.paste("XYZ")
        rig.field.setSelectedRange(NSRange(location: 3, length: 0))
        rig.type("q")
        #expect(rig.field.string == "abXqYZ")
        #expect(rig.marks == "ttotoo")
        rig.field.pasteAsPlainText(nil)
        #expect(rig.marks == "ttotooooo")
    }

    /// A restored draft, an edited message and the Remember sheet set the text as a whole.
    @Test func typingInsideATextThatWasSetKeepsTheRest() {
        let rig = Rig()
        rig.field.replaceAll(with: "Jon leads", origins: [AskInputSpan(0..<3, .typed), AskInputSpan(4..<9, .outside)])
        rig.field.setSelectedRange(NSRange(location: 0, length: 0))
        rig.type("Ca")
        #expect(rig.field.string == "CaJon leads" && rig.marks == "ttttt?ooooo")
        rig.field.setSelectedRange(NSRange(location: 2, length: 5))
        rig.type("ea")
        #expect(rig.field.string == "Caeaeads" && rig.marks == "ttttoooo")
        rig.field.setSelectedRange(NSRange(location: 0, length: 1))
        rig.paste("X")
        #expect(rig.field.string == "Xaeaeads" && rig.marks.first == "o")
    }

    @Test func aServiceAndADropAreFromOutside() {
        let rig = Rig()
        rig.field.pasteboard.clearContents()
        rig.field.pasteboard.setString("abc", forType: .string)
        #expect(rig.field.readSelection(from: rig.field.pasteboard))
        #expect(rig.marks == "ooo")
    }

    @Test func undoAndRedoBringTheOldMarksBack() throws {
        let rig = Rig()
        let undo = try #require(rig.field.undoManager)
        undo.groupsByEvent = false
        func step(_ change: () -> Void) {
            undo.beginUndoGrouping()
            change()
            rig.field.breakUndoCoalescing()
            undo.endUndoGrouping()
        }
        step { rig.type("ab") }
        step { rig.paste("XYZ") }
        step {
            rig.field.selectAll(nil)
            rig.press("\u{7f}", code: 51)
        }
        #expect(rig.field.string.isEmpty && rig.field.origins.isEmpty)
        undo.undo()
        #expect(rig.field.string == "abXYZ")
        #expect(rig.marks == "ttooo")
        undo.undo()
        #expect(rig.marks == "tt")
        undo.redo()
        #expect(rig.field.string == "abXYZ")
        #expect(rig.marks == "ttooo", "Redo of a paste is not typing")
    }

    /// The same words once typed and once pasted: after an Undo nobody knows which it was.
    @Test func aStateThatWasSeenTwiceKeepsTheLowerMark() throws {
        let rig = Rig()
        let undo = try #require(rig.field.undoManager)
        undo.groupsByEvent = false
        func step(_ change: () -> Void) {
            undo.beginUndoGrouping()
            change()
            rig.field.breakUndoCoalescing()
            undo.endUndoGrouping()
        }
        step { rig.type("a") }
        step {
            rig.field.selectAll(nil)
            rig.paste("a")
        }
        #expect(rig.marks == "o")
        step { rig.type("b") }
        undo.undo()
        #expect(rig.marks == "o")
        undo.undo()
        #expect(rig.field.string == "a" && rig.marks == "o")
    }

    @Test func cutAndYankIsUnknown() {
        let rig = Rig()
        rig.type("abc")
        rig.field.setSelectedRange(NSRange(location: 0, length: 0))
        rig.press("\u{0b}", code: 40, .control, plain: "k")
        #expect(rig.field.string.isEmpty, "Control-K")
        rig.press("\u{19}", code: 16, .control, plain: "y")
        #expect(rig.field.string == "abc", "Control-Y")
        #expect(rig.marks == "???")
    }

    @Test func aDictationKeepsItsIDAndItsClipboardPart() throws {
        let rig = Rig()
        let handle = AskComposerFieldHandle()
        handle.textView = rig.field
        rig.type("a ")
        let id = try #require(handle.dictationFieldID)
        let marks = [AskInputSpan(0..<2, .dictated, dictationID: "d"), AskInputSpan(2..<4, .outside)]
        #expect(handle.insertDictation("bcXY", origins: marks, into: id))
        #expect(rig.marks == "ttddoo")
        #expect(rig.field.origins.map(\.dictationID) == [nil, "d", nil])
        // Paste Last Transcript goes the same way without marks, and so does what another app writes.
        #expect(handle.insertDictation("ef", into: id))
        handle.insert("gh")
        #expect(rig.marks == "ttddoo????")
    }

    @Test func anInputMethodTypesWhatItCommits() {
        let rig = Rig()
        let field = rig.field
        let caret = NSRange(location: NSNotFound, length: 0)
        // The keys compose, and the text is committed from a key or by a click on a candidate.
        field.isTyping = true
        field.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: caret)
        field.isTyping = false
        #expect(field.hasMarkedText() && rig.marks == "tt")
        field.insertText("\u{4F60}", replacementRange: caret)
        #expect(field.string == "\u{4F60}" && rig.marks == "t")
        // The system's dictation composes without keys.
        field.setMarkedText("go", selectedRange: NSRange(location: 2, length: 0), replacementRange: caret)
        field.insertText("gone", replacementRange: caret)
        #expect(rig.marks == "t????")
    }

    /// macOS gives its own fixes to `handleTextCheckingResults` after a word, each with its type. `omw` is a text
    /// replacement that comes with the system. The spelling server answers by itself, so a Mac without one proves nothing.
    @Test func theSystemsFixesKeepTheMarkAndATextReplacementDoesNot() async throws {
        let rig = Rig()
        rig.paste("Hi ")
        rig.field.isAutomaticQuoteSubstitutionEnabled = true
        rig.field.isAutomaticDashSubstitutionEnabled = true
        rig.field.isAutomaticTextReplacementEnabled = true
        func settle(_ text: String) async throws {
            let end = ContinuousClock.now + .seconds(5)
            while rig.field.string != text, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(20)) }
        }
        rig.type("don't ")
        try await settle("Hi don\u{2019}t ")
        rig.type("go--no ")
        try await settle("Hi don\u{2019}t go\u{2014}no ")
        rig.type("omw ")
        try await settle("Hi don\u{2019}t go\u{2014}no On my way! ")
        let isComplete = rig.field.string.hasSuffix("don\u{2019}t go\u{2014}no On my way! ")
        withKnownIssue("the spelling server did not answer", isIntermittent: true) {
            #expect(isComplete)
        }
        guard isComplete else { return }
        #expect(rig.marks == "ooo" + "tttttt" + "tttttt" + "??????????" + "t")
    }

    /// A spelling fix and a text replacement in one go.
    @Test func eachFixIsJudgedByItself() {
        let rig = Rig()
        rig.type("teh omw")
        rig.paste("teh")
        rig.field.editing(as: .correction(except: ["On my way!"])) {
            for (range, text) in [(7..<10, "the"), (4..<7, "On my way!"), (0..<3, "the")] {
                rig.field.insertText(text, replacementRange: NSRange(range))
            }
        }
        #expect(rig.field.string == "the On my way!the")
        #expect(rig.marks == "tttt??????????ooo")
    }

    /// The same fixes by some other way: only the words that stay the same keep their mark.
    @Test func aChangeNobodyExplainsIsUnknownUnlessTheWordsAreTheSame() {
        let rig = Rig()
        rig.type("don't go cafe")
        func put(_ text: String, at range: Range<Int>) {
            rig.field.textStorage?.replaceCharacters(in: NSRange(range), with: text)
        }
        put("\u{2019}", at: 3..<4)
        put("\u{E9}", at: 12..<13)
        #expect(rig.marks.allSatisfy { $0 == "t" })
        put("gone", at: 6..<8)
        #expect(rig.field.string == "don\u{2019}t gone caf\u{E9}")
        #expect(rig.marks == "tttttt????ttttt")
    }

    @Test func aLongTextFromOneKeyIsNotTyping() {
        let rig = Rig()
        rig.press("send all of it")
        #expect(rig.marks.allSatisfy { $0 == "?" })
    }

    @Test func aNewDraftBringsItsOwnMarks() {
        let rig = Rig()
        rig.type("abc")
        rig.field.replaceAll(with: "xy", origins: [AskInputSpan(0..<1, .outside)])
        #expect(rig.marks == "o?")
        rig.field.replaceAll(with: "xy")
        #expect(rig.marks == "??")
    }
}
