import Foundation
import HaloCore
import Testing

@testable import HaloData

@Suite struct GraphOwnerRelationshipReadTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let scope = GraphEvidenceScope(
        notes: .only([]), meetings: .only([]), relationScopes: ["owner"], ownerIdentities: true)

    @Test func endTargetCapturesCurrentEndpointsOnlyForLiveOwnerProof() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Taylor", at: start).identity
        let company = try await store.createGraphIdentity(kind: .company, displayName: "Fir", at: start).identity
        let relationship = try await store.createWorksAt(
            person: person, company: company, start: .init(instant: start, zone: "UTC", precision: .instant), at: start
        ).relationship
        let rows = try await store.graphViewProjection(scope: scope, time: .during(nil)).rows
        let proof = try #require(rows.first?.evidenceID)
        let rename = try #require(
            try await store.renameGraphIdentity(
                id: person.id, expectedRevision: person.revision, to: "Taylor Lee", at: start.addingTimeInterval(1)))
        let target = try #require(
            try await store.workplaceTarget(evidenceID: proof, scope: scope, time: .during(nil), action: .end))
        #expect(target.id == relationship.id && target.relationship == relationship)
        #expect(target.person == rename.identity && target.company == company)
        for time in [GraphTimeFilter.asOf(start), .during(DateInterval(start: start, duration: 10))] {
            #expect(try await store.graphEvidence(id: proof, scope: scope, time: time) != nil)
            #expect(try await store.workplaceTarget(evidenceID: proof, scope: scope, time: time, action: .end) == nil)
        }
        _ = try await store.trashGraphIdentity(
            id: company.id, expectedRevision: company.revision, at: start.addingTimeInterval(2))
        #expect(
            try await store.workplaceTarget(evidenceID: proof, scope: scope, time: .during(nil), action: .end) == nil)
    }

    @Test func removingEndedWorkplaceWithdrawsEvenHistoricalProofAndUndoRestoresIt() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Taylor", at: start).identity
        let company = try await store.createGraphIdentity(kind: .company, displayName: "Fir", at: start).identity
        let created = try await store.createWorksAt(
            person: person, company: company, start: .init(instant: start, zone: "UTC", precision: .instant), at: start
        ).relationship
        let rows = try await store.graphViewProjection(scope: scope, time: .during(nil)).rows
        let proof = try #require(rows.first?.evidenceID)
        let stale = try #require(
            try await store.workplaceTarget(
                evidenceID: proof, scope: scope, time: .during(nil), action: .remove))
        let later = start.addingTimeInterval(60)
        let ended = try await store.endWorksAt(
            id: created.id, expectedRevision: created.revision, person: person, company: company,
            end: .init(instant: later, zone: "UTC", precision: .instant, phrase: "one minute later"), at: later
        ).relationship
        await #expect(throws: StoreError.conflict) { try await store.removeWorksAt(stale, at: later) }
        #expect(
            try await store.workplaceTarget(evidenceID: proof, scope: scope, time: .asOf(start), action: .remove) == nil
        )
        let target = try #require(
            try await store.workplaceTarget(
                evidenceID: proof, scope: scope, time: .during(nil), action: .remove))
        #expect(target.relationship == ended)
        let prior = await store.graphPresentationFence.presentationID
        let removed = try await store.removeWorksAt(target, at: later)
        let next = await store.graphPresentationFence.presentationID
        #expect(next != nil && next != prior)
        #expect(removed.relationship.id == ended.id && removed.relationship.revision != ended.revision)
        #expect(removed.relationship.start == ended.start && removed.relationship.end == ended.end)
        #expect(try await store.changeMessage(id: removed.changeSetID) == "Removed a workplace")
        for time in [GraphTimeFilter.during(nil), .asOf(start), .during(DateInterval(start: start, end: later))] {
            #expect(try await store.graphEvidence(id: proof, scope: scope, time: time) == nil)
            #expect(try await store.graphViewProjection(scope: scope, time: time).rows.isEmpty)
        }
        let undo = try await store.undoChangeSet(id: removed.changeSetID, at: later)
        let restored = try await store.workplaceTarget(
            evidenceID: proof, scope: scope, time: .during(nil), action: .remove)
        #expect(restored == target)
        let redo = try #require(undo.recordedChangeSetID)
        _ = try await store.undoChangeSet(id: redo, at: later)
        #expect(try await store.graphEvidence(id: proof, scope: scope, time: .asOf(start)) == nil)
    }

    @Test func bothEndpointsUseStatedValidityAndNeverOfferText() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Taylor", at: start).identity
        let company = try await store.createGraphIdentity(kind: .company, displayName: "Fir", at: start).identity
        let from = start.addingTimeInterval(10)
        let recorded = start.addingTimeInterval(20)
        let to = start.addingTimeInterval(30)
        let created = try await store.createWorksAt(
            person: person, company: company, start: .init(instant: from, zone: "UTC", precision: .instant),
            at: recorded
        ).relationship
        let active = try await store.graphViewProjection(scope: scope, time: .asOf(from))
        let proof = try #require(active.rows.first)
        #expect(active.rows.count == 1)
        #expect(proof.id == created.id && proof.layer == .owner && proof.predicate == .worksAt)
        #expect(proof.status == .accepted && proof.evidenceKind == .owner && proof.taint == .firstParty)
        #expect(proof.observedAt == recorded && proof.time == .interval(start: from, end: nil))
        #expect(proof.source.id == person.id && proof.target.id == company.id)
        let stream = try await store.observeGraphCitedSource(id: proof.evidenceID, scope: scope, time: .asOf(from))
        var iterator = stream.makeAsyncIterator()
        let first = try await iterator.next()
        #expect(first != nil)
        #expect((first ?? nil) == nil)

        let ended = try await store.endWorksAt(
            id: created.id, expectedRevision: created.revision, person: person, company: company,
            end: .init(instant: to, zone: "UTC", precision: .instant), at: to.addingTimeInterval(1)
        ).relationship
        #expect(
            try await store.workplaceTarget(
                evidenceID: proof.evidenceID, scope: scope, time: .during(nil), action: .end) == nil)
        let historical = try await store.graphViewProjection(scope: scope, time: .asOf(from))
        let row = try #require(historical.rows.first)
        #expect(row.evidenceID == proof.evidenceID && row.status == .ended)
        #expect(row.observedAt == recorded && row.time == .interval(start: from, end: to))
        let location = try await store.graphEvidence(id: proof.evidenceID, scope: scope, time: .asOf(from))
        #expect(location?.source == .owner(relationshipID: ended.id, revision: ended.revision))
        for id in [person.id, company.id] {
            let query = GraphNeighborQuery(nodeID: id, scope: scope, time: .asOf(from))
            #expect(try await store.graphNeighbors(query).neighbors == [row])
            #expect(try await store.graphTimeline(query).rows == [row])
        }
        let outside: [GraphTimeFilter] = [
            .asOf(from.addingTimeInterval(-0.001)), .asOf(to),
            .during(DateInterval(start: start, end: from)), .during(DateInterval(start: to, duration: 10)),
        ]
        for time in outside {
            #expect(try await store.graphViewProjection(scope: scope, time: time).rows.isEmpty)
            #expect(try await store.graphEvidence(id: proof.evidenceID, scope: scope, time: time) == nil)
        }
        let inside = GraphTimeFilter.during(DateInterval(start: from, end: to))
        #expect(try await store.graphViewProjection(scope: scope, time: inside).rows == [row])
        _ = try await store.trashGraphIdentity(
            id: company.id, expectedRevision: company.revision, at: to.addingTimeInterval(2))
        #expect(try await store.graphViewProjection(scope: scope, time: inside).rows.isEmpty)
        #expect(try await store.graphEvidence(id: proof.evidenceID, scope: scope, time: .asOf(from)) == nil)
    }

    @Test func ownerScopeRequiresBothPermissionsAndNoLensSearchOrTags() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Taylor", at: start).identity
        let company = try await store.createGraphIdentity(kind: .company, displayName: "Fir", at: start).identity
        let edit = try await store.createWorksAt(
            person: person, company: company,
            start: .init(instant: start.addingTimeInterval(-60), zone: "UTC", precision: .instant),
            at: start.addingTimeInterval(1))
        func lens(_ query: String, tags: Set<String> = [], identities: Bool = true) async throws -> GraphEvidenceScope {
            try await store.graphSourceScope(
                query: query, tagPaths: tags, includeNotes: true, includeMeetings: true,
                ownerIdentities: identities, calendar: .current
            ).scope
        }
        let unrestricted = try await lens("")
        let rows = try await store.graphViewProjection(scope: unrestricted, time: .during(nil)).rows
        let proof = try #require(rows.first?.evidenceID)
        let beforeIdentity = GraphTimeFilter.asOf(start.addingTimeInterval(-1))
        #expect(try await store.graphEvidence(id: proof, scope: unrestricted, time: beforeIdentity) == nil)
        let denied = [
            try await lens("Taylor"), try await lens("", tags: ["work"]), try await lens("", identities: false),
            GraphEvidenceScope(notes: .all, meetings: .all, relationScopes: ["owner"]),
            GraphEvidenceScope(notes: .all, meetings: .all, ownerIdentities: true),
        ]
        for restricted in denied {
            #expect(try await store.graphViewProjection(scope: restricted, time: .during(nil)).rows.isEmpty)
            #expect(try await store.graphEvidence(id: proof, scope: restricted, time: .during(nil)) == nil)
            for action in [GraphWorkplaceAction.end, .remove] {
                #expect(
                    try await store.workplaceTarget(
                        evidenceID: proof, scope: restricted, time: .during(nil), action: action) == nil)
            }
        }
        _ = try await store.undoChangeSet(id: edit.changeSetID, at: start.addingTimeInterval(2))
        #expect(try await store.graphViewProjection(scope: unrestricted, time: .during(nil)).rows.isEmpty)
        #expect(try await store.graphEvidence(id: proof, scope: unrestricted, time: .during(nil)) == nil)
    }
}
