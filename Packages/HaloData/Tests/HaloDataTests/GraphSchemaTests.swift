import Foundation
import GRDB
import HaloCore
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
            "v53-writing-signs",
            "v54-graph-attendance",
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

    /// A library someone used comes forward from any earlier schema with its notes, history, files, search, Trash and
    /// people, opens twice, and the graph then works on it (add-knowledge-graph 2.1).
    @Test(arguments: [
        "v5-personalization", "v12-trash", "v22-note-retrieval-revisions", "v37-graph-name-review",
        "v46-meeting-speakers", "v47-ask-steps", "v53-writing-signs",
    ])
    func aUsedLibraryUpgradesToAttendance(_ target: String) async throws {
        let f = StoreFixture()
        defer { f.remove() }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let plan = try LocalStore.migrationPlan().migrations
        let hasNotes = target != "v5-personalization"
        let hasPeople = !["v5-personalization", "v12-trash", "v22-note-retrieval-revisions"].contains(target)
        let old = LocalStore(root: f.root, keys: f.keys, migrationTarget: target)
        try await old.open()
        #expect(try await old.migrationIdentifiers().last == target)
        let dictation = try await old.insertDictation(
            rawText: "donor sentinel", cleanedText: "Donor sentinel.", bundleID: "com.apple.Notes", createdAt: start)
        var note = ""
        var trashed = ""
        var edited = ""
        var person: GraphOwnerIdentity?
        if hasNotes {
            await old.setNoteIndexer(FakeNoteIndexer())
            _ = try await old.createNote(title: "Rail", body: "", at: start)
            note = try await old.createNote(title: "Plan", body: "See [[Rail]]", at: start)
            edited = try await old.commitNote(
                id: note, title: "Plan", body: "See [[Rail]]. Jon Reed met Cameron Park. ![[chart.png]]",
                author: .owner,
                at: start + 60)
            try await old.addAttachment(
                noteID: note, name: "chart.png", contentType: "image/png", data: Data([0x89, 0x50, 0x4E, 0x47]),
                taint: .firstParty, at: start)
            trashed = try await old.createNote(title: "Old", body: "Quillfeather", at: start)
            _ = try await old.trashNote(id: trashed, at: start)
        }
        if hasPeople {
            let owner = try await old.createGraphIdentity(kind: .person, displayName: "Jon Reed", at: start).identity
            person = owner
            // A mention as v23 to v53 wrote it, with its proof.
            let version = try #require(try await old.noteVersionID(id: note))
            try await old.withWrite { [note] db in
                try Self.mention(db, of: owner.id, note: note, version: version, at: 14..<22)
            }
        }
        await old.close()

        for _ in 0..<2 {
            let store = f.store()
            try await store.open()
            #expect(try await store.migrationIdentifiers() == plan)
            #expect(try await store.dictationRawText(id: dictation) == "donor sentinel")
            #expect(
                try await store.withDatabase { db in try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty })
            #expect(
                try await store.withDatabase { db in try String.fetchOne(db, sql: "PRAGMA integrity_check") } == "ok")
            await store.close()
        }

        let store = f.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        if hasNotes {
            #expect(try await store.attachmentData(name: "chart.png")?.data.count == 4)
            #expect(try await store.outgoingLinks(noteID: note).map(\.targetText).contains("Rail"))
            let hits = try await store.withDatabase { db in
                try String.fetchAll(
                    db,
                    sql:
                        "SELECT n.id FROM note_fts JOIN note n ON n.rowid=note_fts.rowid WHERE note_fts MATCH 'cameron'"
                )
            }
            #expect(hits == [note])
            _ = try await store.restoreNote(id: trashed, at: start + 120)
        }
        let scope = GraphEvidenceScope(notes: .all, meetings: .all, relationScopes: ["owner"], ownerIdentities: true)
        if person == nil {
            person = try await store.createGraphIdentity(kind: .person, displayName: "Jon Reed", at: start).identity
        }
        let jon = try #require(person)
        let cameron = try await store.createGraphIdentity(kind: .person, displayName: "Cameron Park", at: start)
            .identity
        func settle() async throws {
            while try await store.advanceGraphBackfill(
                noteIndexer: GraphWordIndexer(), meetingIndexer: GraphWordIndexer(), mayProceed: { true }) != .idle
            {}
        }
        try await settle()
        guard hasNotes else { return await store.close() }
        // The old mention is found again, not written again, and it is counted and paired now.
        let query = GraphNeighborQuery(nodeID: jon.id, scope: scope, time: .during(nil), includeMentions: true)
        #expect(try await store.graphNeighbors(query).neighbors.map(\.source.id) == [NoteGraph.noteKey(note)])
        let rows = try await store.withDatabase { db in
            try [
                "mention", "cooccur_event", "activity_day", "graph_activity_dirty", "graph_event_series",
                "graph_claim_work",
            ].map { try Int.fetchOne(db, sql: "SELECT count(*) FROM \($0)") ?? -1 }
        }
        #expect(rows == [2, 1, 2, 0, 0, 0])
        #expect(try await store.ownerGraphIdentity(id: cameron.id) == cameron)
        // Undo of the edit made before the upgrade.
        _ = try await store.undoChangeSet(id: edited, at: start + 180)
        try await settle()
        let body = try await store.withDatabase { [note] db in
            try String.fetchOne(db, sql: "SELECT body FROM note WHERE id=?", arguments: [note])
        }
        #expect(body == "See [[Rail]]")
        await store.close()
    }

    private static func mention(
        _ db: Database, of node: String, note: String, version: String, at range: Range<Int>
    ) throws {
        let entity = String(node.dropFirst("entity:".count))
        let stamp = try String.fetchOne(db, sql: "SELECT created_at FROM note_version WHERE id=?", arguments: [version])
        let hash = GraphMentionRoster.quoteHash("Jon Reed")
        try db.execute(
            sql: """
                INSERT INTO graph_membership(id,kind,source_id,revision,start_utf16,end_utf16,observed_at,taint)
                VALUES ('old-member','note',?,?,?,?,?,'first-party')
                """, arguments: [note, version, range.lowerBound, range.upperBound, stamp])
        try db.execute(
            literal: """
                INSERT INTO graph_lineage VALUES ('old-lineage','old-member',0);
                INSERT INTO graph_dependency SELECT 'old-lineage',l.primary_member FROM entity e
                  JOIN graph_lineage l ON l.id=e.lineage_id WHERE e.id=\(entity);
                INSERT INTO mention VALUES ('old-mention','old-lineage','old-member','note','first-party',\(entity),1);
                INSERT INTO edge(id,src_key,dst_key,type,layer,recorded_at,status,author)
                  VALUES ('old-edge',\(NoteGraph.noteKey(note)),\(node),'MENTIONS','B',\(stamp),'accepted','system');
                INSERT INTO edge_evidence(id,edge_id,episode_kind,episode_id,chunk_id,span_start,span_end,observed_at,
                  quote_hash,taint) VALUES ('old-proof','old-edge','note',\(note),\(version),\(range.lowerBound),
                  \(range.upperBound),\(stamp),\(hash),'first-party');
                INSERT INTO graph_edge_lineage VALUES ('old-proof','old-lineage');
                """)
    }

    /// What the tables refuse on their own.
    @Test func attendanceRowsAreChecked() async throws {
        let f = StoreFixture()
        defer { f.remove() }
        let store = f.store()
        try await store.open()
        try await store.withWrite { db in
            func edge(_ id: String, _ type: String, _ basis: String?) throws {
                try db.execute(
                    sql: """
                        INSERT INTO edge(id,src_key,dst_key,type,layer,recorded_at,status,author,basis)
                        VALUES (?,'a','b',?,'A','2026','accepted','system',?)
                        """, arguments: [id, type, basis])
            }
            try edge("invited", "ATTENDED", "invited")
            try edge("present", "ATTENDED", "present")
            try edge("other", "OCCURRENCE_OF", nil)
            for (type, basis) in [("ATTENDED", nil), ("ATTENDED", "came"), ("OCCURRENCE_OF", "invited")] {
                #expect(throws: DatabaseError.self, "\(type)") { try edge("bad", type, basis) }
            }
            try db.execute(
                sql: """
                    INSERT INTO graph_membership(id,kind,source_id,revision,scope,occurrence,observed_at,taint)
                    VALUES ('m','calendar','s','g','calendar','series','2026','mixed');
                    INSERT INTO graph_lineage VALUES ('l','m',0);
                    INSERT INTO graph_node(key,kind,created_at) VALUES ('entity:e','event','2026'),('entity:f','event','2026');
                    INSERT INTO entity VALUES ('e','entity:e','event','Planning','l'),('f','entity:f','event','Planning','l');
                    INSERT INTO graph_event_series VALUES ('s','account','calendar','item','e');
                    INSERT INTO graph_activity_dirty(node_key) VALUES ('entity:e');
                    """)
            // One Event per series, and one series per Event.
            for (id, item, entity) in [("t", "item", "f"), ("t", "other", "e"), ("t", "", "f")] {
                #expect(throws: DatabaseError.self) {
                    try db.execute(
                        sql: "INSERT INTO graph_event_series VALUES (?,'account','calendar',?,?)",
                        arguments: [id, item, entity])
                }
            }
            try db.execute(sql: "INSERT INTO graph_event_series VALUES ('t','other','calendar','item','f')")
            // The series and the queue go with the Event.
            try db.execute(sql: "DELETE FROM entity WHERE id='e'")
            try db.execute(sql: "DELETE FROM graph_node WHERE key='entity:e'")
            #expect(try String.fetchAll(db, sql: "SELECT id FROM graph_event_series") == ["t"])
            #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM graph_activity_dirty") == 0)
            #expect(throws: DatabaseError.self) {
                try db.execute(sql: "INSERT INTO graph_claim_work(meeting_id) VALUES ('nobody')")
            }
        }
    }
}
