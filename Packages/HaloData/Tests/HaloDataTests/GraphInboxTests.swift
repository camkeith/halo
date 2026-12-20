import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct GraphInboxTests {
    private struct Indexer: GraphNoteMentionIndexing {
        func matches(in snapshot: GraphNoteMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
            -> [GraphNoteMentionMatch]
        {
            let person = try #require(snapshot.people.first)
            return [3..<10, 12..<19].map { GraphNoteMentionMatch(personID: person.id, range: $0) }
        }
    }

    @Test func completedNoteBackfillSeedsReviewAfterUpgrade() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v35-meeting-calendar-proof")
        try await old.open()
        await old.setNoteIndexer(FakeNoteIndexer())
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        _ = try await old.createGraphIdentity(kind: .person, displayName: "Jose Li", at: start)
        _ = try await old.createGraphIdentity(kind: .person, displayName: "José Li", at: start)
        let note = try await old.createNote(title: "Plan", body: "😀 Jose Li, José Li", at: start)
        try await old.write { db in
            try db.execute(sql: "DELETE FROM graph_note_seed")
            try db.execute(sql: "DELETE FROM graph_work WHERE kind='note'")
        }
        await old.close()
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        for _ in 0..<4 {
            _ = try await store.advanceGraphNoteWork(indexer: Indexer(), mayProceed: { true })
        }
        let scope = GraphEvidenceScope(notes: .only([note]), meetings: .all, ownerIdentities: true)
        // One question per note: an answer covers every time the name appears there.
        let items = try await store.graphInbox(scope: scope)
        #expect(items.map(\.name) == ["Jose Li"])
        #expect(items.first?.sourceTitle == "Plan")
    }

    @Test func workerQueuesTiesWithoutLinksAndPurgesExactOccurrences() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let first = try await store.createGraphIdentity(kind: .person, displayName: "José Li", at: start)
        let second = try await store.createGraphIdentity(kind: .person, displayName: "Jose Li", at: start)
        let note = try await store.createNote(title: "Plan", body: "😀 Jose Li, José Li", at: start)
        let scope = GraphEvidenceScope(notes: .only([note]), meetings: .all, ownerIdentities: true)
        for _ in 0..<4 {
            _ = try await store.advanceGraphNoteWork(indexer: Indexer(), mayProceed: { true })
        }
        let items = try await store.graphInbox(scope: scope)
        let issue = try #require(items.first)
        #expect(items.count == 1)
        guard case .note(note, _, 3..<10) = issue.source else {
            Issue.record("the first place the name appears")
            return
        }
        #expect(issue.candidates == [first.identity, second.identity].sorted { $0.id < $1.id })
        #expect(issue.observedAt == start)
        #expect(try await store.graphInbox(scope: .init(notes: .all, meetings: .all)).isEmpty)
        #expect(
            try await store.graphInbox(scope: .init(notes: .only([]), meetings: .all, ownerIdentities: true)).isEmpty)
        let links = try await store.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM mention") }
        #expect(links == 0)
        let excluded = GraphTimeFilter.during(DateInterval(start: start.addingTimeInterval(-1), end: start))
        #expect(try await store.graphInbox(scope: scope, time: excluded).isEmpty)
        await #expect(throws: StoreError.conflict) {
            try await store.answerGraphInboxItem(
                issue, with: nil, scope: .init(notes: .only([]), meetings: .all, ownerIdentities: true), at: start)
        }

        // Leave it unlinked, undo, redo.
        let decision = try await store.answerGraphInboxItem(issue, with: nil, scope: scope, at: start)
        #expect(try await store.graphInbox(scope: scope).isEmpty)
        let undo = try await store.undoChangeSet(id: decision, at: start)
        #expect(try await store.graphInbox(scope: scope) == items)
        let redo = try await store.undoChangeSet(id: try #require(undo.recordedChangeSetID), at: start)
        #expect(try await store.graphInbox(scope: scope).isEmpty)
        let inverse = try #require(redo.recordedChangeSetID)

        // A third person with the name makes it a new question.
        _ = try await store.createGraphIdentity(kind: .person, displayName: "Jose Li", at: start.addingTimeInterval(1))
        await #expect(throws: StoreError.conflict) {
            try await store.answerGraphInboxItem(issue, with: nil, scope: scope, at: start.addingTimeInterval(2))
        }
        _ = try await store.advanceGraphNoteWork(indexer: Indexer(), mayProceed: { true })
        #expect(try await store.graphInbox(scope: scope).first?.candidates.count == 3)

        try await store.deleteNoteNow(id: note)
        let left = try await store.read { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT (SELECT COUNT(*) FROM graph_review)+(SELECT COUNT(*) FROM graph_name_choice)
                        +(SELECT COUNT(*) FROM change_field WHERE object_kind='graphInbox')
                    """)
        }
        #expect(left == 0)
        let purged = try await store.undoChangeSet(id: inverse, at: start.addingTimeInterval(3))
        #expect(purged.state == .tombstone)
        #expect(purged.recordedChangeSetID == nil)
    }
}
