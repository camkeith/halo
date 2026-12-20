import CryptoKit
import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct GraphNeighborTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let scope = GraphEvidenceScope(notes: .all, meetings: .all)

    @Test func authoredLinksUseTheirExactVersionAndHideOtherEndpoints() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let target = try await store.createNote(title: "Plan", body: "Rail", at: start)
        let source = try await store.createNote(title: "Journal", body: "See [[Plan]]", at: start)
        let targetKey = NoteGraph.noteKey(target)
        let sourceKey = NoteGraph.noteKey(source)
        let original = try #require(try await store.noteVersionID(id: source))
        let edit = start.addingTimeInterval(60)
        try await store.commitNote(id: source, title: "Journal", body: "No link", author: .owner, at: edit)
        let query = GraphNeighborQuery(nodeID: sourceKey, scope: scope, time: .asOf(edit.addingTimeInterval(-0.001)))
        let page = try await store.graphNeighbors(query)
        let link = try #require(page.neighbors.first)
        #expect(page.neighbors.count == 1 && page.next == nil)
        #expect(link.source.id == sourceKey && link.target.id == targetKey)
        #expect(link.predicate == .linksTo && link.layer == .authored)
        #expect(
            try await store.graphEvidence(id: link.evidenceID, scope: scope, time: query.time)?.source
                == .note(id: source, version: original, range: 4..<12))
        let cutoff = GraphNeighborQuery(nodeID: sourceKey, scope: scope, time: .asOf(edit))
        #expect(try await store.graphNeighbors(cutoff).neighbors.isEmpty)
        let limited = GraphEvidenceScope(notes: .only([source]), meetings: .all)
        #expect(
            try await store.graphNeighbors(.init(nodeID: sourceKey, scope: limited, time: query.time)).neighbors.isEmpty
        )
        _ = try await store.trashNote(id: target, at: edit)
        #expect(try await store.graphNeighbors(query).neighbors.isEmpty)
    }

    @Test func resolvingAGhostCannotRewriteAnEarlierSnapshot() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let source = try await store.createNote(title: "Journal", body: "See [[Later]]", at: start)
        let sourceKey = NoteGraph.noteKey(source)
        let resolved = start.addingTimeInterval(60)
        let target = try await store.createNote(title: "Later", body: "Rail", at: resolved)
        let all = GraphNeighborQuery(nodeID: sourceKey, scope: scope, time: .during(nil))
        #expect(try await store.graphNeighbors(all).neighbors.map(\.target.id) == [NoteGraph.noteKey(target)])
        let earlier = GraphNeighborQuery(nodeID: sourceKey, scope: scope, time: .asOf(resolved))
        #expect(try await store.graphNeighbors(earlier).neighbors.isEmpty)
        let edit = resolved.addingTimeInterval(60)
        try await store.commitNote(id: source, title: "Journal", body: "Now see [[Later]]", author: .owner, at: edit)
        let current = GraphNeighborQuery(nodeID: sourceKey, scope: scope, time: .asOf(edit))
        #expect(try await store.graphNeighbors(current).neighbors.map(\.target.id) == [NoteGraph.noteKey(target)])
    }

    @Test func paginationResumesWithinAnEdgeAndBindsTheExactQueryAndGeneration() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let note = try await store.createNote(title: "Plan", body: "Rail", at: start)
        let excluded = try await store.createNote(title: "Other", body: "Rail", at: start)
        let version = try #require(try await store.noteVersionID(id: note))
        let excludedVersion = try #require(try await store.noteVersionID(id: excluded))
        try await store.withWrite { db in
            try Self.entity(db, id: "visible", name: "Pat", note: note, version: version, at: start)
            try Self.entity(db, id: "address", name: "private＠example.org", note: note, version: version, at: start)
            try Self.entity(db, id: "hidden", name: "Hidden", note: excluded, version: excludedVersion, at: start)
            let source = NoteGraph.noteKey(note)
            try Self.edge(db, id: "a", source: source, target: "entity:visible")
            try Self.edge(db, id: "b", source: "entity:address", target: source)
            try Self.edge(db, id: "c", source: source, target: "entity:hidden")
            try Self.edge(db, id: "d", source: source, target: source)
            try Self.edge(db, id: "e", source: source, target: "entity:visible", layer: "B")
            try db.execute(
                sql: "UPDATE edge SET type='PROPERTY:secret@example.org',layer='E' WHERE id='b'")
            try db.execute(sql: "UPDATE edge SET type='MENTIONS' WHERE id='e'")
            for index in 10..<24 {
                try Self.evidence(db, id: "proof-\(index)", edge: "a", primary: "hidden")
            }
            try Self.evidence(db, id: "proof-24", edge: "a", primary: "visible")
            try Self.evidence(db, id: "proof-25", edge: "a", primary: "visible")
            for edge in ["b", "c", "d", "e"] {
                try Self.evidence(db, id: "evidence-\(edge)", edge: edge, primary: "visible")
            }
        }
        let limited = GraphEvidenceScope(notes: .only([note]), meetings: .all)
        let query = GraphNeighborQuery(nodeID: NoteGraph.noteKey(note), scope: limited, time: .during(nil))
        let empty = try await store.graphNeighbors(query, limit: 1)
        #expect(empty.neighbors.isEmpty)
        let continued = try #require(empty.next)
        let first = try await store.graphNeighbors(query, after: continued, limit: 1)
        #expect(first.neighbors.map(\.id) == ["a"])
        #expect(first.neighbors.map(\.evidenceID) == ["proof-24"])
        let cursor = try #require(first.next)
        let last = try await store.graphNeighbors(query, after: cursor, limit: 20)
        #expect(last.neighbors.map(\.id) == ["b"])
        #expect(last.neighbors.map(\.source.title) == ["Person"])
        #expect(last.next == nil)
        let properties = GraphNeighborQuery(
            nodeID: query.nodeID, scope: limited, time: query.time, predicates: [.property])
        #expect(try await store.graphNeighbors(properties).neighbors.map(\.predicate) == [.property])
        await #expect(throws: StoreError.conflict) { try await store.graphNeighbors(properties, after: cursor) }
        let changed = GraphNeighborQuery(
            nodeID: query.nodeID, scope: limited, time: query.time, includeMentions: true)
        await #expect(throws: StoreError.conflict) { try await store.graphNeighbors(changed, after: cursor) }
        let mentionCursor = try #require(try await store.graphNeighbors(changed).next)
        let context = try await store.graphNeighbors(changed, after: mentionCursor)
        #expect(context.neighbors.map(\.id) == ["a", "b", "e"])
        _ = try await store.trashNote(id: excluded, at: start)
        await #expect(throws: StoreError.conflict) { try await store.graphNeighbors(query, after: cursor) }
        await store.close()
        try await store.open()
        await #expect(throws: StoreError.conflict) { try await store.graphNeighbors(query, after: cursor) }
    }

    @Test func anEndedRelationStillOpensDuringItsStatedInterval() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let note = try await store.createNote(title: "Plan", body: "Rail", at: start)
        let version = try #require(try await store.noteVersionID(id: note))
        let end = start.addingTimeInterval(60)
        try await store.withWrite { db in
            try Self.entity(db, id: "pat", name: "Pat", note: note, version: version, at: start)
            try Self.edge(db, id: "relation", source: NoteGraph.noteKey(note), target: "entity:pat")
            try Self.evidence(db, id: "citation", edge: "relation", primary: "pat")
            try db.execute(
                sql: "UPDATE edge SET layer='E',type='OWNS',status='ended',valid_from=?,valid_to=? WHERE id='relation'",
                arguments: [StoreTime.string(from: start), StoreTime.string(from: end)])
        }
        let query = GraphNeighborQuery(nodeID: NoteGraph.noteKey(note), scope: scope, time: .asOf(start))
        let row = try #require(try await store.graphNeighbors(query).neighbors.first)
        #expect(row.status == .ended && row.time == .interval(start: start, end: end))
        #expect(try await store.graphEvidence(id: row.evidenceID, scope: scope, time: query.time) != nil)
        let cutoff = GraphNeighborQuery(nodeID: query.nodeID, scope: scope, time: .asOf(end))
        #expect(try await store.graphNeighbors(cutoff).neighbors.isEmpty)
        #expect(try await store.graphEvidence(id: row.evidenceID, scope: scope, time: cutoff.time) == nil)
    }

    private static func entity(
        _ db: Database, id: String, name: String, note: String, version: String, at date: Date
    ) throws {
        let stamp = StoreTime.string(from: date)
        try db.execute(
            sql: """
                INSERT INTO graph_membership(id,kind,source_id,revision,start_utf16,end_utf16,observed_at,taint)
                VALUES (?,'note',?,?,0,4,?,'first-party')
                """, arguments: [id, note, version, stamp])
        try db.execute(sql: "INSERT INTO graph_lineage VALUES (?1,?1,1)", arguments: [id])
        try db.execute(
            sql: "INSERT INTO graph_node(key,kind,created_at) VALUES ('entity:' || ?,'person',?)",
            arguments: [id, stamp])
        try db.execute(
            sql: "INSERT INTO entity VALUES (?1,'entity:' || ?1,'person',?2,?1)", arguments: [id, name])
    }

    private static func edge(_ db: Database, id: String, source: String, target: String, layer: String = "C") throws {
        try db.execute(
            sql: """
                INSERT INTO edge(id,src_key,dst_key,type,layer,recorded_at,status,author)
                VALUES (?,?,?,'ABOUT',?,'2026','accepted','system')
                """, arguments: [id, source, target, layer])
    }

    private static func evidence(_ db: Database, id: String, edge: String, primary: String) throws {
        let digest = SHA256.hash(data: Data("Rail".utf8)).map { String(format: "%02x", $0) }.joined()
        try db.execute(
            sql: """
                INSERT INTO edge_evidence(id,edge_id,episode_kind,episode_id,span_start,span_end,observed_at,quote_hash,taint)
                VALUES (?,?,'fixture',?,0,4,'2026',?,'first-party')
                """, arguments: [id, edge, primary, digest])
        try db.execute(sql: "INSERT INTO graph_edge_lineage VALUES (?,?)", arguments: [id, primary])
    }
}
