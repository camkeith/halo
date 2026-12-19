import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct RetrievalNoteLifecycleTests {
    @Test func editingClosesEvidenceAndTrashRestoreInvalidatesPriorWork() async throws {
        try await withIndexedStore { store, _ in
            let first = try storeInstant("2026-12-01T09:00:00Z")
            let second = try storeInstant("2026-12-02T09:00:00Z")
            let note = try await store.createNote(title: "Draft", body: "juniper", at: first)
            let version = try #require(try await store.noteVersionID(id: note))
            let original = try #require(try await projection(store, note: note, version: version))
            try await seed(store, projection: original)
            try await store.commitNote(id: note, title: "Draft", body: "cedar", author: .owner, at: second)
            try await store.withDatabase { db throws in
                #expect(try !original.matchesSource(db))
                #expect(
                    try String.fetchOne(db, sql: "SELECT valid_until FROM retrieval_chunk")
                        == StoreTime.string(from: second))
                #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM semantic_passage") == 0)
                #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM retrieval_work WHERE kind = 'note'") == 0)
                #expect(
                    try Int.fetchOne(db, sql: "SELECT count(*) FROM retrieval_fts WHERE retrieval_fts MATCH 'juniper'")
                        == 1)
            }

            let current = try #require(try await store.noteVersionID(id: note))
            let beforeTrash = try #require(try await projection(store, note: note, version: current))
            _ = try await store.trashNote(id: note, at: second)
            #expect(try await projection(store, note: note, version: current) == nil)
            _ = try await store.restoreNote(id: note, at: second)
            try await store.withDatabase { db throws in #expect(try !beforeTrash.matchesSource(db)) }
            let restored = try #require(try await projection(store, note: note, version: current))
            try await store.createFolder(name: "Filed", parentID: nil, at: second)
            let folder = try #require(try await store.folders().first { $0.name == "Filed" }?.id)
            _ = try await store.fileNotes(ids: [note], folderID: folder, at: second)
            try await store.withDatabase { db throws in #expect(try !restored.matchesSource(db)) }
        }
    }

    @Test func thinningAndForgetRemoveQueuedAndIndexedEvidence() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        await store.setNoteIndexer(FakeNoteIndexer())
        try await store.open()
        let first = try storeInstant("2026-12-01T09:00:00Z")
        let second = try storeInstant("2026-12-02T09:00:00Z")
        let pastPin = try storeInstant("2027-04-15T09:00:00Z")
        try await store.beginVaultImport(sourceID: "batch", at: first)
        let imported = VaultImportNote(
            sourceID: "batch", entryID: "doc", noteID: "doc", title: "Draft", body: "juniper", folders: [],
            clipping: false, occurrences: [])
        try await store.importVaultNote(imported, at: first)
        let version = try #require(try await store.noteVersionID(id: "doc"))
        let old = try #require(try await projection(store, note: "doc", version: version))
        try await seed(store, projection: old)
        try await store.commitNote(id: "doc", title: "Draft", body: "cedar", author: .owner, at: second)
        try await seedWork(store, projection: old, kind: "note")
        try await seedWork(store, projection: old, kind: "meeting")
        _ = try await store.thinHistory(at: pastPin, capBytes: 1)
        let wal = fixture.root.appending(path: "halo.db-wal")
        let size = try? FileManager.default.attributesOfItem(atPath: wal.path)[.size] as? NSNumber
        #expect(size?.intValue ?? 0 == 0)
        #expect(try await projection(store, note: "doc", version: version) == nil)
        try await store.withDatabase { db throws in
            #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM retrieval_chunk") == 0)
            #expect(
                try Int.fetchOne(db, sql: "SELECT count(*) FROM retrieval_fts WHERE retrieval_fts MATCH 'juniper'") == 0
            )
            #expect(try String.fetchAll(db, sql: "SELECT kind FROM retrieval_work") == ["meeting"])
        }

        let current = try #require(try await store.noteVersionID(id: "doc"))
        let latest = try #require(try await projection(store, note: "doc", version: current))
        try await seed(store, projection: latest)
        let preview = try #require(try await store.vaultForgetPreview(sourceID: "batch"))
        #expect(
            try await store.forgetVaultSource(confirming: preview)
                == .forgotten(noteIDs: ["doc"], cleanupPending: false))
        await store.close()
        try await store.open()
        try await store.withDatabase { db throws in
            #expect(try !latest.matchesSource(db))
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM retrieval_chunk") == 0)
            #expect(
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM retrieval_fts WHERE retrieval_fts MATCH 'cedar'") == 0)
            #expect(try String.fetchAll(db, sql: "SELECT kind FROM retrieval_work") == ["meeting"])
        }
        await store.close()
    }

    private func projection(_ store: LocalStore, note: String, version: String) async throws -> RetrievalNoteProjection?
    {
        try await store.withDatabase { db throws in
            try RetrievalNoteProjection.read(db, noteID: note, versionID: version)
        }
    }

    private func seed(_ store: LocalStore, projection: RetrievalNoteProjection) async throws {
        let piece = try #require(projection.pieces.first)
        try await store.withWrite { db in
            let args: StatementArguments = [
                projection.noteID, projection.versionID, projection.sourceRevision, projection.noteID, piece.text,
                piece.taint.rawValue, piece.firstWrittenAt, projection.createdAt,
            ]
            try db.execute(
                sql: """
                    INSERT INTO retrieval_chunk
                      (kind, source_id, revision, generation, ordinal, note_id, body, taint, observed_at, valid_from)
                    VALUES ('note', ?, ?, ?, 0, ?, ?, ?, ?, ?)
                    """, arguments: args)
            let chunk = db.lastInsertedRowID
            try db.execute(sql: "INSERT OR IGNORE INTO semantic_space VALUES (1, 'm', 4)")
            try db.execute(
                sql: """
                    INSERT INTO semantic_passage(chunk_id, start_offset, utf16_length, embedding)
                    VALUES (?, 0, 1, zeroblob(4))
                    """, arguments: [chunk])
        }
        try await seedWork(store, projection: projection, kind: "note")
    }

    private func seedWork(_ store: LocalStore, projection: RetrievalNoteProjection, kind: String) async throws {
        try await store.withWrite { db in
            try db.execute(
                sql: "INSERT INTO retrieval_work VALUES (?, ?, ?, ?, 'project', ?)",
                arguments: [
                    kind, projection.noteID, projection.versionID, projection.sourceRevision, projection.createdAt,
                ])
        }
    }
}
