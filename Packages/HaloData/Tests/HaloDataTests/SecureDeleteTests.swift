import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct SecureDeleteTests {
    @Test func deletedTokenIsGoneFromDecryptedPages() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let secure = try await store.withDatabase { db in
            try Int.fetchOne(db, sql: "PRAGMA secure_delete")
        }
        #expect(secure == 1)
        let token = "halomarker\(UUID().uuidString.prefix(16).lowercased())"
        let id = try await store.insertDictation(
            rawText: token, cleanedText: nil, bundleID: nil, createdAt: Date())
        let needle = Data(token.utf8)
        let before = try await decryptedPages(store)
        #expect(contains(needle, in: before))
        try await store.deleteDictation(id: id)
        #expect(try await store.dictationRawText(id: id) == nil)
        await store.close()
        let reopened = fixture.store()
        try await reopened.open()
        let after = try await decryptedPages(reopened)
        #expect(!contains(needle, in: after))
        #expect(walBytes(fixture.databaseURL) == 0)
    }

    @Test func secureDeleteOffLeavesTheTokenOnADecryptedPage() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let key = Data((0..<32).map { UInt8($0) })
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA cipher_log_level = NONE")
            try db.execute(sql: "PRAGMA cipher_default_hmac_algorithm = HMAC_SHA256")
            try db.useRawKey(key)
            try db.execute(sql: "PRAGMA secure_delete = OFF")
        }
        try FileManager.default.createDirectory(at: fixture.support, withIntermediateDirectories: true)
        let path = fixture.support.appending(path: "off.db").path
        let pool = try DatabasePool(path: path, configuration: configuration)
        let sql = try String(
            contentsOf: repoRoot().appending(path: "Packages/HaloData/Sources/HaloData/Migrations/v1.sql"),
            encoding: .utf8)
        try await pool.write { db in
            try db.execute(sql: sql)
            let off = try Int.fetchOne(db, sql: "PRAGMA secure_delete")
            #expect(off == 0)
        }
        let token = "halomarker\(UUID().uuidString.prefix(16).lowercased())"
        try await pool.write { db in
            try db.execute(
                sql: """
                    INSERT INTO dictation (id, created_at, expires_at, bundle_id, raw_text, cleaned_text)
                    VALUES ('row', '2026-01-01T00:00:00Z', '2026-01-31T00:00:00Z', NULL, ?, NULL)
                    """,
                arguments: [token]
            )
        }
        let needle = Data(token.utf8)
        let before = try await pool.read { db in
            try Data.fetchAll(db, sql: "SELECT data FROM sqlite_dbpage WHERE schema = 'main'")
        }
        #expect(contains(needle, in: before))
        try await pool.write { db in
            try db.execute(sql: "DELETE FROM dictation WHERE id = 'row'")
        }
        let counts = try await pool.barrierWriteWithoutTransaction { db in
            try db.checkpoint(.truncate)
        }
        #expect(counts.walFrameCount == 0)
        #expect(counts.checkpointedFrameCount == 0)
        let after = try await pool.read { db in
            try Data.fetchAll(db, sql: "SELECT data FROM sqlite_dbpage WHERE schema = 'main'")
        }
        #expect(contains(needle, in: after))
    }
}

private func walBytes(_ database: URL) -> Int {
    let wal = URL(filePath: database.path + "-wal")
    let values = try? wal.resourceValues(forKeys: [.fileSizeKey])
    return values?.fileSize ?? 0
}
