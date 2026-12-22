import CryptoKit
import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite(.timeLimit(.minutes(1))) struct GraphEvidenceTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let all = GraphEvidenceScope(notes: .all, meetings: .all)

    @Test func retainedEvidenceKeepsItsOriginalSpanAndStopsAtTheDirectSuccessor() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let note = try await store.createNote(title: "Plan", body: "🚀 Rail", at: start)
        let original = try await noteVersion(store, note: note)
        let change = start.addingTimeInterval(60)
        try await store.commitNote(id: note, title: "Revised", body: "Rail 🚀", author: .owner, at: change)
        let current = try await noteVersion(store, note: note)
        try await store.withWrite { db in
            try Self.member(db, id: "before", note: note, version: original, range: 3..<7)
            try Self.member(db, id: "after", note: note, version: current, range: 0..<4)
            try Self.evidence(db, id: "before", primary: "before", span: 3..<7, text: "Rail")
            try Self.evidence(db, id: "after", primary: "after", span: 0..<4, text: "Rail")
        }

        let before = try #require(
            try await store.graphEvidence(id: "before", scope: all, time: .asOf(change.addingTimeInterval(-0.001))))
        #expect(before.source == .note(id: note, version: original, range: 3..<7))
        #expect(before.time == .interval(start: start, end: change))
        let cited = try await store.observeGraphCitedSource(
            id: "before", scope: all, time: .asOf(change.addingTimeInterval(-0.001)))
        var source = cited.makeAsyncIterator()
        let value = try #require(try await source.next() ?? nil)
        #expect(value.location == before)
        #expect(value.title == "Plan")
        #expect(value.date == start)
        #expect(value.text == "🚀 Rail")
        #expect(value.range == 3..<7)
        #expect(try await store.graphEvidence(id: "before", scope: all, time: .asOf(change)) == nil)
        #expect(
            try await store.graphEvidence(id: "before", scope: all, time: .during(.init(start: change, duration: 30)))
                == nil)
        let after = try #require(try await store.graphEvidence(id: "after", scope: all, time: .asOf(change)))
        #expect(after.source == .note(id: note, version: current, range: 0..<4))
    }

    @Test func lineageRequiresEverySourceAndPreservesTheStrongestLiveTaint() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let note = try await store.createNote(title: "Plan", body: "Rail", at: start)
        let supporting = try await store.createNote(
            title: "Import", body: "Rail", runs: [.init(start: 0, end: 4, label: .thirdParty)], at: start)
        let primary = try await noteVersion(store, note: note)
        let dependency = try await noteVersion(store, note: supporting)
        try await store.withWrite { db in
            try Self.member(db, id: "primary", note: note, version: primary, range: 0..<4)
            try Self.member(db, id: "dependency", note: supporting, version: dependency, range: 0..<4)
            try Self.evidence(
                db, id: "dependent", primary: "primary", span: 0..<4, text: "Rail", scope: "selected")
            try Self.evidence(db, id: "independent", primary: "primary", span: 0..<4, text: "Rail")
            try db.execute(sql: "INSERT INTO graph_dependency VALUES ('dependent','dependency')")
        }

        let selected = GraphEvidenceScope(notes: .all, meetings: .all, relationScopes: ["selected"])
        #expect(try await store.graphEvidence(id: "dependent", scope: all, time: .during(nil)) == nil)
        let onlyNote = GraphEvidenceScope(notes: .only([note]), meetings: .all, relationScopes: ["selected"])
        #expect(try await store.graphEvidence(id: "dependent", scope: onlyNote, time: .during(nil)) == nil)
        #expect(
            try await store.graphEvidence(id: "dependent", scope: selected, time: .during(nil))?.taint == .thirdParty)

        let cited = try await store.observeGraphCitedSource(id: "dependent", scope: selected, time: .asOf(start))
        var source = cited.makeAsyncIterator()
        #expect((try await source.next() ?? nil)?.text == "Rail")
        _ = try await store.trashNote(id: supporting, at: start.addingTimeInterval(60))
        let withdrawn = try #require(try await source.next())
        #expect(withdrawn == nil)
        #expect(try await store.graphEvidence(id: "dependent", scope: selected, time: .asOf(start)) == nil)
        #expect(
            try await store.graphEvidence(id: "independent", scope: selected, time: .asOf(start))?.taint == .firstParty)
        _ = try await store.restoreNote(id: supporting, at: start.addingTimeInterval(120))
        #expect(
            try await store.graphEvidence(id: "dependent", scope: selected, time: .asOf(start))?.taint == .thirdParty)
    }

    @Test func stagedOrMismatchedEvidenceCannotOpenASource() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let note = try await store.createNote(title: "Plan", body: "🚀 Rail", at: start)
        let version = try await noteVersion(store, note: note)
        try await store.withWrite { db in
            try Self.member(db, id: "valid", note: note, version: version, range: 3..<7)
            try Self.member(db, id: "split", note: note, version: version, range: 0..<1)
            try Self.evidence(db, id: "wrong-hash", primary: "valid", span: 3..<7, text: "Sail")
            try Self.evidence(db, id: "wrong-span", primary: "valid", span: 4..<7, text: "ail")
            try Self.evidence(db, id: "split", primary: "split", span: 0..<1, text: "🚀")
            try Self.evidence(db, id: "reserved", primary: "valid", span: 3..<7, text: "Rail", layer: "D")
            try Self.evidence(db, id: "suggested", primary: "valid", span: 3..<7, text: "Rail", status: "suggested")
        }
        for id in ["wrong-hash", "wrong-span", "split", "reserved", "suggested"] {
            #expect(try await store.graphEvidence(id: id, scope: all, time: .during(nil)) == nil)
        }
    }

    @Test func meetingEvidenceUsesFinalBlockTimeAndRejectsAStaleRevision() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let meeting = try await startMeeting(store, at: start, title: "Planning owner＠example.test")
        try await store.setMeetingState(id: meeting, .done)
        try await store.replaceSegments(
            meetingID: meeting, track: .me, with: [.init(startMs: 500, endMs: 750, text: "🚀 Rail")],
            engine: "test", ms: 1)
        let segment = try #require(try await store.meetingSegments(id: meeting).first)
        let revision = try #require(
            try await store.withDatabase { db in
                try Int.fetchOne(db, sql: "SELECT retrieval_revision FROM meeting WHERE id=?", arguments: [meeting])
            })
        try await store.withWrite { db in
            try db.execute(
                sql: """
                    INSERT INTO graph_membership(
                        id,kind,source_id,revision,block_id,start_utf16,end_utf16,observed_at,taint
                    ) VALUES ('turn','meeting',?,?,?,3,7,'2026','mixed')
                    """, arguments: [meeting, String(revision), segment.id])
            try Self.evidence(db, id: "turn", primary: "turn", span: 3..<7, text: "Rail")
        }

        let first = start.addingTimeInterval(0.5)
        let last = start.addingTimeInterval(0.75)
        let anchor = try #require(try await store.graphEvidence(id: "turn", scope: all, time: .asOf(first)))
        #expect(anchor.source == .meeting(id: meeting, revision: revision, block: segment.id, range: 3..<7))
        #expect(anchor.time == .interval(start: first, end: last))
        #expect(anchor.taint == .mixed)
        #expect(try await store.graphEvidence(id: "turn", scope: all, time: .asOf(last)) == nil)

        try await store.withWrite { [all] db in
            try db.inSavepoint {
                try db.execute(sql: "UPDATE meeting SET started_at=NULL WHERE id=?", arguments: [meeting])
                try db.execute(
                    sql: """
                        UPDATE graph_membership SET revision=(
                            SELECT CAST(retrieval_revision AS TEXT) FROM meeting WHERE id=?
                        ) WHERE id='turn'
                        """, arguments: [meeting])
                #expect(try GraphEvidenceReader.location(db, id: "turn", scope: all, time: .during(nil)) == nil)
                return .rollback
            }
        }

        let cited = try await store.observeGraphCitedSource(id: "turn", scope: all, time: .during(nil))
        var source = cited.makeAsyncIterator()
        let value = try #require(try await source.next() ?? nil)
        #expect(value.location == anchor)
        #expect(value.title == nil)
        #expect(value.date == first)
        #expect(value.text == "🚀 Rail")
        #expect(value.range == 3..<7)

        try await store.replaceSegments(
            meetingID: meeting, track: .others, with: [.init(startMs: 0, endMs: 300, text: "New")],
            engine: "test", ms: 1)
        #expect(try await store.graphEvidence(id: "turn", scope: all, time: .during(nil)) == nil)
        let withdrawn = try #require(try await source.next())
        #expect(withdrawn == nil)
        await store.close()
        await #expect(throws: StoreError.notOpen) {
            _ = try await source.next()
        }
    }

    private func noteVersion(_ store: LocalStore, note: String) async throws -> String {
        try #require(try await store.noteVersionID(id: note))
    }

    private static func member(_ db: Database, id: String, note: String, version: String, range: Range<Int>) throws {
        try db.execute(
            sql: """
                INSERT INTO graph_membership(id,kind,source_id,revision,start_utf16,end_utf16,observed_at,taint)
                VALUES (?,'note',?,?,?,?,'2026','first-party')
                """, arguments: [id, note, version, range.lowerBound, range.upperBound])
    }

    /// The kinds a renderer maps: a note's and a meeting's, and the six the graph owns. Layer D has no name to ask for.
    @Test func theGraphOwnsSixKindsAndNoReservedLayer() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        #expect(GraphNeighbor.Layer(rawValue: "D") == nil)
        let kinds = GraphNodeSummary.Kind.allCases.map(\.rawValue)
        #expect(kinds == ["note", "meeting", "person", "organization", "project", "topic", "place", "event"])
        let note = try await store.createNote(title: "Plan", body: "Rail", at: start)
        let version = try await noteVersion(store, note: note)
        try await store.withWrite { db in
            try Self.member(db, id: "member", note: note, version: version, range: 0..<4)
            try db.execute(sql: "INSERT INTO graph_lineage VALUES ('lineage','member',0)")
            for kind in kinds {
                try db.execute(
                    sql: "INSERT INTO graph_node(key,kind,created_at) VALUES ('entity:'||?1,?1,'2026')",
                    arguments: [kind])
                let insert = "INSERT INTO entity VALUES (?1,'entity:'||?1,?1,'Name','lineage')"
                if ["note", "meeting"].contains(kind) {
                    #expect(throws: DatabaseError.self) { try db.execute(sql: insert, arguments: [kind]) }
                } else {
                    try db.execute(sql: insert, arguments: [kind])
                }
            }
        }
    }

    private static func evidence(
        _ db: Database, id: String, primary: String, span: Range<Int>, text: String,
        scope: String? = nil, layer: String = "B", status: String = "accepted"
    ) throws {
        try db.execute(sql: "INSERT INTO graph_lineage VALUES (?,?,1)", arguments: [id, primary])
        try db.execute(
            sql: """
                INSERT INTO edge(id,src_key,dst_key,type,layer,recorded_at,status,author,scope_key)
                VALUES (?,'entity:a','entity:b','MENTIONS',?,'2026',?,'system',?)
                """, arguments: [id, layer, status, scope])
        let hash = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        try db.execute(
            sql: """
                INSERT INTO edge_evidence(id,edge_id,episode_kind,episode_id,span_start,span_end,observed_at,quote_hash,taint)
                VALUES (?,?,'fixture',?,?,?,'2026',?,'first-party')
                """, arguments: [id, id, primary, span.lowerBound, span.upperBound, hash])
        try db.execute(sql: "INSERT INTO graph_edge_lineage VALUES (?,?)", arguments: [id, id])
    }
}
