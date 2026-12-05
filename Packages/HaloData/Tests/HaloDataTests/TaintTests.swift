import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct TaintTests {
    @Test func emojiRunUsesUTF16Offsets() async throws {
        try await withStore { store in
            let body = "A😀B"
            let units = Array(body.utf16)
            #expect(units.count == 4)
            #expect(Unicode.UTF16.isLeadSurrogate(units[1]))
            #expect(Unicode.UTF16.isTrailSurrogate(units[2]))
            let time = Date()
            let note = try await store.insertNote(title: nil, body: "", createdAt: time)
            _ = try await store.commitNote(
                id: note,
                title: nil,
                body: body,
                author: .owner,
                runs: [TaintRun(start: 1, end: 3, label: .thirdParty)],
                at: time
            )
            #expect(try await store.noteBody(id: note) == body)
            #expect(
                try await store.noteTaintRuns(id: note) == [TaintRun(start: 1, end: 3, label: .thirdParty)])
            let raw = try await taintJSON(store, noteID: note)
            #expect(raw == "[{\"start\":1,\"end\":3,\"label\":\"third-party\"}]")
        }
    }

    @Test func runPastTheEndWritesNothing() async throws {
        try await withStore { store in
            let time = Date()
            let note = try await store.insertNote(title: "Kept", body: "kept", createdAt: time)
            let body = "A😀B"
            // End 5 is past the UTF-16 length (4) and inside the UTF-8 length (6).
            #expect(body.utf16.count == 4)
            #expect(body.utf8.count == 6)
            let before = try await snapshot(store, noteID: note)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.commitNote(
                    id: note,
                    title: "Other",
                    body: body,
                    author: .owner,
                    runs: [TaintRun(start: 0, end: 5, label: .thirdParty)],
                    at: time
                )
            }
            #expect(try await snapshot(store, noteID: note) == before)
        }
    }

    @Test func agentEmptyListOnTaintedTextWritesNothing() async throws {
        try await withStore { store in
            let time = Date()
            let body = "tainted"
            let note = try await seed(
                store, body: body, runs: [TaintRun(start: 0, end: body.utf16.count, label: .thirdParty)], at: time)
            let before = try await snapshot(store, noteID: note)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.commitNote(id: note, title: nil, body: body, author: .agent, runs: [], at: time)
            }
            #expect(try await snapshot(store, noteID: note) == before)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.commitNote(
                    id: note, title: nil, body: body + "!", author: .agent, runs: [], at: time)
            }
            #expect(try await snapshot(store, noteID: note) == before)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.commitNote(id: note, title: nil, body: body, author: .owner, runs: [], at: time)
            }
            #expect(try await snapshot(store, noteID: note) == before)
        }
    }

    @Test func ownerEditSplitsAThirdPartyRun() async throws {
        try await withStore { store in
            let time = Date()
            let source = "abcdef"
            let note = try await seed(
                store, body: source, runs: [TaintRun(start: 0, end: source.utf16.count, label: .thirdParty)],
                at: time)
            let edited = "abXYef"
            _ = try await store.commitNote(id: note, title: nil, body: edited, author: .owner, at: time)
            #expect(try await store.noteBody(id: note) == edited)
            #expect(
                try await store.noteTaintRuns(id: note) == [
                    TaintRun(start: 0, end: 2, label: .thirdParty),
                    TaintRun(start: 4, end: 6, label: .thirdParty),
                ])
        }
    }

    @Test func ownerInsertionStaysThirdParty() async throws {
        try await withStore { store in
            let time = Date()
            let original = "ab cd"
            let note = try await seed(
                store, body: original, runs: [TaintRun(start: 0, end: 2, label: .thirdParty)], at: time)
            let edited = original + "QQ"
            let start = original.utf16.count
            let end = edited.utf16.count
            _ = try await store.commitNote(
                id: note,
                title: nil,
                body: edited,
                author: .owner,
                runs: [TaintRun(start: start, end: end, label: .thirdParty)],
                at: time
            )
            #expect(try await store.noteBody(id: note) == edited)
            #expect(
                try await store.noteTaintRuns(id: note) == [
                    TaintRun(start: 0, end: 2, label: .thirdParty),
                    TaintRun(start: start, end: end, label: .thirdParty),
                ])
        }
    }

    @Test func agentAppendKeepsTheOwnerLineFirstParty() async throws {
        try await withStore { store in
            let time = Date()
            let owned = "alpha\n"
            let note = try await store.insertNote(title: nil, body: owned, createdAt: time)
            let edited = "alpha\nbeta\n"
            _ = try await store.commitNote(id: note, title: nil, body: edited, author: .agent, at: time)
            let start = owned.utf16.count
            #expect(
                try await store.noteTaintRuns(id: note) == [
                    TaintRun(start: start, end: edited.utf16.count, label: .thirdParty)
                ])
            #expect(try await store.noteBody(id: note) == edited)
        }
    }

    @Test func ownerClearsAMiddleSpan() async throws {
        try await withStore { store in
            let time = Date()
            let body = "abcdef"
            let note = try await seed(
                store, body: body, runs: [TaintRun(start: 0, end: body.utf16.count, label: .thirdParty)], at: time)
            let beforeVersion = try await currentVersion(store, noteID: note)
            let beforeHashes = try await sectionHashes(store, versionID: beforeVersion)
            #expect(beforeHashes.count == 1)
            let before = try await snapshot(store, noteID: note)
            let setID = try await store.markNoteAsOwn(id: note, start: 2, end: 4, at: time)
            let after = try await snapshot(store, noteID: note)
            #expect(after.body == body)
            #expect(after.title == before.title)
            #expect(
                after.runs == [
                    TaintRun(start: 0, end: 2, label: .thirdParty),
                    TaintRun(start: 4, end: 6, label: .thirdParty),
                ])
            #expect(after.versions == before.versions + 1)
            #expect(after.changeSets == before.changeSets + 1)
            #expect(after.storedBytes == before.storedBytes)
            #expect(after.blobs == before.blobs)
            #expect(after.refSum == before.refSum + 1)
            let afterVersion = try await currentVersion(store, noteID: note)
            #expect(afterVersion != beforeVersion)
            #expect(try await sectionHashes(store, versionID: afterVersion) == beforeHashes)
            let key = try await store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT message_key FROM change_set WHERE id = ?", arguments: [setID])
            }
            #expect(key == "marked-own")
            let cleared = try await snapshot(store, noteID: note)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.markNoteAsOwn(id: note, start: 0, end: body.utf16.count + 1, at: time)
            }
            #expect(try await snapshot(store, noteID: note) == cleared)
        }
    }

    @Test func agentInsertionUndoLeavesTheOwnerLineFirstParty() async throws {
        try await withStore { store in
            let time = Date()
            let owned = "alpha\n"
            let note = try await store.insertNote(title: nil, body: owned, createdAt: time)
            let agentBody = "alpha\nbeta\n"
            let agent = try await store.commitNote(id: note, title: nil, body: agentBody, author: .agent, at: time)
            let start = owned.utf16.count
            #expect(
                try await store.noteTaintRuns(id: note) == [
                    TaintRun(start: start, end: agentBody.utf16.count, label: .thirdParty)
                ])
            let ownerBody = "alpha\nbeta\ngamma\n"
            _ = try await store.commitNote(id: note, title: nil, body: ownerBody, author: .owner, at: time)
            _ = try await store.undoChangeSet(id: agent, at: time)
            #expect(try await store.noteBody(id: note) == "alpha\ngamma\n")
            #expect(try await store.noteTaintRuns(id: note) == [])
        }
    }

    @Test func restoredSpanKeepsTheEarlierLabel() async throws {
        try await withStore { store in
            let time = Date()
            let head = "alpha\n"
            let note = try await store.insertNote(title: nil, body: head, createdAt: time)
            let agent = try await store.commitNote(
                id: note, title: nil, body: "BETA\n", author: .agent, at: time)
            #expect(try await store.noteBody(id: note) == "BETA\n")
            let tainted = try await store.noteTaintRuns(id: note)
            #expect(tainted.contains { $0.label == .thirdParty && $0.start == 0 && $0.end >= 4 })
            _ = try await store.undoChangeSet(id: agent, at: time)
            #expect(try await store.noteBody(id: note) == head)
            #expect(try await store.noteTaintRuns(id: note) == [])

            let pasted = "alpha\nbeta\n"
            let marked = try await store.insertNote(title: nil, body: head, createdAt: time)
            _ = try await store.commitNote(
                id: marked,
                title: nil,
                body: pasted,
                author: .owner,
                runs: [TaintRun(start: head.utf16.count, end: pasted.utf16.count, label: .thirdParty)],
                at: time
            )
            let replaced = "alpha\nGAMMA\n"
            let replacement = try await store.commitNote(
                id: marked, title: nil, body: replaced, author: .agent, at: time)
            _ = try await store.undoChangeSet(id: replacement, at: time)
            #expect(try await store.noteBody(id: marked) == pasted)
            #expect(
                try await store.noteTaintRuns(id: marked) == [
                    TaintRun(start: head.utf16.count, end: pasted.utf16.count, label: .thirdParty)
                ])
        }
    }

    @Test func agentClearWritesNothing() async throws {
        try await withStore { store in
            let time = Date()
            let body = "abcdef"
            let note = try await seed(
                store, body: body, runs: [TaintRun(start: 0, end: body.utf16.count, label: .thirdParty)], at: time)
            let before = try await snapshot(store, noteID: note)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.markNoteAsOwn(id: note, start: 2, end: 4, author: .agent, at: time)
            }
            #expect(try await snapshot(store, noteID: note) == before)
        }
    }
}

