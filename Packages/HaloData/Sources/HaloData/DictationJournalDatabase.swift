import CryptoKit
import Darwin
import Foundation
import GRDB
import Synchronization

/// A single writer independent of halo.db. DELETE mode retires the rollback file at each commit,
/// so deleting a wrapped audio key does not leave an old key in a second WAL.
final class DictationJournalDatabase: Sendable {
    static let filename = "dictation-journal.db"
    private let writer: Mutex<DatabaseQueue?>

    init(
        root: URL, databaseKey: Data, lease: ShippingLibraryLease? = nil,
        allowCreate: Bool = true, verifyingAudioKey: Data? = nil
    ) throws {
        let key = try Self.journalKey(databaseKey)
        let path = root.appending(path: Self.filename).path
        let identity = try Self.prepareFile(path, allowCreate: allowCreate)
        var configuration = Configuration()
        configuration.busyMode = .immediateError
        let requiresLease = lease != nil
        configuration.prepareDatabase { [weak lease] db in
            if requiresLease {
                guard let lease else { throw StoreError.notOpen }
                try lease.retainThroughClose(of: db.sqliteConnection)
            }
            try LocalStore.prepareCipher(db, key: key)
            try db.execute(sql: "PRAGMA secure_delete = ON")
            try db.execute(sql: "PRAGMA temp_store = MEMORY")
            try db.execute(sql: "PRAGMA mmap_size = 0")
            try db.execute(sql: "PRAGMA fullfsync = ON")
            // EXTRA adds a directory sync after deleting the rollback journal.
            try db.execute(sql: "PRAGMA synchronous = EXTRA")
            guard try Int.fetchOne(db, sql: "PRAGMA secure_delete") == 1,
                try Int.fetchOne(db, sql: "PRAGMA temp_store") == 2,
                try Int.fetchOne(db, sql: "PRAGMA mmap_size") == 0,
                try Int.fetchOne(db, sql: "PRAGMA fullfsync") == 1,
                try Int.fetchOne(db, sql: "PRAGMA synchronous") == 3,
                try String.fetchOne(db, sql: "PRAGMA journal_mode") == "delete"
            else { throw StoreError.cipherMismatch }
        }
        do {
            let queue = try DatabaseQueue(path: path, configuration: configuration)
            var named = stat()
            guard lstat(path, &named) == 0, ShippingLibraryLease.Identity(named) == identity else {
                throw StoreError.invalidPath
            }
            try queue.write { db in
                let version = try Int.fetchOne(db, sql: "PRAGMA user_version")
                if let verifyingAudioKey, version == 1 || version == 2 {
                    let wrappedKeys = try Data.fetchCursor(db, sql: "SELECT wrapped_file_key FROM recording")
                    while let wrapped = try wrappedKeys.next() {
                        guard var key = try? LocalStore.unwrap(wrapped, audioKey: verifyingAudioKey) else {
                            throw StoreError.wrongKey
                        }
                        defer { key.resetBytes(in: key.startIndex..<key.endIndex) }
                        guard key.count == 32 else { throw StoreError.wrongKey }
                    }
                }
                switch version {
                case 0:
                    guard allowCreate else { throw StoreError.invalidJournal }
                    try db.execute(sql: Self.schema)
                    fallthrough
                case 1:
                    try db.execute(sql: Self.recordingIdentity)
                case 2:
                    break
                default:
                    throw StoreError.invalidJournal
                }
            }
            writer = Mutex(queue)
        } catch let error as DatabaseError where error.resultCode == .SQLITE_NOTADB {
            throw StoreError.wrongKey
        }
    }

    // Keep the open check and the complete GRDB operation in the same critical section as close.
    @concurrent func read<T: Sendable>(_ body: @Sendable (Database) throws -> T) async throws -> T {
        try writer.withLock { queue in
            guard let queue else { throw StoreError.notOpen }
            return try queue.read(body)
        }
    }

    @concurrent func write<T: Sendable>(_ body: @Sendable (Database) throws -> T) async throws -> T {
        try writer.withLock { queue in
            guard let queue else { throw StoreError.notOpen }
            return try queue.write(body)
        }
    }

    func close() throws {
        try writer.withLock { queue in
            try queue?.close()
            queue = nil
        }
    }

    /// Relocation may omit only an authenticated empty copy of an exact known schema.
    /// This path never creates a journal or upgrades the copy.
    static func verifyDrained(at file: URL, databaseKey: Data) throws {
        let key = try journalKey(databaseKey)
        var configuration = Configuration()
        configuration.readonly = true
        configuration.prepareDatabase { db in
            try LocalStore.prepareCipher(db, key: key)
            try db.execute(sql: "PRAGMA temp_store = MEMORY")
        }
        let copy = try DatabaseQueue(path: file.path, configuration: configuration)
        try copy.read { db in
            let version = try Int.fetchOne(db, sql: "PRAGMA user_version")
            guard version == 1 || version == 2, try String.fetchOne(db, sql: "PRAGMA journal_mode") == "delete",
                try String.fetchAll(db, sql: "PRAGMA cipher_integrity_check").isEmpty,
                try String.fetchAll(db, sql: "PRAGMA integrity_check") == ["ok"]
            else { throw StoreError.invalidJournal }
            let reference = try DatabaseQueue()
            let definitions = "SELECT type, name, tbl_name, sql FROM sqlite_schema ORDER BY type, name"
            let expected = try reference.write { schemaDB in
                try schemaDB.execute(sql: Self.schema)
                if version == 2 { try schemaDB.execute(sql: Self.recordingIdentity) }
                return try Row.fetchAll(schemaDB, sql: definitions)
            }
            guard try Row.fetchAll(db, sql: definitions) == expected,
                try Int.fetchOne(db, sql: "SELECT 1 FROM dictation LIMIT 1") == nil,
                try Int.fetchOne(db, sql: "SELECT 1 FROM recording LIMIT 1") == nil,
                try Int.fetchOne(db, sql: "SELECT 1 FROM dictation_replacement LIMIT 1") == nil
            else { throw StoreError.invalidJournal }
        }
        try copy.close()
    }

