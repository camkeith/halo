import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct GraphSchemaTests {
    @Test(arguments: [true, false])
    func upgradePreservesAuthoredLinks(ask: Bool) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(
            root: fixture.root, keys: fixture.keys,
            migrationTarget: ask ? "v22-note-retrieval-revisions" : nil, includesAsk: ask)
        try await old.open()
        if !ask {
            #expect(try await old.migrationIdentifiers().last == "v16-meeting-redaction")
        }
        await old.setNoteIndexer(FakeNoteIndexer())
        let note = try await old.createNote(title: "Keeper", body: "Halo", at: Date())
        let version = try #require(try await old.noteVersionID(id: note))
        try await old.withWrite { db in
            #expect(try !db.tableExists("entity"))
            try db.execute(
                sql: """
                    INSERT INTO edge(id,src_key,dst_key,type,layer,recorded_at,status,author)
                    VALUES ('link',?,'ghost:target','LINKS_TO','A','2026','accepted','owner')
                    """, arguments: [note])
            try db.execute(
                sql: """
                    INSERT INTO edge_evidence(id,edge_id,episode_kind,episode_id,observed_at,taint)
                    VALUES ('ev','link','note',?,'2026','first-party')
                    """, arguments: [note])
        }
        await old.close()
        let expectedMigrations = [
            "v23-knowledge-graph", "v24-retrieval-projection", "v25-ask-retrieval-lineage",
            "v26-graph-note-work", "v27-graph-meeting-work", "v28-dictation-publication", "v29-graph-alias",
            "v30-calendar-graph-grant", "v31-graph-meeting-roots",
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
        for pass in 0...2 {
            let store = fixture.store()
            try await store.open()
            let applied = try await store.migrationIdentifiers()
            #expect(applied.suffix(expectedMigrations.count) == expectedMigrations)
            try await store.withWrite { db in
                let link = "SELECT dst_key FROM edge JOIN edge_evidence ON edge.id=edge_id WHERE edge_evidence.id='ev'"
                #expect(try String.fetchOne(db, sql: link) == "ghost:target")
                if pass == 0 {
                    #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM entity") == 0)
                    let insert = """
                        INSERT INTO graph_membership(id,kind,source_id,revision,start_utf16,end_utf16,observed_at,taint)
                        VALUES ('m','note',?,?,0,4,'2026','first-party')
                        """
                    #expect(throws: DatabaseError.self) {
                        try db.execute(sql: insert, arguments: ["wrong", version])
                    }
                    try db.execute(sql: insert, arguments: [note, version])
                    try db.execute(
                        sql: """
                            INSERT INTO graph_lineage VALUES ('l','m',1);
                            INSERT INTO graph_node(key,kind,created_at) VALUES ('entity:p','person','2026');
                            INSERT INTO entity VALUES ('p','entity:p','person','Pat','l');
                            INSERT INTO graph_membership(id,kind,source_id,revision,scope,occurrence,observed_at,taint)
                            VALUES ('cal','calendar','series','1','account/calendar','instant','2026','mixed');
                            INSERT INTO graph_dependency VALUES ('l','cal');
                            """)
                    #expect(throws: DatabaseError.self) {
                        try db.execute(sql: "DELETE FROM graph_membership WHERE id='cal'")
                    }
                    #expect(throws: DatabaseError.self) {
                        try db.execute(sql: "UPDATE entity SET kind='topic'")
                    }
                    let email = """
                        INSERT INTO entity_email VALUES ('e','p','a@example.org','a@example.org','l',?,?,?,?,?)
                        """
                    #expect(throws: DatabaseError.self) {
                        try db.execute(sql: email, arguments: ["m", "note", "first-party", 1, "owner"])
                    }
                    #expect(throws: DatabaseError.self) {
                        try db.execute(sql: email, arguments: ["cal", "calendar", "mixed", 0, "none"])
                    }
                    try db.execute(sql: email, arguments: ["m", "note", "first-party", 0, "none"])
                }
                #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM graph_work") == 0)
                #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM entity_email") == 1)
                #expect(try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty)
            }
            await store.close()
        }
    }
}
