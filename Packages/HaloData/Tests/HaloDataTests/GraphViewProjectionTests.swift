import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite(.timeLimit(.minutes(1))) struct GraphViewProjectionTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let all = GraphEvidenceScope(notes: .all, meetings: .all, ownerIdentities: true)

    @Test func pagesEveryRetainedAuthoredProofWithStableIDsAndExactValidity() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let target = try await store.createNote(title: "Plan", body: "Rail", at: start)
        let old = try await store.createNote(title: "Journal", body: "[[Plan]] and [[Plan]]", at: start)
        let cutoff = start.addingTimeInterval(60)
        try await store.commitNote(id: old, title: "Journal", body: "Revised", author: .owner, at: cutoff)
        let recent = try await store.createNote(title: "Next", body: "[[Plan]]", at: cutoff)

        let full = try await store.graphViewProjection(scope: all, time: .during(nil))
        #expect(full.next == nil)
        #expect(full.rows.count == 3)
        #expect(full.rows.map(\.evidenceID) == full.rows.map(\.evidenceID).sorted())
        #expect(Set(full.rows.map(\.evidenceID)).count == 3)
        let earlier = full.rows.filter { $0.source.id == NoteGraph.noteKey(old) }
        #expect(earlier.count == 2)
        #expect(Set(earlier.map(\.id)).count == 1)
        #expect(full.rows.allSatisfy { $0.target.id == NoteGraph.noteKey(target) && $0.layer == .authored })
        #expect(earlier.allSatisfy { $0.time == .interval(start: start, end: cutoff) })
        #expect(earlier.allSatisfy { $0.evidenceKind == .note && $0.observedAt == start })

        var rows: [GraphNeighbor] = []
        var cursor: GraphViewProjectionCursor?
        for _ in 0..<3 {
            let page = try await store.graphViewProjection(scope: all, time: .during(nil), after: cursor, limit: 1)
            #expect(page.generation == full.generation)
            #expect(page.rows.count == 1)
            rows += page.rows
            cursor = page.next
        }
        #expect(cursor == nil)
        #expect(rows == full.rows)
        let before = GraphTimeFilter.during(DateInterval(start: start, end: cutoff))
        #expect(try await store.graphViewProjection(scope: all, time: before).rows == earlier)
        let after = try await store.graphViewProjection(scope: all, time: .asOf(cutoff))
        #expect(after.rows.map(\.source.id) == [NoteGraph.noteKey(recent)])
        let missingEndpoint = GraphEvidenceScope(notes: .only([old, recent]), meetings: .all)
        #expect(try await store.graphViewProjection(scope: missingEndpoint, time: .during(nil)).rows.isEmpty)

        try await store.withWrite { db in
            try db.execute(
                sql: "UPDATE edge SET scope_key='selected' WHERE src_key=?",
                arguments: [NoteGraph.noteKey(recent)])
        }
        #expect(try await store.graphViewProjection(scope: all, time: .during(nil)).rows == earlier)
        let selected = GraphEvidenceScope(notes: .all, meetings: .all, relationScopes: ["selected"])
        #expect(try await store.graphViewProjection(scope: selected, time: .during(nil)).rows == full.rows)
    }

    @Test func finalMeetingProofRespectsScopeAndHalfOpenTimeAndRedactInvalidatesCursor() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "José Li", at: start).identity
        let meeting = try await startMeeting(store, at: start, title: "Planning")
        try await store.setMeetingState(id: meeting, .done)
        try await store.replaceSegments(
            meetingID: meeting, track: .others,
            with: [
                .init(startMs: 500, endMs: 750, text: "🚀 José Li"),
                .init(startMs: 1250, endMs: 1500, text: "🚀 José Li"),
            ],
            engine: "test", ms: 1)
        let blocks = try await store.meetingSegments(id: meeting)
        let firstID = try #require(blocks.first { $0.startMs == 500 }?.id)
        let secondID = try #require(blocks.first { $0.startMs == 1250 }?.id)
        let matches = [GraphNoteMentionMatch(personID: person.id, range: 3..<10)]
        let first = try #require(
            try await store.snapshotGraphMeetingMentions(id: meeting, afterBlock: firstID, offset: 1))
        try await store.publishGraphMeetingMentions(first, matches: matches)
        let second = try #require(
            try await store.snapshotGraphMeetingMentions(id: meeting, afterBlock: secondID, offset: 1))
        try await store.publishGraphMeetingMentions(second, matches: matches)

        let atStart = start.addingTimeInterval(0.5)
        let atEnd = start.addingTimeInterval(0.75)
        let secondStart = start.addingTimeInterval(1.25)
        let exact = try await store.graphViewProjection(scope: all, time: .asOf(atStart))
        let row = try #require(exact.rows.first)
        #expect(exact.rows.count == 1)
        #expect(row.layer == .mention)
        #expect(row.taint == .mixed)
        #expect(row.time == .interval(start: atStart, end: atEnd))
        #expect(row.evidenceKind == .meeting && row.observedAt == atStart)
        let citation = try await store.graphEvidence(id: row.evidenceID, scope: all, time: .asOf(atStart))
        #expect(
            citation?.source == .meeting(id: meeting, revision: first.revision, block: first.blockID, range: 3..<10))
        #expect(try await store.graphViewProjection(scope: all, time: .asOf(atEnd)).rows.isEmpty)
        let gap = GraphTimeFilter.during(DateInterval(start: atEnd, end: secondStart))
        #expect(try await store.graphViewProjection(scope: all, time: gap).rows.isEmpty)

        let withoutOwner = GraphEvidenceScope(notes: .all, meetings: .only([meeting]))
        let withoutMeeting = GraphEvidenceScope(notes: .all, meetings: .only([]), ownerIdentities: true)
        for scope in [withoutOwner, withoutMeeting] {
            #expect(try await store.graphViewProjection(scope: scope, time: .during(nil)).rows.isEmpty)
        }
        let cursor = try #require(try await store.graphViewProjection(scope: all, time: .during(nil), limit: 1).next)
        await #expect(throws: StoreError.conflict) {
            try await store.graphViewProjection(scope: withoutMeeting, time: .during(nil), after: cursor)
        }
        await #expect(throws: StoreError.conflict) {
            try await store.graphViewProjection(scope: all, time: .asOf(atStart), after: cursor)
        }

        try await store.redactMeetingSegment(meetingID: meeting, segmentID: first.blockID)
        await #expect(throws: StoreError.conflict) {
            try await store.graphViewProjection(scope: all, time: .during(nil), after: cursor)
        }
        #expect(try await store.graphEvidence(id: row.evidenceID, scope: all, time: .asOf(atStart)) == nil)
        #expect(try await store.graphViewProjection(scope: all, time: .asOf(atStart)).rows.isEmpty)
    }

    /// The Graph draws invitations from the refresh itself and does not ask for the stored relations, so a busy calendar
    /// adds no page to its read.
    @Test func storedInvitationsCostAReaderThatDoesNotAskForThemNothing() async throws {
        let c = try await GraphCalendarFixture()
        defer { c.f.files.remove() }
        _ = try await c.person("Jon Reed")
        let note = try await c.store.createNote(title: "Journal", body: "Jon Reed called.", at: c.f.start)
        try await c.f.index()
        try await c.refresh(
            (0..<70).map { c.event("standup", at: 10 + Double($0) * 24, original: Double($0), "Jon Reed") })
        func pages(_ scope: GraphEvidenceScope) async throws -> [GraphViewProjectionPage] {
            var pages = [try await c.store.graphViewProjection(scope: scope, time: .during(nil))]
            while let next = pages.last?.next {
                pages.append(try await c.store.graphViewProjection(scope: scope, time: .during(nil), after: next))
            }
            return pages
        }
        let mine = try await pages(c.f.scope)
        #expect(mine.count == 1)
        #expect(mine.flatMap(\.rows).map(\.source.id) == [NoteGraph.noteKey(note)])
        let all = try await pages(c.scope).flatMap(\.rows)
        #expect(all.count == 71 && all.filter { $0.predicate == .attended }.count == 70)
    }

    @Test func fullyExcludedScanReturnsAnEmptyPageWithAContinuation() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let target = try await store.createNote(title: "Plan", body: "Rail", at: start)
        let visible = try await store.createNote(title: "Visible", body: "[[Plan]]", at: start)
        _ = try await store.createNote(
            title: "Private", body: String(repeating: "[[Plan]] ", count: 64), at: start)
        try await store.withWrite { db in
            // Put the sole visible proof after the excluded batch without relying on generated ID order.
            try db.execute(
                sql: """
                    UPDATE edge_evidence SET id='z-visible'
                    WHERE edge_id IN (SELECT id FROM edge WHERE src_key=?)
                    """, arguments: [NoteGraph.noteKey(visible)])
        }
        let scope = GraphEvidenceScope(notes: .only([target, visible]), meetings: .only([]))
        let first = try await store.graphViewProjection(scope: scope, time: .during(nil))
        #expect(first.rows.isEmpty)
        let cursor = try #require(first.next)
        let second = try await store.graphViewProjection(scope: scope, time: .during(nil), after: cursor)
        #expect(second.rows.map(\.source.id) == [NoteGraph.noteKey(visible)])
        #expect(second.rows.map(\.evidenceID) == ["z-visible"])
        #expect(second.generation == first.generation)
        #expect(second.next == nil)

        _ = try await store.trashNote(id: visible, at: start.addingTimeInterval(60))
        await #expect(throws: StoreError.conflict) {
            try await store.graphViewProjection(scope: scope, time: .during(nil), after: cursor)
        }
        await store.close()
        await #expect(throws: StoreError.notOpen) {
            try await store.graphViewProjection(scope: scope, time: .during(nil))
        }
        try await store.open()
        await #expect(throws: StoreError.conflict) {
            try await store.graphViewProjection(scope: scope, time: .during(nil), after: cursor)
        }
    }
}
