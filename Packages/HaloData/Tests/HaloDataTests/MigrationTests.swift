import CryptoKit
import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct MigrationTests {
    private let digest = "f06dcfa3ff974a43a170288d74ac5f830a48e25d14e04e37ad8cf3565da554f7"
    private let v2Digest = "9457a8e945f6aecdc1bbce63439b3e8f74905b96d312eeb06ab6b43b87ddfe90"
    private let v3Digest = "1efc486a5fd844fdd83f19db0b4c26224776b8a1292dac99e49e1fdf133bcf9d"
    private let meetingDigest = "3b8f4e931daf823213c480d962b2d396bb3cdadac96fc24678c3055060a10561"

    @Test func v1TextMatchesThePin() throws {
        let url = repoRoot().appending(path: "Packages/HaloData/Sources/HaloData/Migrations/v1.sql")
        let data = try Data(contentsOf: url)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(hash == digest)
    }

    @Test func v2TextMatchesThePin() throws {
        let url = repoRoot().appending(path: "Packages/HaloData/Sources/HaloData/Migrations/v2.sql")
        let data = try Data(contentsOf: url)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(hash == v2Digest)
    }

    @Test func v3TextMatchesThePin() throws {
        let url = repoRoot().appending(path: "Packages/HaloData/Sources/HaloData/Migrations/v3.sql")
        let data = try Data(contentsOf: url)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(hash == v3Digest)
    }

    @Test func meetingCaptureTextMatchesThePin() throws {
        let url = repoRoot().appending(
            path: "Packages/HaloData/Sources/HaloData/Migrations/v4-meeting-capture.sql")
        let data = try Data(contentsOf: url)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(hash == meetingDigest)
    }

    @Test func aV3StoreWithDictationsMigratesOnce() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v3")
        try await old.open()
        #expect(try await old.migrationIdentifiers() == ["v1", "v2", "v3"])
        let id = try await old.insertDictation(
            rawText: "kept as it was", cleanedText: "Kept as it was.", bundleID: "com.apple.Notes", createdAt: Date())
        let meeting = try await old.insertMeeting(title: "Before meetings", createdAt: Date())
        let before = try await old.withDatabase { db in
            try Row.fetchOne(db, sql: "SELECT * FROM dictation WHERE id = ?", arguments: [id])
                .map { row in row.databaseValues.map(\.description) }
        }
        await old.close()

        let store = fixture.store()
        try await store.open()
        #expect(try await store.migrationIdentifiers() == ["v1", "v2", "v3", "v4-meeting-capture"])
        let after = try await store.withDatabase { db in
            try Row.fetchOne(db, sql: "SELECT * FROM dictation WHERE id = ?", arguments: [id])
                .map { row in row.databaseValues.map(\.description) }
        }
        #expect(before != nil)
        #expect(after == before)
        let record = try #require(try await store.meeting(id: meeting))
        #expect(record.state == .done)
        #expect(record.title == "Before meetings")
        #expect(record.othersCaptured == .unknown)
        #expect(!record.inPerson)
        await store.close()

        let again = fixture.store()
        try await again.open()
        #expect(try await again.migrationIdentifiers() == ["v1", "v2", "v3", "v4-meeting-capture"])
        let count = try await again.withDatabase { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM dictation")
        }
        #expect(count == 1)
    }

    @Test func meetingTablesAndTriggerExist() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let names = try await store.withDatabase { db in
            try String.fetchSet(db, sql: "SELECT name FROM sqlite_master")
        }
        for name in ["meeting_span", "transcript_segment", "transcript_fts", "meeting_journal_ad"] {
            #expect(names.contains(name))
        }
        let columns = try await store.withDatabase { db in
            try Row.fetchAll(db, sql: "PRAGMA table_info(meeting)").map { row -> String in row["name"] }
        }
        for column in [
            "state", "source_app", "in_person", "calendar_series_key", "occurrence_date", "others_captured",
            "auto_stop_reason", "trashed_at", "language", "duration_ms", "final_engine", "final_ms",
            "final_stopped_ms", "speaker_others",
        ] {
            #expect(columns.contains(column))
        }
        let recording = try await store.withDatabase { db in
            try Row.fetchAll(db, sql: "PRAGMA table_info(recording)").map { row -> String in row["name"] }
        }
        #expect(recording.contains("track"))
        #expect(recording.contains("start_offset_ms"))
    }

    /// Spec "Secure delete": a deleted segment's text is gone from the FTS shadow tables.
    @Test func aDeletedSegmentLeavesNoTextInTheShadowTables() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let token = "halosegment\(UUID().uuidString.prefix(8).lowercased())"
        let meeting = try await store.insertMeeting(title: nil, createdAt: Date())
        try await store.insertLiveSegments(
            meetingID: meeting, track: .others,
            segments: [MeetingSegmentDraft(startMs: 0, endMs: 900, text: "said \(token) once")], onSpeakers: false)
        #expect(try await store.search(.meeting, query: token) == [meeting])
        try await store.withWrite { db in
            try db.execute(sql: "DELETE FROM transcript_segment WHERE meeting_id = ?", arguments: [meeting])
        }
        _ = try await store.walTruncateCounts()
        let shadow = try await store.withDatabase { db -> [Data] in
            let tables = try String.fetchAll(
                db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name LIKE 'transcript_fts_%'")
            var blobs: [Data] = []
            for table in tables {
                for row in try Row.fetchAll(db, sql: "SELECT * FROM \"\(table)\"") {
                    for index in 0..<row.count {
                        let value: DatabaseValue = row[index]
                        switch value.storage {
                        case .blob(let data): blobs.append(data)
                        case .string(let text): blobs.append(Data(text.utf8))
                        default: break
                        }
                    }
                }
            }
            return blobs
        }
        #expect(!shadow.isEmpty)
        #expect(!contains(Data(token.utf8), in: shadow))
        #expect(!contains(Data(token.utf8), in: try await decryptedPages(store)))
    }

    @Test func aV2DictationMigratesToV3AsDone() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v2")
        try await old.open()
        #expect(try await old.migrationIdentifiers() == ["v1", "v2"])
        let id = try await old.insertDictation(
            rawText: "before history", cleanedText: nil, bundleID: "com.apple.Notes", createdAt: Date())
        await old.close()
        let store = fixture.store()
        try await store.open()
        #expect(try await store.migrationIdentifiers() == ["v1", "v2", "v3", "v4-meeting-capture"])
        let fetched = try await store.withDatabase { db -> [String?] in
            guard
                let row = try Row.fetchOne(
                    db,
                    sql: "SELECT state, ai_edit_undone, recovered, previous_text FROM dictation WHERE id = ?",
                    arguments: [id])
            else { return [] }
            let undone: Int = row["ai_edit_undone"]
            let recovered: Int = row["recovered"]
            return [row["state"], String(undone), String(recovered), row["previous_text"]]
        }
        #expect(fetched == ["done", "0", "0", nil])
        let record = try #require(try await store.dictation(id: id))
        #expect(record.rawText == "before history")
        #expect(record.cleanedText == "before history")
        #expect(record.state == .done)
    }

    @Test func openingTwiceDoesNotDuplicateRows() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let first = fixture.store()
        try await first.open()
        #expect(try await first.migrationIdentifiers() == ["v1", "v2", "v3", "v4-meeting-capture"])
        let id = try await first.insertDictation(
            rawText: "once", cleanedText: nil, bundleID: nil, createdAt: Date())
        await first.close()
        let second = fixture.store()
        try await second.open()
        #expect(try await second.migrationIdentifiers() == ["v1", "v2", "v3", "v4-meeting-capture"])
        #expect(try await second.dictationRawText(id: id) == "once")
        let count = try await second.withDatabase { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM dictation")
        }
        #expect(count == 1)
    }
}
