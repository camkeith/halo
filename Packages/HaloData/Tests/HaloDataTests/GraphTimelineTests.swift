import CryptoKit
import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite(.timeLimit(.minutes(1))) struct GraphTimelineTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let scope = GraphEvidenceScope(notes: .all, meetings: .all)

    @Test func pagesGloballyByOccurrenceWithStableTies() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let target = try await store.createNote(title: "Plan", body: "Rail", at: start)
        let old = try await store.createNote(title: "First", body: "[[Plan]]", at: start)
        let later = start.addingTimeInterval(60)
        let recent = try await store.createNote(title: "Second", body: "[[Plan]] and [[Plan]]", at: later)
        let key = NoteGraph.noteKey(target)
        let query = GraphNeighborQuery(nodeID: key, scope: scope, time: .during(nil))
        let rows = try await store.graphTimeline(query).rows
        #expect(rows.map(\.source.id) == [recent, recent, old].map(NoteGraph.noteKey))
        #expect(Set(rows.map(\.evidenceID)).count == 3)
        let tied = rows.prefix(2).map(\.evidenceID)
        #expect(tied == tied.sorted())
        var cursor: GraphTimelineCursor?
        var paged: [GraphNeighbor] = []
        repeat {
            let page = try await store.graphTimeline(query, after: cursor, limit: 1)
            #expect(page.rows.count == 1)
            paged += page.rows
            cursor = page.next
        } while cursor != nil
        #expect(paged == rows)
        let limited = GraphEvidenceScope(notes: .only([target, old]), meetings: .all)
        let scoped = GraphNeighborQuery(nodeID: key, scope: limited, time: .during(nil))
        let earlier = GraphNeighborQuery(nodeID: key, scope: scope, time: .asOf(start))
        #expect(try await store.graphTimeline(scoped).rows == Array(rows.suffix(1)))
        #expect(try await store.graphTimeline(earlier).rows == Array(rows.suffix(1)))
    }

    @Test func timelineOrdersExactValidityAndFinalBlockWithMixedDatePrecision() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Taylor", at: start).identity
        let note = try await store.createNote(title: "Journal", body: "Rail", at: start)
        let version = try #require(try await store.noteVersionID(id: note))
        let meeting = try await startMeeting(store, at: start, title: "Planning")
        try await store.setMeetingState(id: meeting, .done)
        try await store.replaceSegments(
            meetingID: meeting, track: .me, with: [.init(startMs: 500, endMs: 750, text: "Rail")],
            engine: "test", ms: 1)
        let block = try #require(try await store.meetingSegments(id: meeting).first?.id)
        let revision = try #require(
            try await store.withDatabase { db in
                try Int.fetchOne(db, sql: "SELECT retrieval_revision FROM meeting WHERE id=?", arguments: [meeting])
            })
        let after = start.addingTimeInterval(0.25)
        let stamp = StoreTime.string(from: start)
        let validity = StoreTime.retrievalStamp(from: after)
        let target = NoteGraph.noteKey(note)
        let digest = SHA256.hash(data: Data("Rail".utf8)).map { String(format: "%02x", $0) }.joined()
        try await store.withWrite { db in
            try db.execute(
                sql: """
                    INSERT INTO graph_membership(
                        id,kind,source_id,revision,block_id,start_utf16,end_utf16,observed_at,taint
                    ) VALUES ('note','note',?,?,NULL,0,4,?,'first-party'),
                        ('meeting','meeting',?,?,?,?,4,?,'mixed')
                    """, arguments: [note, version, stamp, meeting, String(revision), block, 0, stamp])
            for (proof, member, validFrom) in [
                ("note", "note", nil), ("dated", "note", validity),
                ("meeting", "meeting", nil),
            ] {
                try db.execute(sql: "INSERT INTO graph_lineage VALUES (?,?,1)", arguments: [proof, member])
                try db.execute(
                    sql: """
                        INSERT INTO edge(id,src_key,dst_key,type,layer,valid_from,recorded_at,status,author)
                        VALUES (?,?,?,'ABOUT','E',?,?,'accepted','owner')
                        """, arguments: [proof, person.id, target, validFrom, stamp])
                try db.execute(
                    sql: """
                        INSERT INTO edge_evidence(
                            id,edge_id,episode_kind,episode_id,span_start,span_end,observed_at,quote_hash,taint
                        ) VALUES (?1,?1,'fixture',?2,0,4,?3,?4,'first-party')
                        """, arguments: [proof, member, stamp, digest])
                try db.execute(sql: "INSERT INTO graph_edge_lineage VALUES (?1,?1)", arguments: [proof])
            }
        }

        let peopleScope = GraphEvidenceScope(notes: .all, meetings: .all, ownerIdentities: true)
        let all = GraphNeighborQuery(nodeID: person.id, scope: peopleScope, time: .during(nil))
        let rows = try await store.graphTimeline(all).rows
        #expect(rows.map(\.evidenceID) == ["meeting", "dated", "note"])
        #expect(rows.dropFirst().first?.time == .interval(start: after, end: nil))
        let range = DateInterval(start: after, end: start.addingTimeInterval(0.5))
        for filter in [GraphTimeFilter.during(range), .asOf(after)] {
            let query = GraphNeighborQuery(nodeID: person.id, scope: peopleScope, time: filter)
            #expect(try await store.graphTimeline(query).rows.map(\.evidenceID) == ["dated", "note"])
        }
    }

    @Test func excludedProofsCanProduceAnEmptyPageWithContinuation() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let target = try await store.createNote(title: "Plan", body: "Rail", at: start)
        let old = try await store.createNote(title: "First", body: "[[Plan]]", at: start)
        _ = try await store.createNote(
            title: "Hidden", body: String(repeating: "[[Plan]] ", count: 64), at: start.addingTimeInterval(60))
        let limited = GraphEvidenceScope(notes: .only([target, old]), meetings: .all)
        let query = GraphNeighborQuery(nodeID: NoteGraph.noteKey(target), scope: limited, time: .during(nil))
        let page = try await store.graphTimeline(query)
        #expect(page.rows.isEmpty)
        let cursor = try #require(page.next)
        let last = try await store.graphTimeline(query, after: cursor)
        #expect(last.rows.map(\.source.id) == [NoteGraph.noteKey(old)])
        #expect(last.next == nil)
    }

    @Test func invalidatesOnSourceMutationAndClose() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let target = try await store.createNote(title: "Plan", body: "Rail", at: start)
        let source = try await store.createNote(title: "Journal", body: "[[Plan]] and [[Plan]]", at: start)
        let key = NoteGraph.noteKey(target)
        let query = GraphNeighborQuery(nodeID: key, scope: scope, time: .during(nil))
        let cursor = try #require(try await store.graphTimeline(query, limit: 1).next)
        let changed = GraphNeighborQuery(nodeID: key, scope: scope, time: .asOf(start))
        await #expect(throws: StoreError.conflict) { try await store.graphTimeline(changed, after: cursor) }
        var changes = try await store.observeGraphTimelineChanges().makeAsyncIterator()
        let initial = try #require(try await changes.next())
        _ = try await store.trashNote(id: source, at: start.addingTimeInterval(60))
        let signal = try #require(try await changes.next())
        #expect(initial != signal)
        #expect(try await store.graphTimeline(query).rows.isEmpty)
        await #expect(throws: StoreError.conflict) { try await store.graphTimeline(query, after: cursor) }
        await store.close()
        await #expect(throws: StoreError.notOpen) { try await store.graphTimeline(query) }
        try await store.open()
        await #expect(throws: StoreError.conflict) { try await store.graphTimeline(query, after: cursor) }
    }
}
