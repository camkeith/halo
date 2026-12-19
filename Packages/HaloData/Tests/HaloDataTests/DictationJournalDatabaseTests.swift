import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct DictationJournalDatabaseTests {
    private let key = Data(repeating: 17, count: 32)

    private func withRoot(_ body: (URL, URL) async throws -> Void) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        try FileManager.default.createDirectory(
            at: fixture.root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try await body(fixture.root, fixture.root.appending(path: DictationJournalDatabase.filename))
    }

    @Test func independentConnectionReadsOnlyCommittedRows() async throws {
        try await withRoot { root, url in
            let journal = try DictationJournalDatabase(root: root, databaseKey: key)
            let derived = try DictationJournalDatabase.journalKey(key)
            #expect(derived != key)
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            #expect(attributes[.posixPermissions] as? Int == 0o600)
            let wrapped = Data(repeating: 91, count: 61)
            try await journal.write { db in
                #expect(try String.fetchOne(db, sql: "PRAGMA journal_mode") == "delete")
                #expect(try Int.fetchOne(db, sql: "PRAGMA synchronous") == 3)
                #expect(try Int.fetchOne(db, sql: "PRAGMA fullfsync") == 1)
                try db.execute(
                    sql: """
                        INSERT INTO dictation (id, created_at, expires_at, raw_text, state)
                        VALUES ('session', 'start', 'expiry', '', 'recording')
                        """)
                try db.execute(
                    sql: """
                        INSERT INTO recording VALUES
                            ('audio', 'dictation', 'session', 'start', NULL, 16000, 1, 0, 0, 'Staging/audio', ?)
                        """, arguments: [wrapped])
            }
            var config = Configuration()
            config.readonly = true
            config.prepareDatabase { try LocalStore.prepareCipher($0, key: derived) }
            let reader = try DatabaseQueue(path: url.path, configuration: config)
            try await reader.read { db throws -> Void in
                #expect(try Data.fetchOne(db, sql: "SELECT wrapped_file_key FROM recording") == wrapped)
                #expect(try String.fetchOne(db, sql: "SELECT state FROM dictation") == "recording")
            }
            try await journal.write { db in
                try db.execute(
                    sql: """
                        UPDATE recording SET frame_count = 2, relative_path = 'Audio/audio';
                        UPDATE dictation SET state = 'done', raw_text = 'private journal marker', outcome = 'inserted';
                        INSERT INTO dictation_replacement VALUES
                            ('session', 0, 'original', 'replacement', 0, 'exact', 'dictionary', NULL, 0);
                        """)
            }
            try await reader.read { db in
                let row = try #require(
                    try Row.fetchOne(
                        db,
                        sql: """
                            SELECT state, raw_text, outcome, frame_count, replacement
                            FROM dictation d JOIN recording r ON r.subject_id = d.id
                            JOIN dictation_replacement p ON p.dictation_id = d.id
                            """))
                #expect(row["state"] as String == "done")
                #expect(row["raw_text"] as String == "private journal marker")
                #expect(row["outcome"] as String == "inserted")
                #expect(row["frame_count"] as Int == 2)
                #expect(row["replacement"] as String == "replacement")
            }
            try reader.close()
            try journal.close()
            await #expect(throws: StoreError.notOpen) { try await journal.read { _ in } }
            await #expect(throws: StoreError.notOpen) { try await journal.write { _ in } }
            let bytes = try Data(contentsOf: url)
            #expect(bytes.range(of: Data("private journal marker".utf8)) == nil)
            #expect(bytes.range(of: wrapped) == nil)
            let reopened = try DictationJournalDatabase(root: root, databaseKey: key)
            try await reopened.write { db in
                try db.execute(sql: "DELETE FROM dictation")
                #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM recording") == 0)
                #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM dictation_replacement") == 0)
            }
            #expect(!FileManager.default.fileExists(atPath: url.path + "-journal"))
            try reopened.close()
        }
    }

    @Test(.timeLimit(.minutes(1))) func closeDrainsAnAdmittedWrite() async throws {
        try await withRoot { root, _ in
            let journal = try DictationJournalDatabase(root: root, databaseKey: key)
            let writing = AsyncStream<Void>.makeStream()
            let resume = DispatchSemaphore(value: 0)
            let write = Task {
                defer { writing.continuation.finish() }
                try await journal.write { db in
                    try db.execute(
                        sql: """
                            INSERT INTO dictation (id, created_at, expires_at, raw_text, state)
                            VALUES ('closing', 'start', 'expiry', 'saved', 'done')
                            """)
                    writing.continuation.yield()
                    guard resume.wait(timeout: .now() + waitLimit(.seconds(5)) / .seconds(1)) == .success else {
                        throw StoreError.fileSystem
                    }
                }
            }
            defer { resume.signal() }
            var events = writing.stream.makeAsyncIterator()
            try #require(await events.next() != nil)
            let closing = AsyncStream<Void>.makeStream()
            let close = Task.detached {
                closing.continuation.yield()
                try journal.close()
            }
            var starts = closing.stream.makeAsyncIterator()
            try #require(await starts.next() != nil)
            resume.signal()
            try await write.value
            try await close.value
            let reopened = try DictationJournalDatabase(root: root, databaseKey: key)
            let saved = try await reopened.read { db in
                try String.fetchOne(db, sql: "SELECT raw_text FROM dictation WHERE id = 'closing'")
            }
            #expect(saved == "saved")
            try reopened.close()
        }
    }

    @Test func rejectsWrongKeyWithoutRewriting() async throws {
        try await withRoot { root, url in
            try DictationJournalDatabase(root: root, databaseKey: key).close()
            let bytes = try Data(contentsOf: url)
            #expect(throws: StoreError.wrongKey) {
                _ = try DictationJournalDatabase(root: root, databaseKey: Data(repeating: 18, count: 32))
            }
            #expect(try Data(contentsOf: url) == bytes)
        }
    }

    @Test func refusesOrphanedRollbackJournal() async throws {
        try await withRoot { root, url in
            let rollback = url.path + "-journal"
            let bytes = Data("unfinished transaction".utf8)
            try #require(
                FileManager.default.createFile(
                    atPath: rollback, contents: bytes, attributes: [.posixPermissions: 0o600]))
            #expect(throws: StoreError.invalidPath) {
                _ = try DictationJournalDatabase(root: root, databaseKey: key)
            }
            #expect(!FileManager.default.fileExists(atPath: url.path))
            #expect(try Data(contentsOf: URL(fileURLWithPath: rollback)) == bytes)
        }
    }

    @Test func rejectsPlaintextAndLinksWithoutRewriting() async throws {
        try await withRoot { root, url in
            let bytes = Data("SQLite format 3\0".utf8)
            try #require(
                FileManager.default.createFile(
                    atPath: url.path, contents: bytes, attributes: [.posixPermissions: 0o600]))
            #expect(throws: StoreError.plaintextDatabase) {
                _ = try DictationJournalDatabase(root: root, databaseKey: key)
            }
            let original = root.appending(path: "original")
            try FileManager.default.moveItem(at: url, to: original)
            try FileManager.default.createSymbolicLink(at: url, withDestinationURL: original)
            #expect(throws: StoreError.invalidPath) {
                _ = try DictationJournalDatabase(root: root, databaseKey: key)
            }
            #expect(try Data(contentsOf: original) == bytes)
        }
    }
}
