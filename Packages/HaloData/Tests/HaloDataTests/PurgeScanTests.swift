import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct PurgeScanTests {
    /// Commit the purge, truncate the WAL, then read every application text column and every decrypted page.
    /// `sqlite_dbpage` uses the pager, so the walk includes freelist pages. A tombstone may remain.
    @Test func purgedTokenIsAbsentFromTablesAndPages() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let secure = try await store.withDatabase { db in
            try Int.fetchOne(db, sql: "PRAGMA secure_delete")
        }
        #expect(secure == 1)
        let token = purgeToken()
        let note = try await store.insertNote(title: nil, body: token, createdAt: Date())
        #expect(try await store.noteBody(id: note) == token)
        #expect(try await textHit(store, token: token) == "note.body")
        let needle = Data(token.utf8)
        #expect(contains(needle, in: try await decryptedPages(store)))

        try await store.deleteNoteNow(id: note)
        let counts = try await store.walTruncateCounts()
        #expect(counts.walFrameCount == 0)
        #expect(counts.checkpointedFrameCount == 0)

        await store.close()
        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await reopened.noteBody(id: note) == nil)
        #expect(try await textHit(reopened, token: token) == nil)
        let coverage = try await pageCoverage(reopened)
        #expect(coverage.walked == coverage.pages)
        #expect(coverage.pages > 0)
        #expect(!contains(needle, in: try await decryptedPages(reopened)))
        let tombstones = try await reopened.withDatabase { db in
            try Int.fetchOne(
                db, sql: "SELECT COUNT(*) FROM change_set WHERE undo_state = 'tombstone'") ?? 0
        }
        #expect(tombstones > 0)
    }
}

extension PurgeScanTests {
    /// Spec "Purge leaves no content": a renamed, labelled, trashed meeting purged at 30 days leaves no current or
    /// old title, speaker label or transcript text in any column or decrypted page; tombstones with null values stay.
    @Test func aPurgedMeetingLeavesNoContent() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let oldTitle = purgeToken()
        let newTitle = purgeToken()
        let label = purgeToken()
        let spoken = purgeToken()
        let live = purgeToken()
        let start = try meetingDate("2026-04-01T09:00:00Z")
        let id = try await finishedMeeting(store, at: start, title: oldTitle, state: .processing)
        try await store.insertLiveSegments(
            meetingID: id, track: .me, segments: [MeetingSegmentDraft(startMs: 0, endMs: 900, text: live)],
            onSpeakers: false)
        try await store.replaceSegments(
            meetingID: id, track: .others, with: [MeetingSegmentDraft(startMs: 0, endMs: 900, text: spoken)],
            engine: "parakeetUltra", ms: 10)
        try await store.setMeetingState(id: id, .done)
        _ = try await store.renameMeeting(id: id, title: newTitle, at: start)
        _ = try await store.renameOthersSpeaker(id: id, label: label, at: start)
        let tokens = [oldTitle, newTitle, label, spoken, live]
        let pagesBefore = try await decryptedPages(store)
        for token in tokens {
            #expect(contains(Data(token.utf8), in: pagesBefore), "\(token)")
        }

        try await store.trashMeeting(id: id, at: start)
        try await store.runRetention(at: start.addingTimeInterval(30 * 86_400))
        await store.close()
        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await reopened.meeting(id: id) == nil)
        let pages = try await decryptedPages(reopened)
        for token in tokens {
            #expect(try await textHit(reopened, token: token) == nil)
            #expect(!contains(Data(token.utf8), in: pages), "\(token)")
        }
        let journal = try await reopened.withDatabase { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT change_field.before_value, change_field.after_value, change_set.undo_state
                    FROM change_field JOIN change_set ON change_set.id = change_field.change_set_id
                    WHERE change_field.object_kind = 'meeting' AND change_field.object_id = ?
                    """,
                arguments: [id]
            ).map { row -> [String?] in [row["before_value"], row["after_value"], row["undo_state"]] }
        }
        #expect(journal.count == 3)
        #expect(journal.allSatisfy { $0[0] == nil && $0[1] == nil && $0[2] == "tombstone" })
    }
}

private func purgeToken() -> String {
    let hex = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    return "halopurge\(hex.prefix(16))"
}

/// First `table.column` whose text contains `token`, or nil. Tables come from `sqlite_master`, skipping `sqlite_*`.
private func textHit(_ store: LocalStore, token: String) async throws -> String? {
    try await store.withDatabase { db in
        let tables = try String.fetchAll(
            db,
            sql: """
                SELECT name FROM sqlite_master
                WHERE type = 'table' AND name NOT LIKE 'sqlite_%'
                ORDER BY name
                """
        )
        for table in tables {
            let info = try Row.fetchAll(db, sql: "PRAGMA table_info(\(quote(table)))")
            for column in info {
                let name: String = column["name"]
                let declared: String = column["type"]
                guard isText(declared) else { continue }
                // CAST keeps an integer stored in an untyped column from failing the text read.
                let rows = try Row.fetchAll(
                    db, sql: "SELECT CAST(\(quote(name)) AS TEXT) AS value FROM \(quote(table))")
                for row in rows {
                    let stored: (any DatabaseValueConvertible)? = row["value"]
                    if let value = stored as? String, value.contains(token) { return "\(table).\(name)" }
                }
            }
        }
        return nil
    }
}

private func pageCoverage(_ store: LocalStore) async throws -> (pages: Int, walked: Int) {
    try await store.withDatabase { db in
        let pages = try Int.fetchOne(db, sql: "PRAGMA page_count") ?? 0
        let walked =
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sqlite_dbpage WHERE schema = 'main'") ?? 0
        return (pages, walked)
    }
}

private func quote(_ identifier: String) -> String {
    "\"" + identifier.replacingOccurrences(of: "\"", with: "\"\"") + "\""
}

private func isText(_ declared: String) -> Bool {
    let type = declared.uppercased()
    if type.isEmpty { return true }
    if type.contains("INT") || type.contains("REAL") || type.contains("FLOA") || type.contains("DOUB")
        || type.contains("BLOB") || type.contains("NUM")
    {
        return false
    }
    return true
}
