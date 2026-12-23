import AppKit
import HaloNotes
import Testing

@testable import HaloUI

/// The list and quote keys in Source (add-notes-live-editing D4): Return, Tab, Shift-Tab and Backspace, each one
/// Undo, and none of them while marked text composes, in code or with completion open.
@Suite(.serialized) @MainActor struct ListKeyTests {
    private func type(_ text: String, into view: HaloTextView) {
        for character in text { view.insertText(String(character), replacementRange: view.selectedRange()) }
    }

    private func press(_ selector: Selector, in view: HaloTextView) {
        view.doCommand(by: selector)
    }

    private let returnKey = #selector(NSResponder.insertNewline(_:))
    private let tab = #selector(NSResponder.insertTab(_:))
    private let shiftTab = #selector(NSResponder.insertBacktab(_:))
    private let backspace = #selector(NSResponder.deleteBackward(_:))

    /// The spec's "Continue and end a list".
    @Test func continueAndEndAList() throws {
        let harness = EditorHarness(text: "")
        let view = harness.textView
        let undo = try #require(view.undoManager)
        type("- [ ] Call Jon", into: view)
        harness.endEvent()
        press(returnKey, in: view)
        harness.endEvent()
        #expect(view.string == "- [ ] Call Jon\n- [ ] ")
        type("Email Cameron", into: view)
        harness.endEvent()
        press(returnKey, in: view)
        harness.endEvent()
        press(returnKey, in: view)
        harness.endEvent()
        #expect(view.string == "- [ ] Call Jon\n- [ ] Email Cameron\n\n")
        #expect(view.selectedRange() == NSRange(location: (view.string as NSString).length, length: 0))
        // Each Return is one Undo.
        undo.undo()
        #expect(view.string == "- [ ] Call Jon\n- [ ] Email Cameron\n- [ ] ")
        undo.redo()
        type("Notes", into: view)
        let blocks = HaloMarkdown.parse(view.string).blocks
        #expect(blocks.last?.kind == .paragraph)
    }

