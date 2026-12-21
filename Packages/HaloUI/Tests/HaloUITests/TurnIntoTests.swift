import AppKit
import HaloNotes
import Testing

@testable import HaloUI

/// The context menu's Insert and Turn Into (add-notes-live-editing D2, D3), and the spec's kind changes through
/// them: each one Undo, words byte-identical, the result parsing as the intended blocks.
@Suite(.serialized) @MainActor struct TurnIntoTests {
    /// The context menu for a right-click on the selection's first character, which keeps the selection.
    private func contextMenu(_ view: HaloTextView, _ harness: EditorHarness) throws -> NSMenu {
        let selection = view.selectedRange()
        let screen = view.firstRect(
            forCharacterRange: NSRange(location: selection.location, length: 1), actualRange: nil)
        let point = harness.window.convertPoint(fromScreen: NSPoint(x: screen.midX, y: screen.midY))
        defer { view.setSelectedRange(selection) }
        let event = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: harness.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        return try #require(view.menu(for: event))
    }

    private func submenu(_ title: String, of menu: NSMenu) throws -> NSMenu {
        try #require(menu.items.first { $0.title == title }?.submenu)
    }

    private func choose(_ title: String, in menu: NSMenu, view: HaloTextView) throws {
        let item = try #require(menu.items.first { $0.title == title })
        #expect(view.validateUserInterfaceItem(item), "\(title)")
        _ = (item.target as? NSObject)?.perform(item.action, with: item)
    }

