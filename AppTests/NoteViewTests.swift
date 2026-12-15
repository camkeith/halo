import AppKit
import Foundation
import HaloCore
import HaloData
import HaloNotes
import HaloUI
import SwiftUI
import Testing

@testable import Halo

/// The note view in the live main window (add-notes-editor D5, D7, D14, D18): New Note, the title field, the modes,
/// the inspector, link following and Back, the diff and As of views, the Dictate item, and no note title or id in
/// Saved Application State. The window shows Notes through the fixture registry until task 15.2 ships it.
@Suite(.serialized) @MainActor struct NoteViewTests {
    @Test func firstLaunchWithNoNotes() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        rig.model.state.select(.section(.notes))
        try await waitUntil { rig.model.state.load == .ready }
        #expect(rig.model.state.emptyCopy.title == "No notes yet")

        await rig.context.newNote(folderID: nil)
        let host = try await rig.openedHost()
        #expect(host.storedTitle == "Untitled")
        try await waitUntil { rig.titleEditor()?.string == "Untitled" }
        let field = try #require(rig.titleEditor())
        #expect(field.selectedRange() == NSRange(location: 0, length: 8))

        // Left with no edit, the empty "Untitled" is gone (D7).
        rig.model.state.back()
        try await waitUntil { try await rig.store.noteRecord(id: host.noteID) == nil }
    }

    @Test func saveVersionNamesTheCurrentVersion() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "A", body: "Text", at: rig.notes.instant)
        let host = try await rig.open(id)
        #expect(host.defaultVersionName == "Version Dec 7, 2026")

        host.savingVersion = true
        host.saveVersion(named: "Before review")
        #expect(!host.savingVersion)
        try await waitUntil { try await rig.store.noteVersions(id: id).first?.name == "Before review" }
        try await waitUntil { host.inspector.history.rows.first?.name == "Before review" }
    }

    @Test func titleRenameCommitsOnReturn() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Q1 planning", body: "Text", at: rig.notes.instant)
        let host = try await rig.open(id)
        host.focusTitle()
        try await waitUntil { rig.titleEditor() != nil }
        let field = try #require(rig.titleEditor())
        field.selectAll(nil)
        field.insertText("Q1 plan", replacementRange: field.selectedRange())
        field.insertNewline(nil)

        try await waitUntil { try await rig.store.noteRecord(id: id)?.title == "Q1 plan" }
        // The store commit is visible before `rename(to:)` resumes on the main actor and sets the stored title.
        try await waitUntil { host.storedTitle == "Q1 plan" }
        #expect(rig.controller.window.title == "Notes")
    }

    /// A new note's title typed without Return is kept when the view goes away, so the note is not discarded as an
    /// empty "Untitled" (D7).
    @Test func typedTitleIsKeptWhenLeavingANewNote() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        rig.model.state.select(.section(.notes))
        try await waitUntil { rig.model.state.load == .ready }
        await rig.context.newNote(folderID: nil)
        let host = try await rig.openedHost()
        try await waitUntil { rig.titleEditor()?.string == "Untitled" }
        let field = try #require(rig.titleEditor())
        field.selectAll(nil)
        field.insertText("Q1 planning", replacementRange: field.selectedRange())
        try await waitUntil { host.title == "Q1 planning" }

        rig.model.state.back()
        try await waitUntil { try await rig.store.noteRecord(id: host.noteID)?.title == "Q1 planning" }
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await rig.store.noteRecord(id: host.noteID)?.title == "Q1 planning")
    }

    @Test func takenTitleLineAndOpen() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let other = try await rig.store.createNote(title: "Budget", at: rig.notes.instant)
        let id = try await rig.store.createNote(title: "Draft", at: rig.notes.instant)
        let host = try await rig.open(id)

        await host.rename(to: "budget")
        #expect(host.takenTitle == NoteEditorHost.TakenTitle(title: "budget", noteID: other))
        #expect(host.takenTitle?.message == "A note named 'budget' already exists.")
        #expect(host.title == "Draft")
        #expect(try await rig.store.noteRecord(id: id)?.title == "Draft")

        host.openTaken()
        #expect(rig.model.state.path.last == .item(.note, other))
        #expect(host.takenTitle == nil)
    }

    @Test func readingViewShortcutSwitchesMode() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "A", body: "# One\n\nText", at: rig.notes.instant)
        let host = try await rig.open(id)
        let item = NSMenuItem(
            title: "Reading View", action: #selector(MainWindowController.toggleReadingView(_:)), keyEquivalent: "e")
        #expect(rig.controller.validateMenuItem(item))

        rig.controller.toggleReadingView(nil)
        #expect(host.mode == .reading)
        try await waitUntil { host.editor.documentView === host.editor.readingView }
        rig.controller.toggleReadingView(nil)
        #expect(host.mode == .source)
        #expect(host.editor.documentView === host.editor.sourceView)
        #expect(try await rig.store.noteBody(id: id) == "# One\n\nText")
    }

    @Test func inspectorToggles() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "A", at: rig.notes.instant)
        let host = try await rig.open(id)
        #expect(host.inspectorShown)
        let item = NSMenuItem(
            title: "", action: #selector(MainWindowController.toggleNoteInspector(_:)), keyEquivalent: "i")
        #expect(rig.controller.validateMenuItem(item))
        #expect(item.title == "Hide Inspector")

        rig.controller.toggleNoteInspector(nil)
        #expect(!host.inspectorShown)
        #expect(rig.controller.validateMenuItem(item))
        #expect(item.title == "Show Inspector")
        rig.controller.toggleNoteInspector(nil)
        #expect(host.inspectorShown)
    }

    @Test func noTitleInSavedState() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Q1 planning", body: "Body", at: rig.notes.instant)
        _ = try await rig.open(id)

        #expect(rig.controller.window.title == "Notes")
        #expect(!rig.controller.window.title.contains("Q1 planning"))
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        rig.controller.window.encodeRestorableState(with: archiver)
        archiver.finishEncoding()
        let data = archiver.encodedData
        for needle in ["Q1 planning", id] {
            #expect(data.range(of: Data(needle.utf8)) == nil)
            #expect(data.range(of: needle.data(using: .utf16BigEndian)!) == nil)
            #expect(data.range(of: needle.data(using: .utf16LittleEndian)!) == nil)
        }
    }

    @Test func followThenBack() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let filler = (1...80).map { "Line \($0) of the plan." }.joined(separator: "\n\n")
        let b = try await rig.store.createNote(
            title: "B", body: "\(filler)\n\n# Budget\n\nNumbers\n\n\(filler)", at: rig.notes.instant)
        let a = try await rig.store.createNote(
            title: "A", body: "\(filler)\n\nSee [[B#Budget]] now.\n\n\(filler)", at: rig.notes.instant)
        let hostA = try await rig.open(a)
        let link = try #require(HaloMarkdown.parse(hostA.editor.sourceView.string).links.first)
        hostA.editor.scroll(hostA.editor.sourceView, toOffset: link.range.location)
        hostA.editor.sourceView.setSelectedRange(NSRange(location: link.range.location + 3, length: 2))
        let origin = hostA.editor.contentView.bounds.origin
        #expect(origin.y > 0)

        let follow = try #require(hostA.editor.sourceView.followLink)
        follow(link)
        let hostB = try await rig.openedHost(b)
        let budget = (hostB.editor.sourceView.string as NSString).range(of: "# Budget").location
        try await waitUntil { hostB.editor.topVisibleOffset(in: hostB.editor.sourceView) == budget }

        rig.controller.libraryBack(nil)
        try await waitUntil { rig.model.state.path.last == .item(.note, a) }
        try await Task.sleep(for: .milliseconds(500))
        #expect(rig.controller.activeNote === hostA)
        try await waitUntil {
            hostA.editor.contentView.bounds.origin == origin
        }
        #expect(hostA.editor.contentView.bounds.origin == origin)
        #expect(hostA.editor.sourceView.selectedRange() == NSRange(location: link.range.location + 3, length: 2))
    }

    @Test func blockLinkScrollsToTheBlock() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let filler = (1...80).map { "Line \($0)." }.joined(separator: "\n\n")
        let b = try await rig.store.createNote(
            title: "B", body: "\(filler)\n\nThe decision ^ab12cd\n\n\(filler)", at: rig.notes.instant)
        let a = try await rig.store.createNote(title: "A", body: "See [[B#^ab12cd]]", at: rig.notes.instant)
        let hostA = try await rig.open(a)
        let link = try #require(HaloMarkdown.parse(hostA.editor.sourceView.string).links.first)

        hostA.follow(link)
        let hostB = try await rig.openedHost(b)
        let block = (hostB.editor.sourceView.string as NSString).range(of: "The decision").location
        try await waitUntil { hostB.editor.topVisibleOffset(in: hostB.editor.sourceView) == block }
    }

    @Test func missingHeadingOpensAtTheTop() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let filler = (1...80).map { "Line \($0)." }.joined(separator: "\n\n")
        let b = try await rig.store.createNote(title: "B", body: "# Plan\n\n\(filler)", at: rig.notes.instant)
        let a = try await rig.store.createNote(title: "A", body: "See [[B#Hiring]]", at: rig.notes.instant)
        let hostA = try await rig.open(a)
        let link = try #require(HaloMarkdown.parse(hostA.editor.sourceView.string).links.first)

        hostA.follow(link)
        let hostB = try await rig.openedHost(b)
        try await Task.sleep(for: .milliseconds(200))
        #expect(hostB.editor.contentView.bounds.origin.y <= 0)
        #expect(hostB.editor.topVisibleOffset(in: hostB.editor.sourceView) == 0)
    }

    @Test func asOfBeforeCreation() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Q1", body: "Text", at: NotesRig.day(5, 9, 0))
        let host = try await rig.open(id)

        await host.openAsOf(NotesRig.day(1, 9, 0))
        #expect(host.asOf == AsOfState(instant: NotesRig.day(1, 9, 0), existed: false))
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.controller.window.firstResponder !== host.editor.sourceView)

        host.closeHistoryView()
        #expect(host.asOf == nil)
    }

    @Test func asOfShowsTheLinksOfThatInstant() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let target = try await rig.store.createNote(title: "Plan", body: "Text", at: NotesRig.day(5, 9, 0))
        let source = try await rig.store.createNote(title: "Source", body: "Nothing yet", at: NotesRig.day(5, 9, 0))
        try await rig.store.commitNote(
            id: source, title: "Source", body: "Ask [[Plan]] owners", author: .owner, runs: [],
            at: NotesRig.day(6, 9, 0))
        let host = try await rig.open(target)
        #expect(host.inspector.links.backlinks.map(\.id) == [source])

        await host.openAsOf(NotesRig.day(5, 12, 0))
        #expect(host.asOf?.existed == true)
        #expect(host.inspector.links.backlinks.isEmpty)
        #expect(host.asOfEditor?.readingView.string.contains("Text") == true)

        host.closeHistoryView()
        try await waitUntil { host.inspector.links.backlinks.map(\.id) == [source] }
    }

    /// An image embed is an attachment, not a note the Links tab offers to create (snapshot review, task 16.2).
    @Test func imageEmbedIsNotAnUnresolvedLink() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Plan", at: NotesRig.day(5, 9, 0))
        let name = try await rig.store.addAttachment(
            noteID: id, name: "chart.png", contentType: "image/png", data: Data([0x89, 0x50, 0x4E, 0x47]),
            taint: .firstParty, at: NotesRig.day(5, 9, 1))
        try await rig.store.commitNote(
            id: id, title: "Plan", body: "![[\(name)]] and [[Missing]]", author: .owner, runs: [],
            at: NotesRig.day(5, 9, 2))
        let host = try await rig.open(id)
        try await waitUntil { host.inspector.links.unresolved == ["Missing"] }
        #expect(host.inspector.links.outgoing.isEmpty)
    }

    @Test func diffBannerDoneAndEscapeReturnTheEditor() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "A", body: "one\ntwo", at: NotesRig.day(5, 9, 0))
        try await rig.store.commitNote(
            id: id, title: "A", body: "one\nthree", author: .owner, runs: [], at: NotesRig.day(6, 9, 0))
        let host = try await rig.open(id)
        let view = host.editor.sourceView
        rig.controller.window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 2, length: 3))
        let latest = try #require(host.inspector.history.rows.first?.id)

        host.selectVersion(latest)
        try await waitUntil { host.diff != nil }
        #expect(host.diff?.rows.contains(.line(1, DiffLine(.removed, "two"))) == true)
        // The diff covers the editor, which stays in the window but gives up focus.
        try await waitUntil { rig.controller.window.firstResponder !== view }
        #expect(host.editor.window === rig.controller.window)
        try await Task.sleep(for: .milliseconds(200))
        host.closeHistoryView()
        try await waitUntil { rig.controller.window.firstResponder === view }
        #expect(host.diff == nil)
        #expect(view.selectedRange() == NSRange(location: 2, length: 3))

        host.selectVersion(latest)
        try await waitUntil { host.diff != nil }
        try await Task.sleep(for: .milliseconds(200))
        let escape = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: rig.controller.window.windowNumber, context: nil, characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        let window = rig.controller.window
        if !window.performKeyEquivalent(with: escape) { window.sendEvent(escape) }
        try await waitUntil { host.diff == nil }
        try await waitUntil { rig.controller.window.firstResponder === view }
        #expect(view.selectedRange() == NSRange(location: 2, length: 3))
    }

    @Test func dictateItemStartsAndStopsALockedDictation() async throws {
        let fake = FakeNoteDictation()
        let rig = try await NoteViewRig(dictation: fake.seam)
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "A", body: "Text", at: rig.notes.instant)
        let host = try await rig.open(id)
        #expect(host.dictateState == .idle)

        host.dictate()
        #expect(fake.toggles == 1)
        #expect(rig.controller.window.firstResponder === host.editor.sourceView)
        fake.listening = true
        #expect(host.dictateState == .listening)
        host.dictate()
        #expect(fake.toggles == 2)
        fake.listening = false
        #expect(host.dictateState == .idle)

        fake.ready = false
        #expect(host.dictateState == .unavailable)
        host.dictate()
        #expect(fake.toggles == 2)
    }
}

