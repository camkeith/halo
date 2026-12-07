import CryptoKit
import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct MigrationTests {
    private let digest = "f06dcfa3ff974a43a170288d74ac5f830a48e25d14e04e37ad8cf3565da554f7"
    private let v2Digest = "9457a8e945f6aecdc1bbce63439b3e8f74905b96d312eeb06ab6b43b87ddfe90"
    private let v3Digest = "1efc486a5fd844fdd83f19db0b4c26224776b8a1292dac99e49e1fdf133bcf9d"
    private let v4Digest = "3b19bfa2f59a04d3be8fc1a49c298a18a6a0e2e4f1b1baa82d0d9a3145ac7e65"
    private let v5NotesDigest = "b4c0aed18b3d2c305fd4743319fc2917944304618a84e72c32024ff49bfe5557"
    private static let all = ["v1", "v2", "v3", "v4-library-views", "v5-notes-editor"]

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

    @Test func v5NotesTextMatchesThePin() throws {
        let url = repoRoot().appending(path: "Packages/HaloData/Sources/HaloData/Migrations/v5-notes-editor.sql")
        let data = try Data(contentsOf: url)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(hash == v5NotesDigest)
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(
            text.hasPrefix(
                "-- add-notes-editor: graph core, attachments, aliases, properties, daily notes, templates\n"))
    }

    /// notes-links "Migration": the new tables exist and are empty, and existing bodies are unchanged.
    @Test func notesAtTheLastVersionMigrateUnchanged() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v4-library-views")
        try await old.open()
        #expect(try await old.migrationIdentifiers() == ["v1", "v2", "v3", "v4-library-views"])
        let bodies = ["# Plan\n\nSee [[Ideas]] and #work.\n", "Café ✓ second\n"]
        try await old.withWrite { db in
            for (index, body) in bodies.enumerated() {
                try db.execute(
                    sql: "INSERT INTO note (id, created_at, title, body) VALUES (?, ?, ?, ?)",
                    arguments: ["note-\(index)", "2026-11-0\(index + 1)T00:00:00Z", "Note \(index)", body])
            }
        }
        await old.close()
        let store = fixture.store()
        try await store.open()
        #expect(try await store.migrationIdentifiers() == Self.all)
        #expect(try await store.noteBody(id: "note-0") == bodies[0])
        #expect(try await store.noteBody(id: "note-1") == bodies[1])
        let counts = try await store.withDatabase { db -> [Int] in
            try [
                "note_alias", "note_property", "property_type", "graph_node", "edge", "edge_evidence", "attachment",
            ].map { try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \($0)") ?? -1 }
        }
        #expect(counts == [0, 0, 0, 0, 0, 0, 0])
        let columns = try await store.withDatabase { db -> [String?] in
            let row = try Row.fetchOne(
                db, sql: "SELECT daily_date, is_template, indexed_at FROM note WHERE id = 'note-1'")
            let template: Int? = row?["is_template"]
            return [row?["daily_date"], template.map(String.init), row?["indexed_at"]]
        }
        #expect(columns == [nil, "0", nil])
    }

    /// notes-links "A later node kind": `graph_node.kind` is open text checked in Swift.
    @Test func graphNodeKindsAreOpen() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let note = try await store.createNote(title: "Ideas", at: Date())
        try await store.withWrite { db in
            let rows: [(String, String, String?)] = [
                ("note:\(note)", "note", note), ("ghost:ideas 2", "ghost", nil),
                ("attachment:a.png", "attachment", nil), ("entity:person:1", "entity", nil),
            ]
            for (key, kind, noteID) in rows {
                try db.execute(
                    sql: "INSERT INTO graph_node (key, kind, note_id, label, created_at) VALUES (?, ?, ?, NULL, ?)",
                    arguments: [key, kind, noteID, "2026-12-06T00:00:00Z"])
            }
        }
        let kinds = try await store.withDatabase { db in
            try String.fetchAll(db, sql: "SELECT kind FROM graph_node ORDER BY kind")
        }
        #expect(kinds == ["attachment", "entity", "ghost", "note"])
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
        #expect(try await store.migrationIdentifiers() == Self.all)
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
        #expect(try await first.migrationIdentifiers() == Self.all)
        let id = try await first.insertDictation(
            rawText: "once", cleanedText: nil, bundleID: nil, createdAt: Date())
        await first.close()
        let second = fixture.store()
        try await second.open()
        #expect(try await second.migrationIdentifiers() == Self.all)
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
        #expect(try await store.migrationIdentifiers() == Self.all)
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
            try db.execute(sql: "PRAGMA cipher_log_level = NONE")
            try db.execute(sql: "PRAGMA cipher_default_hmac_algorithm = HMAC_SHA256")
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
