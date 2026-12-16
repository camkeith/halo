import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct BackfillStoreTests {
    @Test func preIndexNotesComeOldestFirstAndReindexIsIdempotent() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let middle = try await store.createNote(
            title: "Middle", body: "[[Oldest]]", at: try storeInstant("2026-11-02T09:00:00Z"))
        let oldest = try await store.createNote(
            title: "Oldest", body: "x", at: try storeInstant("2026-11-01T09:00:00Z"))
        let newest = try await store.createNote(
            title: "Newest", body: "[[Middle]] [[Nobody]]", at: try storeInstant("2026-11-03T09:00:00Z"))
        try await store.trashNote(id: newest, at: try storeInstant("2026-11-04T09:00:00Z"))
        #expect(try await store.notesNeedingIndex(limit: 10) == [oldest, middle, newest])
        #expect(try await store.notesNeedingIndex(limit: 2) == [oldest, middle])

        // No indexer yet: a reindex writes nothing.
        try await store.reindexNote(id: middle)
        #expect(try await store.notesNeedingIndex(limit: 10) == [oldest, middle, newest])

        await store.setNoteIndexer(FakeNoteIndexer())
        try await store.reindexNote(id: middle)
        #expect(try await store.notesNeedingIndex(limit: 10) == [oldest, newest])
        #expect(try await store.backlinks(noteID: oldest).map(\.sourceNoteID) == [middle])
        let stamps = try await indexStamps(store, noteID: middle)
        #expect(stamps.indexedAt == "2026-11-02T09:00:00Z")

        let edges = try await rowCount(store, "SELECT COUNT(*) FROM edge")
        let evidence = try await rowCount(store, "SELECT COUNT(*) FROM edge_evidence")
        try await store.reindexNote(id: middle)
        #expect(try await rowCount(store, "SELECT COUNT(*) FROM edge") == edges)
        #expect(try await rowCount(store, "SELECT COUNT(*) FROM edge_evidence") == evidence)

        try await store.reindexNote(id: oldest)
        try await store.reindexNote(id: newest)
        #expect(try await store.notesNeedingIndex(limit: 10).isEmpty)
        #expect(try await store.outgoingLinks(noteID: newest).map(\.targetNoteID) == [middle, nil])
    }
}