    static func journalKey(_ databaseKey: Data) throws -> Data {
        guard databaseKey.count == 32 else { throw StoreError.wrongKey }
        let key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: databaseKey), info: Data("Halo dictation journal v1".utf8),
            outputByteCount: 32)
        return key.withUnsafeBytes { Data($0) }
    }

    /// Inspect before opening SQLite. Closing another descriptor after SQLite takes a lock can release it.
    private static func prepareFile(_ path: String, allowCreate: Bool) throws -> ShippingLibraryLease.Identity {
        var flags = O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        if allowCreate { flags |= O_CREAT }
        var sidecar = stat()
        for suffix in ["-journal", "-wal", "-shm"] {
            if lstat(path + suffix, &sidecar) == 0 {
                guard suffix == "-journal", isPrivateFile(sidecar) else { throw StoreError.invalidPath }
                // Recovery of a hot rollback journal requires its original database.
                flags &= ~O_CREAT
            } else if errno != ENOENT {
                throw StoreError.fileSystem
            }
        }
        let descriptor = open(path, flags, 0o600)
        guard descriptor >= 0 else { throw StoreError.invalidPath }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, isPrivateFile(info) else { throw StoreError.invalidPath }
        if try LocalStore.headerIsPlaintext(handle) { throw StoreError.plaintextDatabase }
        return ShippingLibraryLease.Identity(info)
    }

    private static func isPrivateFile(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1 && info.st_uid == geteuid()
            && info.st_mode & 0o777 == 0o600
    }

    // Keep the original ID after a no-audio finish removes the wrapped key and recording row.
    private static let recordingIdentity = """
        ALTER TABLE dictation ADD COLUMN original_recording_id TEXT;
        UPDATE dictation SET original_recording_id = (SELECT id FROM recording WHERE subject_id = dictation.id);
        -- v1 removed the original ID with the audio. Reserve a stable, non-UUID receipt for that session.
        UPDATE dictation SET original_recording_id = 'text-only:' || id
        WHERE state = 'done' AND original_recording_id IS NULL;
        CREATE TRIGGER journal_recording_identity AFTER INSERT ON recording BEGIN
          UPDATE dictation SET original_recording_id = NEW.id WHERE id = NEW.subject_id;
        END;
        PRAGMA user_version = 2;
        """

    // Keep column names compatible with the journal writer and the exact-session record decoder.
    private static let schema = """
        CREATE TABLE dictation (
          id TEXT PRIMARY KEY NOT NULL,
          created_at TEXT NOT NULL,
          created_at_fraction REAL NOT NULL DEFAULT 0 CHECK (created_at_fraction >= 0 AND created_at_fraction < 1),
          expires_at TEXT NOT NULL,
          bundle_id TEXT, raw_text TEXT NOT NULL, cleaned_text TEXT,
          state TEXT NOT NULL CHECK (state IN ('recording', 'untranscribed', 'done')),
          language TEXT, mode TEXT, app_name TEXT, engine TEXT,
          audio_ms INTEGER, decode_ms INTEGER, outcome TEXT, field_group_id TEXT,
          cleanup_model TEXT, cleanup_ms INTEGER, ai_edit_undone INTEGER NOT NULL DEFAULT 0,
          recovered INTEGER NOT NULL DEFAULT 0, speech_ms INTEGER, word_count INTEGER, tz_offset_min INTEGER,
          previous_text TEXT, previous_engine TEXT, previous_decode_ms INTEGER, corrected_text TEXT
        );
        CREATE TABLE recording (
          id TEXT PRIMARY KEY NOT NULL,
          subject_kind TEXT NOT NULL CHECK (subject_kind = 'dictation'),
          subject_id TEXT NOT NULL UNIQUE REFERENCES dictation(id) ON DELETE CASCADE,
          created_at TEXT NOT NULL, audio_expires_at TEXT,
          sample_rate INTEGER NOT NULL, channel_count INTEGER NOT NULL,
          frame_count INTEGER NOT NULL, byte_count INTEGER NOT NULL,
          relative_path TEXT NOT NULL, wrapped_file_key BLOB NOT NULL
        );
        CREATE TABLE dictation_replacement (
          dictation_id TEXT NOT NULL REFERENCES dictation(id) ON DELETE CASCADE,
          ordinal INTEGER NOT NULL, original TEXT NOT NULL, replacement TEXT NOT NULL,
          occurrence INTEGER NOT NULL, kind TEXT NOT NULL, source TEXT NOT NULL,
          note TEXT, undone INTEGER NOT NULL DEFAULT 0,
          PRIMARY KEY (dictation_id, ordinal)
        );
        PRAGMA user_version = 1;
        """
}
