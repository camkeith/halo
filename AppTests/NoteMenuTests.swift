import AppKit
import Foundation
import HaloNotes
import HaloUI
import Testing

@testable import Halo

/// The note menu items in the live main window (add-notes-editor D11, D19): each is a nil-targeted action the focused
/// note answers, enabled only where something can act.
@Suite(.serialized) @MainActor struct NoteMenuTests {
    @Test func findShowsTheFindBar() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "A", body: "Find this text", at: rig.notes.instant)
        let host = try await rig.open(id)
        let view = host.editor.sourceView
        rig.controller.window.makeFirstResponder(view)
        let find = try #require(Self.item(NoteShortcuts.find))
        #expect(find.action == #selector(NSTextView.performTextFinderAction(_:)))
        #expect(find.tag == NSTextFinder.Action.showFindInterface.rawValue)
        #expect(view.validateUserInterfaceItem(find))

        #expect(Self.send(find, in: rig.controller.window))
        try await waitUntil { host.editor.isFindBarVisible }
        #expect(!view.didSwitchToTextKit1)
    }

    @Test func boldWrapsTheSelection() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "A", body: "make this bold", at: rig.notes.instant)
        let host = try await rig.open(id)
        let view = host.editor.sourceView
        rig.controller.window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 10, length: 4))
        let bold = try #require(Self.item(NoteShortcuts.bold))
        #expect(bold.action == #selector(HaloTextView.formatBold(_:)))

        #expect(Self.send(bold, in: rig.controller.window))
        #expect(view.string == "make this **bold**")
        rig.undo.undo()
        #expect(view.string == "make this bold")
    }

    @Test func formatItemsAreDisabledInTheReadingView() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "A", body: "Text", at: rig.notes.instant)
        let host = try await rig.open(id)
        let items = Self.menu.items.first { $0.title == "Format" }?.submenu?.items.filter { $0.action != nil } ?? []
        #expect(items.count == 19)
        rig.controller.window.makeFirstResponder(host.editor.sourceView)
        let needLinks = [#selector(HaloTextView.formatLink(_:)), #selector(HaloTextView.editLink(_:))]
        for item in items where !needLinks.contains(where: { $0 == item.action }) {
            #expect(host.editor.sourceView.validateUserInterfaceItem(item), "\(item.title)")
        }

        rig.controller.toggleReadingView(nil)
        try await waitUntil { host.editor.documentView === host.editor.readingView }
        rig.controller.window.makeFirstResponder(host.editor.readingView)
        for item in items {
            #expect(!host.editor.readingView.validateUserInterfaceItem(item), "\(item.title)")
        }
        let save = try #require(Self.item(NoteShortcuts.saveVersion))
        #expect(rig.controller.validateMenuItem(save))
    }

    @Test func pasteAndMatchStyleIgnoresHTML() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "A", at: rig.notes.instant)
        let host = try await rig.open(id)
        let view = host.editor.sourceView
        let item = try #require(Self.item(NoteShortcuts.matchStyle))
        #expect(item.action == #selector(NSTextView.pasteAsPlainText(_:)))
        let pasteboard = FakeNotePasteboard()
        pasteboard.strings[.html] = "<p><b>Bold</b> words</p>"
        pasteboard.strings[.string] = "Bold words"

        #expect(view.readPaste(from: pasteboard, matchStyle: true))
        #expect(view.string == "Bold words")
        view.string = ""
        #expect(view.readPaste(from: pasteboard, matchStyle: false))
        #expect(view.string.contains("**Bold**"))
    }

    @Test func noteCommandsNeedAShownNote() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        for chord in [NoteShortcuts.saveVersion, NoteShortcuts.readingView, NoteShortcuts.inspector] {
            let item = try #require(Self.item(chord))
            #expect(!rig.controller.validateMenuItem(item), "\(item.title)")
        }
        let id = try await rig.store.createNote(title: "A", at: rig.notes.instant)
        _ = try await rig.open(id)
        for chord in [NoteShortcuts.saveVersion, NoteShortcuts.readingView, NoteShortcuts.inspector] {
            let item = try #require(Self.item(chord))
            #expect(rig.controller.validateMenuItem(item), "\(item.title)")
        }
        let mark = try #require(Self.items.first { $0.title == "Mark as My Own Writing" })
        #expect(!rig.controller.validateMenuItem(mark))
    }

    // MARK: Insert (add-notes-live-editing D2)

    static var insertMenu: NSMenu? { menu.items.first { $0.title == "Insert" }?.submenu }

    /// The Insert menu's catalog items, without the separators and the two moved items.
    static var catalogItems: [NSMenuItem] {
        insertMenu?.items.filter { $0.representedObject is NoteComponentRequest } ?? []
    }

    static func insertItem(_ component: NoteComponent) -> NSMenuItem? {
        catalogItems.first { $0.identifier == component.itemIdentifier }
    }

    /// The responder that would answer `item` along the window's chain, as AppKit enables a nil-targeted item.
    static func target(for item: NSMenuItem, in window: NSWindow) -> NSResponder? {
        guard let action = item.action else { return nil }
        return sequence(first: window.firstResponder, next: { $0?.nextResponder }).compactMap { $0 }
            .first { $0.responds(to: action) }
    }

    /// Choices for every chooser, so each catalog item writes at once.
    static func answerChoosers(in view: HaloTextView) {
        view.presentChooser = { chooser, _, done in
            switch chooser {
            case .tableSize: done(.table(columns: 2, rows: 1))
            case .calloutType: done(.callout(type: "tip"))
            case .codeLanguage: done(.codeBlock(language: "swift"))
            case .link: done(.text("[Roadmap](https://example.com)"))
            case .noteLink: done(.text("[[Roadmap]]"))
            case .date: done(.text("[[2026-12-07]]"))
            case .file: done(nil)
            }
        }
    }

    @Test func insertSitsBetweenEditAndFormat() throws {
        let titles = Self.menu.items.map(\.title)
        let edit = try #require(titles.firstIndex(of: "Edit"))
        #expect(Array(titles[edit...].prefix(3)) == ["Edit", "Insert", "Format"])
        #expect(Self.catalogItems.compactMap(\.identifier) == NoteComponent.allCases.map(\.itemIdentifier))
        let moved = try #require(Self.insertMenu?.items.suffix(2))
        #expect(moved.map(\.title) == ["Note, Meeting or Dictation\u{2026}", "Template\u{2026}"])
        #expect(
            moved.map(\.action) == [
                #selector(MainWindowController.insertInNote(_:)),
                #selector(MainWindowController.insertNoteTemplate(_:)),
            ])
        let editItems = Self.menu.items.first { $0.title == "Edit" }?.submenu?.items ?? []
        #expect(!editItems.contains { moved.map(\.action).contains($0.action) })
        // Without Notes there is no Insert menu.
        let plain = withAppMenusKept { MainMenu.make(registry: LibrarySectionRegistry(shipped: [.home, .dictations])) }
        #expect(!plain.items.contains { $0.title == "Insert" })
    }

    @Test func eachInsertItemWritesInAnEditableNote() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "A", body: "Plans", at: rig.notes.instant)
        let host = try await rig.open(id)
        let view = host.editor.sourceView
        rig.controller.window.makeFirstResponder(view)
        Self.answerChoosers(in: view)
        for item in Self.catalogItems {
            let component = try #require((item.representedObject as? NoteComponentRequest)?.component)
            view.setSelectedRange(NSRange(location: 5, length: 0))
            #expect(Self.target(for: item, in: rig.controller.window) === view, "\(item.title)")
            #expect(view.validateUserInterfaceItem(item), "\(item.title)")
            guard component != .imageOrPDF else { continue }
            #expect(Self.send(item, in: rig.controller.window), "\(item.title)")
            #expect(view.string != "Plans", "\(item.title)")
            #expect(rig.undo.undoActionName == "Insert " + component.plainTitle, "\(item.title)")
            rig.undo.undo()
            #expect(view.string == "Plans", "\(item.title)")
        }
    }

    @Test func insertItemsAreOffInReadingAndWithoutANote() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let window = rig.controller.window
        for item in Self.catalogItems {
            #expect(!(Self.target(for: item, in: window) is HaloTextView), "\(item.title)")
        }
        let moved = Self.insertMenu?.items.suffix(2) ?? []
        for item in moved { #expect(!rig.controller.validateMenuItem(item), "\(item.title)") }

        let id = try await rig.store.createNote(title: "A", body: "Plans", at: rig.notes.instant)
        let host = try await rig.open(id)
        window.makeFirstResponder(host.editor.sourceView)
        for item in moved { #expect(rig.controller.validateMenuItem(item), "\(item.title)") }
        rig.controller.toggleReadingView(nil)
        try await waitUntil { host.editor.documentView === host.editor.readingView }
        window.makeFirstResponder(host.editor.readingView)
        for item in Self.catalogItems {
            #expect(!host.editor.readingView.validateUserInterfaceItem(item), "\(item.title)")
            #expect(item.toolTip == HaloTextView.switchToSourceToAdd, "\(item.title)")
        }
        for item in moved {
            #expect(!rig.controller.validateMenuItem(item), "\(item.title)")
            #expect(item.toolTip == HaloTextView.switchToSourceToAdd, "\(item.title)")
            #expect(item.accessibilityHelp() == HaloTextView.switchToSourceToAdd, "\(item.title)")
        }
        // Back in Source the reason is gone.
        rig.controller.toggleReadingView(nil)
        try await waitUntil { host.editor.documentView === host.editor.sourceView }
        window.makeFirstResponder(host.editor.sourceView)
        for item in moved {
            #expect(rig.controller.validateMenuItem(item), "\(item.title)")
            #expect(item.toolTip == nil, "\(item.title)")
        }
        // While an input method composes, both are off and say why, as the catalog items do.
        host.editor.sourceView.setMarkedText(
            "か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 5, length: 0))
        for item in moved {
            #expect(!rig.controller.validateMenuItem(item), "\(item.title)")
            #expect(item.toolTip == HaloTextView.finishComposingFirst, "\(item.title)")
            #expect(item.accessibilityHelp() == HaloTextView.finishComposingFirst, "\(item.title)")
        }
        for item in Self.catalogItems {
            #expect(!host.editor.sourceView.validateUserInterfaceItem(item), "\(item.title)")
            #expect(item.toolTip == HaloTextView.finishComposingFirst, "\(item.title)")
        }
        host.editor.sourceView.unmarkText()
        for item in moved {
            #expect(rig.controller.validateMenuItem(item), "\(item.title)")
            #expect(item.toolTip == nil, "\(item.title)")
        }
    }

    /// The two items moved from Edit keep working: the picker opens, and Template… is on in the body.
    @Test func theMovedItemsStillWork() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "A", body: "Plans", at: rig.notes.instant)
        let host = try await rig.open(id)
        rig.controller.window.makeFirstResponder(host.editor.sourceView)
        let library = try #require(Self.insertMenu?.items.first { $0.title == MainMenu.insertFromLibraryTitle })
        let template = try #require(Self.insertMenu?.items.first { $0.title == MainMenu.insertTemplateTitle })
        #expect(rig.controller.validateMenuItem(template))
        #expect(template.toolTip == nil)
        #expect(rig.controller.validateMenuItem(library))
        rig.controller.insertInNote(library)
        #expect(host.insertPicker != nil)
    }

    /// The spec's "Caret in a table row in Source", "Caret in a code block", "Help in front matter" and "Help on
    /// Template…": the Insert menu offers only what goes there, and each item that is off says why.
    @Test(arguments: [
        ("| a | b |\n| - | - |\n| 1 | 2 |\n\nNext", 22, "table"), ("```\ncode\n```\n\nNext", 5, "code block"),
        ("---\ntitle: x\n---\n\nNext", 6, "properties"),
    ])
    func insertItemsWhereABlockCannotGo(body: String, caret: Int, place: String) async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "A", body: body, at: rig.notes.instant)
        let host = try await rig.open(id)
        let view = host.editor.sourceView
        rig.controller.window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: caret, length: 0))
        let first = "Move out of the \(place) to add this."
        for item in Self.catalogItems {
            let component = try #require((item.representedObject as? NoteComponentRequest)?.component)
            let on = view.validateUserInterfaceItem(item)
            let expected =
                switch component {
                case .todaysDate, .currentTime: true
                case .link, .noteLink, .date: place == "table"
                default: false
                }
            #expect(on == expected, "\(item.title)")
            #expect(
                item.toolTip == (on ? component.help : first + " The + beside the \(place) adds it after the \(place).")
            )
            #expect(item.accessibilityHelp() == (on ? nil : first))
        }
        let template = try #require(Self.insertMenu?.items.first { $0.title == MainMenu.insertTemplateTitle })
        #expect(!rig.controller.validateMenuItem(template))
        #expect(template.toolTip == first)
        #expect(template.accessibilityHelp() == first)
        #expect(view.string == body)
    }

    /// A selection from a paragraph above a table into its first body row counts as in the table.
    @Test func aSelectionIntoATable() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let body = "Plans\n\n| a | b |\n| - | - |\n| 1 | 2 |"
        let id = try await rig.store.createNote(title: "A", body: body, at: rig.notes.instant)
        let host = try await rig.open(id)
        let view = host.editor.sourceView
        rig.controller.window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 2, length: 25))
        for component in [NoteComponent.table, .divider, .imageOrPDF, .bodyText] {
            #expect(!view.validateUserInterfaceItem(try #require(Self.insertItem(component))), "\(component)")
        }
        #expect(view.validateUserInterfaceItem(try #require(Self.insertItem(.todaysDate))))
        let template = try #require(Self.insertMenu?.items.first { $0.title == MainMenu.insertTemplateTitle })
        #expect(!rig.controller.validateMenuItem(template))
    }

    /// "/" in a table row lists no Insert Template… and no block component, and the row keeps only the typed `/`.
    @Test func slashInATableRow() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let body = "| a | b |\n| - | - |\n| 1 | 2 |"
        let id = try await rig.store.createNote(title: "A", body: body, at: rig.notes.instant)
        let host = try await rig.open(id)
        let view = host.editor.sourceView
        rig.controller.window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 22, length: 0))
        view.insertText("/", replacementRange: view.selectedRange())
        let commands = SlashCommand.matching("", inTableRow: true)
        #expect(!commands.contains(.insertTemplate))
        #expect(
            !commands.contains { if case .component(let component) = $0 { component.kind == .block } else { false } })
        #expect(view.string == "| a | b |\n| - | - |\n| /1 | 2 |")
    }

    /// The "+" beside a table or a code block places a divider after it.
    @Test(arguments: ["| a | b |\n| - | - |\n| 1 | 2 |", "```\ncode\n```"])
    func plusBesideAClosedBlockAddsADivider(body: String) async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "A", body: body + "\n\nNext", at: rig.notes.instant)
        let host = try await rig.open(id)
        let view = host.editor.sourceView
        view.insertComponent(.divider, placement: .after(block: BlockEdits.plusBlock(in: view.string, at: 0)))
        #expect(view.string.hasPrefix(body + "\n\n---\n\n"))
        #expect(view.string.hasSuffix("Next"))
    }

    /// The main menu with Notes.
    static let menu = withAppMenusKept { MainMenu.make(registry: LibraryFixtures.registry) }
    static var items: [NSMenuItem] { ShortcutCollisions.items(in: menu) }

    static func item(_ chord: KeyChord) -> NSMenuItem? {
        items.first { ShortcutCollisions.chord($0) == chord }
    }

    /// Sends a nil-targeted item's action along the window's responder chain, as the menu does.
    static func send(_ item: NSMenuItem, in window: NSWindow) -> Bool {
        guard let action = item.action, let responder = window.firstResponder else { return false }
        return responder.tryToPerform(action, with: item)
    }
}
