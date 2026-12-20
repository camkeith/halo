import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct RetrievalMeetingProjectionTests {
    @Test func sameTrackKeepsEachInstantAndTheStrongestProvenance() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let start = try meetingDate("2026-12-03T09:00:00Z")
        let id = try await finishedMeeting(store, at: start)
        try await store.addSpan(
            meetingID: id, MeetingSpan(track: .me, startMs: 500, endMs: 800, reason: .speakers))
        try await store.replaceSegments(
            meetingID: id, track: .others, with: [.init(startMs: 500, endMs: 700, text: "Other")], engine: "test", ms: 1
        )
        try await store.replaceSegments(
            meetingID: id, track: .me,
            with: [
                .init(startMs: 0, endMs: 0, text: "🚀"),
                .init(startMs: 500, endMs: 750, text: "Later"),
                .init(startMs: 800, endMs: 950, text: "End"),
            ], engine: "test", ms: 1)
        let result = try #require(try await projection(store, id))
        #expect(result.windows.map(\.track) == [.me, .others, .me])
        #expect(result.windows.map(\.text) == ["🚀 Later", "Other", "End"])
        let first = try #require(result.windows.first)
        #expect(first.parts.map(\.windowRange) == [0..<2, 3..<8])
        #expect(first.parts.map(\.blockRange) == [0..<2, 0..<5])
        #expect(first.parts.map(\.taint) == [.firstParty, .mixed])
        #expect(first.taint == .mixed)
        #expect(
            first.parts.map(\.time) == [
                .point(start), .interval(start: start.addingTimeInterval(0.5), end: start.addingTimeInterval(0.75)),
            ])
    }

    @Test func splitProtectsUnicodeAndCountsSeparators() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await finishedMeeting(store, at: Date())
        let prefix = String(repeating: "a", count: 599)
        let long = prefix + "🚀" + String(repeating: "e\u{301}", count: 300)
        try await store.replaceSegments(
            meetingID: id, track: .me,
            with: [
                .init(startMs: 0, endMs: 100, text: prefix),
                .init(startMs: 100, endMs: 200, text: "B"),
                .init(startMs: 200, endMs: 300, text: long),
            ], engine: "test", ms: 1)
        let result = try #require(try await projection(store, id))
        #expect(result.windows.allSatisfy { $0.text.utf16.count <= AskPassages.windowLimit })
        #expect(result.windows.prefix(2).map(\.text) == [prefix, "B"])
        let split = result.windows.dropFirst(2)
        #expect(split.map(\.text).joined().utf8.elementsEqual(long.utf8))
        #expect(split.flatMap(\.parts).map(\.blockRange) == [0..<599, 599..<1199, 1199..<1201])
        let segment = try #require(try await store.meetingSegments(id: id).last)
        for window in split {
            let part = try #require(window.parts.first)
            #expect(part.blockID == segment.id)
            #expect(part.windowRange == 0..<window.text.utf16.count)
            #expect(window.text == (long as NSString).substring(with: NSRange(part.blockRange)))
        }
    }

    @Test func replacementAndRedactionRemoveStaleEvidence() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await finishedMeeting(store, at: Date(), state: .processing)
        try await store.replaceSegments(
            meetingID: id, track: .me, with: [.init(startMs: 0, endMs: 800, text: "café time")], engine: "test", ms: 1)
        #expect(try await projection(store, id) == nil)
        try await store.insertLiveSegments(
            meetingID: id, track: .others, segments: [.init(startMs: 0, endMs: 100, text: "Live")], onSpeakers: false)
        try await store.setMeetingState(id: id, .done)
        let original = try #require(try await projection(store, id))
        #expect(original.windows.map(\.text) == ["café time"])
        try await seedIndex(store, original)
        try await store.replaceSegments(
            meetingID: id, track: .me, with: [.init(startMs: 0, endMs: 800, text: "café time")], engine: "test", ms: 2)
        #expect(try await store.withDatabase { db in try original.isCurrent(db) })
        #expect(try await indexedKinds(store) == ["meeting", "note", "passage"])
        let old = try #require(original.windows.first?.parts.first?.blockID)
        try await store.replaceSegments(
            meetingID: id, track: .me,
            with: [.init(startMs: 0, endMs: 400, text: "café"), .init(startMs: 400, endMs: 800, text: "time")],
            engine: "test", ms: 1)
        let split = try #require(try await projection(store, id))
        #expect(split.redactionGeneration == original.redactionGeneration)
        #expect(split.revision == original.revision + 1)
        #expect(try await indexedKinds(store) == ["note"])
        try await seedIndex(store, split)
        let ids = split.windows.flatMap(\.parts).map(\.blockID)
        #expect(ids.count == 2)
        #expect(!ids.contains(old))
        #expect(try await store.transcriptBlockParts(meetingID: id, blockID: old) == ids)
        let last = try #require(ids.last)
        try await store.redactMeetingSegment(meetingID: id, segmentID: last)
        let redacted = try #require(try await projection(store, id))
        #expect(redacted.redactionGeneration == original.redactionGeneration + 1)
        #expect(redacted.windows.map(\.text) == ["café"])
        #expect(try await indexedKinds(store) == ["note"])
        try await seedIndex(store, redacted)
        _ = try await store.trashMeeting(id: id, at: Date())
        #expect(try await projection(store, id) == nil)
        #expect(try await indexedKinds(store) == ["note"])
        _ = try await store.restoreMeeting(id: id, at: Date())
        #expect(try await projection(store, id) != nil)
        #expect(try await store.withDatabase { db in try !redacted.isCurrent(db) })
    }

    @Test func brokenCurrentBlockCannotProducePartialEvidence() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await finishedMeeting(store, at: Date())
        try await store.replaceSegments(
            meetingID: id, track: .me,
            with: [.init(startMs: 0, endMs: 200, text: "First"), .init(startMs: 200, endMs: 400, text: "Second")],
            engine: "test", ms: 1)
        try await store.withWrite { db in
            try db.execute(sql: "DELETE FROM transcript_block WHERE start_ms = 200")
        }
        await #expect(throws: StoreError.invalidJournal) { try await projection(store, id) }
    }
}

private func projection(_ store: LocalStore, _ id: String) async throws -> RetrievalMeetingProjection? {
    try await store.withDatabase { db in
        try RetrievalMeetingProjection.read(db, meetingID: id)
    }
}

private func seedIndex(_ store: LocalStore, _ source: RetrievalMeetingProjection) async throws {
    try await store.withWrite { db in
        try db.execute(
            sql: """
                INSERT INTO retrieval_chunk
                  (kind, source_id, revision, generation, ordinal, meeting_id, body, taint, observed_at, valid_from)
                VALUES ('meeting', ?, ?, ?, 0, ?, 'passage', 'mixed', 't', 't')
                """,
            arguments: [source.meetingID, String(source.revision), source.redactionGeneration, source.meetingID])
        for kind in ["meeting", "note"] {
            try db.execute(
                sql: "INSERT OR IGNORE INTO retrieval_work VALUES (?, ?, 'r', 0, 'project', 't')",
                arguments: [kind, source.meetingID])
        }
    }
}

private func indexedKinds(_ store: LocalStore) async throws -> [String] {
    try await store.withDatabase { db in
        try String.fetchAll(
            db,
            sql: """
                SELECT kind FROM retrieval_work
                UNION ALL SELECT 'passage' FROM retrieval_fts WHERE retrieval_fts MATCH 'passage'
                ORDER BY 1
                """)
    }
}
