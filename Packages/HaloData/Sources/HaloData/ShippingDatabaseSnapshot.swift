import Darwin
import Foundation
import GRDB

/// Database-only staging. The caller must hold a quiescence lease for the source and supply
/// an unused stage path under a trusted, stable destination parent. This never activates storage.
enum ShippingDatabaseSnapshot {
    static func stage(
        from source: URL, in directory: URL, key: Data, afterCopy: () throws -> Void = {}
    ) throws -> URL {
        // mkdir with no intermediate creation also refuses an existing stage or symlink.
        guard mkdir(directory.path, 0o700) == 0 else { throw StoreError.fileSystem }
        let snapshot = directory.appending(path: "halo.db")
        do {
            try copyFile(from: source, to: snapshot, optional: false)
            try copyFile(from: wal(for: source), to: wal(for: snapshot), optional: true)
            // SQLite rebuilds its transient shared memory from the copied WAL in the private stage.
            try afterCopy()
            try verifyAndConsolidate(snapshot, key: key)
            return snapshot
        } catch {
            try FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    private static func wal(for database: URL) -> URL {
        URL(filePath: database.path + "-wal")
    }

    private static func copyFile(from source: URL, to destination: URL, optional: Bool) throws {
        let fd = open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0, optional, errno == ENOENT { return }
        guard fd >= 0 else { throw StoreError.fileSystem }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw StoreError.fileSystem }
        let outputFD = open(destination.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard outputFD >= 0 else { throw StoreError.fileSystem }
        let output = FileHandle(fileDescriptor: outputFD, closeOnDealloc: true)
        while let bytes = try input.read(upToCount: 1_048_576), !bytes.isEmpty {
            try output.write(contentsOf: bytes)
        }
        try output.close()
    }

    private static func verifyAndConsolidate(_ snapshot: URL, key: Data) throws {
        do {
            var configuration = Configuration()
            configuration.prepareDatabase { db in
                try LocalStore.prepareCipher(db, key: key)
            }
            let queue = try DatabaseQueue(path: snapshot.path, configuration: configuration)
            let registered = try LocalStore.migrationPlan().migrations
            try queue.writeWithoutTransaction { db in
                // The interim library is WAL-backed. Do not silently accept another journal format.
                guard try String.fetchOne(db, sql: "PRAGMA journal_mode") == "wal",
                    try db.tableExists("grdb_migrations")
                else { throw StoreError.cipherMismatch }
                // GRDB's appliedMigrations filters unknown IDs and sorts by registration order.
                let applied = try String.fetchAll(
                    db, sql: "SELECT identifier FROM grdb_migrations ORDER BY rowid LIMIT ?",
                    arguments: [registered.count + 1])
                guard !applied.isEmpty, registered.starts(with: applied),
                    try String.fetchOne(db, sql: "PRAGMA journal_mode = DELETE") == "delete",
                    try String.fetchAll(db, sql: "PRAGMA integrity_check") == ["ok"],
                    try String.fetchAll(db, sql: "PRAGMA cipher_integrity_check").isEmpty
                else { throw StoreError.cipherMismatch }
            }
            try queue.close()
        } catch let error as DatabaseError where error.resultCode == .SQLITE_NOTADB {
            throw StoreError.wrongKey
        } catch is DatabaseError {
            throw StoreError.fileSystem
        }
    }
}
