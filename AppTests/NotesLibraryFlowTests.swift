import AppKit
import Foundation
import HaloData
import HaloUI
import SwiftUI
import Testing

@testable import Halo

/// Notes in the library window (add-notes-editor D7, D16, D18): New Note, Move to Trash from the editor's context
/// menu, Restore, ⌘O's Create note, Home and search, over a temporary store with the App's notes wiring.
@Suite(.serialized) @MainActor struct NotesLibraryFlowTests {
    /// The note view rig with what the App attaches once the library opens (`attachNotes`), and the library list
    /// following note writes, as `AppDelegate` wires them.
    private func rig() async throws -> NoteViewRig {
        let rig = try await NoteViewRig()
        rig.model.attachNotes(rig.context)
        rig.notes.coordinator.notesChanged = { [weak model = rig.model] in Task { await model?.reload() } }
        return rig
    }

    @Test(arguments: [TemplatesSheetMode.manage, .insert, .newNote])
    func templateSheetHasRoomBeforeTheStoreAnswers(_ mode: TemplatesSheetMode) async throws {
        let rig = try await rig()
        defer { rig.close() }
        rig.controller.presentTemplates(mode)
        let sheet = try #require(rig.controller.window.contentViewController?.presentedViewControllers?.first)
        let presenter = try #require(sheet.representedObject as? TemplatesSheetPresenter)
        defer { presenter.close() }
        // Do not yield to the reload task before reading the live sheet.
        let size = try #require(sheet.view.window?.frame.size)
        #expect(size.width >= 440)
        #expect(size.height >= 160)
        // The store's answer changes the content, never to a sheet that cannot be read.
        try await waitUntil { presenter.loaded }
        sheet.view.layoutSubtreeIfNeeded()
        let loaded = try #require(sheet.view.window?.frame.size)
        #expect(loaded.width >= 440)
        #expect(loaded.height >= 160)
    }

