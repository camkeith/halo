import Foundation
import GRDB
import HaloCore
import Testing
import os

@testable import HaloData

@Suite struct GraphMentionTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let scope = GraphEvidenceScope(notes: .all, meetings: .all, ownerIdentities: true)

    @Test func repeatedUnicodeSpansRespectOwnerVisibilityAndPurge() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let owner = try await store.createGraphIdentity(kind: .person, displayName: "José Li", at: start)
        let note = try await store.createNote(title: "Plan", body: "😀 Jose Li, José Li", at: start)
        let matches = [3..<10, 12..<19].map { GraphNoteMentionMatch(personID: owner.identity.id, range: $0) }
        for _ in 0..<2 {
            let snapshot = try #require(try await store.snapshotGraphNoteMentions(id: note))
            try await store.publishGraphNoteMentions(snapshot, matches: matches)
        }
        let query = GraphNeighborQuery(
            nodeID: owner.identity.id, scope: scope, time: .during(nil), includeMentions: true)
        let rows = try await store.graphTimeline(query).rows
        #expect(rows.count == 2)
        let evidence = try #require(rows.first?.evidenceID)
        let restricted = GraphEvidenceScope(notes: .all, meetings: .all)
        #expect(try await store.graphEvidence(id: evidence, scope: restricted, time: .during(nil)) == nil)
        let undo = try await store.undoChangeSet(id: owner.changeSetID, at: start.addingTimeInterval(1))
        #expect(try await store.graphEvidence(id: evidence, scope: scope, time: .during(nil)) == nil)
        let redo = try #require(undo.recordedChangeSetID)
        _ = try await store.undoChangeSet(id: redo, at: start.addingTimeInterval(2))
        #expect(try await store.graphTimeline(query).rows == rows)
        try await store.deleteNoteNow(id: note)
        #expect(try await store.graphEvidence(id: evidence, scope: scope, time: .during(nil)) == nil)
        #expect(try await store.ownerGraphIdentity(id: owner.identity.id) == owner.identity)
    }

    @Test func interruptionRollsBackAndVersionsRemainIndependent() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Sam Li", at: start)
        let note = try await store.createNote(title: "Plan", body: "Sam Li Sam Li", at: start)
        let matches = [0..<6, 7..<13].map { GraphNoteMentionMatch(personID: person.identity.id, range: $0) }
        let first = try #require(try await store.snapshotGraphNoteMentions(id: note))
        let checks = OSAllocatedUnfairLock(initialState: 0)
        await #expect(throws: CancellationError.self) {
            try await store.publishGraphNoteMentions(first, matches: matches) {
                checks.withLock {
                    $0 += 1
                    return $0 < 7
                }
            }
        }
        #expect(try await store.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM mention") } == 0)
        let retry = try #require(try await store.snapshotGraphNoteMentions(id: note))
        try await store.publishGraphNoteMentions(retry, matches: matches)
        try await store.commitNote(
            id: note, title: "Plan", body: "Sam Li Sam Li!", author: .owner, at: start.addingTimeInterval(1))
        let edited = try #require(try await store.snapshotGraphNoteMentions(id: note))
        try await store.publishGraphNoteMentions(edited, matches: matches)
        #expect(try await store.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM mention") } == 4)
    }

    @Test func ambiguousSingleAndStaleMatchesAreRejected() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let owner = try await store.createGraphIdentity(kind: .person, displayName: "José Li", at: start)
        _ = try await store.createGraphIdentity(kind: .person, displayName: "José", at: start)
        let note = try await store.createNote(title: "Plan", body: "😀 Jose Li", at: start)
        let snapshot = try #require(try await store.snapshotGraphNoteMentions(id: note))
        #expect(snapshot.people == [owner.identity])
        let match = GraphNoteMentionMatch(personID: owner.identity.id, range: 3..<10)
        await #expect(throws: StoreError.invalidText) {
            try await store.publishGraphNoteMentions(
                snapshot, matches: [.init(personID: owner.identity.id, range: 1..<10)])
        }
        await #expect(throws: CancellationError.self) {
            try await store.publishGraphNoteMentions(snapshot, matches: [match], mayProceed: { false })
        }
        try await store.commitNote(
            id: note, title: "Plan", body: "😀 Jose Li!", author: .owner, at: start.addingTimeInterval(1))
        await #expect(throws: StoreError.conflict) {
            try await store.publishGraphNoteMentions(snapshot, matches: [match])
        }
        let current = try #require(try await store.snapshotGraphNoteMentions(id: note))
        _ = try await store.createGraphIdentity(kind: .person, displayName: "JOSE  LI", at: start)
        #expect(try await store.snapshotGraphNoteMentions(id: note)?.people.isEmpty == true)
        await #expect(throws: StoreError.conflict) {
            try await store.publishGraphNoteMentions(current, matches: [match])
        }
    }

    @Test func publishedMentionRequiresAUniqueNameAtTheRequestedTime() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let original = try await store.createGraphIdentity(kind: .person, displayName: "José Li", at: start).identity
        let note = try await store.createNote(title: "Plan", body: "😀 Jose Li", at: start)
        let snapshot = try #require(try await store.snapshotGraphNoteMentions(id: note))
        try await store.publishGraphNoteMentions(snapshot, matches: [.init(personID: original.id, range: 3..<10)])
        let current: GraphTimeFilter = .during(nil)
        let prior: GraphTimeFilter = .asOf(start.addingTimeInterval(1))
        let query = GraphNeighborQuery(nodeID: original.id, scope: scope, time: current, includeMentions: true)
        let oldEvidence = try #require(try await store.graphTimeline(query).rows.first?.evidenceID)

        let duplicate = try await store.createGraphIdentity(
            kind: .person, displayName: "JOSE  LI", at: start.addingTimeInterval(2)
        ).identity
        #expect(try await store.graphTimeline(query).rows.isEmpty)
        #expect(try await store.graphEvidence(id: oldEvidence, scope: scope, time: current) == nil)
        #expect(try await store.graphEvidence(id: oldEvidence, scope: scope, time: prior) != nil)

        _ = try await store.renameGraphIdentity(
            id: original.id, expectedRevision: original.revision, to: "Morgan Li", at: start.addingTimeInterval(3))
        let newSnapshot = try #require(try await store.snapshotGraphNoteMentions(id: note))
        try await store.publishGraphNoteMentions(newSnapshot, matches: [.init(personID: duplicate.id, range: 3..<10)])
        let latest = try await store.graphViewProjection(scope: scope, time: current).rows
        #expect(latest.map(\.target.id) == [duplicate.id])
        #expect(try await store.graphViewProjection(scope: scope, time: prior).rows.map(\.target.id) == [original.id])
    }
}