    @Test func menuOrder() throws {
        let harness = EditorHarness(text: "Plans")
        let view = harness.textView
        view.noteMenuItems = { [NSMenuItem(title: "Move to Trash", action: nil, keyEquivalent: "")] }
        let menu = try contextMenu(view, harness)
        #expect(menu.items.first?.title == "Insert")
        #expect(menu.items[1].title == "Turn Into")
        #expect(menu.items[2].isSeparatorItem)
        #expect(menu.items.last?.title == "Move to Trash")
        let turn = try submenu("Turn Into", of: menu)
        #expect(
            turn.items.map(\.title) == [
                "Body Text", "Heading 1", "Heading 2", "Heading 3", "Bulleted List", "Numbered List", "Checklist",
                "Quote", "Callout\u{2026}", "Code Block\u{2026}",
            ])
        let insert = try submenu("Insert", of: menu)
        let ids = insert.items.compactMap(\.identifier)
        #expect(ids == NoteComponent.allCases.map(\.itemIdentifier))
    }

    @Test func noComponentItemsInReading() throws {
        let harness = EditorHarness(text: "Plans")
        let view = harness.textView
        view.isEditable = false
        let menu = try contextMenu(view, harness)
        #expect(!menu.items.contains { $0.title == "Insert" || $0.title == "Turn Into" })
    }

    /// The spec's "Quote to body text".
    @Test func quoteToBodyText() throws {
        let text = "> one\n> two\n> three"
        let harness = EditorHarness(text: text)
        let view = harness.textView
        let undo = try #require(view.undoManager)
        view.setSelectedRange(NSRange(location: 0, length: 19))
        try choose("Body Text", in: try submenu("Turn Into", of: try contextMenu(view, harness)), view: view)
        harness.endEvent()
        #expect(view.string == "one\ntwo\nthree")
        undo.undo()
        #expect(view.string == text)
    }

    /// The spec's "Three paragraphs into one callout".
    @Test func threeParagraphsIntoOneCallout() throws {
        let harness = EditorHarness(text: "Plans\n\nNext\n\nLater")
        let view = harness.textView
        view.presentChooser = { _, _, done in done(.callout(type: "note")) }
        view.setSelectedRange(NSRange(location: 0, length: 17))
        try choose("Callout\u{2026}", in: try submenu("Turn Into", of: try contextMenu(view, harness)), view: view)
        #expect(view.string == "> [!note]\n> Plans\n>\n> Next\n>\n> Later")
        #expect(HaloMarkdown.parse(view.string).blocks.map(\.kind) == [.callout(type: "note")])
    }

    /// The spec's "Lines into one heading".
    @Test func linesIntoOneHeading() throws {
        let harness = EditorHarness(text: "Plans for  \nJon")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 0, length: 15))
        try choose("Heading 2", in: try submenu("Turn Into", of: try contextMenu(view, harness)), view: view)
        #expect(view.string == "## Plans for Jon")
    }

    /// The spec's "Callout with a title to body text" and "Callout to quote", the caret on the callout's head line
    /// (a caret on a body line changes that line, design D3).
    @Test func calloutWithATitle() throws {
        let text = "> [!tip] Before you ship\n> Run the tests"
        let harness = EditorHarness(text: text)
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 12, length: 0))
        try choose("Body Text", in: try submenu("Turn Into", of: try contextMenu(view, harness)), view: view)
        #expect(view.string == "Before you ship\n\nRun the tests")
        view.load(text, runs: [])
        view.setSelectedRange(NSRange(location: 12, length: 0))
        try choose("Quote", in: try submenu("Turn Into", of: try contextMenu(view, harness)), view: view)
        #expect(view.string == "> Before you ship\n>\n> Run the tests")
    }

    /// The spec's "Middle item to body text" and "First numbered item to body text".
    @Test func itemsToBodyText() throws {
        let harness = EditorHarness(text: "- a\n- b\n- c")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 6, length: 0))
        try choose("Body Text", in: try submenu("Turn Into", of: try contextMenu(view, harness)), view: view)
        #expect(view.string == "- a\n\nb\n\n- c")
        view.load("1. a\n2. b\n3. c", runs: [])
        view.setSelectedRange(NSRange(location: 3, length: 0))
        try choose("Body Text", in: try submenu("Turn Into", of: try contextMenu(view, harness)), view: view)
        #expect(view.string == "a\n\n1. b\n2. c")
    }

    /// Turn Into is off in front matter and tables; Insert follows "Where a block can go" with the D2 help.
    @Test func whereTheyAreOff() throws {
        let text = "---\ntitle: x\n---\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n\n```\ncode\n```\n"
        let harness = EditorHarness(text: text)
        let view = harness.textView
        for (offset, place, offered) in [
            (6, "properties", Set<NoteComponent>([.todaysDate, .currentTime])),
            (40, "table", Set(NoteComponent.allCases.filter { $0.kind == .inline })),
            (55, "code block", Set<NoteComponent>([.todaysDate, .currentTime])),
        ] {
            view.setSelectedRange(NSRange(location: offset, length: 0))
            let menu = try contextMenu(view, harness)
            let turn = try submenu("Turn Into", of: menu)
            let turnOn = turn.items.filter { view.validateUserInterfaceItem($0) }
            #expect(turnOn.isEmpty == (place != "code block"), "\(place)")
            let insert = try submenu("Insert", of: menu)
            for item in insert.items where !item.isSeparatorItem {
                let component = try #require((item.representedObject as? NoteComponentRequest)?.component)
                let on = view.validateUserInterfaceItem(item)
                #expect(on == offered.contains(component), "\(place) \(component)")
                if !on {
                    #expect(
                        item.toolTip
                            == "Move out of the \(place) to add this. The + beside the \(place) adds it after the \(place)."
                    )
                    #expect(item.accessibilityHelp() == "Move out of the \(place) to add this.")
                }
            }
        }
        // A selection from a paragraph into a table's first row counts as in the table.
        view.load("Plans\n\n| a | b |\n| --- | --- |\n| 1 | 2 |", runs: [])
        view.setSelectedRange(NSRange(location: 2, length: 33))
        let insert = try submenu("Insert", of: try contextMenu(view, harness))
        let table = try #require(insert.items.first { $0.identifier == NoteComponent.table.itemIdentifier })
        #expect(!view.validateUserInterfaceItem(table))
    }

    @Test func insertFromTheContextMenu() throws {
        let harness = EditorHarness(text: "Plans")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 5, length: 0))
        let insert = try submenu("Insert", of: try contextMenu(view, harness))
        let divider = try #require(insert.items.first { $0.identifier == NoteComponent.divider.itemIdentifier })
        #expect(view.validateUserInterfaceItem(divider))
        view.insertNoteComponent(divider)
        #expect(view.string == "Plans\n\n---\n\n")
        #expect(view.undoManager?.undoActionName == "Insert Divider")
    }
}
