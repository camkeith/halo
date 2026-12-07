import Foundation
import GRDB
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

    /// The same scan for a dictation with a corrected text and a replacement log: every copy goes with the delete,
    /// including `dictation_replacement` and the rebuilt `dictation_fts`.
    @Test func purgedDictationTokenIsAbsentFromTablesAndPages() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let tables = Set(try await applicationTables(store))
        for table in [
            "dictation_replacement", "dictionary_entry", "dictionary_alias", "vocabulary_tombstone",
            "learn_candidate", "snippet",
        ] {
            #expect(tables.contains(table), "the scan walks \(table)")
        }
        let token = purgeToken()
        let id = UUID()
        try await beginJournal(store, id: id)
        try await appendInChunks(store, id: id, samples: sineSamples(16_000))
        var fields = textFields("said \(token)")
        fields.replacements = [
            StoredReplacement(original: token, replacement: "Siobhan", occurrence: 0, kind: .alias, source: .dictionary)
        ]
        try await store.finishDictationJournal(id: id, text: fields)
        let key = LocalStore.key(id)
        try await store.setCorrectedText(id: key, text: "corrected \(token)")
        #expect(try await textHit(store, token: token) != nil)

        try await store.deleteDictation(id: key)
        await store.close()
        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await textHit(reopened, token: token) == nil)
        #expect(!contains(Data(token.utf8), in: try await decryptedPages(reopened)))
    }
}

/// Every application table the scan reads, from `sqlite_master`.
private func applicationTables(_ store: LocalStore) async throws -> [String] {
    try await store.withDatabase { db in
        try String.fetchAll(
            db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name")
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