/// A dictation controller for the Dictate item: counts toggles; ready and listening are set by the test.
@MainActor final class FakeNoteDictation {
    var ready = true
    var listening = false
    var toggles = 0

    var seam: NoteDictation {
        NoteDictation(
            isReady: { [weak self] in self?.ready ?? false }, isListening: { [weak self] in self?.listening ?? false },
            level: { -30 }, toggle: { [weak self] in self?.toggles += 1 })
    }
}

/// The live main window over a temporary library, with the notes registry and a note view context.
@MainActor final class NoteViewRig {
    let notes: NotesRig
    let model: LibraryWindowModel
    let context: NoteViewContext
    let controller: MainWindowController

    var store: LocalStore { notes.store }
    var undo: UndoManager { controller.window.undoManager! }

    init(dictation: NoteDictation = NoteDictation()) async throws {
        notes = try await NotesRig()
        model = LibraryWindowModel(store: notes.store, registry: LibraryFixtures.registry, defaults: notes.defaults)
        let attachments = NoteAttachments(store: notes.store) { [coordinator = notes.coordinator] view in
            coordinator.session(for: view)?.noteID
        }
        context = NoteViewContext(
            coordinator: notes.coordinator, readingStyle: ReadingStyle(defaults: notes.defaults),
            paste: NotePasteSupport(settings: notes.settings, attachments: attachments), links: .inert,
            dictation: dictation)
        let context = self.context
        let model = self.model
        context.openNote = { id in model.state.open(.item(.note, id)) }
        context.isOpenInWindow = { id in model.state.path.contains(.item(.note, id)) }
        context.clock = { NoteClock(now: NotesRig.day(7, 12, 0), locale: Locale(identifier: "en_US")) }
        controller = MainWindowController(model: model, notes: { context })
        let window = controller.window
        notes.coordinator.undoManager = { window.undoManager }
        await model.storeOpened()
        controller.show()
    }

    /// Opens the note in the window and waits for its view to load.
    func open(_ noteID: String) async throws -> NoteEditorHost {
        model.state.open(.item(.note, noteID))
        return try await openedHost(noteID)
    }

    /// The loaded view of `noteID` (or of the note on top of the stack) once it shows.
    func openedHost(_ noteID: String? = nil) async throws -> NoteEditorHost {
        var found: NoteEditorHost?
        try await waitUntil {
            guard case .item(.note, let top)? = model.state.path.last, noteID == nil || top == noteID,
                let host = context.shownHost(path: model.state.path), host.noteID == top
            else { return false }
            found = host
            return true
        }
        let host = try #require(found)
        controller.window.contentView?.layoutSubtreeIfNeeded()
        return host
    }

    /// The field editor of the focused title field.
    func titleEditor() -> NSTextView? {
        guard let editor = controller.window.firstResponder as? NSTextView, editor.isFieldEditor else { return nil }
        return editor
    }

    func close() {
        controller.window.close()
        notes.close()
    }
}
