import Darwin
import Foundation
import GRDB

/// Stages the database, optional recovery envelope and encrypted recordings under the source's advisory lock.
/// The caller must quiesce nonparticipating writers and supply an unused path under a trusted, stable parent.
enum ShippingDatabaseSnapshot {
    static func stage(
        from source: ShippingRelocationSource, in directory: URL, key: Data, afterCopy: () throws -> Void = {}
    ) throws -> URL {
        defer { withExtendedLifetime(source) {} }
        // mkdir with no intermediate creation also refuses an existing stage or symlink.
        guard mkdir(directory.path, 0o700) == 0 else { throw StoreError.fileSystem }
        do {
            let folders = try prepareAudioDirectories(from: source, in: directory) { folder in
                try publishExcludedDirectory(at: folder)
            }
            return try populate(from: source, in: directory, audioDirectories: folders, key: key, afterCopy: afterCopy)
        } catch {
            try FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    static func prepareAudioDirectories(
        from source: ShippingRelocationSource, in directory: URL, create: (URL) throws -> Void
    ) throws -> [URL] {
        var directories: [URL] = []
        for folder in ShippingRelocationSource.audioFolders where !source.audioFiles(in: folder).isEmpty {
            let destination = directory.appending(path: folder, directoryHint: .isDirectory)
            try create(destination)
            // Exclusion is visible before any recording is copied into the directory.
            try LocalStore.excludeFromBackup(destination)
            try waitForBackupExclusion(destination)
            directories.append(destination)
        }
        return directories
    }

    static func populate(
        from source: ShippingRelocationSource, in directory: URL, audioDirectories: [URL], key: Data,
        afterCopy: () throws -> Void
    ) throws -> URL {
        if source.hasDictationJournal {
            // Only inspect a private copy. Opening the original could recover or migrate it.
            try source.validateSnapshotInputs()
            let name = DictationJournalDatabase.filename
            let journal = directory.appending(path: name)
            try copyFile(from: source.openRootFile(name), to: journal)
            try DictationJournalDatabase.verifyDrained(at: journal, databaseKey: key)
            try FileManager.default.removeItem(at: journal)
        }
        let snapshot = directory.appending(path: "halo.db")
        try copyFile(from: source.openRootFile("halo.db"), to: snapshot)
        for name in ["halo.db-wal", "recovery.bin"] where source.files.contains(name) {
            try copyFile(from: source.openRootFile(name), to: directory.appending(path: name))
        }
        for destination in audioDirectories {
            let folder = destination.lastPathComponent
            for name in source.audioFiles(in: folder) {
                try copyRecording(
                    from: source.openAudioFile(name, in: folder), to: destination.appending(path: name))
            }
        }
        // SQLite rebuilds its transient shared memory from the copied WAL in the private stage.
        try afterCopy()
        try verifyAndConsolidate(snapshot, key: key)
        try source.validateSnapshotInputs()
        for directory in audioDirectories { try verifyBackupExclusion(directory) }
        return snapshot
    }

    /// The exclusion attribute `isExcludedFromBackup` writes. A resource-value read of that flag can still
    /// report the previous answer after the attribute has changed, so the check reads the attribute.
    private static let backupExclusionAttribute = "com.apple.metadata:com_apple_backup_excludeItem"

    static func verifyBackupExclusion(_ file: URL, expected: Bool = true) throws {
        guard try backupExclusionAttributeIsPresent(file) == expected else { throw StoreError.fileSystem }
    }

    /// Creates `destination` only after its backup exclusion attribute is visible.
    private static func publishExcludedDirectory(at destination: URL) throws {
        let hidden = destination.deletingLastPathComponent().appending(
            path: ".\(destination.lastPathComponent).unpublished", directoryHint: .isDirectory)
        guard mkdir(hidden.path, 0o700) == 0 else { throw StoreError.fileSystem }
        try LocalStore.excludeFromBackup(hidden)
        try waitForBackupExclusion(hidden)
        guard rename(hidden.path, destination.path) == 0 else { throw StoreError.fileSystem }
    }

    /// Waits until `url`'s backup exclusion attribute is visible.
    private static func waitForBackupExclusion(_ url: URL) throws {
        for _ in 0..<200 {
            if (try? verifyBackupExclusion(url)) != nil { return }
            usleep(10_000)
        }
        try verifyBackupExclusion(url)
    }

    private static func backupExclusionAttributeIsPresent(_ file: URL) throws -> Bool {
        if getxattr(file.path, backupExclusionAttribute, nil, 0, 0, XATTR_NOFOLLOW) >= 0 { return true }
        let error = errno
        guard error == ENOATTR else { throw StoreError.fileSystem }
        return false
    }

    private static func copyFile(from input: FileHandle, to destination: URL) throws {
        let outputFD = open(destination.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard outputFD >= 0 else { throw StoreError.fileSystem }
        let output = FileHandle(fileDescriptor: outputFD, closeOnDealloc: true)
        guard fchmod(outputFD, 0o600) == 0 else { throw StoreError.fileSystem }
        while let bytes = try input.read(upToCount: 1_048_576), !bytes.isEmpty {
            try output.write(contentsOf: bytes)
        }
        try output.close()
    }

    /// Copies one recording through a private name and publishes that name only after its backup exclusion
    /// attribute is visible.
    private static func copyRecording(from input: FileHandle, to destination: URL) throws {
        let hidden = destination.deletingLastPathComponent().appending(
            path: ".\(destination.lastPathComponent).unpublished")
        let outputFD = open(hidden.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard outputFD >= 0 else { throw StoreError.fileSystem }
        let output = FileHandle(fileDescriptor: outputFD, closeOnDealloc: true)
        guard fchmod(outputFD, 0o600) == 0 else { throw StoreError.fileSystem }
        try LocalStore.excludeFromBackup(hidden)
        try waitForBackupExclusion(hidden)
        while let bytes = try input.read(upToCount: 1_048_576), !bytes.isEmpty {
            try output.write(contentsOf: bytes)
        }
        try output.close()
        guard rename(hidden.path, destination.path) == 0 else { throw StoreError.fileSystem }
    }

    private static func verifyAndConsolidate(_ snapshot: URL, key: Data) throws {
        do {
            var configuration = Configuration()
            configuration.prepareDatabase { db in
                try LocalStore.prepareCipher(db, key: key)
            }
            let queue = try DatabaseQueue(path: snapshot.path, configuration: configuration)
            let migrationPlan = try LocalStore.migrationPlan()
            let registered = migrationPlan.migrations
            try queue.writeWithoutTransaction { db in
                // The interim library is WAL-backed. Do not silently accept another journal format.
                guard try String.fetchOne(db, sql: "PRAGMA journal_mode") == "wal",
                    try db.tableExists("grdb_migrations")
                else { throw StoreError.cipherMismatch }
                // GRDB's appliedMigrations filters unknown IDs and sorts by registration order.
                let applied = try String.fetchAll(
                    db, sql: "SELECT identifier FROM grdb_migrations ORDER BY rowid LIMIT ?",
                    arguments: [registered.count + 1])
                guard let latest = applied.last, registered.starts(with: applied),
                    try String.fetchOne(db, sql: "PRAGMA journal_mode = DELETE") == "delete",
                    try String.fetchAll(db, sql: "PRAGMA integrity_check") == ["ok"],
                    try String.fetchAll(db, sql: "PRAGMA cipher_integrity_check").isEmpty
                else { throw StoreError.cipherMismatch }
                // Use SQLite's persisted definitions from the verified migration prefix as the reference.
                let reference = try DatabaseQueue()
                try migrationPlan.migrate(reference, upTo: latest)
                let expected = try reference.read(searchSchema)
                guard try searchSchema(db) == expected else { throw StoreError.cipherMismatch }
                if try db.tableExists("dictation_publication") {
                    guard try Int.fetchOne(db, sql: "SELECT 1 FROM dictation_publication LIMIT 1") == nil else {
                        throw StoreError.invalidJournal
                    }
                }
                try verifySearchIndexes(db)
                try verifyRecordingPaths(db)
            }
            try queue.close()
        } catch let error as DatabaseError where error.resultCode == .SQLITE_NOTADB {
            throw StoreError.wrongKey
        } catch is DatabaseError {
            throw StoreError.fileSystem
        }
    }

    private static func verifyRecordingPaths(_ db: Database) throws {
        let rows = try Row.fetchCursor(db, sql: "SELECT id, relative_path FROM recording")
        while let row = try rows.next() {
            // Preserve canonical links even if a backup omitted audio or a crash moved a file ahead of its commit.
            guard let id: String = row["id"], let path: String = row["relative_path"],
                UUID(uuidString: id)?.uuidString.lowercased() == id,
                path == "Audio/\(id).haloaudio" || path == "Staging/\(id).haloaudio"
            else { throw StoreError.invalidPath }
        }
    }

    private static func searchSchema(_ db: Database) throws -> [Row] {
        try Row.fetchAll(
            db,
            sql: """
                SELECT type, name, tbl_name, sql FROM sqlite_schema
                WHERE (type = 'table' AND name IN (
                    'dictation_fts', 'meeting_fts', 'note_fts', 'ask_fts', 'dictation_publication'))
                   OR (type = 'trigger' AND tbl_name IN (
                     'dictation', 'meeting', 'note', 'ask_conversation', 'ask_version', 'ask_reply'))
                ORDER BY type, name
                """
        )
    }

    private static func verifySearchIndexes(_ db: Database) throws {
        // A library from before `v6-ask` has no chat index.
        let ask = try db.tableExists("ask_fts") ? ["ask_fts"] : []
        for table in ["dictation_fts", "meeting_fts", "note_fts"] + ask {
            let secureDelete = try Int.fetchOne(db, sql: "SELECT v FROM \(table)_config WHERE k = 'secure-delete'")
            guard secureDelete == 1 else { throw StoreError.cipherMismatch }
            // FTS5 checks both the index structure and the external content when rank is 1.
            do {
                try db.execute(sql: "INSERT INTO \(table)(\(table), rank) VALUES('integrity-check', 1)")
            } catch let error as DatabaseError where error.resultCode == .SQLITE_CORRUPT {
                throw StoreError.cipherMismatch
            }
        }
    }
}
