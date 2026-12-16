import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct ChangeSetTests {
    @Test func insertWritesOneVersionAndDictationWritesNoChangeSet() async throws {
        try await withStore { store in
            _ = try await store.insertDictation(
                rawText: "dictated", cleanedText: nil, bundleID: nil, createdAt: Date())
            _ = try await store.insertMeeting(title: "weekly", createdAt: Date())
            #expect(try await changeSetCount(store) == 0)

            let body = "inserted-body"
            let title = "HaloInsertTitle"
            let note = try await store.insertNote(title: title, body: body, createdAt: Date())
            let bodies = try await versionBodies(store, noteID: note)
            #expect(bodies.filter { $0 == body }.count == 1)
            #expect(bodies.count == 2)
            #expect(bodies[0].isEmpty)
            #expect(bodies[1] == body)
            #expect(try await store.noteBody(id: note) == body)

            let sets = try await changeRows(store)
            #expect(sets.count == 1)
            #expect(sets[0].key == "created-note")
            #expect(sets[0].author == "owner")
            #expect(sets[0].turnID == nil)
            #expect(sets[0].pinUntil == nil)
            #expect(sets[0].undoState == "available")
            #expect(sets[0].refs == "[{\"kind\":\"note\",\"id\":\"\(note)\"}]")
            #expect(!sets[0].storedMessage.contains(body))
            #expect(!sets[0].storedMessage.contains(title))

            let fields = try await fieldRows(store, changeSetID: sets[0].id)
            let bodyField = try #require(fields.first { $0.name == "body" })
            #expect(bodyField.beforeVersionID != nil)
            #expect(bodyField.afterVersionID != nil)
            #expect(bodyField.beforeValue == nil)
            #expect(bodyField.afterValue == nil)
            #expect(try await store.noteVersionBody(id: try #require(bodyField.beforeVersionID)) == "")
            #expect(try await store.noteVersionBody(id: try #require(bodyField.afterVersionID)) == body)
            let journal = try await journalText(store)
            #expect(!journal.contains(body))
        }
    }

    @Test func bodyTokenStaysOffTheChangeRow() async throws {
        try await withStore { store in
            let token = "HaloBodyToken"
            let note = try await store.insertNote(title: nil, body: "before-edit", createdAt: Date())
            let edited = "before-edit \(token)"
            let setID = try await store.commitNote(
                id: note, title: nil, body: edited, author: .owner, turnID: "turn-body", at: Date())
            #expect(try await store.noteBody(id: note) == edited)
            let fields = try await fieldRows(store, changeSetID: setID)
            #expect(fields.count == 1)
            let field = try #require(fields.first)
            #expect(field.name == "body")
            #expect(field.beforeVersionID != nil)
            #expect(field.afterVersionID != nil)
            #expect(field.beforeValue == nil)
            #expect(field.afterValue == nil)
            #expect(try await store.noteVersionBody(id: try #require(field.afterVersionID)) == edited)
            let journal = try await journalText(store)
            #expect(!journal.contains(token))
            let turn = try await store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT turn_id FROM change_set WHERE id = ?", arguments: [setID])
            }
            #expect(turn == "turn-body")
        }
    }

    @Test func titleOnlyEditAddsNoSectionBytes() async throws {
        try await withStore { store in
            let body = "title-only-body"
            let note = try await store.insertNote(title: "BeforeTitle", body: body, createdAt: Date())
            let bytes = try await storedBytes(store)
            let refs = try await refSum(store)
            let versions = try await versionCount(store, noteID: note)
            #expect(bytes > 0)
            #expect(versions == 2)
            _ = try await store.commitNote(id: note, title: "AfterTitle", body: body, author: .owner, at: Date())
            #expect(try await storedBytes(store) == bytes)
            #expect(try await refSum(store) == refs)
            #expect(try await versionCount(store, noteID: note) == versions)
            #expect(try await store.noteBody(id: note) == body)
            let title = try await store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT title FROM note WHERE id = ?", arguments: [note])
            }
            #expect(title == "AfterTitle")
        }
    }

    @Test func templateKeepsItsKeyAndRenderingUsesTheLiveTitle() async throws {
        try await withStore { store in
            let oldTitle = "HaloOldTitle"
            let newTitle = "HaloNewTitle"
            let note = try await store.insertNote(title: oldTitle, body: "alpha", createdAt: Date())
            let edit = try await store.commitNote(
                id: note, title: oldTitle, body: "alpha beta", author: .owner, at: Date())
            let beforeRename = try await changeRow(store, id: edit)
            #expect(beforeRename.key == "edited-note")
            #expect(!beforeRename.storedMessage.contains(oldTitle))
            #expect(try await store.changeMessage(id: edit).contains(oldTitle))

            _ = try await store.commitNote(id: note, title: newTitle, body: "alpha beta", author: .owner, at: Date())
            let afterRename = try await changeRow(store, id: edit)
            #expect(afterRename.key == beforeRename.key)
            #expect(afterRename.refs == beforeRename.refs)
            #expect(!afterRename.storedMessage.contains(oldTitle))
            #expect(!afterRename.storedMessage.contains(newTitle))
            let live = try await store.changeMessage(id: edit)
            #expect(live.contains(newTitle))
            #expect(!live.contains(oldTitle))

            try await store.withWrite { db in
                try db.execute(sql: "DELETE FROM note WHERE id = ?", arguments: [note])
            }
            let purged = try await store.changeMessage(id: edit)
            #expect(!purged.contains(oldTitle))
            #expect(!purged.contains(newTitle))
            #expect(purged == "Edited a note")
            let leftover = try await journalText(store)
            #expect(!leftover.contains(oldTitle))
            #expect(!leftover.contains(newTitle))
        }
    }

    @Test func agentEditPinsTwelveCalendarMonths() async throws {
        try await withStore { store in
            let at = try #require(StoreTime.date(from: "2026-01-15T12:00:00Z"))
            let note = try await store.insertNote(title: nil, body: "pin-base", createdAt: at)
            let setID = try await store.commitNote(
                id: note, title: nil, body: "pin-next", author: .agent, at: at)
            let pin = try await store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT pin_until FROM change_set WHERE id = ?", arguments: [setID])
            }
            #expect(pin == "2027-01-15T12:00:00Z")
            let ownerPin = try await store.withDatabase { db in
                try String.fetchOne(
                    db,
                    sql: "SELECT pin_until FROM change_set WHERE message_key = 'created-note'",
                    arguments: []
                )
            }
            #expect(ownerPin == nil)
        }
    }

    @Test func unchangedCommitWritesNothing() async throws {
        try await withStore { store in
            let note = try await store.insertNote(title: "Same", body: "same-body", createdAt: Date())
            let before = try await changeSetCount(store)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.commitNote(id: note, title: "Same", body: "same-body", author: .owner, at: Date())
            }
            #expect(try await changeSetCount(store) == before)
            #expect(try await store.noteBody(id: note) == "same-body")
            await #expect(throws: StoreError.invalidJournal) {
                try await store.commitNote(
                    id: UUID().uuidString.lowercased(), title: nil, body: "x", author: .owner, at: Date())
            }
            #expect(try await changeSetCount(store) == before)
        }
    }
}

