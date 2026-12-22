import Foundation
import GRDB
import Testing

@testable import HaloData

/// add-notes-editor D15: `commitNotes` writes several notes as one change set with one Undo, refuses a note that
/// moved past its expected version, and renders its message from live titles.
@Suite struct MultiNoteCommitTests {
    @Test func threeNotesCommitAsOneSetAndOneUndo() async throws {
        try await withIndexedStore { store, _ in
            let when = try storeInstant("2026-12-01T10:00:00Z")
            let plan = try await store.createNote(title: "Plan", body: "Goals", at: when)
            let one = try await store.createNote(title: "One", body: "See [[Plan]]", at: when)
            let two = try await store.createNote(title: "Two", body: "Also [[Plan#Goals]]", at: when)
            let before = try await setCount(store)

            let set = try await store.commitNotes(
                [
                    try await edit(store, plan, title: "Roadmap", body: "Goals"),
                    try await edit(store, one, title: "One", body: "See [[Roadmap]]"),
                    try await edit(store, two, title: "Two", body: "Also [[Roadmap#Goals]]"),
                ], messageKey: "renamed-note", refs: .note(id: plan), author: .owner,
                at: try storeInstant("2026-12-01T10:01:00Z"))
            #expect(try await setCount(store) == before + 1)
            #expect(try await store.noteBody(id: one) == "See [[Roadmap]]")
            #expect(try await store.noteBody(id: two) == "Also [[Roadmap#Goals]]")
            #expect(try await store.noteID(forTitleKey: "roadmap") == plan)
            #expect(try await store.backlinks(noteID: plan).map(\.sourceNoteID).sorted() == [one, two].sorted())

            let undo = try await store.undoChangeSet(id: set, at: try storeInstant("2026-12-01T10:02:00Z"))
            #expect(undo.state == .undone)
            #expect(try await store.noteBody(id: one) == "See [[Plan]]")
            #expect(try await store.noteBody(id: two) == "Also [[Plan#Goals]]")
            #expect(try await store.noteID(forTitleKey: "plan") == plan)
            #expect(try await store.noteID(forTitleKey: "roadmap") == nil)
            #expect(try await store.backlinks(noteID: plan).map(\.sourceNoteID).sorted() == [one, two].sorted())
        }
    }

