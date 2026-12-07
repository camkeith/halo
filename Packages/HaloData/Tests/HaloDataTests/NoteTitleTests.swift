import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// Unique titles among notes not in Trash (add-notes-editor D7, task 5.2).
@Suite struct NoteTitleTests {
    /// notes-editor "Taken title" at the store level: the rename throws and the note keeps its old title.
    @Test func renameToATakenTitleThrowsAndKeepsTheOldTitle() async throws {
        try await withStore { store in
            let when = try at("2026-12-01T09:00:00Z")
            let planning = try await store.createNote(title: "Q1 planning", at: when)
            let other = try await store.createNote(title: "Draft", body: "text\n", at: when)
            let sets = try await changeSetCount(store)
            await #expect(throws: StoreError.titleTaken) {
                try await store.commitNote(
                    id: other, title: "q1 PLANNING", body: "text\n", author: .owner, at: when)
            }
            #expect(try await title(store, other) == "Draft")
            #expect(try await changeSetCount(store) == sets)
            #expect(try await store.noteID(forTitleKey: TitleKey.make("Q1  Planning ")) == planning)
            await #expect(throws: StoreError.titleTaken) {
                try await store.createNote(title: "Q1 PLANNING", at: when)
            }
        }
    }

    @Test func commitKeepsTheTitleKeyCurrent() async throws {
        try await withStore { store in
            let when = try at("2026-12-01T09:00:00Z")
            let note = try await store.createNote(title: "Draft", at: when)
            #expect(try await titleKey(store, note) == "draft")
            try await store.commitNote(id: note, title: "Hiring  Loop", body: "", author: .owner, at: when)
            #expect(try await titleKey(store, note) == "hiring loop")
            #expect(try await store.noteID(forTitleKey: "draft") == nil)
            #expect(try await store.noteID(forTitleKey: "hiring loop") == note)
            // A case-only rename of the same note is not a collision with itself.
            try await store.commitNote(id: note, title: "Hiring loop", body: "", author: .owner, at: when)
            #expect(try await title(store, note) == "Hiring loop")
        }
    }

    @Test func untitledNumbering() async throws {
        try await withStore { store in
            let when = try at("2026-12-01T09:00:00Z")
            #expect(try await store.nextUntitledTitle() == "Untitled")
            let first = try await store.createNote(title: try await store.nextUntitledTitle(), at: when)
            #expect(try await store.nextUntitledTitle() == "Untitled 2")
            try await store.createNote(title: try await store.nextUntitledTitle(), at: when)
            #expect(try await store.nextUntitledTitle() == "Untitled 3")
            try await store.trashNote(id: first, at: when)
            #expect(try await store.nextUntitledTitle() == "Untitled")
        }
    }

    @Test func titleKeyIsFilledAtOpenForAnOlderRow() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await store.withWrite { db in
            try db.execute(
                sql: "INSERT INTO note (id, created_at, title, body) VALUES (?, ?, ?, ?)",
                arguments: ["older", "2026-11-01T00:00:00Z", "Cafe\u{301}  Notes", "body\n"])
            try db.execute(
                sql: "INSERT INTO note (id, created_at, title, body) VALUES (?, ?, NULL, ?)",
                arguments: ["untitled", "2026-11-01T00:00:00Z", "body\n"])
        }
        #expect(try await titleKey(store, "older") == nil)
        await store.close()
        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await titleKey(reopened, "older") == TitleKey.make("Café Notes"))
        #expect(try await titleKey(reopened, "untitled") == "")
        #expect(try await reopened.noteID(forTitleKey: TitleKey.make("café notes")) == "older")
        await #expect(throws: StoreError.titleTaken) {
            try await reopened.createNote(title: "CAFÉ NOTES", at: try at("2026-12-01T09:00:00Z"))
        }
    }

    @Test func aTrashedNoteReservesNothing() async throws {
        try await withStore { store in
            let when = try at("2026-12-01T09:00:00Z")
            let old = try await store.createNote(title: "Ideas", body: "old\n", at: when)
            try await store.trashNote(id: old, at: when)
            #expect(try await store.noteID(forTitleKey: "ideas") == nil)
            let fresh = try await store.createNote(title: "Ideas", body: "new\n", at: when)
            #expect(try await store.noteID(forTitleKey: "ideas") == fresh)
            let renamed = try await store.createNote(title: "Other", at: when)
            try await store.trashNote(id: fresh, at: when)
            try await store.commitNote(id: renamed, title: "IDEAS", body: "", author: .owner, at: when)
            #expect(try await title(store, renamed) == "IDEAS")
        }
    }

    /// notes-editor "Restore into a taken title": "Ideas 2", and one Undo puts it back in Trash as "Ideas".
    @Test func restoreIntoATakenTitle() async throws {
        try await withStore { store in
            let old = try await store.createNote(title: "Ideas", body: "old\n", at: try at("2026-12-01T09:00:00Z"))
            try await store.trashNote(id: old, at: try at("2026-12-01T10:00:00Z"))
            let trashedAt = try await trashed(store, old)
            let fresh = try await store.createNote(
                title: "Ideas", body: "new\n", at: try at("2026-12-01T11:00:00Z"))
            try await store.restoreNote(id: old, at: try at("2026-12-01T12:00:00Z"))
            #expect(try await title(store, old) == "Ideas 2")
            #expect(try await trashed(store, old) == nil)
            #expect(try await store.noteID(forTitleKey: "ideas") == fresh)
            #expect(try await store.noteID(forTitleKey: "ideas 2") == old)

            let restoreSet = try await lastSet(store, key: "restored-note")
            let result = try await store.undoChangeSet(id: restoreSet, at: try at("2026-12-01T13:00:00Z"))
            #expect(result.state == .undone)
            #expect(result.keptFields.isEmpty)
            #expect(try await title(store, old) == "Ideas")
            #expect(try await trashed(store, old) == trashedAt)
            #expect(try await store.noteID(forTitleKey: "ideas") == fresh)
            #expect(try await store.noteBody(id: old) == "old\n")

            // A second free slot: with "Ideas" and "Ideas 2" both live, a restore takes "Ideas 3".
            try await store.createNote(title: "Ideas 2", at: try at("2026-12-01T14:00:00Z"))
            try await store.restoreNote(id: old, at: try at("2026-12-01T15:00:00Z"))
            #expect(try await title(store, old) == "Ideas 3")
        }
    }

    @Test func restoreIntoAFreeTitleKeepsIt() async throws {
        try await withStore { store in
            let when = try at("2026-12-01T09:00:00Z")
            let note = try await store.createNote(title: "Ideas", at: when)
            try await store.trashNote(id: note, at: when)
            try await store.restoreNote(id: note, at: when)
            #expect(try await title(store, note) == "Ideas")
            let restoreSet = try await lastSet(store, key: "restored-note")
            let fields = try await store.withDatabase { db in
                try String.fetchAll(
                    db, sql: "SELECT field_name FROM change_field WHERE change_set_id = ?", arguments: [restoreSet])
            }
            #expect(fields == ["trashed_at"])
        }
    }

    /// Undo of a trash is a restore, so it keeps titles unique the same way.
    @Test func undoOfATrashIntoATakenTitleNumbersIt() async throws {
        try await withStore { store in
            let when = try at("2026-12-01T09:00:00Z")
            let old = try await store.createNote(title: "Ideas", at: when)
            try await store.trashNote(id: old, at: when)
            let trashSet = try await lastSet(store, key: "trashed-note")
            let fresh = try await store.createNote(title: "Ideas", at: when)
            let result = try await store.undoChangeSet(id: trashSet, at: when)
            #expect(result.state == .undone)
            #expect(try await trashed(store, old) == nil)
            #expect(try await title(store, old) == "Ideas 2")
            #expect(try await store.noteID(forTitleKey: "ideas") == fresh)
        }
    }

    @Test func createNoteStoresTaintDailyDateAndTemplateFlag() async throws {
        try await withStore { store in
            let when = try at("2026-12-01T09:00:00Z")
            let runs = [TaintRun(start: 0, end: 5, label: .thirdParty)]
            let note = try await store.createNote(
                title: "2026-12-06", body: "quote mine\n", runs: runs, dailyDate: "2026-12-06", isTemplate: true,
                at: when)
            #expect(try await store.noteTaintRuns(id: note) == runs)
            let row = try await store.withDatabase { db -> [String?] in
                let row = try Row.fetchOne(
                    db, sql: "SELECT daily_date, is_template FROM note WHERE id = ?", arguments: [note])
                let template: Int? = row?["is_template"]
                return [row?["daily_date"], template.map(String.init)]
            }
            #expect(row == ["2026-12-06", "1"])
        }
    }
}