private struct ChangeRow {
    var id: String
    var author: String
    var turnID: String?
    var key: String
    var refs: String
    var undoState: String
    var pinUntil: String?

    var storedMessage: String { "\(key)\n\(refs)" }
}

private struct FieldRow {
    var name: String
    var beforeVersionID: String?
    var afterVersionID: String?
    var beforeValue: String?
    var afterValue: String?
}

private func withStore(_ body: (LocalStore) async throws -> Void) async throws {
    let fixture = StoreFixture()
    defer { fixture.remove() }
    let store = fixture.store()
    try await store.open()
    try await body(store)
}

private func versionBodies(_ store: LocalStore, noteID: String) async throws -> [String] {
    let ids = try await store.withDatabase { db in
        try String.fetchAll(
            db,
            sql: "SELECT id FROM note_version WHERE note_id = ? ORDER BY created_at, id",
            arguments: [noteID]
        )
    }
    var bodies: [String] = []
    for id in ids {
        bodies.append(try await store.noteVersionBody(id: id))
    }
    return bodies
}

private func changeSetCount(_ store: LocalStore) async throws -> Int {
    try await store.withDatabase { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM change_set") ?? 0
    }
}

private func changeRows(_ store: LocalStore) async throws -> [ChangeRow] {
    try await store.withDatabase { db in
        try Row.fetchAll(
            db,
            sql:
                "SELECT id, author, turn_id, message_key, message_refs, undo_state, pin_until FROM change_set ORDER BY seq"
        )
        .map(changeRow)
    }
}

