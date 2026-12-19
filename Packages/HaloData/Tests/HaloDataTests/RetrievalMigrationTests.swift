import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct RetrievalMigrationTests {
    @Test func blankLibraryUsesIndexes() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await store.withDatabase { db in
            #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM retrieval_chunk") == 0)
            let queries = [
                "retrieval_source": "retrieval_chunk WHERE kind='note' AND source_id='a' AND revision='b'",
                "retrieval_interval": "retrieval_chunk WHERE valid_from < '2026' AND valid_until > '2025'",
                "retrieval_pending": "retrieval_work WHERE operation='embed' ORDER BY queued_at LIMIT 10",
            ]
            for (index, query) in queries {
                let rows = try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN SELECT * FROM " + query)
                let details: [String] = rows.map { $0["detail"] }
                #expect(details.contains { $0.contains("SEARCH") && $0.contains(index) })
            }
        }
        await store.close()
    }

    @Test(arguments: [false, true])
    func upgradePreservesNotes(interrupted: Bool) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let target = "v19-ask-meeting-citation-writes"
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: target)
        try await old.open()
        await old.setNoteIndexer(FakeNoteIndexer())
        let note = try await old.createNote(title: "Keeper", body: "peregrine", at: Date())
        let version = try #require(try await old.noteVersionID(id: note))
        let previous = try await old.migrationIdentifiers()
        if interrupted {
            // Force the final CREATE TABLE to fail after the FTS and vector setup.
            try await old.withWrite { db in try db.execute(sql: "CREATE TABLE retrieval_work(dummy TEXT)") }
        }
        await old.close()
        if interrupted {
            let failed = fixture.store()
            await #expect(throws: (any Error).self) { try await failed.open() }
            await failed.close()
            let prior = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: target)
            try await prior.open()
            #expect(try await prior.migrationIdentifiers() == previous)
            try await prior.withWrite { db in
                #expect(try !db.tableExists("retrieval_chunk"))
                #expect(try !db.tableExists("retrieval_fts"))
                try db.execute(sql: "DROP TABLE retrieval_work")
            }
            await prior.close()
        }
        for pass in 0...2 {
            let store = fixture.store()
            try await store.open()
            let appended = [
                "v20-context-retrieval", "v21-meeting-retrieval-revisions", "v22-note-retrieval-revisions",
                "v23-knowledge-graph",
                "v24-retrieval-projection",
                "v25-ask-retrieval-lineage", "v26-graph-note-work", "v27-graph-meeting-work",
                "v28-dictation-publication", "v29-graph-alias", "v30-calendar-graph-grant", "v31-graph-meeting-roots",
                "v32-graph-layout", "v33-graph-sources", "v34-graph-named-views", "v35-meeting-calendar-proof",
                "v36-graph-inbox-seed",
            ]
            #expect(try await store.migrationIdentifiers().starts(with: previous + appended))
            #expect(try await store.noteVersionID(id: note) == version)
            try await store.withWrite { db in
                if pass == 0 {
                    try db.execute(
                        sql: """
                            INSERT INTO retrieval_chunk
                              (kind,source_id,revision,generation,ordinal,note_id,body,taint,observed_at,valid_from)
                            VALUES ('note',?,?,1,0,?,'peregrine','first-party','2025','2025')
                            """, arguments: [note, version, note])
                    try db.execute(sql: "INSERT INTO semantic_space VALUES (1, 'm', 4)")
                    let insert =
                        "INSERT INTO semantic_passage(chunk_id,start_offset,utf16_length,embedding) VALUES (1,0,9,?)"
                    #expect(throws: DatabaseError.self) { try db.execute(sql: insert, arguments: [Data(count: 3)]) }
                    try db.execute(sql: insert, arguments: [Data(count: 4)])
                    try db.execute(sql: "UPDATE retrieval_chunk SET valid_until='2026'")
                }
                #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM semantic_passage") == 0)
                let search = "SELECT count(*) FROM retrieval_fts WHERE retrieval_fts MATCH 'peregrine'"
                #expect(try Int.fetchOne(db, sql: search) == 1)
                if pass == 2 {
                    try db.execute(sql: "DELETE FROM retrieval_chunk")
                    #expect(try Int.fetchOne(db, sql: search) == 0)
                }
            }
            await store.close()
        }
    }
}