private func at(_ text: String) throws -> Date {
    try #require(StoreTime.date(from: text))
}

private func withStore(_ body: (LocalStore) async throws -> Void) async throws {
    let fixture = StoreFixture()
    defer { fixture.remove() }
    let store = fixture.store()
    try await store.open()
    try await body(store)
}

private func title(_ store: LocalStore, _ id: String) async throws -> String? {
    try await store.withDatabase { db in
        try String.fetchOne(db, sql: "SELECT title FROM note WHERE id = ?", arguments: [id])
    }
}

private func titleKey(_ store: LocalStore, _ id: String) async throws -> String? {
    try await store.withDatabase { db in
        try String.fetchOne(db, sql: "SELECT title_key FROM note WHERE id = ?", arguments: [id])
    }
}

private func trashed(_ store: LocalStore, _ id: String) async throws -> String? {
    try await store.withDatabase { db in
        try String.fetchOne(db, sql: "SELECT trashed_at FROM note WHERE id = ?", arguments: [id])
    }
}

private func changeSetCount(_ store: LocalStore) async throws -> Int {
    try await store.withDatabase { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM change_set") ?? 0
    }
}

private func lastSet(_ store: LocalStore, key: String) async throws -> String {
    try await store.withDatabase { db in
        guard
            let id = try String.fetchOne(
                db, sql: "SELECT id FROM change_set WHERE message_key = ? ORDER BY seq DESC LIMIT 1",
                arguments: [key])
        else { throw StoreError.invalidJournal }
        return id
    }
}