private func changeRow(_ store: LocalStore, id: String) async throws -> ChangeRow {
    try await store.withDatabase { db in
        guard
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT id, author, turn_id, message_key, message_refs, undo_state, pin_until
                    FROM change_set WHERE id = ?
                    """,
                arguments: [id]
            )
        else { throw StoreError.invalidJournal }
        return changeRow(row)
    }
}

private func changeRow(_ row: Row) -> ChangeRow {
    let id: String = row["id"]
    let author: String = row["author"]
    let turnID: String? = row["turn_id"]
    let key: String = row["message_key"]
    let refs: String = row["message_refs"]
    let undoState: String = row["undo_state"]
    let pinUntil: String? = row["pin_until"]
    return ChangeRow(
        id: id, author: author, turnID: turnID, key: key, refs: refs, undoState: undoState, pinUntil: pinUntil)
}

private func fieldRows(_ store: LocalStore, changeSetID: String) async throws -> [FieldRow] {
    try await store.withDatabase { db in
        try Row.fetchAll(
            db,
            sql: """
                SELECT field_name, before_version_id, after_version_id, before_value, after_value
                FROM change_field WHERE change_set_id = ? ORDER BY field_name
                """,
            arguments: [changeSetID]
        ).map { row in
            let name: String = row["field_name"]
            let beforeVersionID: String? = row["before_version_id"]
            let afterVersionID: String? = row["after_version_id"]
            let beforeValue: String? = row["before_value"]
            let afterValue: String? = row["after_value"]
            return FieldRow(
                name: name,
                beforeVersionID: beforeVersionID,
                afterVersionID: afterVersionID,
                beforeValue: beforeValue,
                afterValue: afterValue
            )
        }
    }
}

private func journalText(_ store: LocalStore) async throws -> String {
    try await store.withDatabase { db in
        let sets = try Row.fetchAll(
            db,
            sql:
                "SELECT id, created_at, author, turn_id, message_key, message_refs, undo_state, pin_until FROM change_set"
        )
        let fields = try Row.fetchAll(
            db,
            sql: """
                SELECT id, change_set_id, object_kind, object_id, field_name,
                       before_version_id, after_version_id, before_value, after_value
                FROM change_field
                """
        )
        var parts: [String] = []
        for row in sets + fields {
            for value in row.columnNames {
                if let text: String = row[value] {
                    parts.append(text)
                }
            }
        }
        return parts.joined(separator: "\n")
    }
}

private func storedBytes(_ store: LocalStore) async throws -> Int {
    try await store.withDatabase { db in
        try Int.fetchOne(db, sql: "SELECT COALESCE(SUM(stored_bytes), 0) FROM section_blob") ?? 0
    }
}

private func refSum(_ store: LocalStore) async throws -> Int {
    try await store.withDatabase { db in
        try Int.fetchOne(db, sql: "SELECT COALESCE(SUM(ref_count), 0) FROM section_blob") ?? 0
    }
}

private func versionCount(_ store: LocalStore, noteID: String) async throws -> Int {
    try await store.withDatabase { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM note_version WHERE note_id = ?", arguments: [noteID]) ?? 0
    }
}
