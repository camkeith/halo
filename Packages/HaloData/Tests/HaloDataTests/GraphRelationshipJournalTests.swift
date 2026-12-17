import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct GraphRelationshipJournalTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func bound(_ seconds: TimeInterval) -> GraphRelationshipBound {
        GraphRelationshipBound(instant: now.addingTimeInterval(seconds), zone: "UTC", precision: .instant)
    }

    private func current(_ store: LocalStore, _ id: String) async throws -> GraphOwnerRelationship? {
        try await store.withDatabase { db in try GraphRelationshipJournal.current(db, id: id) }
    }

    @Test func endAndAdjacentWorkplacesPreserveIndependentIntervals() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Pat", at: now).identity
        let company = try await store.createGraphIdentity(kind: .company, displayName: "Oak", at: now).identity
        let other = try await store.createGraphIdentity(kind: .company, displayName: "Pine", at: now).identity
        let utc = try #require(TimeZone(secondsFromGMT: 0))
        let start = GraphRelationshipBound(
            instant: Date(timeIntervalSince1970: 0), zone: utc.identifier, precision: .day, phrase: "1 January 1970")
        let create = try await store.createWorksAt(person: person, company: company, start: start, at: now)
        let r = create.relationship
        #expect(try await current(store, r.id) == r)
        #expect(r.start == start)
        let parallel = try await store.createWorksAt(person: person, company: other, start: start, at: now)
        await #expect(throws: StoreError.conflict) {
            try await store.createWorksAt(person: person, company: company, start: bound(0), at: now)
        }
        await #expect(throws: StoreError.invalidQuery) {
            try await store.endWorksAt(
                id: r.id, expectedRevision: r.revision, person: person, company: company, end: start, at: now)
        }
        let end = try await store.endWorksAt(
            id: r.id, expectedRevision: r.revision, person: person, company: company, end: bound(0.5), at: now)
        #expect(end.relationship.id == r.id && end.relationship.revision != r.revision)
        #expect(try await current(store, r.id) == end.relationship)
        await #expect(throws: StoreError.conflict) {
            try await store.createWorksAt(person: person, company: company, start: bound(0.499), at: now)
        }
        _ = try await store.createWorksAt(person: person, company: company, start: bound(0.5), at: now)
        await #expect(throws: StoreError.conflict) {
            try await store.undoChangeSet(id: end.changeSetID, at: now)
        }
        #expect(try await current(store, r.id) == end.relationship)
        #expect(try await current(store, parallel.relationship.id) == parallel.relationship)
    }

    @Test func staleEndpointsRevisionsAndInvalidBoundsCannotChangeTheAssertion() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Pat", at: now).identity
        let company = try await store.createGraphIdentity(kind: .company, displayName: "Oak", at: now).identity
        for invalid in [
            GraphRelationshipBound(instant: now, zone: "invalid", precision: .instant),
            GraphRelationshipBound(instant: now, zone: "UTC", precision: .day),
        ] {
            await #expect(throws: StoreError.invalidQuery) {
                try await store.createWorksAt(person: person, company: company, start: invalid, at: now)
            }
        }
        let edit = try await store.createWorksAt(person: person, company: company, start: bound(0), at: now)
        let r = edit.relationship
        await #expect(throws: StoreError.conflict) {
            try await store.endWorksAt(
                id: r.id, expectedRevision: "old", person: person, company: company, end: bound(1), at: now)
        }
        _ = try await store.renameGraphIdentity(id: company.id, expectedRevision: company.revision, to: "Elm", at: now)
        await #expect(throws: StoreError.conflict) {
            try await store.endWorksAt(
                id: r.id, expectedRevision: r.revision, person: person, company: company, end: bound(1), at: now)
        }
        #expect(try await current(store, r.id) == r)
        _ = try await store.trashGraphIdentity(id: person.id, expectedRevision: person.revision, at: now)
        #expect(try await current(store, r.id) == nil)
    }

    @Test func detachedOwnerEvidenceCannotBeReadOrEnded() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Pat", at: now).identity
        let company = try await store.createGraphIdentity(kind: .company, displayName: "Oak", at: now).identity
        let edit = try await store.createWorksAt(person: person, company: company, start: bound(0), at: now)
        let r = edit.relationship
        try await store.withWrite { db in
            try db.execute(
                sql: """
                    DELETE FROM graph_dependency WHERE member_id IN (
                        SELECT l.primary_member FROM graph_lineage l JOIN entity e ON e.lineage_id=l.id
                        WHERE e.node_key=?
                    )
                    """, arguments: [company.id])
        }
        #expect(try await current(store, r.id) == nil)
        await #expect(throws: StoreError.conflict) {
            try await store.endWorksAt(
                id: r.id, expectedRevision: r.revision, person: person, company: company, end: bound(1), at: now)
        }
    }

    @Test func redoCannotReviveAnOverlappingWorkplaceOrDuplicateEvidence() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Pat", at: now).identity
        let company = try await store.createGraphIdentity(kind: .company, displayName: "Oak", at: now).identity
        let original = try await store.createWorksAt(person: person, company: company, start: bound(0), at: now)
        let undo = try await store.undoChangeSet(id: original.changeSetID, at: now)
        let redo = try #require(undo.recordedChangeSetID)
        #expect(try await current(store, original.relationship.id) == nil)
        let replacement = try await store.createWorksAt(person: person, company: company, start: bound(1), at: now)
        await #expect(throws: StoreError.conflict) {
            try await store.undoChangeSet(id: redo, at: now)
        }
        #expect(try await current(store, original.relationship.id) == nil)
        #expect(try await current(store, replacement.relationship.id) == replacement.relationship)
        try await store.withDatabase { db throws in
            #expect(
                try String.fetchAll(db, sql: "SELECT id FROM edge WHERE expired_at IS NULL") == [
                    replacement.relationship.id
                ])
            #expect(try Int.fetchAll(db, sql: "SELECT count(*) FROM edge_evidence GROUP BY edge_id") == [1, 1])
            #expect(
                try String.fetchOne(db, sql: "SELECT undo_state FROM change_set WHERE id=?", arguments: [redo])
                    == "available")
            #expect(
                try Int.fetchOne(db, sql: "SELECT count(*) FROM change_field WHERE object_kind='graph_relationship'")
                    == 3)
        }
    }

    @Test func removalChecksBothEndpointsAndUndoCannotOverlapAReplacement() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Pat", at: now).identity
        let company = try await store.createGraphIdentity(kind: .company, displayName: "Oak", at: now).identity
        let original = try await store.createWorksAt(person: person, company: company, start: bound(0), at: now)
            .relationship
        let stale = GraphWorkplaceTarget(relationship: original, person: person, company: company)
        let renamed = try #require(
            try await store.renameGraphIdentity(
                id: person.id, expectedRevision: person.revision, to: "Pat Lee", at: now)
        ).identity
        await #expect(throws: StoreError.conflict) { try await store.removeWorksAt(stale, at: now) }
        let target = GraphWorkplaceTarget(relationship: original, person: renamed, company: company)
        let updated = try #require(
            try await store.renameGraphIdentity(
                id: company.id, expectedRevision: company.revision, to: "Elm", at: now)
        ).identity
        await #expect(throws: StoreError.conflict) { try await store.removeWorksAt(target, at: now) }
        let fresh = GraphWorkplaceTarget(relationship: original, person: renamed, company: updated)
        let removed = try await store.removeWorksAt(fresh, at: now)
        await #expect(throws: StoreError.conflict) { try await store.removeWorksAt(fresh, at: now) }
        let replacement = try await store.createWorksAt(person: renamed, company: updated, start: bound(1), at: now)
        await #expect(throws: StoreError.conflict) {
            try await store.undoChangeSet(id: removed.changeSetID, at: now)
        }
        #expect(try await current(store, original.id) == nil)
        #expect(try await current(store, replacement.relationship.id) == replacement.relationship)
        let trash = try await store.trashGraphIdentity(id: updated.id, expectedRevision: updated.revision, at: now)
        try await store.deleteGraphIdentityNow(id: updated.id, expectedRevision: trash.identity.revision)
        let undo = try await store.undoChangeSet(id: removed.changeSetID, at: now)
        #expect(undo.state == .tombstone)
    }

    @Test func stackedUndoRedoAndEndpointErasureRetireEveryRelationshipVersion() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Pat", at: now).identity
        let company = try await store.createGraphIdentity(kind: .company, displayName: "Oak", at: now).identity
        let create = try await store.createWorksAt(person: person, company: company, start: bound(0), at: now)
        let r = create.relationship
        let end = try await store.endWorksAt(
            id: r.id, expectedRevision: r.revision, person: person, company: company, end: bound(1), at: now)
        let undoEnd = try await store.undoChangeSet(id: end.changeSetID, at: now)
        #expect(try await current(store, r.id) == r)
        let undoCreate = try await store.undoChangeSet(id: create.changeSetID, at: now)
        #expect(try await current(store, r.id) == nil)
        let redoCreate = try #require(undoCreate.recordedChangeSetID)
        let redoEnd = try #require(undoEnd.recordedChangeSetID)
        let restored = try await store.undoChangeSet(id: redoCreate, at: now)
        #expect(try await current(store, r.id) == r)
        let reended = try await store.undoChangeSet(id: redoEnd, at: now)
        #expect(try await current(store, r.id) == end.relationship)
        let trash = try await store.trashGraphIdentity(id: company.id, expectedRevision: company.revision, at: now)
        try await store.deleteGraphIdentityNow(id: company.id, expectedRevision: trash.identity.revision)
        #expect(try await store.ownerGraphIdentity(id: person.id) == person)
        let versions = [
            create.changeSetID, end.changeSetID, redoCreate, redoEnd,
            try #require(restored.recordedChangeSetID), try #require(reended.recordedChangeSetID),
        ]
        for set in versions {
            let undo = try await store.undoChangeSet(id: set, at: now)
            #expect(undo.state == .tombstone)
        }
        try await store.withDatabase { db throws in
            for table in ["edge", "edge_evidence", "graph_dependency", "graph_edge_lineage"] {
                #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM \(table)") == 0)
            }
            #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM graph_membership") == 1)
            #expect(
                try Int.fetchOne(db, sql: "SELECT count(*) FROM change_field WHERE object_kind='graph_relationship'")
                    == 0)
            #expect(try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty)
        }
    }
}