private struct NoteSnapshot: Equatable {
    var title: String?
    var body: String?
    var runs: [TaintRun]
    var versions: Int
    var changeSets: Int
    var storedBytes: Int
    var refSum: Int
    var blobs: Int
}

private func withStore(_ body: (LocalStore) async throws -> Void) async throws {
    let fixture = StoreFixture()
    defer { fixture.remove() }
    let store = fixture.store()
    try await store.open()
    try await body(store)
}

private func seed(_ store: LocalStore, body: String, runs: [TaintRun], at time: Date) async throws -> String {
    let note = try await store.insertNote(title: nil, body: "", createdAt: time)
    _ = try await store.commitNote(id: note, title: nil, body: body, author: .owner, runs: runs, at: time)
    return note
}

private func snapshot(_ store: LocalStore, noteID: String) async throws -> NoteSnapshot {
    let counts = try await store.withDatabase {
        db -> (title: String?, versions: Int, sets: Int, bytes: Int, refs: Int, blobs: Int) in
        let title = try String.fetchOne(db, sql: "SELECT title FROM note WHERE id = ?", arguments: [noteID])
        let versions =
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM note_version WHERE note_id = ?", arguments: [noteID]) ?? 0
        let sets = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM change_set") ?? 0
        let bytes = try Int.fetchOne(db, sql: "SELECT COALESCE(SUM(stored_bytes), 0) FROM section_blob") ?? 0
        let refs = try Int.fetchOne(db, sql: "SELECT COALESCE(SUM(ref_count), 0) FROM section_blob") ?? 0
        let blobs = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM section_blob") ?? 0
        return (title, versions, sets, bytes, refs, blobs)
    }
    return NoteSnapshot(
        title: counts.title,
        body: try await store.noteBody(id: noteID),
        runs: try await store.noteTaintRuns(id: noteID),
        versions: counts.versions,
        changeSets: counts.sets,
        storedBytes: counts.bytes,
        refSum: counts.refs,
        blobs: counts.blobs
    )
}

private func taintJSON(_ store: LocalStore, noteID: String) async throws -> String {
    try await store.withDatabase { db in
        guard
            let json = try String.fetchOne(
                db,
                sql: """
                    SELECT taint_runs FROM note_version
                    WHERE id = (SELECT current_version_id FROM note WHERE id = ?)
                    """,
                arguments: [noteID]
            )
        else { throw StoreError.invalidJournal }
        return json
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

private func sectionHashes(_ store: LocalStore, versionID: String) async throws -> [String] {
    try await store.withDatabase { db in
        try String.fetchAll(
            db,
            sql: "SELECT section_hash FROM note_version_section WHERE version_id = ? ORDER BY ordinal",
            arguments: [versionID]
        )
    }
}
