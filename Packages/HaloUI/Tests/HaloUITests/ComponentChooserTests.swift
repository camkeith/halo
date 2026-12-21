import AppKit
import HaloNotes
import Testing

@testable import HaloUI

/// The choosers that take key (add-notes-live-editing D2, D16): the table size grid, the callout type menu, the code
/// language list with Other…, and Date… through the shared date picker.
@Suite(.serialized) @MainActor struct ComponentChooserTests {
    private func editor(_ text: String) -> EditorHarness {
        let harness = EditorHarness(text: text)
        harness.window.orderFront(nil)
        harness.textView.completionSource = CompletionSource()
        return harness
    }

    private func key(_ code: UInt16, _ characters: String = "", flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    private func press(_ code: UInt16, in controller: ComponentChooserController) throws {
        controller.keyView.keyDown(with: try key(code))
    }

    private static let left: UInt16 = 123
    private static let right: UInt16 = 124
    private static let down: UInt16 = 125
    private static let returnKey: UInt16 = 36
    private static let escape: UInt16 = 53

    @Test func gridKeysChooseASize() throws {
        let harness = editor("Plans")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.insertComponent(.table)
        let controller = try #require(view.componentChoosers.controller)
        #expect(controller.table.accessibilityValue == "3 columns by 2 rows")
        try press(Self.right, in: controller)
        try press(Self.down, in: controller)
        #expect(controller.table.accessibilityValue == "4 columns by 3 rows")
        for _ in 0..<12 { try press(Self.right, in: controller) }
        #expect(controller.table.columns == TableSizeModel.maxColumns)
        for _ in 0..<4 { try press(Self.left, in: controller) }
        #expect(view.string == "Plans")
        try press(Self.returnKey, in: controller)
        let table = try #require(HaloMarkdown.parse(view.string).blocks.last)
        #expect(table.kind == .table)
        #expect(view.string.contains("| Column 1 | Column 2 | Column 3 | Column 4 |"))
        #expect(view.string.components(separatedBy: "\n").filter { $0.hasPrefix("|  |") }.count == 3)
        #expect(view.undoManager?.undoActionName == "Insert Table")
        #expect(harness.window.firstResponder === view)
        #expect(view.componentChoosers.controller == nil)
    }

    @Test(arguments: [false, true])
    func escapeAndCommandWInsertNothing(commandW: Bool) throws {
        let harness = editor("Plans\n\nMore")
        defer { harness.window.close() }
        let view = harness.textView
        let caret = NSRange(location: 3, length: 0)
        view.setSelectedRange(caret)
        view.insertComponent(.table)
        let controller = try #require(view.componentChoosers.controller)
        try press(Self.right, in: controller)
        // Whatever held focus while the chooser was open, it comes back to the note.
        harness.window.makeFirstResponder(nil)
        if commandW {
            #expect(controller.keyView.performKeyEquivalent(with: try key(13, "w", flags: .command)))
        } else {
            try press(Self.escape, in: controller)
        }
        #expect(view.string == "Plans\n\nMore")
        #expect(view.undoManager?.canUndo == false)
        #expect(harness.window.firstResponder === view)
        #expect(view.selectedRange() == caret)
        #expect(view.componentChoosers.controller == nil)
    }

    @Test func calloutTypeMenu() throws {
        let harness = editor("Plans")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.insertComponent(.callout)
        let controller = try #require(view.componentChoosers.controller)
        let list = try #require(controller.list)
        #expect(list.options.map(\.title) == ["Note", "Tip", "Warning", "Danger", "Quote"])
        try press(Self.down, in: controller)
        try press(Self.returnKey, in: controller)
        #expect(view.string == "Plans\n\n> [!tip]\n> \n\n")
        #expect(view.undoManager?.undoActionName == "Insert Callout")
    }

    @Test func codeLanguageListAndOther() throws {
        let harness = editor("Plans")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.insertComponent(.codeBlock)
        let controller = try #require(view.componentChoosers.controller)
        let list = try #require(controller.list)
        #expect(controller.chooser == .codeLanguage)
        #expect(ComponentChooserLabels.codeLanguage == "Code language")
        #expect(
            list.options.map(\.title) == [
                "Plain Text", "Swift", "Python", "JavaScript", "TypeScript", "JSON", "Shell", "HTML", "CSS", "SQL",
                "Markdown", "YAML",
            ])
        // Up from the first row wraps to Other…; Return opens its field without writing.
        controller.keyView.keyDown(with: try key(126))
        #expect(list.selected == list.options.count)
        try press(Self.returnKey, in: controller)
        #expect(list.editingOther)
        #expect(view.string == "Plans")
        list.otherText = "c plus"
        #expect(list.otherMessage == ListChooserModel.otherRefusal)
        controller.handle(.commit)
        #expect(view.string == "Plans")
        #expect(!controller.isFinished)
        list.otherText = "c++"
        #expect(list.otherMessage == nil)
        controller.handle(.commit)
        #expect(view.string == "Plans\n\n```c++\n\n```\n\n")
        #expect(view.undoManager?.undoActionName == "Insert Code Block")
    }

