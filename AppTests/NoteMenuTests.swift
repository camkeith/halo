import AppKit
import Foundation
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
        #expect(items.count == 10)
        rig.controller.window.makeFirstResponder(host.editor.sourceView)
        for item in items where item.action != #selector(HaloTextView.formatLink(_:)) {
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

    /// Edit › Give a Command… (add-voice-commands slice 3) has no chord, reaches the app delegate from a note, and is off
    /// where there are no voice commands. A menu without Notes has nothing for it to work on.
    @Test func giveACommandIsInTheEditMenu() throws {
        let item = try #require(Self.items.first { $0.title == CommandController.menuTitle })
        #expect(item.title == "Give a Command…" && item.menu?.title == "Edit")
        #expect(item.action == #selector(AppDelegate.giveCommand(_:)) && item.target == nil)
        #expect(item.keyEquivalent.isEmpty)
        #expect(!AppDelegate().validateMenuItem(item))
        let plain = withAppMenusKept { MainMenu.make(registry: LibrarySectionRegistry(shipped: [.home, .dictations])) }
        #expect(!ShortcutCollisions.items(in: plain).contains { $0.title == CommandController.menuTitle })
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
