import CryptoKit
import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct MigrationTests {
    private let digest = "f06dcfa3ff974a43a170288d74ac5f830a48e25d14e04e37ad8cf3565da554f7"
    private let v2Digest = "9457a8e945f6aecdc1bbce63439b3e8f74905b96d312eeb06ab6b43b87ddfe90"
    private let v3Digest = "1efc486a5fd844fdd83f19db0b4c26224776b8a1292dac99e49e1fdf133bcf9d"
    private let v4Digest = "653ba3c3bfcef9f08bd6b731cf669af85d6bffba625b5354eb74682d1962e8da"
    private let personalizationTables = [
        "dictionary_entry", "dictionary_alias", "vocabulary_tombstone", "learn_candidate", "snippet",
        "dictation_replacement",
    ]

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

    @Test func v4TextMatchesThePin() throws {
        let url = repoRoot().appending(
            path: "Packages/HaloData/Sources/HaloData/Migrations/v4-personalization.sql")
        let data = try Data(contentsOf: url)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(hash == v4Digest)
    }

    @Test func aV3DictationMigratesToV4WithEmptyPersonalization() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v3")
        try await old.open()
        #expect(try await old.migrationIdentifiers() == ["v1", "v2", "v3"])
        let id = try await old.insertDictation(
            rawText: "before personalization", cleanedText: "Before personalization.", bundleID: nil,
            createdAt: Date())
        await old.close()
        let store = fixture.store()
        try await store.open()
        #expect(try await store.migrationIdentifiers() == ["v1", "v2", "v3", "v4-personalization"])
        let tables = personalizationTables
        let (corrected, counts) = try await store.withDatabase { db -> (String?, [Int]) in
            let corrected = try String.fetchOne(
                db, sql: "SELECT corrected_text FROM dictation WHERE id = ?", arguments: [id])
            let counts = try tables.map { try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \($0)") ?? -1 }
            return (corrected, counts)
        }
        #expect(corrected == nil)
        #expect(counts == Array(repeating: 0, count: tables.count))
        // The rebuilt index still finds text stored before the migration.
        #expect(try await store.search(.dictation, query: "personalization") == [id])
    }

    @Test func anEmptyKeyFailsItsCheck() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await #expect(throws: DatabaseError.self) {
            try await store.withWrite { db in
                try db.execute(
                    sql: """
                        INSERT INTO dictionary_entry (id, term, folded, source, created_at)
                        VALUES ('a', 'Siobhan', '', 'manual', '2026-12-06T00:00:00.000Z')
                        """)
            }
        }
        await #expect(throws: DatabaseError.self) {
            try await store.withWrite { db in
                try db.execute(
                    sql: """
                        INSERT INTO snippet (id, trigger_phrase, folded, expansion, created_at, updated_at)
                        VALUES ('b', '!!', '', 'text', '2026-12-06T00:00:00.000Z', '2026-12-06T00:00:00.000Z')
                        """)
            }
        }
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
        #expect(try await store.migrationIdentifiers() == ["v1", "v2", "v3", "v4-personalization"])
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
        #expect(try await first.migrationIdentifiers() == ["v1", "v2", "v3", "v4-personalization"])
        let id = try await first.insertDictation(
            rawText: "once", cleanedText: nil, bundleID: nil, createdAt: Date())
        await first.close()
        let second = fixture.store()
        try await second.open()
        #expect(try await second.migrationIdentifiers() == ["v1", "v2", "v3", "v4-personalization"])
        #expect(try await second.dictationRawText(id: id) == "once")
        let count = try await second.withDatabase { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM dictation")
        }
        #expect(count == 1)
    }
}