    /// Return then Backspace after an item leaves no marker, and a word typed next is a paragraph.
    @Test func returnThenBackspace() throws {
        let harness = EditorHarness(text: "- [ ] Call Jon")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 14, length: 0))
        press(returnKey, in: view)
        harness.endEvent()
        press(backspace, in: view)
        harness.endEvent()
        #expect(!view.string.contains("- [ ] \n") && !view.string.hasSuffix("- [ ] "))
        type("Later", into: view)
        #expect(HaloMarkdown.parse(view.string).blocks.last?.kind == .paragraph)
        #expect(view.string == "- [ ] Call Jon\n\nLater")
    }

    /// The spec's "Continue and end a quote", in Source.
    @Test func continueAndEndAQuote() {
        let harness = EditorHarness(text: "> Ship it")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 9, length: 0))
        press(returnKey, in: view)
        type("Friday", into: view)
        press(returnKey, in: view)
        press(returnKey, in: view)
        #expect(view.string == "> Ship it\n> Friday\n\n")
        type("After", into: view)
        #expect(view.string == "> Ship it\n> Friday\n\nAfter")
        #expect(HaloMarkdown.parse(view.string).blocks.map(\.kind) == [.blockQuote, .paragraph])
    }

    /// The spec's "Rejoin a split numbered list", in Source.
    @Test func rejoinASplitNumberedList() throws {
        let harness = EditorHarness(text: "1. a\n2. \n3. c")
        let view = harness.textView
        let undo = try #require(view.undoManager)
        view.setSelectedRange(NSRange(location: 8, length: 0))
        press(returnKey, in: view)
        harness.endEvent()
        #expect(view.string == "1. a\n\n\n\n3. c")
        press(backspace, in: view)
        harness.endEvent()
        #expect(view.string == "1. a\n2. c")
        undo.undo()
        #expect(view.string == "1. a\n\n\n\n3. c")
    }

    /// Backspace on an empty line between blank lines whose neighbors are not one list deletes one character.
    @Test func backspaceElsewhereDeletesOneCharacter() {
        let harness = EditorHarness(text: "- a\n\n\n\nPlans")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 5, length: 0))
        press(backspace, in: view)
        #expect(view.string == "- a\n\n\nPlans")
    }

    @Test func numbersFollow() throws {
        let harness = EditorHarness(text: "1. a\n2. b\n3. c")
        let view = harness.textView
        let undo = try #require(view.undoManager)
        view.setSelectedRange(NSRange(location: 4, length: 0))
        press(returnKey, in: view)
        harness.endEvent()
        type("x", into: view)
        harness.endEvent()
        #expect(view.string == "1. a\n2. x\n3. b\n4. c")
        undo.undo()
        undo.undo()
        #expect(view.string == "1. a\n2. b\n3. c")
    }

    /// An imported list: a picture under an item, and the next number with no blank line after it.
    @Test func numbersFollowPastAPicture() throws {
        let picture = "1. Open Settings\n\n   ![[Photo.png]]\n"
        let note = picture + "2. Click General\n3. Choose Halo\n4. Restart"
        let harness = EditorHarness(text: note)
        let view = harness.textView
        let undo = try #require(view.undoManager)
        view.setSelectedRange(NSRange(location: NSMaxRange((note as NSString).range(of: "General")), length: 0))
        for word in ["x", "y"] {
            press(returnKey, in: view)
            harness.endEvent()
            type(word, into: view)
            harness.endEvent()
        }
        #expect(view.string == picture + "2. Click General\n3. x\n4. y\n5. Choose Halo\n6. Restart")
        for _ in 0..<4 { undo.undo() }
        #expect(view.string == note)
        view.setSelectedRange(NSRange(location: NSMaxRange((note as NSString).range(of: "General")), length: 0))
        press(tab, in: view)
        #expect(view.string == picture + "   1. Click General\n2. Choose Halo\n3. Restart")
    }

    @Test func tabAndShiftTab() throws {
        let harness = EditorHarness(text: "- a\n- b")
        let view = harness.textView
        let undo = try #require(view.undoManager)
        var beeps = 0
        view.beepHook = { beeps += 1 }
        view.setSelectedRange(NSRange(location: 7, length: 0))
        press(tab, in: view)
        harness.endEvent()
        #expect(view.string == "- a\n  - b")
        press(shiftTab, in: view)
        harness.endEvent()
        #expect(view.string == "- a\n- b")
        undo.undo()
        #expect(view.string == "- a\n  - b")
        undo.undo()
        #expect(view.string == "- a\n- b")
        // Tab on the first item and Shift-Tab on a top-level item change nothing and register no Undo.
        view.load("- a\n- b", runs: [])
        view.setSelectedRange(NSRange(location: 3, length: 0))
        press(tab, in: view)
        press(shiftTab, in: view)
        #expect(view.string == "- a\n- b")
        #expect(!undo.canUndo)
        #expect(beeps == 2)
        // Tab in a paragraph types a tab, as today.
        view.load("Plans", runs: [])
        view.setSelectedRange(NSRange(location: 5, length: 0))
        press(tab, in: view)
        #expect(view.string == "Plans\t")
    }

    /// Lists nested with tabs, as Obsidian and Halo 0.0.2 write them: each key moves the item, and Return ends it.
    @Test func keysInATabIndentedList() throws {
        let harness = EditorHarness(text: "- a\n\t- b\n\t- c")
        let view = harness.textView
        let undo = try #require(view.undoManager)
        var beeps = 0
        view.beepHook = { beeps += 1 }
        view.setSelectedRange(NSRange(location: 13, length: 0))
        press(tab, in: view)
        harness.endEvent()
        #expect(view.string == "- a\n\t- b\n      - c")
        undo.undo()
        #expect(view.string == "- a\n\t- b\n\t- c")
        view.setSelectedRange(NSRange(location: 13, length: 0))
        press(shiftTab, in: view)
        harness.endEvent()
        #expect(view.string == "- a\n\t- b\n- c")
        view.load("- a\n\t- ", runs: [])
        view.setSelectedRange(NSRange(location: 7, length: 0))
        press(returnKey, in: view)
        harness.endEvent()
        #expect(view.string == "- a\n- ")
        press(returnKey, in: view)
        harness.endEvent()
        #expect(view.string == "- a\n\n")
        #expect(beeps == 0)
    }

    /// Code whose tabs would run to other stops: the key beeps, and nothing changes, numbers included.
    @Test func tabThatWouldChangeCodeBeeps() throws {
        let code = "1. a\n2. b\n\n\t```\n\t\tx\n\t```"
        let harness = EditorHarness(text: code)
        let view = harness.textView
        var beeps = 0
        view.beepHook = { beeps += 1 }
        view.setSelectedRange(NSRange(location: 9, length: 0))
        press(tab, in: view)
        harness.endEvent()
        #expect(view.string == code)
        #expect(try #require(view.undoManager).canUndo == false)
        #expect(beeps == 1)
    }

    /// The way out of a nested numbered list: Return on the empty middle item, then typing. The next item nests in it.
    @Test func returnOnAnEmptyMiddleNumberedItem() {
        let harness = EditorHarness(text: "1. a\n   1. b\n   2. \n   3. d")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 19, length: 0))
        press(returnKey, in: view)
        type("c", into: view)
        #expect(view.string == "1. a\n   1. b\n2. c\n   1. d")
        let items = HaloMarkdown.parse(view.string).blocks.filter {
            if case .listItem = $0.kind { true } else { false }
        }
        #expect(items.map(\.depth) == [1, 2, 1, 2])
    }

    /// A numbered outline typed with the keys: an item that comes back out of a deeper one, or that Tab puts beside it,
    /// goes on from the item before it there, and so does Return.
    @Test func numbersGoOnInATypedOutline() {
        let harness = EditorHarness(text: "")
        let view = harness.textView
        type("1. Venue", into: view)
        press(returnKey, in: view)
        press(tab, in: view)
        type("Dates", into: view)
        press(returnKey, in: view)
        press(tab, in: view)
        type("Rooms", into: view)
        press(returnKey, in: view)
        press(shiftTab, in: view)
        press(shiftTab, in: view)
        type("Food", into: view)
        #expect(view.string == "1. Venue\n   1. Dates\n      1. Rooms\n2. Food")
        press(tab, in: view)
        press(returnKey, in: view)
        type("Music", into: view)
        #expect(view.string == "1. Venue\n   1. Dates\n      1. Rooms\n   2. Food\n   3. Music")
    }

    /// An item nested with Tab in a list indented by four spaces or a tab, then its parent moved out: the parent's next
    /// sibling comes to nest beside it, not in it. One Undo takes the move back.
    @Test func shiftTabNestsTheNextItemsBesideItsOwn() throws {
        for indent in ["    ", "\t"] {
            let harness = EditorHarness(text: "- Trip\n\(indent)- Venue\n\(indent)- Food\n- Done")
            let view = harness.textView
            func end(of word: String) -> NSRange {
                NSRange(location: NSMaxRange((view.string as NSString).range(of: word)), length: 0)
            }
            view.setSelectedRange(end(of: "Venue"))
            press(returnKey, in: view)
            type("Deposit", into: view)
            press(tab, in: view)
            harness.endEvent()
            let before = view.string
            view.setSelectedRange(end(of: "Venue"))
            press(shiftTab, in: view)
            harness.endEvent()
            #expect(view.string == "- Trip\n- Venue\n  - Deposit\n  - Food\n- Done")
            let items = HaloMarkdown.parse(view.string).blocks.filter {
                if case .listItem = $0.kind { true } else { false }
            }
            #expect(items.map(\.depth) == [1, 1, 2, 2, 1])
            try #require(view.undoManager).undo()
            #expect(view.string == before)
        }
    }

    /// Return and Backspace on an empty item let the lines nested in it out one level, as one Undo.
    @Test func anEmptyItemLetsItsLinesOut() throws {
        for key in [returnKey, backspace] {
            let harness = EditorHarness(text: "- a\n- \n\t- b")
            let view = harness.textView
            view.setSelectedRange(NSRange(location: 6, length: 0))
            press(key, in: view)
            harness.endEvent()
            #expect(view.string == "- a\n\n\n\n- b")
            #expect(view.selectedRange() == NSRange(location: 5, length: 0))
            try #require(view.undoManager).undo()
            #expect(view.string == "- a\n- \n\t- b")
        }
    }

    /// Over code whose tabs cannot move out, Return beeps and Backspace deletes one character, so the marker can go.
    @Test func anEmptyItemOverCodeThatCannotMove() throws {
        let note = "1. a\n   1. \n\t\t```\n\t\t\tx\n\t\t```"
        let harness = EditorHarness(text: note)
        let view = harness.textView
        var beeps = 0
        view.beepHook = { beeps += 1 }
        view.setSelectedRange(NSRange(location: 11, length: 0))
        press(returnKey, in: view)
        harness.endEvent()
        #expect(view.string == note)
        #expect(beeps == 1)
        #expect(try #require(view.undoManager).canUndo == false)
        press(backspace, in: view)
        #expect(view.string == note.replacingOccurrences(of: "1. \n", with: "1.\n"))
        #expect(beeps == 1)
    }

    @Test func notInCode() {
        let harness = EditorHarness(text: "```\n- item\n```")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 10, length: 0))
        press(returnKey, in: view)
        #expect(view.string == "```\n- item\n\n```")
        view.load("---\ntags: [a]\n---\n", runs: [])
        view.setSelectedRange(NSRange(location: 13, length: 0))
        press(returnKey, in: view)
        #expect(view.string == "---\ntags: [a]\n\n---\n")
    }

    @Test func notWhileComposing() {
        let harness = EditorHarness(text: "- a")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 3, length: 0))
        view.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        #expect(view.hasMarkedText())
        #expect(!view.handleBlockKey(returnKey))
        #expect(!view.handleBlockKey(tab))
        view.unmarkText()
        view.setSelectedRange(NSRange(location: 4, length: 0))
        #expect(view.handleBlockKey(returnKey))
        #expect(view.string == "- ak\n- ")
    }

    @Test func notWithCompletionOpen() throws {
        let harness = EditorHarness(text: "- see ")
        let view = harness.textView
        view.completionSource = CompletionTests.source()
        view.setSelectedRange(NSRange(location: 6, length: 0))
        type("[[Ro", into: view)
        let completion = try #require(view.completion)
        #expect(completion.isActive)
        #expect(!view.handleBlockKey(returnKey))
        #expect(!view.handleBlockKey(tab))
        #expect(!view.handleBlockKey(backspace))
        view.closeCompletion()
    }
}
