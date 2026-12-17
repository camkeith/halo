import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct GraphNoteWorkTests {
    @Test func upgradeSeedsExistingNotesAndKeepsNewWorkAfterReopen() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v25-ask-retrieval-lineage")
        try await old.open()
        let now = Date.now
        let kept = try await old.createNote(title: "Kept", body: "Rail", at: now)
        let trashed = try await old.createNote(title: "Trashed", body: "Road", at: now)
        _ = try await old.trashNote(id: trashed, at: now)
        await old.close()

        let store = fixture.store()
        try await store.open()
        #expect(try await queuedRevision(store, note: kept) == nil)
        await #expect(throws: CancellationError.self) { try await store.seedGraphNoteWork(mayProceed: { false }) }
        #expect(try await store.seedGraphNoteWork(mayProceed: { true }))
        #expect(try await queuedRevision(store, note: kept) == store.noteVersionID(id: kept))
        #expect(try await queuedRevision(store, note: trashed) == nil)
        await store.close()
        try await store.open()
        #expect(try await !store.seedGraphNoteWork(mayProceed: { true }))
        try await store.commitNote(
            id: kept, title: "Kept", body: "New rail", author: .owner, at: now.addingTimeInterval(60))
        #expect(try await queuedRevision(store, note: kept) == store.noteVersionID(id: kept))
    }

    @Test func undoAndRestoreQueueTheActualVersionAndHistoryRemovalKeepsIt() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let now = Date.now
        let note = try await store.createNote(title: "Plan", body: "Rail", at: now)
        let first = try #require(try await store.noteVersionID(id: note))
        #expect(try await queuedRevision(store, note: note) == first)
        let edit = try await store.commitNote(
            id: note, title: "Plan", body: "Road", author: .owner, at: now.addingTimeInterval(60))
        let version = try #require(try await store.noteVersionID(id: note))
        #expect(version != first)
        #expect(try await queuedRevision(store, note: note) == version)
        _ = try await store.undoChangeSet(id: edit, at: now.addingTimeInterval(120))
        let undone = try #require(try await store.noteVersionID(id: note))
        #expect(undone != version)
        #expect(try await queuedRevision(store, note: note) == undone)
        try await store.removeNoteHistory(id: note)
        #expect(try await queuedRevision(store, note: note) == undone)
        _ = try await store.trashNote(id: note, at: now.addingTimeInterval(180))
        #expect(try await queuedRevision(store, note: note) == nil)
        _ = try await store.restoreNote(id: note, at: now.addingTimeInterval(240))
        #expect(try await queuedRevision(store, note: note) == undone)
    }

    private func queuedRevision(_ store: LocalStore, note: String) async throws -> String? {
        try await store.withDatabase { db in
            try String.fetchOne(
                db, sql: "SELECT revision FROM graph_work WHERE kind='note' AND source_id=?", arguments: [note])
        }
    }
}
