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
        #expect(try await store.graphInbox(scope: scope).count == 2)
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
        #expect(items.map(\.range) == [3..<10, 12..<19])
        #expect(items.first?.candidates == [first.identity, second.identity].sorted { $0.id < $1.id })
        #expect(try await store.graphInbox(scope: scope, limit: 1).count == 1)
        #expect(try await store.graphInbox(scope: .init(notes: .all, meetings: .all)).isEmpty)
        #expect(
            try await store.graphInbox(scope: .init(notes: .only([]), meetings: .all, ownerIdentities: true)).isEmpty)
        let snapshot = try #require(
            try await store.graphNoteSnapshot(id: note, includeTies: true, mayProceed: { true }))
        let matches = try Indexer().matches(in: snapshot, mayProceed: { true })
        try await store.publishGraphNoteMentions(snapshot, matches: matches)
        #expect(try await store.graphInbox(scope: scope) == items)
        let links = try await store.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM mention") }
        #expect(links == 0)
        let issue = try #require(items.first)
        #expect(issue.observedAt == start)
        let excluded = GraphTimeFilter.during(DateInterval(start: start.addingTimeInterval(-1), end: start))
        #expect(try await store.graphInbox(scope: scope, time: excluded).isEmpty)
        await #expect(throws: StoreError.conflict) {
            try await store.ignoreGraphInboxItem(
                issue, scope: .init(notes: .only([]), meetings: .all, ownerIdentities: true), at: start)
        }
        let decision = try await store.ignoreGraphInboxItem(issue, scope: scope, at: start)
        #expect(try await store.graphInbox(scope: scope) == Array(items.dropFirst()))
        let undo = try await store.undoChangeSet(id: decision, at: start)
        #expect(try await store.graphInbox(scope: scope).map(\.id) == items.map(\.id))
        await #expect(throws: StoreError.conflict) {
            try await store.ignoreGraphInboxItem(issue, scope: scope, at: start)
        }
        let redoID = try #require(undo.recordedChangeSetID)
        let redo = try await store.undoChangeSet(id: redoID, at: start)
        #expect(try await store.graphInbox(scope: scope) == Array(items.dropFirst()))
        let inverse = try #require(redo.recordedChangeSetID)
        let secondIssue = try #require(items.last)
        _ = try await store.createGraphIdentity(kind: .person, displayName: "Jose Li", at: start.addingTimeInterval(1))
        #expect(try await store.graphInbox(scope: scope).isEmpty)
        await #expect(throws: StoreError.conflict) {
            try await store.publishGraphNoteMentions(snapshot, matches: matches)
        }
        await #expect(throws: StoreError.conflict) {
            try await store.ignoreGraphInboxItem(secondIssue, scope: scope, at: start.addingTimeInterval(2))
        }
        try await store.deleteNoteNow(id: note)
        let reviews = try await store.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM graph_review") }
        #expect(reviews == 0)
        let purged = try await store.undoChangeSet(id: inverse, at: start.addingTimeInterval(3))
        #expect(purged.state == .tombstone)
        #expect(purged.recordedChangeSetID == nil)
    }
}
