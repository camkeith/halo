import AppKit
import Foundation
import HaloCore
import HaloData
import HaloNotes
import HaloUI
import Testing

@testable import Halo

/// The one write path (add-notes-editor D9, D10, D13, D15, D16): rename, links, block ids, mentions, tags, daily
/// notes and the empty Untitled rule, each one change set and one Undo.
@Suite @MainActor struct NotesCoordinatorTests {
    @Test func renameWithAnchors() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let plan = try await rig.store.createNote(title: "Q1 planning", body: "# Budget\n\nNumbers", at: rig.instant)
        let referrer = try await rig.store.createNote(
            title: "C", body: "---\nowner: \"[[Q1 planning]]\"\n---\nSee [[Q1 planning#Budget|budget]] now",
            at: rig.instant)
        rig.tick()

        try await rig.coordinator.rename(noteID: plan, to: "Q1 plan")

        #expect(try await rig.store.noteRecord(id: plan)?.title == "Q1 plan")
        #expect(try await rig.body(referrer) == "---\nowner: \"[[Q1 plan]]\"\n---\nSee [[Q1 plan#Budget|budget]] now")
        try await waitUntil { rig.undo.canUndo }
        #expect(rig.undo.undoActionName == "Rename")

        rig.tick()
        rig.undo.undo()
        try await waitUntil { try await rig.store.noteRecord(id: plan)?.title == "Q1 planning" }
        #expect(
            try await rig.body(referrer)
                == "---\nowner: \"[[Q1 planning]]\"\n---\nSee [[Q1 planning#Budget|budget]] now")
    }

    @Test func createFromALinkIsOneUndo() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let source = try await rig.store.createNote(title: "Source", at: rig.instant)
        let session = try await rig.open(source)
        let undo = rig.undo
        undo.groupsByEvent = false

        undo.beginUndoGrouping()
        session.view.insert("[[Hiring loop]]", runs: [])
        let created = rig.coordinator.createFromLink("Hiring loop")
        undo.endUndoGrouping()
        let id = try await created.value

        #expect(session.view.string == "[[Hiring loop]]")
        #expect(try await rig.store.noteID(forTitleKey: TitleKey.make("Hiring loop")) == id)

        undo.undo()
        #expect(session.view.string == "")
        try await waitUntil { try await rig.store.noteRecord(id: id) == nil }
        #expect(try await rig.store.noteID(forTitleKey: TitleKey.make("Hiring loop")) == nil)
    }

    @Test(arguments: [false, true], [false, true])
    func linkCreationUndoRedoUndo(edited: Bool, changedWindow: Bool) async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let source = try await rig.store.createNote(title: "Source", at: rig.instant)
        let session = try await rig.open(source)
        let undo = rig.undo
        undo.groupsByEvent = false
        let otherUndo = UndoManager()
        let link = "[[Hiring loop]]"
        let key = TitleKey.make("Hiring loop")
        let body = edited ? "Edited after creation" : ""
        let runs = edited ? [TaintRun(start: 0, end: 6, label: .thirdParty)] : []

        undo.beginUndoGrouping()
        session.view.insert(link, runs: [])
        let created = rig.coordinator.createFromLink("Hiring loop")
        undo.endUndoGrouping()
        let id = try await created.value
        if edited {
            rig.tick()
            try await rig.store.commitNote(
                id: id, title: "Hiring loop", body: body, author: .owner, runs: runs, at: rig.instant)
        }

        // The source window still owns the group even when another window is active.
        if changedWindow { rig.coordinator.undoManager = { otherUndo } }
        rig.tick()
        undo.undo()
        #expect(session.view.string == "")
        try await waitUntil { try await rig.store.noteID(forTitleKey: key) == nil }
        #expect(try await rig.store.noteRecord(id: id)?.isTrashed == (edited ? true : nil))

        rig.tick()
        try #require(undo.canRedo)
        undo.redo()
        #expect(session.view.string == link)
        try await waitUntil { try await rig.store.noteID(forTitleKey: key) != nil }
        let redoneID = try #require(try await rig.store.noteID(forTitleKey: key))
        if edited { #expect(redoneID == id) }
        #expect(try await rig.body(redoneID) == body)
        #expect(try await rig.store.noteTaintRuns(id: redoneID) == runs)
        #expect(!otherUndo.canUndo)

        rig.tick()
        undo.undo()
        #expect(session.view.string == "")
        try await waitUntil { try await rig.store.noteID(forTitleKey: key) == nil }
        #expect(try await rig.store.noteRecord(id: redoneID)?.isTrashed == (edited ? true : nil))
        if edited {
            #expect(try await rig.body(redoneID) == body)
            #expect(try await rig.store.noteTaintRuns(id: redoneID) == runs)
        }
    }

    /// `@tomorrow` inserts a link to tomorrow's daily title; following it on the 7th and ⌘T on the 8th open one note.
    @Test func dailyNoteFromALink() async throws {
        let rig = try await NotesRig(now: NotesRig.day(7, 10, 0))
        defer { rig.close() }
        let template = try await rig.store.createNote(
            title: "Daily", body: "# {{date:dddd}}\n\n", isTemplate: true, at: rig.instant)
        rig.settings.dailyTemplateID = template
        let tomorrow = rig.coordinator.days.title(
            NotesRig.day(8, 12, 0), format: rig.settings.effectiveDailyTitleFormat)
        #expect(tomorrow == "2026-12-08")

        let followed = try await rig.coordinator.noteForLink(tomorrow)
        rig.instant = NotesRig.day(8, 9, 0)
        let today = try await rig.coordinator.openToday()

        #expect(today == followed)
        let record = try #require(try await rig.store.noteRecord(id: today))
        #expect(record.title == "2026-12-08")
        #expect(record.dailyDate == "2026-12-08")
        #expect(record.body == "# Tuesday\n\n")
        #expect(try await rig.store.noteID(forTitleKey: TitleKey.make("2026-12-08 2")) == nil)
    }

    @Test(arguments: [false, true])
    func dailyLinkUndoOnlyOwnsNewNote(preexisting: Bool) async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let day = NotesRig.day(8, 12, 0)
        let title = "2026-12-08"
        let link = "[[\(title)]]"
        let template = try await rig.store.createNote(
            title: "Daily", body: "# {{date:dddd}}\n\n", isTemplate: true, at: rig.instant)
        rig.settings.dailyTemplateID = template
        let existing =
            preexisting
            ? try await rig.store.createNote(
                title: "Renamed daily note", body: "Keep my notes", dailyDate: title, at: rig.instant)
            : nil
        let source = try await rig.store.createNote(title: "Source", at: rig.instant)
        let session = try await rig.open(source)
        let undo = rig.undo
        undo.groupsByEvent = false

        undo.beginUndoGrouping()
        session.view.insert(link, runs: [])
        let creation = rig.coordinator.createFromLink(title)
        undo.endUndoGrouping()
        let id = try await creation.value
        #expect(id == (try await rig.store.dailyNoteID(for: title)))
        if let existing { #expect(id == existing) }

        undo.undo()
        #expect(session.view.string.isEmpty)
        if let existing {
            #expect(try await rig.store.dailyNoteID(for: title) == existing)
            #expect(try await rig.body(existing) == "Keep my notes")
        } else {
            try await waitUntil { try await rig.store.noteRecord(id: id) == nil }
        }

        rig.tick()
        try #require(undo.canRedo)
        undo.redo()
        #expect(session.view.string == link)
        try await waitUntil { try await rig.store.dailyNoteID(for: title) != nil }
        let redone = try #require(try await rig.store.dailyNoteID(for: title))
        let record = try #require(try await rig.store.noteRecord(id: redone))
        #expect(record.dailyDate == title)
        #expect(record.body == (preexisting ? "Keep my notes" : "# Tuesday\n\n"))
        if let existing { #expect(redone == existing) }
        #expect(try await rig.coordinator.dailyNote(for: day) == redone)
        #expect(try await rig.store.noteID(forTitleKey: TitleKey.make("2026-12-08 2")) == nil)
    }

    /// A daily note has words from its template. One that the owner remembered is not deleted at once, with its memory.
    @Test func undoOfADailyLinkKeepsWhatWasRemembered() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let title = "2026-12-08"
        rig.settings.dailyTemplateID = try await rig.store.createNote(
            title: "Daily", body: "The standup is at nine.\n", isTemplate: true, at: rig.instant)
        let source = try await rig.store.createNote(title: "Source", at: rig.instant)
        let session = try await rig.open(source)
        rig.undo.groupsByEvent = false
        rig.undo.beginUndoGrouping()
        session.view.insert("[[\(title)]]", runs: [])
        let creation = rig.coordinator.createFromLink(title)
        rig.undo.endUndoGrouping()
        let id = try await creation.value
        try await rig.store.saveMemory(
            "The standup is at nine.", kind: .fact, from: .taken(MemoryItem(.note, id: id)), confirmed: true,
            at: rig.instant)

        for _ in 0..<2 {
            rig.tick()
            rig.undo.undo()
            try await waitUntil { try await rig.store.noteRecord(id: id)?.isTrashed == true }
            #expect(try await rig.store.memories().map(\.words) == ["The standup is at nine."])

            rig.tick()
            rig.undo.redo()
            try await waitUntil { try await rig.store.dailyNoteID(for: title) == id }
            #expect(try await rig.store.memories().map(\.isUsable) == [true])
        }
    }

    @Test func blockLink() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let body = "# Plan\n\nHire two engineers\n\nShip in March"
        let plan = try await rig.store.createNote(title: "Q1 planning", body: body, at: rig.instant)
        let block = try #require(
            HaloMarkdown.parse(body).blocks.first {
                (body as NSString).substring(with: $0.range) == "Hire two engineers"
            })
        let versions = try await rig.versionCount(plan)

        let id = try #require(try await rig.coordinator.ensureBlockID(noteID: plan, blockRange: block.range))

        #expect(id.count == 6)
        #expect(id.allSatisfy { $0.isLowercase || $0.isNumber })
        #expect(try await rig.body(plan) == "# Plan\n\nHire two engineers ^\(id)\n\nShip in March")
        #expect(try await rig.versionCount(plan) == versions + 1)
        // The same block asked again keeps its id and writes nothing.
        let again = HaloMarkdown.parse(try await rig.body(plan)).blocks.first { $0.blockID == id }
        #expect(try await rig.coordinator.ensureBlockID(noteID: plan, blockRange: try #require(again).range) == id)
        #expect(try await rig.versionCount(plan) == versions + 1)
    }

    @Test func aliasMentionLinkAndLinkAll() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let robert = try await rig.store.createNote(
            title: "Robert Chen", body: "---\naliases: [Bob]\n---\nEngineer", at: rig.instant)
        let note = try await rig.store.createNote(title: "D", body: "Bob said yes", at: rig.instant)
        let other = try await rig.store.createNote(
            title: "E", body: "Robert Chen and bob met. `Bob` stays code.", at: rig.instant)

        let mentions = try await rig.coordinator.unlinkedMentions(of: robert)
        #expect(Set(mentions.map(\.candidate.noteID)) == [note, other])
        let inNote = try #require(mentions.first { $0.candidate.noteID == note })
        try await rig.coordinator.linkMention(
            in: inNote.candidate, occurrence: try #require(inNote.ranges.first), to: robert)
        #expect(try await rig.body(note) == "[[Robert Chen|Bob]] said yes")

        try await rig.coordinator.linkAllMentions(to: robert)
        #expect(try await rig.body(other) == "[[Robert Chen]] and [[Robert Chen|bob]] met. `Bob` stays code.")
        #expect(try await rig.coordinator.unlinkedMentions(of: robert).isEmpty)
    }

    @Test func tagFromTheList() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        var ids: [String] = []
        for title in ["One", "Two", "Three"] {
            ids.append(try await rig.store.createNote(title: title, body: "Text", at: rig.instant))
        }
        rig.tick()

        try await rig.coordinator.tag(noteIDs: ids, path: "review")

        for id in ids {
            let tags = HaloMarkdown.parse(try await rig.body(id)).tags
            #expect(tags.map(\.path) == ["review"])
            #expect(tags.first?.source == .frontMatter)
        }
        try await waitUntil { rig.undo.canUndo }
        #expect(rig.undo.undoActionName == "Tag")
        rig.undo.undo()
        for id in ids {
            try await waitUntil { try await rig.body(id) == "Text" }
        }
        #expect(try await rig.store.tags().isEmpty)
    }

    @Test func renameANestedTag() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Halo", body: "Work on #project/halo today", at: rig.instant)

        try await rig.coordinator.renameTag(from: "project", to: "work")

        #expect(try await rig.body(id) == "Work on #work/halo today")
        #expect(try await rig.store.tags().map(\.path) == ["work/halo"])
    }

    @Test func deleteATagUsedInText() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let original = "---\ntags: [review]\n---\nplease #review this"
        let id = try await rig.store.createNote(title: "Ask", body: original, at: rig.instant)
        rig.tick()

        try await rig.coordinator.deleteTag(path: "review")

        let body = try await rig.body(id)
        #expect(!FrontMatterReader.read(body).contains { $0.name == "tags" && $0.value == .list(["review"]) })
        #expect(body.hasSuffix("please review this"))
        #expect(HaloMarkdown.parse(body).tags.isEmpty)
        #expect(try await rig.store.tags().isEmpty)

        try await waitUntil { rig.undo.canUndo }
        rig.undo.undo()
        try await waitUntil { try await rig.body(id) == original }
        #expect(try await rig.store.tags().map(\.path) == ["review"])
    }

    @Test func removeTagFromOneNoteDropsTheBodyTag() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let one = try await rig.store.createNote(
            title: "One", body: "---\ntags: [review]\n---\nplease #review this", at: rig.instant)
        let two = try await rig.store.createNote(title: "Two", body: "also #review", at: rig.instant)

        try await rig.coordinator.untag(noteIDs: [one], path: "review")

        #expect(HaloMarkdown.parse(try await rig.body(one)).tags.isEmpty)
        #expect(try await rig.body(one).hasSuffix("please review this"))
        #expect(try await rig.body(two) == "also #review")
        #expect(try await rig.store.noteIDs(taggedWith: "review", includingDescendants: false) == [two])
    }

    @Test func emptyUntitledIsDiscarded() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let empty = try await rig.coordinator.newNote(folderID: nil)
        #expect(try await rig.store.noteRecord(id: empty)?.title == "Untitled")
        let kept = try await rig.coordinator.newNote(folderID: nil)
        #expect(try await rig.store.noteRecord(id: kept)?.title == "Untitled 2")

        await rig.coordinator.close(try await rig.open(empty))
        let typed = try await rig.open(kept)
        type("x", in: typed.view)
        await rig.coordinator.close(typed)

        #expect(try await rig.store.noteRecord(id: empty) == nil)
        #expect(try await rig.store.trashRows().isEmpty)
        #expect(try await rig.body(kept) == "x")
    }

    /// Reopening an empty "Untitled" while its discard waits for a busy store keeps the note, so what is typed into
    /// the new session saves (D7).
    @Test func reopenWhileTheDiscardWaitsKeepsTheNote() async throws {
        let indexer = BlockingIndexer()
        let rig = try await NotesRig(indexer: indexer)
        defer { rig.close() }
        let empty = try await rig.coordinator.newNote(folderID: nil)
        let busy = try await rig.store.createNote(title: "Busy", at: rig.instant)
        let first = try await rig.open(empty)
        let other = try await rig.coordinator.open(noteID: busy, in: HaloTextView(frame: .zero))
        type("long text", in: other.view)

        indexer.block()
        let save = Task { await other.flush() }
        try await waitUntil { indexer.waiting == 1 }
        let leave = Task { await rig.coordinator.close(first) }
        try await waitUntil { rig.coordinator.session(noteID: empty) == nil }
        for _ in 0..<20 { await Task.yield() }
        let reopen = Task { try await rig.open(empty) }
        for _ in 0..<20 { await Task.yield() }
        indexer.unblock()
        _ = await save.value
        _ = await leave.value
        let second = try await reopen.value

        #expect(try await rig.store.noteRecord(id: empty) != nil)
        type("kept", in: second.view)
        #expect(await rig.coordinator.close(second))
        #expect(try await rig.body(empty) == "kept")
    }
}
