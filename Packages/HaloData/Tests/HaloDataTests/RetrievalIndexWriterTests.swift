import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct RetrievalIndexWriterTests {
    @Test func pagesPreserveExactAnchorsAndRepeatsKeepExistingVectors() async throws {
        try await withIndexedStore { store, _ in
            let date = try storeInstant("2026-12-01T09:00:00Z")
            let first = "# Header 0\n🚀 juniper\n"
            let sections = (1...9).map { "# Header \($0)\nJuniper \($0)\n" }
            let note = try await store.createNote(title: "Project", body: first + sections.joined(), at: date)
            let version = try #require(try await store.noteVersionID(id: note))
            let snapshot = try #require(try await store.snapshotNoteForRetrieval(id: note, versionID: version))
            #expect(try await store.publishRetrievalPage(snapshot) == .published(next: 8))
            try await store.withWrite { db in
                #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM retrieval_chunk") == 8)
                try db.execute(
                    sql: """
                        INSERT INTO semantic_space VALUES (1, 'm', 4);
                        INSERT INTO semantic_passage(chunk_id, start_offset, utf16_length, embedding)
                        SELECT id, 0, 1, zeroblob(4) FROM retrieval_chunk WHERE ordinal = 0
                        """)
            }
            #expect(try await store.publishRetrievalPage(snapshot) == .published(next: 8))
            #expect(try await store.publishRetrievalPage(snapshot, offset: 8) == .published(next: nil))
            try await store.withDatabase { db throws in
                #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM retrieval_chunk") == 10)
                #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM semantic_passage") == 1)
                let row = try #require(
                    try Row.fetchOne(
                        db, sql: "SELECT * FROM retrieval_span WHERE section_ordinal = 1"))
                #expect(row["source_start"] as Int == first.utf16.count)
                #expect(row["utf16_length"] as Int == sections[0].utf16.count)
                #expect(row["start_at"] as String == "2026-12-01T09:00:00.000Z")
                #expect(row["end_at"] as String? == nil)
                #expect(
                    try Int.fetchOne(db, sql: "SELECT count(*) FROM retrieval_fts WHERE retrieval_fts MATCH 'juniper'")
                        == 10)
            }
        }
    }

    @Test func olderPassageEndsAtItsActualSuccessorEvenAfterThinning() async throws {
        try await withIndexedStore { store, _ in
            let monday = try storeInstant("2026-12-01T09:00:00Z")
            let tuesday = try storeInstant("2026-12-02T09:00:00Z")
            let friday = try storeInstant("2026-12-05T09:00:00Z")
            let id = try await store.createNote(title: "Plan", body: "juniper", at: monday)
            let first = try #require(try await store.noteVersionID(id: id))
            let obsolete = try #require(try await store.snapshotNoteForRetrieval(id: id, versionID: first))
            try await store.commitNote(id: id, title: "Plan", body: "cedar", author: .owner, at: tuesday)
            let intermediate = try #require(try await store.noteVersionID(id: id))
            try await store.commitNote(id: id, title: "Plan", body: "spruce", author: .owner, at: friday)
            try await store.withWrite { db in
                try db.execute(sql: "DELETE FROM note_version WHERE id = ?", arguments: [intermediate])
            }
            #expect(try await store.publishRetrievalPage(obsolete) == .stale)
            let earlier = try #require(try await store.snapshotNoteForRetrieval(id: id, versionID: first))
            #expect(try await store.publishRetrievalPage(earlier) == .published(next: nil))
            try await store.withDatabase { db throws in
                #expect(
                    try String.fetchOne(db, sql: "SELECT valid_until FROM retrieval_chunk") == "2026-12-02T09:00:00Z")
                #expect(try String.fetchOne(db, sql: "SELECT body FROM retrieval_chunk") == "juniper")
            }
        }
    }

    @Test func sameSecondSupersessionHasNoSearchableHistoryInterval() async throws {
        try await withIndexedStore { store, _ in
            let date = try storeInstant("2026-12-01T09:00:00Z")
            let id = try await store.createNote(title: "Draft", body: "old", at: date)
            let first = try #require(try await store.noteVersionID(id: id))
            let snapshot = try #require(try await store.snapshotNoteForRetrieval(id: id, versionID: first))
            #expect(try await store.publishRetrievalPage(snapshot) == .published(next: nil))
            try await store.commitNote(id: id, title: "Draft", body: "new", author: .owner, at: date)
            #expect(try await store.snapshotNoteForRetrieval(id: id, versionID: first) == nil)
            #expect(try await store.publishRetrievalPage(snapshot) == .stale)
            try await store.withDatabase { db throws in
                #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM retrieval_chunk") == 0)
            }
        }
    }

    @Test func meetingPublishesMillisecondSpansAndRejectsStaleAndPriorSessionSnapshots() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let started = try storeInstant("2026-12-03T09:00:00Z")
        let meeting = try await finishedMeeting(store, at: started)
        try await store.replaceSegments(
            meetingID: meeting, track: .others,
            with: [
                .init(startMs: 112, endMs: 112, text: "🚀"),
                .init(startMs: 1_001, endMs: 1_005, text: "Juniper"),
            ], engine: "test", ms: 1)
        let original = try #require(try await store.snapshotMeetingForRetrieval(id: meeting))
        #expect(try await store.publishRetrievalPage(original) == .published(next: nil))
        try await store.withDatabase { db throws in
            let row = try #require(try Row.fetchOne(db, sql: "SELECT * FROM retrieval_chunk"))
            #expect(row["observed_at"] as String == "2026-12-03T09:00:00.112Z")
            #expect(row["taint"] as String == "mixed")
            let spans = try Row.fetchAll(db, sql: "SELECT * FROM retrieval_span ORDER BY window_start")
            #expect(spans.map { $0["window_start"] as Int } == [0, 3])
            #expect(spans.map { $0["start_at"] as String } == ["2026-12-03T09:00:00.112Z", "2026-12-03T09:00:01.001Z"])
            #expect(spans.map { $0["end_at"] as String? } == [nil, "2026-12-03T09:00:01.005Z"])
        }
        try await store.replaceSegments(
            meetingID: meeting, track: .others, with: [.init(startMs: 10, endMs: 50, text: "Replacement")],
            engine: "test", ms: 1)
        #expect(try await store.publishRetrievalPage(original) == .stale)
        let latest = try #require(try await store.snapshotMeetingForRetrieval(id: meeting))
        await store.close()
        try await store.open()
        #expect(try await store.publishRetrievalPage(latest) == .stale)
        try await store.withDatabase { db throws in
            #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM retrieval_chunk") == 0)
            #expect(
                try Int.fetchOne(db, sql: "SELECT count(*) FROM retrieval_fts WHERE retrieval_fts MATCH 'Juniper'") == 0
            )
        }
        await store.close()
    }
}
