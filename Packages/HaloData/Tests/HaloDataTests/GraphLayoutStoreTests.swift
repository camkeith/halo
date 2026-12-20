import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct GraphLayoutStoreTests {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    private func access(_ store: LocalStore, allowed: Bool = true) async throws -> GraphLayoutAccess {
        let presentation = await store.graphPresentationFence.presentationID
        return GraphLayoutAccess(
            scope: GraphEvidenceScope(notes: .all, meetings: .only([]), ownerIdentities: allowed),
            time: .during(nil), generation: try await store.vaultExportGeneration(),
            presentationID: try #require(presentation))
    }

    @Test func upgradeReopenAndCompareAndSwap() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v31-graph-meeting-roots")
        try await old.open()
        let id = try await old.createGraphIdentity(kind: .person, displayName: "Sam", at: date).identity.id
        await old.close()
        let store = fixture.store()
        try await store.open()
        let web = GraphLayoutPosition(id: id, x: 12, y: -3, pinned: false)
        let strata = GraphLayoutPosition(id: id, x: 4, y: nil, pinned: true)
        let first = try await store.checkpointGraphLayout(.web, positions: [web], access: access(store))
        let before = try await access(store)
        #expect(first == before.generation)
        let repeatWrite = try await store.checkpointGraphLayout(.web, positions: [web], access: before)
        #expect(repeatWrite == first)
        let pin = try await store.setGraphPin(.strata, position: strata, access: before, at: date)
        #expect(try await store.vaultExportGeneration() == pin.generation)
        await #expect(throws: StoreError.conflict) {
            try await store.checkpointGraphLayout(.web, positions: [web], access: before)
        }
        for _ in 0..<2 {
            await store.close()
            try await store.open()
            let current = try await access(store)
            #expect(try await store.graphLayout(.web, ids: [id], access: current) == [web])
            #expect(try await store.graphLayout(.strata, ids: [id], access: current) == [strata])
        }
        let free = GraphLayoutPosition(id: id, x: 4, y: nil, pinned: false)
        let moved = GraphLayoutPosition(id: id, x: 99, y: nil, pinned: false)
        _ = try await store.checkpointGraphLayout(.strata, positions: [moved], access: access(store))
        #expect(try await store.graphLayout(.strata, ids: [id], access: access(store)) == [strata])
        let unpin = try await store.setGraphPin(.strata, position: free, access: access(store), at: date)
        _ = try await store.checkpointGraphLayout(.strata, positions: [moved], access: access(store))
        let undo = try await store.undoChangeSet(id: unpin.changeSetID, at: date)
        #expect(try await store.graphLayout(.strata, ids: [id], access: access(store)) == [strata])
        _ = try await store.undoChangeSet(id: #require(undo.recordedChangeSetID), at: date)
        #expect(try await store.graphLayout(.strata, ids: [id], access: access(store)) == [moved])
        let conflict = try await store.undoChangeSet(id: pin.changeSetID, at: date)
        #expect(conflict.keptFields == ["pin"])
        await store.close()
    }

    @Test func rejectsInvalidDeniedAndCancelledWrites() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await store.createGraphIdentity(kind: .person, displayName: "Sam", at: date).identity.id
        let current = try await access(store)
        let valid = GraphLayoutPosition(id: id, x: 0, y: 1, pinned: true)
        for value in [Double.nan, .infinity, -.infinity, 1e10] {
            let invalid = GraphLayoutPosition(id: id, x: value, y: 1, pinned: true)
            await #expect(throws: StoreError.conflict) {
                try await store.setGraphPin(.web, position: invalid, access: current, at: date)
            }
        }
        await #expect(throws: StoreError.conflict) {
            try await store.setGraphPin(.strata, position: valid, access: current, at: date)
        }
        await #expect(throws: StoreError.conflict) {
            try await store.setGraphPin(.web, position: valid, access: access(store, allowed: false), at: date)
        }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.setGraphPin(.web, position: valid, access: current, at: date)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try await store.graphLayout(.web, ids: [id], access: current).isEmpty)
        await store.close()
    }

    @Test func evidenceAndNodeRetirementEraseUndo() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let target = try await store.createNote(title: "Plan", body: "Rail", at: date)
        let source = try await store.createNote(title: "Journal", body: "See [[Plan]]", at: date)
        let key = NoteGraph.noteKey(target)
        let position = GraphLayoutPosition(id: key, x: 23, y: 35, pinned: true)
        let first = try await store.setGraphPin(.web, position: position, access: access(store), at: date)
        try await store.reindexNote(id: source)
        #expect(try await store.graphLayout(.web, ids: [key], access: access(store)) == [position])
        let edit = date.addingTimeInterval(60)
        try await store.commitNote(id: source, title: "Journal", body: "Still [[Plan]]", author: .owner, at: edit)
        let stale = try await access(store)
        try await store.removeNoteHistory(id: source)
        await #expect(throws: StoreError.conflict) {
            try await store.setGraphPin(.web, position: position, access: stale, at: edit)
        }
        #expect(try await store.graphLayout(.web, ids: [key], access: access(store)).isEmpty)
        let second = try await store.setGraphPin(.web, position: position, access: access(store), at: edit)
        try await store.deleteNoteNow(id: target)
        for set in [first.changeSetID, second.changeSetID] {
            let result = try await store.undoChangeSet(id: set, at: date)
            #expect(result.state == .tombstone)
        }
        let count = try await store.withDatabase { db in
            try Int.fetchOne(
                db,
                sql:
                    "SELECT (SELECT count(*) FROM graph_layout)+count(*) FROM change_field WHERE object_kind='graphPin'"
            )
        }
        #expect(count == 0)
        await store.close()
    }
}
