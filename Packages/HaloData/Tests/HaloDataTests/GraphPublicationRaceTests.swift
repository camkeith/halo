import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// Both orders of a graph publication against a destructive write (add-knowledge-graph D8): the write first, so the
/// publication must refuse, and the publication first, so the destructive write must leave nothing behind. One case
/// per graph writer: note mentions, meeting mentions, an Inbox answer, the alias journal, the relationship journal, the
/// identity journal, the calendar projection, a workplace proposal, a standing rule and a speaker's person.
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

    // MARK: Calendar

    /// The pass reads a page and writes it later. Consent can end in between, and it can end right after.
    @Test func aWithdrawnCalendarTakesThePageThatWasUnderWay() async throws {
        for round in 0..<12 {
            let c = try await GraphCalendarFixture()
            defer { c.f.files.remove() }
            _ = try await c.person("Jon Reed")
            try await c.publish((0..<9).map { c.event("item\($0)", at: Double($0 * 30 + 1), "Jon Reed") })
            for _ in 0..<(round % 3) { _ = try await c.store.advanceGraphCalendarWork { true } }
            let store = c.store
            async let step = store.advanceGraphCalendarWork { true }
            if round.isMultiple(of: 2) { await Task.yield() }
            async let ended = store.revokeCalendarGraphAccess(revision: c.grant.revision)
            _ = try await (step, ended)
            try await c.settle()
            #expect(try await c.written().isEmpty, "round \(round)")
            #expect(try await counts(store, ["graph_event_series", "graph_work", "activity_day"]) == [0, 0, 0])
        }
    }

    // MARK: Proposals, rules and speakers

    @Test func aProposalNeedsItsSourceAndItsAssertion() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let store = f.store
        func company(_ name: String) async throws -> GraphOwnerIdentity {
            try await store.createGraphIdentity(kind: .company, displayName: name, at: f.start).identity
        }
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Jon Reed", at: f.start).identity
        let (oak, pine) = (try await company("Oak"), try await company("Pine"))
        func bound(_ seconds: TimeInterval) -> GraphRelationshipBound {
            GraphRelationshipBound(instant: f.start + seconds, zone: "UTC", precision: .instant)
        }
        let job = try await store.createWorksAt(person: person, company: oak, start: bound(0), at: f.start)
        let target = GraphWorkplaceTarget(relationship: job.relationship, person: person, company: oak)
        func propose(_ note: String, _ version: String) async throws {
            _ = try await store.proposeWorkplaceReplacement(
                target, with: pine, start: bound(60), from: .note(id: note, version: version, range: 0..<4),
                at: f.start)
        }
        let doomed = try await store.createNote(title: "A", body: "Moved.", at: f.start)
        let stale = try #require(try await store.snapshotGraphNoteMentions(id: doomed)).versionID
        try await store.deleteNoteNow(id: doomed)
        await #expect(throws: StoreError.conflict) { try await propose(doomed, stale) }
        let note = try await store.createNote(title: "B", body: "Moved.", at: f.start)
        let version = try #require(try await store.snapshotGraphNoteMentions(id: note)).versionID
        try await propose(note, version)
        let card = try #require(try await store.workplaceProposals(scope: f.scope).first)
        // The company goes, and with it the proposal, its card and the right to approve either.
        try await store.forgetGraphIdentity(id: pine.id, expectedRevision: pine.revision, at: f.start)
        #expect(try await counts(store, ["graph_review", "edge"]) == [0, 1])
        await #expect(throws: StoreError.conflict) {
            try await store.approveWorkplaceProposal(card, scope: f.scope, at: f.start)
        }
        await #expect(throws: StoreError.conflict) { try await propose(note, version) }
        await #expect(throws: StoreError.conflict) {
            try await store.keepGraphIdentitiesSeparate(oak, pine, at: f.start)
        }
    }

    @Test func aForgottenPersonIsNotBoundToASpeaker() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let person = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Reed", at: f.start).identity
        let meeting = try await startMeeting(f.store, at: f.start)
        try await f.store.setMeetingState(id: meeting, .processing)
        try await f.store.replaceSegments(
            meetingID: meeting, track: .others,
            with: [MeetingSegmentDraft(startMs: 0, endMs: 900, text: "Hello", speaker: 0)], engine: "ultra", ms: 1)
        try await f.store.markFinalDone(id: meeting)
        let speaker = try #require(try await f.store.meetingSpeakers(id: meeting).first).id
        let label = try #require(try await f.store.meetingSpeakerLabel(id: speaker))
        try await f.store.forgetGraphIdentity(id: person.id, expectedRevision: person.revision, at: f.start)
        await #expect(throws: StoreError.conflict) {
            try await f.store.bindIdentity(label, to: person, at: f.start)
        }
        #expect(try await f.store.meetingSpeakerLabel(id: speaker) == label)
    }
}
