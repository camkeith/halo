import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct RetrievalBackfillTests {
    @Test func restartsDuringSourceScanAndMidwayThroughAVersion() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let date = try storeInstant("2026-12-01T09:00:00Z")
        let predecessor = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v23-knowledge-graph")
        try await predecessor.open()
        let body = (0..<10).map { "# Section \($0)\nJuniper \($0)\n" }.joined()
        let note = try await predecessor.createNote(title: "Long note", body: body, at: date)
        for number in 0..<33 {
            _ = try await predecessor.createNote(title: "Note \(number)", body: "seed", at: date)
        }
        await predecessor.close()

        let store = fixture.store()
        try await store.open()
        #expect(try await store.advanceRetrievalBackfill { true } == .seeded(scanned: 0))
        #expect(try await store.advanceRetrievalBackfill { true } == .seeded(scanned: 32))
        await store.close()
        try await store.open()
        #expect(try await store.advanceRetrievalBackfill { true } == .seeded(scanned: 2))
        #expect(try await store.advanceRetrievalBackfill { true } == .seeded(scanned: 0))

        var reachedPartialPage = false
        for _ in 0..<150 {
            #expect(try await store.advanceRetrievalBackfill { true } == .projected)
            let count = try await countChunks(store, id: note)
            if count == 8 {
                reachedPartialPage = true
                break
            }
        }
        try #require(reachedPartialPage)
        await store.close()
        try await store.open()
        #expect(try await store.advanceRetrievalBackfill { true } == .projected)
        #expect(try await countChunks(store, id: note) == 10)
        try await drain(store, limit: 150)
        #expect(try await countChunks(store, id: note) == 10)
        await store.close()
    }

    @Test func parksBeforeWritingAndReschedulesEditsAndRestoresAfterSeeding() async throws {
        try await withIndexedStore { store, _ in
            try await drain(store)
            let monday = try storeInstant("2026-12-01T09:00:00Z")
            let tuesday = try storeInstant("2026-12-02T09:00:00Z")
            let body = (0..<10).map { "# Section \($0)\nEarlier \($0)\n" }.joined()
            let note = try await store.createNote(title: "Draft", body: body, at: monday)
            let version = try #require(try await store.noteVersionID(id: note))
            await #expect(throws: RetrievalProjectionParked.self) {
                try await store.snapshotNoteForRetrieval(id: note, versionID: version) { false }
            }
            #expect(try await store.advanceRetrievalBackfill { !store.isInWriteTransaction } == .parked)
            #expect(try await countChunks(store, id: note) == 0)
            await #expect(throws: CancellationError.self) {
                try await Task {
                    withUnsafeCurrentTask { $0?.cancel() }
                    return try await store.advanceRetrievalBackfill { true }
                }.value
            }
            for _ in 0..<3 {
                _ = try await store.advanceRetrievalBackfill { true }
                if try await countChunks(store, id: note) == 8 { break }
            }
            #expect(try await countChunks(store, id: note) == 8)
            try await store.commitNote(id: note, title: "Draft", body: "Current", author: .owner, at: tuesday)
            try await drain(store)
            try await store.withDatabase { db throws in
                let history = "SELECT count(*) FROM retrieval_chunk WHERE valid_until IS NOT NULL"
                let current = "SELECT body FROM retrieval_chunk WHERE valid_until IS NULL"
                #expect(try Int.fetchOne(db, sql: history) == 10)
                #expect(try String.fetchOne(db, sql: current) == "Current")
            }
            try await store.trashNote(id: note, at: tuesday)
            #expect(try await store.advanceRetrievalBackfill { true } == .idle)
            try await store.restoreNote(id: note, at: tuesday)
            #expect(try await store.advanceRetrievalBackfill { true } == .projected)
            try await drain(store)
            #expect(try await countChunks(store, id: note) == 11)
            try await store.commitNote(id: note, title: "Draft", body: "Forget", author: .owner, at: Date())
            try await store.deleteNoteNow(id: note)
            #expect(try await store.advanceRetrievalBackfill { true } == .idle)
            #expect(try await countChunks(store, id: note) == 0)
        }
    }

    @Test func meetingReplacementAndRedactionRefreshExistingProjection() async throws {
        try await withIndexedStore { store, _ in
            try await drain(store)
            let date = try storeInstant("2026-12-03T09:00:00Z")
            let meeting = try await finishedMeeting(store, at: date)
            try await store.replaceSegments(
                meetingID: meeting, track: .others, with: [.init(startMs: 10, endMs: 50, text: "Earlier")],
                engine: "test", ms: 1)
            try await drain(store)
            #expect(try await countChunks(store, id: meeting) == 1)
            try await store.replaceSegments(
                meetingID: meeting, track: .others, with: [.init(startMs: 10, endMs: 50, text: "Replacement")],
                engine: "test", ms: 1)
            #expect(try await countChunks(store, id: meeting) == 0)
            try await drain(store)
            let blockID = try await store.withDatabase { db throws in
                #expect(try String.fetchOne(db, sql: "SELECT body FROM retrieval_chunk") == "Replacement")
                let earlier = "SELECT count(*) FROM retrieval_fts WHERE retrieval_fts MATCH 'Earlier'"
                #expect(try Int.fetchOne(db, sql: earlier) == 0)
                return try #require(try String.fetchOne(db, sql: "SELECT block_id FROM retrieval_span"))
            }
            try await store.redactMeetingSegment(meetingID: meeting, segmentID: blockID)
            try await drain(store)
            #expect(try await countChunks(store, id: meeting) == 0)
        }
    }

    private func countChunks(_ store: LocalStore, id: String) async throws -> Int {
        try await store.withDatabase { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM retrieval_chunk WHERE source_id=?", arguments: [id]) ?? 0
        }
    }

    private func drain(_ store: LocalStore, limit: Int = 16) async throws {
        for _ in 0..<limit {
            if try await store.advanceRetrievalBackfill(mayProceed: { true }) == .idle { return }
        }
        Issue.record("Backfill did not drain within \(limit) steps")
    }
}
