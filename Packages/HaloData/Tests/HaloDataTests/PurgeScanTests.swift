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

    /// Title, body, alias, property name and value, and a link target that only names a ghost each carry their own
    /// token. After Delete Now none of them is in any table or decrypted page (tag and attachment tokens join in
    /// tasks 7.2 and 7.6).
    @Test func purgedIndexNamesAreAbsentFromTablesAndPages() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let title = purgeToken()
        let body = purgeToken()
        let alias = purgeToken()
        let propertyName = purgeToken()
        let propertyValue = purgeToken()
        let ghost = purgeToken()
        let text = "---\naliases: \(alias)\n\(propertyName): \(propertyValue)\n---\n\(body) [[\(ghost)]]"
        let keep = try await store.createNote(title: "Keep", body: "unrelated", at: Date())
        let note = try await store.createNote(title: title, body: text, at: Date())
        try await store.setPropertyType(name: propertyName, type: .number, at: Date())
        for token in [title, body, alias, propertyName, ghost] {
            #expect(try await textHit(store, token: token) != nil)
        }

        try await store.deleteNoteNow(id: note)
        await store.close()
        let reopened = fixture.store()
        try await reopened.open()
        let pages = try await decryptedPages(reopened)
        for token in [title, body, alias, propertyName, propertyValue, ghost] {
            #expect(try await textHit(reopened, token: token) == nil)
            #expect(!contains(Data(token.utf8), in: pages))
        }
        #expect(try await reopened.noteBody(id: keep) == "unrelated")
    }

    @Test func purgedNamesDoNotLinger() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let note = try await store.createNote(title: "Pay", body: "---\nsalary_bob: 1\n---\n", at: Date())
        #expect(try await store.propertyTypes().map(\.nameKey) == ["salary_bob"])
        try await store.deleteNoteNow(id: note)
        let named = try await store.withDatabase { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT (SELECT COUNT(*) FROM property_type WHERE name_key = 'salary_bob' OR name = 'salary_bob')
                      + (SELECT COUNT(*) FROM note_property WHERE name_key = 'salary_bob')
                    """) ?? -1
        }
        #expect(named == 0)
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
