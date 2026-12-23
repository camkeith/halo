import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct VaultMigrationTests {
    @Test func missingFormerEditorSchemaFailsOnBothOpens() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v4-library-views")
        try await old.open()
        try await old.withWrite { db in
            try db.execute(sql: "INSERT INTO grdb_migrations VALUES ('v5-notes-editor')")
        }
        await old.close()
        for _ in 0..<2 {
            let store = fixture.store()
            await #expect(throws: StoreError.cipherMismatch) { try await store.open() }
        }
    }

    @Test(arguments: ["v12-trash", "v13-notes-vault"])
    func populatedLibraryReopensTwice(target: String) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: target)
        try await old.open()
        await old.setNoteIndexer(FakeNoteIndexer())
        let note = try await old.createNote(title: "Keeper", body: "peregrine ![[photo.png]]", at: Date())
        let version = try #require(try await old.noteVersionID(id: note))
        let bytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let name = try await old.addAttachment(
            noteID: note, name: "photo.png", contentType: "image/png", data: bytes, taint: .thirdParty, at: Date())
        let dictation = try await old.insertDictation(
            rawText: "recording", cleanedText: nil, bundleID: nil, createdAt: Date())
        let samples: [Float] = [0.25, -0.5]
        let recording = try await old.writeRecording(
            subject: .dictation, subjectID: dictation, samples: samples, createdAt: Date())
        let other = try await old.createNote(title: "Recoverable", at: Date())
        let change = try await old.trashNote(id: other, at: Date())
        await old.close()

        let expectedMigrations = [
            "v18-ask-meeting-lineage", "v19-ask-meeting-citation-writes", "v20-context-retrieval",
            "v21-meeting-retrieval-revisions", "v22-note-retrieval-revisions", "v23-knowledge-graph",
            "v24-retrieval-projection", "v25-ask-retrieval-lineage", "v26-graph-note-work",
            "v27-graph-meeting-work", "v28-dictation-publication", "v29-graph-alias", "v30-calendar-graph-grant",
            "v31-graph-meeting-roots",
            "v32-graph-layout",
            "v33-graph-sources",
            "v34-graph-named-views",
            "v35-meeting-calendar-proof",
            "v36-graph-inbox-seed",
            "v37-graph-name-review",
            "v39-meeting-summaries",
            "v41-semantic-index",
            "v43-learned-sources",
            "v44-agent-memory",
            "v46-meeting-speakers",
            "v47-ask-steps",
            "v49-mcp-servers",
            "v50-item-titles",
            "v51-ask-cards",
            "v52-meeting-marks",
            "v53-writing-signs",
        ]
        for pass in 1...2 {
            let store = fixture.store()
            try await store.open()
            #expect(try await store.migrationIdentifiers().suffix(expectedMigrations.count) == expectedMigrations)
            #expect(try await store.search(.note, query: "peregrine") == [note])
            #expect(try await store.noteVersionID(id: note) == version)
            #expect(try await store.attachmentData(name: name)?.data == bytes)
            #expect(try await store.readSamples(recordingID: recording) == samples)
            #expect(try await store.trashRows().map(\.id) == [other])
            if pass == 1 {
                try await store.withWrite { db in
                    try db.execute(sql: "INSERT INTO source VALUES ('s','markdown','Imported','2026','complete')")
                    try db.execute(sql: "INSERT INTO source_item VALUES ('s',?,'entry',1)", arguments: [note])
                    try db.execute(sql: "INSERT INTO source_version VALUES (?,?,X'01')", arguments: [version, note])
                    try db.execute(
                        sql: "INSERT INTO source_occurrence VALUES (?,0,0,9,'wiki','future',NULL,NULL)",
                        arguments: [version]
                    )
                    try db.execute(
                        sql: "INSERT INTO source_asset VALUES ('a','s','asset','inbox/a.base','base',1,'sha',X'02')")
                    try db.execute(
                        sql: "INSERT INTO vault_recovery_confirmation VALUES (1,zeroblob(32),zeroblob(32))")
                    for phase in ["current", "pending"] {
                        try db.execute(
                            sql: "INSERT INTO export_receipt VALUES ('e',?,'vault',X'01',X'02',X'03')",
                            arguments: [phase])
                    }
                }
            } else {
                let counts = try await store.withDatabase { db in
                    try Int.fetchAll(
                        db,
                        sql: """
                            SELECT count(*) FROM source_occurrence
                            WHERE pending_note_id = 'future' AND target_note_id IS NULL
                            UNION ALL SELECT count(*) FROM source_asset WHERE original_relative_name = 'inbox/a.base'
                            UNION ALL SELECT count(*) FROM vault_recovery_confirmation
                            UNION ALL SELECT count(*) FROM export_receipt
                            """)
                }
                #expect(counts == [1, 1, 1, 2])
                _ = try await store.undoChangeSet(id: change, at: Date())
                #expect(try await store.trashRows().isEmpty)
            }
            await store.close()
        }
    }
}