    /// The list and the field Other… shows are labelled "Code language"; the grid "Table size".
    @Test func chooserLabels() {
        #expect(ComponentChooserController(chooser: .codeLanguage) { _ in }.label == "Code language")
        #expect(ComponentChooserController(chooser: .calloutType) { _ in }.label == "Callout type")
        #expect(ComponentChooserController(chooser: .tableSize) { _ in }.label == "Table size")
        let model = ListChooserModel(options: ListChooserModel.codeLanguages, allowsOther: true)
        model.select(model.options.count)
        #expect(model.commit() == nil)
        #expect(model.editingOther)
    }

    @Test func aHaloWriteClosesTheChooser() throws {
        let harness = editor("Plans")
        defer { harness.window.close() }
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.insertComponent(.table)
        let controller = try #require(view.componentChoosers.controller)
        var said: [String] = []
        view.announce = { said.append($0) }
        view.reload("Plans for Jon", runs: [])
        #expect(view.componentChoosers.controller == nil)
        #expect(said == [HaloTextView.chooserClosedByEdit])
        try press(Self.returnKey, in: controller)
        #expect(view.string == "Plans for Jon")
    }

    /// Any other edit while a chooser is open (a dictation landing in the note) closes it without a choice and says
    /// so, so a later Return commits nothing.
    @Test func anEditClosesTheChooserAndSaysSo() throws {
        let harness = editor("Plans")
        defer { harness.window.close() }
        let view = harness.textView
        var said: [String] = []
        view.announce = { said.append($0) }
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.insertComponent(.table)
        let controller = try #require(view.componentChoosers.controller)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(view.insert("Jon ", runs: []))
        #expect(view.componentChoosers.controller == nil)
        #expect(said == [HaloTextView.chooserClosedByEdit])
        try press(Self.returnKey, in: controller)
        #expect(view.string == "Jon Plans")
        // A chosen size writes once, with no announcement about a change.
        said = []
        view.setSelectedRange(NSRange(location: 9, length: 0))
        view.insertComponent(.table)
        try press(Self.returnKey, in: try #require(view.componentChoosers.controller))
        #expect(view.string.contains("| Column"))
        #expect(!said.contains(HaloTextView.chooserClosedByEdit))
    }

    /// The spec's "Slash command with a chooser" with the real grid.
    @Test func slashWithTheGrid() throws {
        let harness = editor("Plans\n\n")
        defer { harness.window.close() }
        let view = harness.textView
        let undo = try #require(view.undoManager)
        view.setSelectedRange(NSRange(location: 7, length: 0))
        for character in "/tab" { view.insertText(String(character), replacementRange: view.selectedRange()) }
        harness.endEvent()
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        var controller = try #require(view.componentChoosers.controller)
        try press(Self.escape, in: controller)
        #expect(view.string == "Plans\n\n/tab")
        #expect(view.selectedRange() == NSRange(location: 11, length: 0))
        #expect(harness.window.firstResponder === view)
        #expect(undo.undoActionName != "Insert Table")
        view.updateCompletion(openNew: true)
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        controller = try #require(view.componentChoosers.controller)
        try press(Self.returnKey, in: controller)
        harness.endEvent()
        #expect(
            view.string
                == "Plans\n\n| Column 1 | Column 2 | Column 3 |\n| --- | --- | --- |\n|  |  |  |\n|  |  |  |\n\n")
        #expect(undo.undoActionName == "Insert Table")
        undo.undo()
        #expect(view.string == "Plans\n\n/tab")
    }

    /// Date… opens on the note's clock and calendar, so its today is the one `@` completion uses.
    @Test func dateOpensOnTheNoteClock() {
        let harness = editor("Call Jon ")
        defer { harness.window.close() }
        let view = harness.textView
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 14, minute: 20))!
        var source = CompletionSource()
        source.clock = { NoteClock(now: now, calendar: calendar) }
        view.completionSource = source
        view.setSelectedRange(NSRange(location: 9, length: 0))
        view.insertComponent(.date)
        #expect(view.componentChoosers.dateBox?.state.now == now)
        #expect(view.componentChoosers.dateBox?.state.calendar.timeZone == calendar.timeZone)
        view.componentChoosers.answerDate(nil)
        #expect(view.componentChoosers.dateBox == nil)
    }

    /// Date… links the chosen day's daily note as `@` does; closing the picker inserts nothing.
    @Test func dateLinksTheDailyNote() throws {
        let harness = editor("Call Jon ")
        defer { harness.window.close() }
        let view = harness.textView
        var source = CompletionSource()
        source.dailyNoteTitle = { _ in "2026-12-10" }
        view.completionSource = source
        view.setSelectedRange(NSRange(location: 9, length: 0))
        view.insertComponent(.date)
        #expect(view.componentChoosers.isOpen)
        harness.window.makeFirstResponder(nil)
        view.componentChoosers.answerDate(nil)
        #expect(harness.window.firstResponder === view)
        #expect(view.string == "Call Jon ")
        #expect(view.undoManager?.canUndo == false)
        view.insertComponent(.date)
        view.componentChoosers.answerDate(Date())
        #expect(view.string == "Call Jon [[2026-12-10]]")
        #expect(view.undoManager?.undoActionName == "Insert Date")
        #expect(harness.window.firstResponder === view)
        #expect(NoteComponent.date.help == "Links to that day's daily note")
        #expect(NoteComponent.todaysDate.help == "Types today's date as text")
    }
}
