import Foundation
import HaloCore
import Testing

@testable import Halo
@testable import HaloData

@Suite @MainActor struct GraphSnapshotTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let all = GraphEvidenceScope(notes: .all, meetings: .all)

    @Test func emptyPageWithContinuationRetainsTheLaterEligibleProof() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let target = try await store.createNote(title: "Plan", body: "Outline", at: start)
        let visible = try await store.createNote(title: "Visible", body: "[[Plan]]", at: start)
        _ = try await store.createNote(title: "Private", body: String(repeating: "[[Plan]] ", count: 64), at: start)
        try await store.withWrite { db in
            try db.execute(
                sql: "UPDATE edge_evidence SET id='z-visible' WHERE edge_id IN (SELECT id FROM edge WHERE src_key=?)",
                arguments: [NoteGraph.noteKey(visible)])
        }
        let scope = GraphEvidenceScope(notes: .only([target, visible]), meetings: .only([]))
        let first = try await store.graphViewProjection(scope: scope, time: .during(nil))
        #expect(first.rows.isEmpty && first.next != nil)
        let snapshot = try await GraphStore(store: store).load(scope: scope, time: .during(nil))
        #expect(snapshot.generation == first.generation)
        #expect(snapshot.proofs.map(\.id) == ["z-visible"])
        #expect(Set(snapshot.nodes.map(\.title)) == ["Plan", "Visible"])
    }

    @Test func proofDatesPreserveGapsAndDeduplicateAdjacency() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let cutoff = start.addingTimeInterval(60)
        let resume = start.addingTimeInterval(120)
        _ = try await store.createNote(title: "Plan", body: "Outline", at: start)
        let source = try await store.createNote(title: "Journal", body: "[[Plan]] and [[Plan]]", at: start)
        try await store.commitNote(id: source, title: "Journal", body: "Revised", author: .owner, at: cutoff)
        let later = try await store.createNote(title: "Follow-up", body: "[[Plan]]", at: resume)
        let snapshot = try await GraphStore(store: store).load(scope: all, time: .during(nil))
        #expect(snapshot.edges.count == 2)
        #expect(snapshot.proofs.count == 3)
        #expect(Set(snapshot.proofs.map(\.id)).count == 3)
        let authored = try #require(snapshot.edges.firstIndex { snapshot.nodes[$0.source].title == "Journal" })
        let edge = snapshot.edges[authored]
        #expect(snapshot.nodes[edge.target].title == "Plan")
        #expect(Array(snapshot.incidentEdges(at: edge.source)) == [authored])
        #expect(Set(snapshot.incidentEdges(at: edge.target)) == Set(snapshot.edges.indices))
        #expect(snapshot.proofs.prefix(2).allSatisfy { $0.edge == authored && $0.taint == .firstParty })
        #expect(snapshot.proofs.first?.time == .interval(start: start, end: cutoff))
        let endBoundary = snapshot.preview(.asOf(cutoff))
        #expect(!endBoundary.nodes.contains(true) && !endBoundary.edges.contains(true))
        let gap = snapshot.preview(.during(DateInterval(start: cutoff, end: resume)))
        #expect(!gap.nodes.contains(true) && !gap.edges.contains(true))
        let resumed = snapshot.preview(.asOf(resume))
        #expect(
            snapshot.edges.indices.filter { resumed.edges[$0] }.map { snapshot.nodes[snapshot.edges[$0].source].id }
                == [NoteGraph.noteKey(later)])
        #expect(resumed.nodes.filter { $0 }.count == 2)
    }

    @Test func changeAfterReadingFinalPageRejectsTheSnapshot() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        _ = try await store.createNote(title: "Plan", body: "Outline", at: start)
        let source = try await store.createNote(title: "Journal", body: "[[Plan]]", at: start)
        let graph = GraphStore(store: store)
        let removedAt = start.addingTimeInterval(60)
        await #expect(throws: StoreError.conflict) {
            try await graph.load(scope: all, time: .during(nil)) {
                _ = try await store.trashNote(id: source, at: removedAt)
            }
        }
        #expect(try await graph.load(scope: all, time: .during(nil)).edges.isEmpty)
    }

    @Test func invalidationAndCancellationRejectInFlightSnapshots() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let graph = GraphStore(store: fixture.store)
        await #expect(throws: StoreError.conflict) {
            try await graph.load(scope: all, time: .during(nil)) { await graph.invalidate() }
        }
        let scope = all
        let cancelled = Task {
            try await graph.load(scope: scope, time: .during(nil)) {
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try await graph.load(scope: scope, time: .during(nil)).nodes.isEmpty)
    }
}
