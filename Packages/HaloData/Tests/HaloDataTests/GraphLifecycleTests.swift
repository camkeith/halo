import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct GraphLifecycleTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func removeHistoryOnlyRetiresCitationsThatDependOnTheLostVersion() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let edit = start.addingTimeInterval(60)
        let note = try await store.createNote(title: "Plan", body: "Rail", at: start)
        let old = try #require(try await store.noteVersionID(id: note))
        try await store.commitNote(id: note, title: "Plan", body: "Road", author: .owner, at: edit)
        let current = try #require(try await store.noteVersionID(id: note))
        try await store.withWrite { db in
            try Self.noteMember(db, member: "old", note: note, version: old)
            try Self.noteMember(db, member: "current", note: note, version: current)
            try Self.edge(db, id: "relation")
            try Self.evidence(db, id: "primary-loss", edge: "relation", primary: "old")
            try Self.evidence(db, id: "secondary-loss", edge: "relation", primary: "current")
            try Self.evidence(db, id: "independent", edge: "relation", primary: "current")
            try db.execute(
                sql: """
                    INSERT INTO graph_dependency VALUES ('secondary-loss','old');
                    INSERT INTO change_set VALUES (
                      'relation-edit',10000,'2026','owner',NULL,'graph.edge','[]','available','9999-01-01'
                    );
                    INSERT INTO change_field VALUES (
                      'relation-field','relation-edit','graph','relation','evidence',NULL,NULL,'Rail','Road'
                    );
                    UPDATE edge SET layer='E',change_set_id='relation-edit' WHERE id='relation';
                    """)
        }
        try await store.removeNoteHistory(id: note)
        #expect(try await store.noteBody(id: note) == "Road")
        try await store.withDatabase { db throws in
            #expect(try String.fetchAll(db, sql: "SELECT id FROM edge_evidence") == ["independent"])
            #expect(try String.fetchAll(db, sql: "SELECT id FROM graph_lineage") == ["independent"])
            #expect(try String.fetchAll(db, sql: "SELECT id FROM graph_membership") == ["current"])
            #expect(try String.fetchAll(db, sql: "SELECT id FROM edge") == ["relation"])
            #expect(
                try String.fetchOne(db, sql: "SELECT undo_state FROM change_set WHERE id='relation-edit'")
                    == "tombstone")
            #expect(
                try Int.fetchOne(db, sql: "SELECT count(*) FROM change_field WHERE change_set_id='relation-edit'")
                    == 0)
            #expect(try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty)
        }
        try await store.deleteNoteNow(id: note)
        try await store.withDatabase { db throws in
            #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM graph_membership") == 0)
            #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM edge") == 0)
        }
    }

    @Test func aLaterPurgeFailureRollsBackGraphRetirement() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let note = try await store.createNote(title: "Plan", body: "Rail", at: start)
        let version = try #require(try await store.noteVersionID(id: note))
        try await store.withWrite { db in
            try Self.noteMember(db, member: "note", note: note, version: version)
            try Self.edge(db, id: "relation")
            try Self.evidence(db, id: "citation", edge: "relation", primary: "note")
        }
        await store.registerDerivedData(RejectPurge())
        await #expect(throws: StoreError.invalidJournal) {
            try await store.deleteNoteNow(id: note)
        }
        #expect(try await store.noteBody(id: note) == "Rail")
        #expect(try await evidenceIDs(store) == ["citation"])
    }

    private struct RejectPurge: DerivedDataHandler {
        let kind = "graph-lifecycle-test"

        func apply(event: DerivedDataEvent, noteID: String, db: Database) throws {
            throw StoreError.invalidJournal
        }
    }

    @Test(arguments: [false, true])
    func thinningRetiresBothHorizonAndCapVictims(cap: Bool) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let note = try await store.createNote(title: "Plan", body: "Rail", at: start)
        let old = try #require(try await store.noteVersionID(id: note))
        try await store.commitNote(
            id: note, title: "Plan", body: "Road", author: .owner, at: start.addingTimeInterval(60))
        let current = try #require(try await store.noteVersionID(id: note))
        try await store.withWrite { db in
            try Self.noteMember(db, member: "candidate", note: note, version: old)
            try Self.noteMember(db, member: "current", note: note, version: current)
            try Self.edge(db, id: "relation")
            try Self.evidence(db, id: "candidate", edge: "relation", primary: "candidate")
            try Self.evidence(db, id: "current", edge: "relation", primary: "current")
            try db.execute(
                sql: "INSERT INTO graph_work(kind,source_id,revision,generation) VALUES ('note',?,?,1)",
                arguments: [note, old])
        }
        let sweep = start.addingTimeInterval(cap ? 600 : 2 * 86_400)
        _ = try await store.thinHistory(at: sweep, capBytes: cap ? 0 : nil)
        try await store.withDatabase { db throws in
            #expect(try String.fetchAll(db, sql: "SELECT id FROM graph_membership") == ["current"])
            #expect(try String.fetchAll(db, sql: "SELECT id FROM edge_evidence") == ["current"])
            #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM graph_work") == 0)
            #expect(try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty)
        }
    }

    @Test func deletingAnEntityBasisTombstonesItsJournalAndKeepsUnrelatedEntities() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let lost = try await store.createNote(title: "Lost", body: "Rail", at: start)
        let keep = try await store.createNote(title: "Keep", body: "Road", at: start)
        let lostVersion = try #require(try await store.noteVersionID(id: lost))
        let keepVersion = try #require(try await store.noteVersionID(id: keep))
        let sentinel = "removedonly-\(UUID().uuidString)"
        try await store.withWrite { db in
            try Self.noteMember(db, member: "lost", note: lost, version: lostVersion)
            try Self.noteMember(db, member: "retained", note: keep, version: keepVersion)
            try db.execute(
                sql: """
                    INSERT INTO graph_lineage VALUES ('loss','lost',1),('keep','retained',1),('alias','retained',1);
                    INSERT INTO graph_node(key,kind,created_at)
                      VALUES ('entity:lost','person','2026'),('entity:keep','person','2026');
                    INSERT INTO entity VALUES
                      ('lost','entity:lost','person',?1,'loss'),('keep','entity:keep','person','Other','keep');
                    INSERT INTO entity_alias VALUES ('alias','lost','alias',?1,?1,'local',1,'alias');
                    INSERT INTO change_set VALUES (
                      'edit',10000,'2026','owner',NULL,'graph.merge',?1,'available','9999-01-01'
                    );
                    INSERT INTO change_field VALUES ('value','edit','graph','lost','name',NULL,NULL,?1,?1);
                    INSERT INTO graph_identity_revision VALUES ('edit',0,'merge','keep','lost',NULL,'keep');
                    """, arguments: [sentinel, sentinel, sentinel, sentinel])
            try Self.edge(db, id: "unrelated", from: "entity:keep")
            try Self.evidence(db, id: "independent", edge: "unrelated", primary: "retained")
            try Self.edge(db, id: "lost-endpoint", from: "entity:lost")
            try Self.evidence(db, id: "extra", edge: "lost-endpoint", primary: "retained")
        }
        try await store.deleteNoteNow(id: lost)
        try await store.withDatabase { db throws in
            #expect(try String.fetchAll(db, sql: "SELECT id FROM entity") == ["keep"])
            #expect(try String.fetchAll(db, sql: "SELECT id FROM edge") == ["unrelated"])
            #expect(
                try String.fetchAll(db, sql: "SELECT id FROM graph_lineage ORDER BY id") == ["independent", "keep"])
            #expect(try String.fetchOne(db, sql: "SELECT undo_state FROM change_set WHERE id='edit'") == "tombstone")
            #expect(try String.fetchOne(db, sql: "SELECT message_refs FROM change_set WHERE id='edit'") == "[]")
            #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM change_field WHERE change_set_id='edit'") == 0)
            #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM graph_identity_revision") == 0)
            #expect(try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty)
        }
        #expect(!contains(Data(sentinel.utf8), in: try await decryptedPages(store)))
    }

    @Test func forgettingAVaultSourceRetiresGraphEvidenceFromItsLaterEdits() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        try await store.beginVaultImport(sourceID: "vault", at: start)
        try await store.importVaultNote(
            VaultImportNote(
                sourceID: "vault", entryID: "plan", noteID: "imported", title: "Plan", body: "Rail",
                folders: [], clipping: false, occurrences: []), at: start)
        try await store.finishVaultImport(sourceID: "vault")
        let original = try #require(try await store.noteVersionID(id: "imported"))
        try await store.commitNote(
            id: "imported", title: "Plan", body: "Road", author: .owner, at: start.addingTimeInterval(60))
        let edit = try #require(try await store.noteVersionID(id: "imported"))
        let native = try await store.createNote(title: "Native", body: "Road", at: start)
        let retained = try #require(try await store.noteVersionID(id: native))
        try await store.withWrite { db in
            try Self.edge(db, id: "relation")
            for (id, note, revision) in [
                ("original", "imported", original), ("later", "imported", edit), ("native", native, retained),
            ] {
                try Self.noteMember(db, member: id, note: note, version: revision)
                try Self.evidence(db, id: id, edge: "relation", primary: id)
            }
        }
        let preview = try #require(try await store.vaultForgetPreview(sourceID: "vault"))
        #expect(
            try await store.forgetVaultSource(confirming: preview)
                == .forgotten(noteIDs: ["imported"], cleanupPending: false))
        #expect(try await evidenceIDs(store) == ["native"])
        #expect(try await store.noteBody(id: "imported") == nil)
        #expect(try await store.noteBody(id: native) == "Road")
    }

    @Test func transcriptReplacementAndRedactionLeaveUnrelatedSupportUntilPurge() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let meeting = try await finishedMeeting(store, at: start)
        let first = MeetingSegmentDraft(startMs: 0, endMs: 250, text: "Me")
        let overlap = MeetingSegmentDraft(startMs: 0, endMs: 200, text: "Overlap")
        let later = MeetingSegmentDraft(startMs: 500, endMs: 800, text: "Other")
        try await store.replaceSegments(meetingID: meeting, track: .me, with: [first], engine: "test", ms: 1)
        try await store.replaceSegments(
            meetingID: meeting, track: .others, with: [overlap, later], engine: "test", ms: 1)
        let segments = try await store.meetingSegments(id: meeting)
        let ids = Dictionary(uniqueKeysWithValues: segments.map { ($0.text, $0.id) })
        let ownBlock = try #require(ids["Me"])
        let overlapBlock = try #require(ids["Overlap"])
        let otherBlock = try #require(ids["Other"])
        try await store.withWrite { db in
            try Self.edge(db, id: "relation")
            for (member, block) in [("me", ownBlock), ("overlap", overlapBlock), ("other", otherBlock)] {
                try Self.meetingMember(db, member: member, meeting: meeting, block: block)
                try Self.evidence(db, id: member, edge: "relation", primary: member)
            }
        }
        try await store.replaceSegments(meetingID: meeting, track: .me, with: [first], engine: "test", ms: 2)
        #expect(try await evidenceIDs(store) == ["me", "other", "overlap"])
        let revised = MeetingSegmentDraft(startMs: 0, endMs: 250, text: "Revised")
        try await store.replaceSegments(meetingID: meeting, track: .me, with: [revised], engine: "test", ms: 2)
        #expect(try await evidenceIDs(store) == ["other", "overlap"])
        let replacement = try #require(try await store.meetingSegments(id: meeting).first { $0.text == "Revised" })
        try await store.redactMeetingSegment(meetingID: meeting, segmentID: replacement.id)
        #expect(try await evidenceIDs(store) == ["other"])
        try await store.deleteMeetingNow(id: meeting)
        #expect(try await evidenceIDs(store).isEmpty)
        try await store.withDatabase { db throws in
            #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM graph_membership") == 0)
            #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM edge") == 0)
            #expect(try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty)
        }
    }

    private func evidenceIDs(_ store: LocalStore) async throws -> [String] {
        try await store.withDatabase { db throws in
            try String.fetchAll(db, sql: "SELECT id FROM edge_evidence ORDER BY id")
        }
    }

    private static func noteMember(_ db: Database, member: String, note: String, version: String) throws {
        try db.execute(
            sql: """
                INSERT INTO graph_membership(id,kind,source_id,revision,start_utf16,end_utf16,observed_at,taint)
                VALUES (?,'note',?,?,0,4,'2026','first-party')
                """, arguments: [member, note, version])
    }

    private static func meetingMember(_ db: Database, member: String, meeting: String, block: String) throws {
        try db.execute(
            sql: """
                INSERT INTO graph_membership(
                    id,kind,source_id,revision,block_id,start_utf16,end_utf16,observed_at,taint)
                SELECT ?,'meeting',id,CAST(retrieval_revision AS TEXT),?,0,2,'2026','mixed' FROM meeting WHERE id=?
                """, arguments: [member, block, meeting])
    }

    private static func edge(_ db: Database, id: String, from: String = "entity:a") throws {
        try db.execute(
            sql: """
                INSERT INTO edge(id,src_key,dst_key,type,layer,recorded_at,status,author)
                VALUES (?,?,'entity:b','MENTIONS','B','2026','accepted','system')
                """, arguments: [id, from])
    }

    private static func evidence(_ db: Database, id: String, edge: String, primary: String) throws {
        try db.execute(sql: "INSERT INTO graph_lineage VALUES (?,?,1)", arguments: [id, primary])
        try db.execute(
            sql: """
                INSERT INTO edge_evidence(id,edge_id,episode_kind,episode_id,observed_at,taint)
                VALUES (?,?,'fixture',?,'2026','first-party')
                """, arguments: [id, edge, primary])
        try db.execute(sql: "INSERT INTO graph_edge_lineage VALUES (?,?)", arguments: [id, id])
    }
}
