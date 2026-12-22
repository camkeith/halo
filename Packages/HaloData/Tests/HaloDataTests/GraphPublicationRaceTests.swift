import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// Both orders of a graph publication against a destructive write (add-knowledge-graph D8): the write first, so the
/// publication must refuse, and the publication first, so the destructive write must leave nothing behind. One case
/// per graph writer: note mentions, meeting mentions, an Inbox answer, the alias journal, the relationship journal and
/// the identity journal.
@Suite struct GraphPublicationRaceTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let scope = GraphEvidenceScope(
        notes: .all, meetings: .all, relationScopes: ["owner"], ownerIdentities: true)

    private struct TiedIndexer: GraphNoteMentionIndexing {
        func matches(in snapshot: GraphNoteMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
            -> [GraphNoteMentionMatch]
        {
            guard let person = snapshot.people.first else { return [] }
            return [GraphNoteMentionMatch(personID: person.id, range: 0..<8)]
        }
    }

    private func counts(_ store: LocalStore, _ tables: [String]) async throws -> [Int] {
        try await store.withDatabase { db in
            try tables.map { try Int.fetchOne(db, sql: "SELECT count(*) FROM \($0)") ?? -1 }
        }
    }

    // MARK: Note mentions

    @Test func aDeletedNoteRefusesItsPendingMentionAndLeavesNothingAfterOne() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Jon Reed", at: start).identity
        let match = GraphNoteMentionMatch(personID: person.id, range: 0..<8)

        // Destructive write first.
        let doomed = try await store.createNote(title: "Plan", body: "Jon Reed is here", at: start)
        let stale = try #require(try await store.snapshotGraphNoteMentions(id: doomed))
        try await store.deleteNoteNow(id: doomed)
        await #expect(throws: StoreError.conflict) {
            try await store.publishGraphNoteMentions(stale, matches: [match])
        }
        #expect(try await counts(store, ["mention", "graph_membership"]) == [0, 1])

        // Publication first.
        let note = try await store.createNote(title: "Plan", body: "Jon Reed is here", at: start)
        let snapshot = try #require(try await store.snapshotGraphNoteMentions(id: note))
        try await store.publishGraphNoteMentions(snapshot, matches: [match])
        #expect(try await counts(store, ["mention"]) == [1])
        try await store.deleteNoteNow(id: note)
        #expect(try await counts(store, ["mention", "edge_evidence", "graph_edge_lineage"]) == [0, 0, 0])
        #expect(try await store.ownerGraphIdentity(id: person.id) == person)
    }

    // MARK: Meeting mentions

    @Test func aRedactedMeetingRefusesItsPendingMentionAndLeavesNothingAfterOne() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Jon Reed", at: start).identity
        let match = GraphNoteMentionMatch(personID: person.id, range: 0..<8)
        let meeting = try await startMeeting(store, at: start, title: "Standup")
        try await store.replaceSegments(
            meetingID: meeting, track: .others, with: [.init(startMs: 0, endMs: 500, text: "Jon Reed spoke")],
            engine: "test", ms: 1)
        try await store.setMeetingState(id: meeting, .done)
        let stale = try #require(try await store.snapshotGraphMeetingMentions(id: meeting))
        let segment = try #require(try await store.meetingSegments(id: meeting).first { $0.track == .others })
        try await store.redactMeetingSegment(meetingID: meeting, segmentID: segment.id)
        await #expect(throws: StoreError.conflict) {
            try await store.publishGraphMeetingMentions(stale, matches: [match])
        }
        #expect(try await counts(store, ["mention"]) == [0])

        // Publication first, then the destructive write.
        let second = try await startMeeting(store, at: start, title: "Review")
        try await store.replaceSegments(
            meetingID: second, track: .others, with: [.init(startMs: 0, endMs: 500, text: "Jon Reed spoke")],
            engine: "test", ms: 1)
        try await store.setMeetingState(id: second, .done)
        let snapshot = try #require(try await store.snapshotGraphMeetingMentions(id: second))
        try await store.publishGraphMeetingMentions(snapshot, matches: [match])
        #expect(try await counts(store, ["mention"]) == [1])
        try await store.deleteMeetingNow(id: second)
        #expect(try await counts(store, ["mention", "edge_evidence", "graph_edge_lineage"]) == [0, 0, 0])
    }

    // MARK: Inbox answers

    @Test func anInboxAnswerRefusesAStaleGenerationAndLeavesNoChoiceAfterForget() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let first = try await store.createGraphIdentity(kind: .person, displayName: "Jon Reed", at: start).identity
        let second = try await store.createGraphIdentity(kind: .person, displayName: "Jon  Reed", at: start).identity
        let note = try await store.createNote(title: "Plan", body: "Jon Reed is here", at: start)
        for _ in 0..<4 { _ = try await store.advanceGraphNoteWork(indexer: TiedIndexer(), mayProceed: { true }) }
        let items = try await store.graphInbox(scope: scope)
        let item = try #require(items.first)
        #expect(Set(item.candidates.map(\.id)) == [first.id, second.id])

        // A write between the read and the answer invalidates the generation the card was read at.
        let generation = try await store.vaultExportGeneration()
        _ = try await store.createGraphIdentity(kind: .person, displayName: "Cameron Ash", at: start)
        await #expect(throws: StoreError.conflict) {
            try await store.answerGraphInboxItem(
                item, with: first, scope: scope, generation: generation, at: start)
        }
        #expect(try await counts(store, ["graph_name_choice"]) == [0])

        // The answer lands, then the person it names is forgotten.
        let fresh = try #require(try await store.graphInbox(scope: scope).first)
        _ = try await store.answerGraphInboxItem(fresh, with: first, scope: scope, at: start)
        #expect(try await counts(store, ["graph_name_choice"]) == [2])
        try await store.forgetGraphIdentity(id: first.id, expectedRevision: first.revision, at: start)
        let after = try await store.withDatabase { db in
            try Int.fetchOne(
                db, sql: "SELECT count(*) FROM graph_name_choice WHERE entity_id=?",
                arguments: [String(first.id.dropFirst("entity:".count))]) ?? -1
        }
        #expect(after == 0)
        _ = note
    }

    // MARK: Alias journal

    @Test func anAliasRefusesAnErasedOwnerAndIsErasedWithOne() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let doomed = try await store.createGraphIdentity(kind: .person, displayName: "Jon Reed", at: start).identity
        try await store.forgetGraphIdentity(id: doomed.id, expectedRevision: doomed.revision, at: start)
        await #expect(throws: StoreError.conflict) {
            try await store.confirmGraphAlias("Jonathan Reed", for: doomed, at: start)
        }
        #expect(try await counts(store, ["entity_alias"]) == [0])

        let person = try await store.createGraphIdentity(kind: .person, displayName: "Jon Reed", at: start).identity
        let before = try await counts(store, ["entity_alias"])[0]
        _ = try await store.confirmGraphAlias("Jonathan Reed", for: person, at: start)
        #expect(try await counts(store, ["entity_alias"])[0] == before + 1)
        try await store.forgetGraphIdentity(id: person.id, expectedRevision: person.revision, at: start)
        #expect(try await counts(store, ["entity_alias", "entity", "graph_lineage"]) == [0, 0, 0])
    }

    // MARK: Relationship journal

    @Test func aWorkplaceRefusesAnErasedCompanyAndIsErasedWithOne() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Jon Reed", at: start).identity
        let doomed = try await store.createGraphIdentity(kind: .company, displayName: "Oak", at: start).identity
        let bound = GraphRelationshipBound(instant: start, zone: "UTC", precision: .instant)
        try await store.forgetGraphIdentity(id: doomed.id, expectedRevision: doomed.revision, at: start)
        await #expect(throws: StoreError.conflict) {
            try await store.createWorksAt(person: person, company: doomed, start: bound, at: start)
        }
        #expect(try await counts(store, ["edge"]) == [0])

        let company = try await store.createGraphIdentity(kind: .company, displayName: "Pine", at: start).identity
        let created = try await store.createWorksAt(person: person, company: company, start: bound, at: start)
        #expect(try await counts(store, ["edge"]) == [1])
        try await store.forgetGraphIdentity(id: company.id, expectedRevision: company.revision, at: start)
        #expect(try await counts(store, ["edge", "edge_evidence"]) == [0, 0])
        let tombstoned = try await store.withDatabase { db in
            try String.fetchOne(
                db,
                sql: """
                    SELECT undo_state FROM change_set WHERE id=?
                    """, arguments: [created.changeSetID])
        }
        #expect(tombstoned == "tombstone")
    }

    // MARK: Identity journal

    @Test func aRenameRefusesAStaleRevisionAndAnErasedRecord() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Jon Reed", at: start).identity
        let renamed = try #require(
            try await store.renameGraphIdentity(
                id: person.id, expectedRevision: person.revision, to: "Jon R Reed", at: start))
        // The revision the caller held is gone, so the second edit of the same read is refused.
        await #expect(throws: StoreError.conflict) {
            try await store.renameGraphIdentity(
                id: person.id, expectedRevision: person.revision, to: "Jon Reed", at: start)
        }
        try await store.forgetGraphIdentity(
            id: renamed.identity.id, expectedRevision: renamed.identity.revision, at: start)
        await #expect(throws: StoreError.conflict) {
            try await store.renameGraphIdentity(
                id: person.id, expectedRevision: renamed.identity.revision, to: "Jon Reed", at: start)
        }
        #expect(try await counts(store, ["entity", "graph_node"]) == [0, 0])
    }
}