    /// An editor's save (review round 1): written only at its base version and title, keeping the stored title.
    @Test func saveNoteWritesOnlyAtItsBase() async throws {
        try await withIndexedStore { store, _ in
            let when = try storeInstant("2026-12-01T10:00:00Z")
            let plan = try await store.createNote(title: "Plan", body: "Goals", at: when)
            let loaded = try #require(try await store.noteRecord(id: plan))
            let base = NoteBase(versionID: loaded.versionID, title: loaded.title)
            let next = try await store.saveNote(
                id: plan, base: base, body: "Goals and dates", runs: [], at: try storeInstant("2026-12-01T10:01:00Z"))
            let saved = try #require(try await store.noteRecord(id: plan))
            #expect(next.base == NoteBase(versionID: saved.versionID, title: "Plan"))
            #expect(next.runs == [])
            #expect(next.base.versionID != base.versionID)
            #expect(saved.body == "Goals and dates")

            // A save from the older base (another view's) is refused and writes nothing.
            let sets = try await setCount(store)
            await #expect(throws: StoreError.conflict) {
                try await store.saveNote(
                    id: plan, base: base, body: "Goals!", runs: [], at: try storeInstant("2026-12-01T10:02:00Z"))
            }
            #expect(try await store.noteBody(id: plan) == "Goals and dates")
            #expect(try await setCount(store) == sets)

            // A rename moves the base even though the version stays.
            try await store.commitNotes(
                [NoteEdit(id: plan, expectedVersionID: saved.versionID, title: "Roadmap", body: saved.body)],
                messageKey: "renamed-note", refs: .note(id: plan), author: .owner,
                at: try storeInstant("2026-12-01T10:03:00Z"))
            await #expect(throws: StoreError.conflict) {
                try await store.saveNote(
                    id: plan, base: next.base, body: "Goals!", runs: [], at: try storeInstant("2026-12-01T10:04:00Z"))
            }
            let renamed = NoteBase(versionID: saved.versionID, title: "Roadmap")
            _ = try await store.saveNote(
                id: plan, base: renamed, body: "Goals!", runs: [], at: try storeInstant("2026-12-01T10:05:00Z"))
            let last = try #require(try await store.noteRecord(id: plan))
            #expect(last.title == "Roadmap")
            #expect(last.body == "Goals!")
        }
    }

    @Test func aNoteThatMovedMakesTheWriteAConflictThatWritesNothing() async throws {
        try await withIndexedStore { store, _ in
            let when = try storeInstant("2026-12-01T10:00:00Z")
            let plan = try await store.createNote(title: "Plan", body: "Goals", at: when)
            let one = try await store.createNote(title: "One", body: "See [[Plan]]", at: when)
            let edits = [
                try await edit(store, plan, title: "Roadmap", body: "Goals"),
                try await edit(store, one, title: "One", body: "See [[Roadmap]]"),
            ]
            try await store.commitNote(id: one, title: "One", body: "See [[Plan]] today", author: .owner, at: when)
            let before = try await setCount(store)

            await #expect(throws: StoreError.conflict) {
                try await store.commitNotes(
                    edits, messageKey: "renamed-note", refs: .note(id: plan), author: .owner, at: when)
            }
            #expect(try await setCount(store) == before)
            #expect(try await store.noteID(forTitleKey: "plan") == plan)
            #expect(try await store.noteBody(id: one) == "See [[Plan]] today")
        }
    }

    @Test func theRenameMessageRendersTheLiveTitleAndFallsBackAfterPurge() async throws {
        try await withIndexedStore { store, _ in
            let when = try storeInstant("2026-12-01T10:00:00Z")
            let plan = try await store.createNote(title: "Plan", body: "Goals", at: when)
            let set = try await store.commitNotes(
                [try await edit(store, plan, title: "Roadmap", body: "Goals")], messageKey: "renamed-note",
                refs: .note(id: plan), author: .owner, at: when)
            #expect(try await store.changeMessage(id: set) == "Renamed a note to Roadmap")

            try await store.commitNote(id: plan, title: "Roadmap 2027", body: "Goals", author: .owner, at: when)
            #expect(try await store.changeMessage(id: set) == "Renamed a note to Roadmap 2027")

            try await store.deleteNoteNow(id: plan)
            #expect(try await store.changeMessage(id: set) == "Renamed a note")
        }
    }

    @Test func aKeyMustMatchItsSubject() async throws {
        try await withIndexedStore { store, _ in
            let when = try storeInstant("2026-12-01T10:00:00Z")
            let plan = try await store.createNote(title: "Plan", body: "Goals", at: when)
            let edits = [try await edit(store, plan, title: "Plan", body: "Goals #review")]
            await #expect(throws: StoreError.invalidJournal) {
                try await store.commitNotes(
                    edits, messageKey: "tagged-notes", refs: .note(id: plan), author: .owner, at: when)
            }
            let set = try await store.commitNotes(
                edits, messageKey: "tagged-notes", refs: .tag(path: "review", count: 1), author: .owner, at: when)
            #expect(try await store.changeMessage(id: set) == "Tagged 1 note with #review")
        }
    }

    private func edit(_ store: LocalStore, _ id: String, title: String, body: String) async throws -> NoteEdit {
        NoteEdit(id: id, expectedVersionID: try await store.noteVersionID(id: id), title: title, body: body)
    }

    private func setCount(_ store: LocalStore) async throws -> Int {
        try await rowCount(store, "SELECT COUNT(*) FROM change_set")
    }
}
