import CryptoKit
import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct MigrationTests {
    private let digest = "f06dcfa3ff974a43a170288d74ac5f830a48e25d14e04e37ad8cf3565da554f7"
    private let v2Digest = "9457a8e945f6aecdc1bbce63439b3e8f74905b96d312eeb06ab6b43b87ddfe90"
    private let v3Digest = "1efc486a5fd844fdd83f19db0b4c26224776b8a1292dac99e49e1fdf133bcf9d"
    private let v4Digest = "3b19bfa2f59a04d3be8fc1a49c298a18a6a0e2e4f1b1baa82d0d9a3145ac7e65"
    private let v5Digest = "653ba3c3bfcef9f08bd6b731cf669af85d6bffba625b5354eb74682d1962e8da"
    private let v6Digest = "eb5e6d8edbdf61567a498d4856c8b9908e8377286d357608262c9c2f2b3e2ad8"
    private let v6AskDigest = "83c1649eb5908028df40b33eded012b0f6b0c6b39a569dc9be2af89eb84950b5"
    private let identifiers = [
        "v1", "v2", "v3", "v4-library-views", "v5-personalization", "v6-retry-previous", "v6-ask",
    ]
    private let askTables = [
        "ask_conversation", "ask_turn", "ask_version", "ask_reply", "ask_source", "ask_blob",
        "ask_version_attachment",
    ]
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
            path: "Packages/HaloData/Sources/HaloData/Migrations/v4-library-views.sql")
        let data = try Data(contentsOf: url)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(hash == v4Digest)
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(text.hasPrefix("-- add-library-views: folders, tags\n"))
    }

    @Test func v5TextMatchesThePin() throws {
        let url = repoRoot().appending(
            path: "Packages/HaloData/Sources/HaloData/Migrations/v5-personalization.sql")
        let data = try Data(contentsOf: url)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(hash == v5Digest)
    }

    @Test func v6TextMatchesThePin() throws {
        let url = repoRoot().appending(
            path: "Packages/HaloData/Sources/HaloData/Migrations/v6-retry-previous.sql")
        let data = try Data(contentsOf: url)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(hash == v6Digest)
    }

    /// A dictation retried before v6 kept only its raw words as the previous transcript: Restore still shows them, as
    /// it did, and swapping back brings back the retry's cleaned text (QA F2).
    @Test func aV5RetriedDictationStillRestoresItsWords() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v5-personalization")
        try await old.open()
        let id = try await old.insertDictation(
            rawText: "before the retry", cleanedText: "Before the retry.", bundleID: nil, createdAt: Date())
        try await old.withWrite { db in
            try db.execute(
                sql: """
                    UPDATE dictation SET previous_text = raw_text, previous_engine = engine,
                      raw_text = 'after the retry', cleaned_text = 'After the retry.', cleanup_model = 'rules'
                    WHERE id = ?
                    """,
                arguments: [id])
        }
        await old.close()
        let store = fixture.store()
        try await store.open()
        #expect(try await store.migrationIdentifiers() == identifiers)
        #expect(try await store.restorePreviousTranscript(id: id))
        let restored = try #require(try await store.dictation(id: id))
        #expect(restored.shownText == "before the retry")
        #expect(restored.cleanupModel == nil)
        #expect(try await store.restorePreviousTranscript(id: id))
        let again = try #require(try await store.dictation(id: id))
        #expect(again.shownText == "After the retry.")
        #expect(again.cleanupModel == "rules")
    }

    @Test func v6AskTextMatchesThePin() throws {
        let url = repoRoot().appending(path: "Packages/HaloData/Sources/HaloData/Migrations/v6-ask.sql")
        let data = try Data(contentsOf: url)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(hash == v6AskDigest)
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(text.contains("INSERT INTO ask_fts(ask_fts, rank) VALUES('secure-delete', 1);"))
    }

    /// Every library runs `v6-ask` right after `v6-retry-previous` (add-ask D3, the wave 1 order).
    @Test func ownerLibraryRunsAskAfterRetryPreviousInOrder() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: nil, includesAsk: false)
        try await old.open()
        #expect(try await old.migrationIdentifiers() == Array(identifiers.prefix(6)))
        let now = Date()
        let dictation = try await old.insertDictation(
            rawText: "owner library marker", cleanedText: nil, bundleID: nil, createdAt: now)
        let note = try await old.insertNote(title: "Trashed", body: "Synthetic note", createdAt: now)
        try await old.trashNote(id: note, at: now)
        await old.close()

        let store = LocalStore(root: fixture.root, keys: fixture.keys)
        try await store.open()
        let order = try await store.withDatabase { db in
            try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations ORDER BY rowid")
        }
        #expect(order == identifiers)
        let hasAskTables = try await store.withDatabase { db in
            try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM sqlite_master WHERE name GLOB 'ask_*')")
        }
        #expect(hasAskTables == true)
        #expect(try await store.dictationRawText(id: dictation) == "owner library marker")
        #expect(try await store.trashRows().map(\.id) == [note])
        await store.close()

        let reopened = LocalStore(root: fixture.root, keys: fixture.keys)
        try await reopened.open()
        #expect(try await reopened.migrationIdentifiers() == identifiers)
        try await reopened.emptyTrash()
        #expect(try await reopened.trashRows().isEmpty)
    }

    @Test func aV5StoreRunsV6AskOnceAndKeepsItsRows() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v5-personalization")
        try await old.open()
        #expect(try await old.migrationIdentifiers() == Array(identifiers.prefix(5)))
        let dictation = try await old.insertDictation(
            rawText: "before ask", cleanedText: "Before ask.", bundleID: nil, createdAt: Date())
        let note = try await old.insertNote(title: "Kept", body: "note before ask", createdAt: Date())
        await old.close()
        let store = fixture.store()
        try await store.open()
        #expect(try await store.migrationIdentifiers() == identifiers)
        await store.close()
        let again = fixture.store()
        try await again.open()
        #expect(try await again.migrationIdentifiers() == identifiers)
        #expect(try await again.dictationRawText(id: dictation) == "before ask")
        #expect(try await again.noteBody(id: note) == "note before ask")
        let tables = askTables
        let counts = try await again.withDatabase { db in
            try tables.map { try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \($0)") ?? -1 }
        }
        #expect(counts == Array(repeating: 0, count: tables.count))
    }

    @Test func aStreamingFlushDoesNotTouchTheChatIndex() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let when = Date(timeIntervalSince1970: 1_796_000_000)
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "what did I promise", sentAt: when,
            lookIn: AskScope(shipped: [.dictations]))
        let chat = try await store.createConversation(firstVersion: version, attachments: [], at: when)
        let reply = try await store.beginReply(versionID: version.id, at: when)
        let indexed = { () async throws -> String? in
            try await store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT halo_words FROM ask_fts")
            }
        }
        try await store.updateReplyText(id: reply, text: "zanzibarflush partial")
        #expect(try await indexed() == nil)
        #expect(try await store.search(.chat, query: "zanzibarflush").isEmpty)
        try await store.finishReply(
            id: reply, state: .done, text: "zanzibarflush final", modelID: nil, durationMs: 10, sources: [], at: when)
        #expect(try await indexed() == "zanzibarflush final")
        #expect(try await store.search(.chat, query: "zanzibarflush") == [chat])
    }

    @Test func aV4DictationMigratesToV5WithEmptyPersonalization() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v4-library-views")
        try await old.open()
        #expect(try await old.migrationIdentifiers() == Array(identifiers.prefix(4)))
        let id = try await old.insertDictation(
            rawText: "before personalization", cleanedText: "Before personalization.", bundleID: nil,
            createdAt: Date())
        await old.close()
        let store = fixture.store()
        try await store.open()
        #expect(try await store.migrationIdentifiers() == identifiers)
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
        #expect(try await store.migrationIdentifiers() == identifiers)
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
        #expect(try await first.migrationIdentifiers() == identifiers)
        let id = try await first.insertDictation(
            rawText: "once", cleanedText: nil, bundleID: nil, createdAt: Date())
        await first.close()
        let second = fixture.store()
        try await second.open()
        #expect(try await second.migrationIdentifiers() == identifiers)
        #expect(try await second.dictationRawText(id: id) == "once")
        let count = try await second.withDatabase { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM dictation")
        }
        #expect(count == 1)
    }

    @Test func aV2StoreWithNotesGainsNoFolderAndNoTag() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let bodies = ["First line\n\nSecond paragraph", "", "# Heading\n- item #notatag"]
        try await writeV2Store(fixture, bodies: bodies)

        let store = fixture.store()
        try await store.open()
        #expect(try await store.migrationIdentifiers() == identifiers)
        for (index, body) in bodies.enumerated() {
            #expect(try await store.noteBody(id: "note-\(index)") == body)
        }
        let counts = try await store.withDatabase { db in
            [
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM folder") ?? -1,
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tag") ?? -1,
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM note_tag") ?? -1,
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM note WHERE folder_id IS NOT NULL") ?? -1,
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM note") ?? -1,
            ]
        }
        #expect(counts == [0, 0, 0, 0, bodies.count])
        await store.close()
    }

    /// Builds the database the way a v2 build left it: v1, notes, then v2 with its baseline versions.
    private func writeV2Store(_ fixture: StoreFixture, bodies: [String]) async throws {
        let key = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        await fixture.keys.saveDatabaseKey(key)
        await fixture.keys.saveAudioKey(Data((0..<32).map { _ in UInt8.random(in: 0...255) }))
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: true)
        let folder = repoRoot().appending(path: "Packages/HaloData/Sources/HaloData/Migrations")
        let v1 = try String(contentsOf: folder.appending(path: "v1.sql"), encoding: .utf8)
        let v2 = try String(contentsOf: folder.appending(path: "v2.sql"), encoding: .utf8)
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            try db.useRawKey(key)
        }
        let pool = try DatabasePool(path: fixture.databaseURL.path, configuration: configuration)
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in try db.execute(sql: v1) }
        migrator.registerMigration("v2") { db in
            try db.execute(sql: v2)
            try SectionManifest.backfill(db)
        }
        try migrator.migrate(pool, upTo: "v1")
        try await pool.write { db in
            for (index, body) in bodies.enumerated() {
                try db.execute(
                    sql: "INSERT INTO note (id, created_at, title, body) VALUES (?, ?, ?, ?)",
                    arguments: ["note-\(index)", StoreTime.string(from: Date()), "Note \(index)", body])
            }
        }
        try migrator.migrate(pool, upTo: "v2")
        let versions = try await pool.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM note WHERE current_version_id IS NOT NULL")
        }
        #expect(versions == bodies.count)
        try pool.close()
    }
}
