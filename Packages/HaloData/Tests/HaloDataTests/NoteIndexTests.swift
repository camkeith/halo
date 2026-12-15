import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct NoteIndexTests {
    @Test func aliasesAndPropertiesFollowCommitUndoAndCommit() async throws {
        try await withIndexedStore { store, _ in
            let note = try await store.createNote(title: "Robert Chen", at: try storeInstant("2026-12-01T10:00:00Z"))
            let first = try await store.commitNote(
                id: note, title: "Robert Chen", body: "---\naliases: Bob, Rob\nstatus: draft\n---\nHello",
                author: .owner, at: try storeInstant("2026-12-01T10:01:00Z"))
            #expect(try await aliases(store, note) == ["bob", "rob"])
            #expect(try await propertyKeys(store, note) == ["aliases", "status"])

            _ = try await store.undoChangeSet(id: first, at: try storeInstant("2026-12-01T10:02:00Z"))
            #expect(try await aliases(store, note).isEmpty)
            #expect(try await propertyKeys(store, note).isEmpty)

            _ = try await store.commitNote(
                id: note, title: "Robert Chen", body: "---\naliases: Bobby\npriority: 2\n---\nHello",
                author: .owner, at: try storeInstant("2026-12-01T10:03:00Z"))
            #expect(try await aliases(store, note) == ["bobby"])
            #expect(try await propertyKeys(store, note) == ["aliases", "priority"])
            let stamps = try await indexStamps(store, noteID: note)
            #expect(stamps.indexedAt == "2026-12-01T10:03:00Z")
            #expect(stamps.indexedAt == stamps.versionAt)
        }
    }

    @Test func noIndexerLeavesIndexedAtNull() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let note = try await store.createNote(title: "Plain", body: "[[Other]]", at: Date())
        try await store.commitNote(
            id: note, title: "Plain", body: "---\naliases: P\n---\n[[Else]]", author: .owner, at: Date())
        #expect(try await indexStamps(store, noteID: note).indexedAt == nil)
        #expect(try await rowCount(store, "SELECT COUNT(*) FROM note_alias") == 0)
        #expect(try await rowCount(store, "SELECT COUNT(*) FROM note_property") == 0)
        #expect(try await rowCount(store, "SELECT COUNT(*) FROM edge") == 0)
        #expect(try await rowCount(store, "SELECT COUNT(*) FROM graph_node") == 0)
        #expect(try await store.notesNeedingIndex(limit: 10) == [note])
    }

    @Test func commitParsesOutsideTheWriteTransaction() async throws {
        try await withIndexedStore { store, indexer in
            let note = try await store.createNote(title: "A", body: "one", at: Date())
            let commit = try await store.commitNote(
                id: note, title: "A", body: "two [[B]]", author: .owner, at: Date().addingTimeInterval(1))
            let calls = indexer.calls
            #expect(calls.map(\.body) == ["one", "two [[B]]"])
            #expect(calls.allSatisfy { !$0.insideWrite })
            // Undo is the one write that parses inside its transaction (its body is a merge).
            _ = try await store.undoChangeSet(id: commit, at: Date().addingTimeInterval(2))
            #expect(indexer.calls.last == FakeNoteIndexer.Call(body: "one", insideWrite: true))
        }
    }

    @Test func writeTransactionFlagIsOnlySetInsideAWrite() async throws {
        try await withIndexedStore { store, _ in
            #expect(!store.isInWriteTransaction)
            let inside = try await store.withWrite { _ in store.isInWriteTransaction }
            #expect(inside)
            #expect(!store.isInWriteTransaction)
        }
    }
}

private func aliases(_ store: LocalStore, _ note: String) async throws -> [String] {
    try await store.withDatabase { db in
        try String.fetchAll(
            db, sql: "SELECT alias_key FROM note_alias WHERE note_id = ? ORDER BY alias_key", arguments: [note])
    }
}

private func propertyKeys(_ store: LocalStore, _ note: String) async throws -> [String] {
    try await store.withDatabase { db in
        try String.fetchAll(
            db, sql: "SELECT name_key FROM note_property WHERE note_id = ? ORDER BY name_key", arguments: [note])
    }
}
