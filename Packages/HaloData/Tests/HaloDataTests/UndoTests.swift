import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct UndoTests {
    @Test func undoIsByteIdenticalWhenNothingElseChanged() async throws {
        try await withStore { store in
            let note = try await store.insertNote(title: nil, body: "alpha\n", createdAt: at("2026-04-01T00:00:00Z"))
            let agent = try await store.commitNote(
                id: note, title: nil, body: "alpha\nbeta\n", author: .agent, at: at("2026-04-01T00:00:01Z"))
            let beforeSets = try await changeSetCount(store)
            let result = try await store.undoChangeSet(id: agent, at: at("2026-04-01T00:00:02Z"))
            #expect(result.state == .undone)
            #expect(result.keptFields.isEmpty)
            #expect(try await store.noteBody(id: note) == "alpha\n")
            let recorded = try #require(result.recordedChangeSetID)
            let row = try await changeRow(store, id: recorded)
            #expect(row.key == "undone")
            #expect(row.author == "owner")
            #expect(row.turnID == nil)
            #expect(row.pinUntil == nil)
            #expect(row.undoState == "available")
            #expect(!row.refs.contains("alpha"))
            #expect(try await undoState(store, id: agent) == "undone")
            let fields = try await fieldRows(store, changeSetID: recorded)
            #expect(fields.count == 1)
            let body = try #require(fields.first)
            #expect(body.name == "body")
            #expect(body.beforeValue == nil)
            #expect(body.afterValue == nil)
            #expect(try await store.noteVersionBody(id: try #require(body.afterVersionID)) == "alpha\n")
            let current = try await currentVersion(store, noteID: note)
            #expect(try await store.noteVersionBody(id: current) == "alpha\n")

            let again = try await store.undoChangeSet(id: agent, at: at("2026-04-01T00:00:03Z"))
            #expect(again.state == .undone)
            #expect(again.recordedChangeSetID == nil)
            #expect(try await changeSetCount(store) == beforeSets + 1)
            #expect(try await store.noteBody(id: note) == "alpha\n")
        }
    }

    @Test func ownerLineSurvivesAgentUndo() async throws {
        try await withStore { store in
            let note = try await store.insertNote(title: nil, body: "alpha\n", createdAt: at("2026-04-01T00:00:00Z"))
            let agent = try await store.commitNote(
                id: note, title: nil, body: "alpha\nbeta\n", author: .agent, at: at("2026-04-01T00:00:01Z"))
            let owner = try await store.commitNote(
                id: note, title: nil, body: "alpha\nbeta\ngamma\n", author: .owner, at: at("2026-04-01T00:00:02Z"))
            let result = try await store.undoChangeSet(id: agent, at: at("2026-04-01T00:00:03Z"))
            #expect(result.keptFields.isEmpty)
            #expect(result.state == .undone)
            #expect(try await store.noteBody(id: note) == "alpha\ngamma\n")
            #expect(try await undoState(store, id: agent) == "undone")
            #expect(try await undoState(store, id: owner) == "available")
        }
    }

    @Test func sameLineOwnerEditIsKept() async throws {
        try await withStore { store in
            let note = try await store.insertNote(
                title: nil, body: "alpha\nbeta\n", createdAt: at("2026-04-01T00:00:00Z"))
            let agent = try await store.commitNote(
                id: note, title: nil, body: "ALPHA\nbeta\n", author: .agent, at: at("2026-04-01T00:00:01Z"))
            _ = try await store.commitNote(
                id: note, title: nil, body: "GAMMA\nbeta\n", author: .owner, at: at("2026-04-01T00:00:02Z"))
            let result = try await store.undoChangeSet(id: agent, at: at("2026-04-01T00:00:03Z"))
            #expect(result.state == .undone)
            #expect(result.keptFields == ["body"])
            #expect(try await store.noteBody(id: note) == "GAMMA\nbeta\n")
        }
    }

    @Test func titleUndoRestoresThePreviousTitle() async throws {
        try await withStore { store in
            let note = try await store.insertNote(
                title: "Before", body: "alpha\n", createdAt: at("2026-04-01T00:00:00Z"))
            let edit = try await store.commitNote(
                id: note, title: "After", body: "alpha\n", author: .owner, at: at("2026-04-01T00:00:01Z"))
            let result = try await store.undoChangeSet(id: edit, at: at("2026-04-01T00:00:02Z"))
            #expect(result.keptFields.isEmpty)
            #expect(try await noteTitle(store, id: note) == "Before")
            #expect(try await store.noteBody(id: note) == "alpha\n")
            let fields = try await fieldRows(store, changeSetID: try #require(result.recordedChangeSetID))
            let title = try #require(fields.first { $0.name == "title" })
            #expect(title.beforeValue == "After")
            #expect(title.afterValue == "Before")
        }
    }

    @Test func laterTitleIsKept() async throws {
        try await withStore { store in
            let note = try await store.insertNote(
                title: "Before", body: "alpha\n", createdAt: at("2026-04-01T00:00:00Z"))
            let earlier = try await store.commitNote(
                id: note, title: "Middle", body: "alpha\n", author: .owner, at: at("2026-04-01T00:00:01Z"))
            _ = try await store.commitNote(
                id: note, title: "Later", body: "alpha\n", author: .owner, at: at("2026-04-01T00:00:02Z"))
            let result = try await store.undoChangeSet(id: earlier, at: at("2026-04-01T00:00:03Z"))
            #expect(result.keptFields == ["title"])
            #expect(try await noteTitle(store, id: note) == "Later")
            let recorded = try #require(result.recordedChangeSetID)
            let row = try await changeRow(store, id: recorded)
            #expect(!row.refs.contains("Later"))
            #expect(!row.refs.contains("Middle"))
            #expect(!row.refs.contains("Before"))
            let fields = try await fieldRows(store, changeSetID: recorded)
            #expect(fields.allSatisfy { $0.beforeValue == nil && $0.afterValue == nil })
            let stored = fields.compactMap { $0.beforeValue } + fields.compactMap { $0.afterValue }
            #expect(stored.isEmpty)
        }
    }

    @Test func mixedChangeSetRevertsTheBodyAndKeepsTheLaterTitle() async throws {
        try await withStore { store in
            let note = try await store.insertNote(
                title: "Before", body: "alpha\n", createdAt: at("2026-04-01T00:00:00Z"))
            let mixed = try await store.commitNote(
                id: note, title: "Middle", body: "alpha\nbeta\n", author: .owner, at: at("2026-04-01T00:00:01Z"))
            _ = try await store.commitNote(
                id: note, title: "Later", body: "alpha\nbeta\n", author: .owner, at: at("2026-04-01T00:00:02Z"))
            let result = try await store.undoChangeSet(id: mixed, at: at("2026-04-01T00:00:03Z"))
            #expect(result.keptFields == ["title"])
            #expect(try await store.noteBody(id: note) == "alpha\n")
            #expect(try await noteTitle(store, id: note) == "Later")
            let fields = try await fieldRows(store, changeSetID: try #require(result.recordedChangeSetID))
            #expect(fields.allSatisfy { $0.name != "title" })
            #expect(fields.allSatisfy { $0.beforeValue == nil && $0.afterValue == nil })
            let body = try #require(fields.first { $0.name == "body" })
            #expect(try await store.noteVersionBody(id: try #require(body.afterVersionID)) == "alpha\n")
        }
    }

    @Test func undoTurnReturnsToTheEarlierBody() async throws {
        try await withStore { store in
            let note = try await store.insertNote(title: nil, body: "alpha\n", createdAt: at("2026-04-01T00:00:00Z"))
            _ = try await store.commitNote(
                id: note, title: nil, body: "alpha\none\n", author: .agent, turnID: "turn-a",
                at: at("2026-04-01T00:00:01Z"))
            _ = try await store.commitNote(
                id: note, title: nil, body: "alpha\none\ntwo\n", author: .agent, turnID: "turn-a",
                at: at("2026-04-01T00:00:02Z"))
            let results = try await store.undoTurn(id: "turn-a", at: at("2026-04-01T00:00:03Z"))
            #expect(results.count == 2)
            #expect(results.allSatisfy { $0.state == .undone && $0.recordedChangeSetID != nil })
            #expect(try await store.noteBody(id: note) == "alpha\n")
            let unknown = try await store.undoTurn(id: "turn-missing", at: at("2026-04-01T00:00:04Z"))
            #expect(unknown.isEmpty)
            #expect(try await store.noteBody(id: note) == "alpha\n")
        }
    }

    @Test func otherTurnsNoteStaysPut() async throws {
        try await withStore { store in
            let first = try await store.insertNote(title: nil, body: "alpha\n", createdAt: at("2026-04-01T00:00:00Z"))
            let second = try await store.insertNote(title: nil, body: "other\n", createdAt: at("2026-04-01T00:00:00Z"))
            _ = try await store.commitNote(
                id: first, title: nil, body: "alpha\none\n", author: .agent, turnID: "turn-a",
                at: at("2026-04-01T00:00:01Z"))
            let other = try await store.commitNote(
                id: second, title: nil, body: "other\nstay\n", author: .agent, turnID: "turn-b",
                at: at("2026-04-01T00:00:02Z"))
            _ = try await store.undoTurn(id: "turn-a", at: at("2026-04-01T00:00:03Z"))
            #expect(try await store.noteBody(id: first) == "alpha\n")
            #expect(try await store.noteBody(id: second) == "other\nstay\n")
            #expect(try await undoState(store, id: other) == "available")
        }
    }

    @Test func undoRestoresADeletedLineAndKeepsALaterOwnerLine() async throws {
        try await withStore { store in
            let note = try await store.insertNote(
                title: nil, body: "alpha\nbeta\ngamma\n", createdAt: at("2026-04-01T00:00:00Z"))
            let deleted = try await store.commitNote(
                id: note, title: nil, body: "alpha\ngamma\n", author: .agent, at: at("2026-04-01T00:00:01Z"))
            let result = try await store.undoChangeSet(id: deleted, at: at("2026-04-01T00:00:02Z"))
            #expect(result.keptFields.isEmpty)
            #expect(try await store.noteBody(id: note) == "alpha\nbeta\ngamma\n")

            let appended = try await store.insertNote(
                title: nil, body: "alpha\nbeta\ngamma\n", createdAt: at("2026-04-01T00:00:03Z"))
            let removal = try await store.commitNote(
                id: appended, title: nil, body: "alpha\ngamma\n", author: .agent, at: at("2026-04-01T00:00:04Z"))
            _ = try await store.commitNote(
                id: appended, title: nil, body: "alpha\ngamma\ndelta\n", author: .owner,
                at: at("2026-04-01T00:00:05Z"))
            _ = try await store.undoChangeSet(id: removal, at: at("2026-04-01T00:00:06Z"))
            #expect(try await store.noteBody(id: appended) == "alpha\nbeta\ngamma\ndelta\n")
        }
    }

    @Test func expiredTombstoneAndUnknownUndoWriteNothing() async throws {
        try await withStore { store in
            let note = try await store.insertNote(title: "Kept", body: "alpha\n", createdAt: at("2026-04-01T00:00:00Z"))
            let edit = try await store.commitNote(
                id: note, title: "Kept", body: "alpha\nbeta\n", author: .owner, at: at("2026-04-01T00:00:01Z"))
            let sets = try await changeSetCount(store)
            try await store.withWrite { db in
                try db.execute(
                    sql: "UPDATE change_set SET undo_state = 'expired' WHERE id = ?", arguments: [edit])
            }
            let expired = try await store.undoChangeSet(id: edit, at: at("2026-04-01T00:00:02Z"))
            #expect(expired.state == .expired)
            #expect(expired.recordedChangeSetID == nil)
            #expect(try await store.noteBody(id: note) == "alpha\nbeta\n")
            #expect(try await changeSetCount(store) == sets)

            try await store.withWrite { db in
                try db.execute(sql: "DELETE FROM note WHERE id = ?", arguments: [note])
            }
            let tombstone = try await store.undoChangeSet(id: edit, at: at("2026-04-01T00:00:03Z"))
            #expect(tombstone.state == .tombstone)
            #expect(tombstone.recordedChangeSetID == nil)
            #expect(try await store.noteBody(id: note) == nil)
            #expect(try await changeSetCount(store) == sets)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.undoChangeSet(id: "missing-change-set", at: at("2026-04-01T00:00:04Z"))
            }
            #expect(try await changeSetCount(store) == sets)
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

private func changeSetCount(_ store: LocalStore) async throws -> Int {
    try await store.withDatabase { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM change_set") ?? 0
    }
}

private func undoState(_ store: LocalStore, id: String) async throws -> String {
    try await store.withDatabase { db in
        guard
            let state = try String.fetchOne(db, sql: "SELECT undo_state FROM change_set WHERE id = ?", arguments: [id])
        else { throw StoreError.invalidJournal }
        return state
    }
}

private func noteTitle(_ store: LocalStore, id: String) async throws -> String? {
    try await store.withDatabase { db in
        try String.fetchOne(db, sql: "SELECT title FROM note WHERE id = ?", arguments: [id])
    }
}

private func currentVersion(_ store: LocalStore, noteID: String) async throws -> String {
    try await store.withDatabase { db in
        guard
            let id = try String.fetchOne(
                db, sql: "SELECT current_version_id FROM note WHERE id = ?", arguments: [noteID])
        else { throw StoreError.invalidJournal }
        return id
    }
}

private struct ChangeRow {
    var author: String
    var turnID: String?
    var key: String
    var refs: String
    var undoState: String
    var pinUntil: String?
}

private func changeRow(_ store: LocalStore, id: String) async throws -> ChangeRow {
    try await store.withDatabase { db in
        guard
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT author, turn_id, message_key, message_refs, undo_state, pin_until
                    FROM change_set WHERE id = ?
                    """,
                arguments: [id]
            )
        else { throw StoreError.invalidJournal }
        let author: String = row["author"]
        let turnID: String? = row["turn_id"]
        let key: String = row["message_key"]
        let refs: String = row["message_refs"]
        let undoState: String = row["undo_state"]
        let pinUntil: String? = row["pin_until"]
        return ChangeRow(
            author: author, turnID: turnID, key: key, refs: refs, undoState: undoState, pinUntil: pinUntil)
    }
}

private struct FieldRow {
    var name: String
    var beforeVersionID: String?
    var afterVersionID: String?
    var beforeValue: String?
    var afterValue: String?
}

private func fieldRows(_ store: LocalStore, changeSetID: String) async throws -> [FieldRow] {
    try await store.withDatabase { db in
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT field_name, before_version_id, after_version_id, before_value, after_value
                FROM change_field WHERE change_set_id = ? ORDER BY id
                """,
            arguments: [changeSetID]
        )
        return rows.map { row in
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