    @Test func aMemorySheetOpensAtTheSizeOfItsContent() async throws {
        let rig = try await rig()
        defer { rig.close() }
        var close: (@MainActor () -> Void)?
        #expect(
            rig.controller.presentMemorySheet {
                close = $0
                return AnyView(Text("Memory").frame(width: 420, height: 180))
            })
        defer { close?() }
        let sheet = try #require(rig.controller.window.contentViewController?.presentedViewControllers?.first)
        let size = try #require(sheet.view.window?.frame.size)
        #expect(size.width >= 420)
        #expect(size.height >= 180)
    }

    @Test func newNoteOpensUntitledInTheSelectedFolder() async throws {
        let rig = try await rig()
        defer { rig.close() }
        try await rig.store.createFolder(name: "Work", parentID: nil, at: rig.notes.instant)
        await rig.model.reload()
        let folder = try #require(rig.model.state.snapshot.folders.first).id
        rig.model.state.select(.folder(folder))

        rig.model.newNote()

        let host = try await rig.openedHost()
        #expect(host.title == "Untitled")
        let row = try #require(try await rig.store.libraryRows(.note).first { $0.id == host.noteID })
        #expect(row.folderID == folder)
        try await waitUntil { rig.titleEditor()?.string == "Untitled" }
    }

    @Test func notesEmptyStateNewNoteOpensUntitled() async throws {
        let rig = try await rig()
        defer { rig.close() }
        rig.model.state.select(.section(.notes))
        guard case .empty(let copy) = rig.model.state.body(elapsed: .infinity) else {
            Issue.record("expected the Notes empty state")
            return
        }
        #expect(copy.sentence == "Notes you write stay on this Mac, encrypted, with their history.")
        #expect(copy.action == .newNote)

        rig.model.makeActions().newNote(nil)

        let host = try await rig.openedHost()
        #expect(host.title == "Untitled")
    }

    @Test func moveToTrashFromTheContextMenuThenRestore() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Ideas", body: "Some text", at: rig.notes.instant)
        await rig.model.reload()
        let host = try await rig.open(id)
        let view = host.editor.sourceView
        rig.controller.window.makeFirstResponder(view)
        // Typed and not yet saved: the trashed note keeps it.
        view.insertText(" more", replacementRange: NSRange(location: view.string.utf16.count, length: 0))
        let event = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: NSPoint(x: 40, y: 40), modifierFlags: [], timestamp: 0,
                windowNumber: rig.controller.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: 1))
        let menu = try #require(view.menu(for: event))
        let item = try #require(menu.items.first { $0.title == "Move to Trash" })
        #expect(item.action == #selector(MainWindowController.moveNoteToTrash(_:)))
        #expect(menu.items.contains { $0.title == "Open As Of\u{2026}" })
        #expect(!menu.items.contains { $0.title == MainWindowController.markAsOwnTitle })
        #expect(rig.controller.validateMenuItem(item))

        rig.controller.moveNoteToTrash(item)

        try await waitUntil { try await rig.store.trashRows().map(\.id) == [id] }
        #expect(!rig.model.state.path.contains(.item(.note, id)))
        try await waitUntil { rig.model.state.trash.map(\.id) == [id] }
        #expect(try await rig.store.noteBody(id: id) == "Some text more")
        #expect(rig.undo.undoActionName == "Move to Trash")

        rig.model.makeActions().restore([LibraryWindowState.rowID(.note, id)])
        try await waitUntil { try await rig.store.trashRows().isEmpty }
        try await waitUntil { rig.model.state.snapshot.notes.contains { $0.id == id } }
    }

    @Test func restoreIntoATakenTitleAddsANumber() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let first = try await rig.store.createNote(title: "Ideas", body: "old", at: rig.notes.instant)
        await rig.model.reload()
        rig.model.moveToTrash([first])
        try await waitUntil { try await rig.store.trashRows().map(\.id) == [first] }
        _ = try await rig.store.createNote(title: "Ideas", body: "new", at: rig.notes.instant)
        // Restore puts back the rows the window lists, so it waits for the window's Trash.
        try await waitUntil { rig.model.state.trash.map(\.id) == [first] }

        rig.model.makeActions().restore([LibraryWindowState.rowID(.note, first)])

        try await waitUntil { try await rig.store.trashRows().isEmpty }
        #expect(try await rig.store.noteRecord(id: first)?.title == "Ideas 2")
    }

    @Test func switcherCreatesAndOpensANoteAndListsNoTemplate() async throws {
        let rig = try await rig()
        defer { rig.close() }
        _ = try await rig.store.createNote(
            title: "Weekly review", body: "zebra", isTemplate: true, at: rig.notes.instant)
        _ = try await rig.store.createNote(title: "Plan", at: rig.notes.instant)
        await rig.model.reload()
        rig.model.perform(.openQuickly)
        #expect(rig.model.state.overlay == .switcher)
        func switcher(_ text: String) -> CommandOverlayState {
            var overlay = CommandOverlayState(
                mode: .switcher, context: rig.model.state.paletteContext,
                catalog: OverlayCatalog(snapshot: rig.model.state.snapshot, registry: rig.model.state.registry))
            overlay.setText(text)
            return overlay
        }
        #expect(!switcher("Weekly").rows.contains { if case .item = $0.target { true } else { false } })
        #expect(switcher("plan").rows.map(\.target).count == 1)

        var overlay = switcher("Hiring loop")
        guard case .run(let target) = overlay.handle(.returnKey) else {
            Issue.record("expected the create row to run")
            return
        }
        #expect(target == .createNote("Hiring loop"))
        let command = rig.model.state.run(target)
        #expect(command == .createNote(title: "Hiring loop"))
        if let command { rig.model.makeActions().command(command) }

        let host = try await rig.openedHost()
        #expect(try await rig.store.noteRecord(id: host.noteID)?.title == "Hiring loop")
        #expect(rig.model.state.overlay == nil)
    }

    @Test func homeListsNotesAndSearchSkipsTemplates() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let note = try await rig.store.createNote(title: "Zoo", body: "the zebra crossing", at: rig.notes.instant)
        let template = try await rig.store.createNote(
            title: "Weekly review", body: "zebra template", isTemplate: true, at: rig.notes.instant)
        await rig.model.reload()

        rig.model.state.select(.section(.home))
        let home = LibraryViewState(
            section: .home, snapshot: rig.model.state.snapshot, registry: rig.model.state.registry)
        #expect(home.items.map(\.id) == [note])

        rig.model.state.lens.query = "zebra"
        try await waitUntil { rig.model.state.search?.query == "zebra" }
        let hits = rig.model.state.search?.groups.flatMap(\.rows).map(\.itemID) ?? []
        #expect(hits == [note])
        #expect(!hits.contains(template))
    }
}
