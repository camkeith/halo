import Foundation
import HaloCore
import HaloData
import Testing

@testable import Halo

@Suite @MainActor struct GraphOwnerRelationshipReadTests {
    @Test func ownerRowsDoNotOpenCitationsOrCountAsNotesOrMeetings() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Taylor", at: start).identity
        let company = try await store.createGraphIdentity(kind: .company, displayName: "Fir", at: start).identity
        let relation = try await store.createWorksAt(
            person: person, company: company, start: .init(instant: start, zone: "UTC", precision: .instant),
            at: start.addingTimeInterval(1))
        let model = GraphOwnerTimelineModel()
        let observation = Task { await model.observe(store) }
        defer { observation.cancel() }
        try await waitUntil { model.observing }
        await model.load(model.request, from: store, identityID: person.id)
        let row = try #require(model.rows.first)
        #expect(row.evidenceKind == .owner)
        #expect(model.citation(for: row.evidenceID) == nil)
        let snapshot = try await GraphStore(store: store).load(scope: GraphOwnerTimelineModel.scope, time: .during(nil))
        #expect(snapshot.edges.count == 1 && snapshot.proofs.count == 1)
        #expect(snapshot.proofs.first?.source == .owner)
        let timeline = try await GraphActivityTimeline.build(snapshot: snapshot, calendar: .current)
        #expect(timeline.buckets.isEmpty)

        #expect(model.canEditWorkplace(row, action: .end))
        #expect(model.canEditWorkplace(row, action: .remove))
        model.apply(.asOf(start))
        await model.load(model.request, from: store, identityID: person.id)
        let historicalRow = try #require(model.rows.first)
        #expect(!model.canEditWorkplace(historicalRow, action: .end))
        #expect(!model.canEditWorkplace(historicalRow, action: .remove))

        let end = start.addingTimeInterval(60)
        let requestBeforeEnd = model.request
        _ = try await store.endWorksAt(
            id: relation.relationship.id, expectedRevision: relation.relationship.revision, person: person,
            company: company, end: .init(instant: end, zone: "UTC", precision: .instant),
            at: end.addingTimeInterval(1))
        try await waitUntil { model.request > requestBeforeEnd }
        model.apply(.during(nil))
        await model.load(model.request, from: store, identityID: person.id)
        let endedRow = try #require(model.rows.first)
        #expect(endedRow.status == .ended)
        #expect(!model.canEditWorkplace(endedRow, action: .end))
        #expect(model.canEditWorkplace(endedRow, action: .remove))
    }
}
