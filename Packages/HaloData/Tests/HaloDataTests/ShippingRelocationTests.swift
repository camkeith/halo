import Darwin
import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct ShippingRelocationTests {
    private static let productionID = "io.github.camkeith.halo"
    private struct Stop: Error {}

    private func relocationSource(_ fixture: StoreFixture) throws -> ShippingRelocationSource {
        let source = try ShippingRelocationSource.open(in: fixture.support)
        return try #require(source)
    }

    @Test func sharedLeaseBlocksInventoryAndCannotBeTakenDuringStaging() async throws {
        try await withCommittedWAL { fixture, key, _, stage in
            let writer = open(fixture.root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard writer >= 0 else { throw StoreError.fileSystem }
            defer { _ = close(writer) }
            guard flock(writer, LOCK_SH | LOCK_NB) == 0 else { throw StoreError.fileSystem }

            // A caller with a contended lease must stop before it even inspects this entry.
            let unexpected = fixture.root.appending(path: "unexpected")
            try Data([0x41]).write(to: unexpected)
            let before = try sourceState(fixture.root)
            #expect(throws: POSIXError(.EWOULDBLOCK)) {
                try ShippingDatabaseSnapshot.stage(from: relocationSource(fixture), in: stage, key: key)
            }
            #expect(!FileManager.default.fileExists(atPath: stage.path))
            #expect(!FileManager.default.fileExists(atPath: fixture.support.appending(path: "storage-layout-v1").path))
            #expect(try sourceState(fixture.root) == before)
            try FileManager.default.removeItem(at: unexpected)
            guard flock(writer, LOCK_UN) == 0 else { throw StoreError.fileSystem }

            let quiescent = try sourceState(fixture.root)
            let snapshot = try ShippingDatabaseSnapshot.stage(from: relocationSource(fixture), in: stage, key: key) {
                let result = flock(writer, LOCK_SH | LOCK_NB)
                let lockError = errno
                #expect(result == -1 && lockError == EWOULDBLOCK)
            }
            #expect(FileManager.default.fileExists(atPath: snapshot.path))
            #expect(try sourceState(fixture.root) == quiescent)
            let reacquired = flock(writer, LOCK_SH | LOCK_NB)
            let lockError = errno
            #expect(reacquired == 0, "Shared lock after stage returned errno \(lockError)")
        }
    }

    @Test func snapshotKeepsCommittedWALRowsWithoutChangingSource() async throws {
        try await withCommittedWAL { fixture, key, id, stage in
            let before = try sourceState(fixture.root)
            let snapshot = try ShippingDatabaseSnapshot.stage(from: relocationSource(fixture), in: stage, key: key)
            #expect(snapshot == stage.appending(path: "halo.db"))
            #expect(mode(of: stage) == 0o700)
            #expect(mode(of: snapshot) == 0o600)
            #expect(try Data(contentsOf: snapshot).prefix(16) != Data("SQLite format 3\0".utf8))
            let db = try connection(snapshot, key: key)
            let text = try db.read {
                try String.fetchOne($0, sql: "SELECT raw_text FROM dictation WHERE id = ?", arguments: [id])
            }
            #expect(text == "WAL-only relocation marker")
            let stagedFiles = try FileManager.default.contentsOfDirectory(atPath: stage.path).sorted()
            #expect(stagedFiles == ["halo.db", "recovery.bin"])
            #expect(!FileManager.default.fileExists(atPath: fixture.support.appending(path: "storage-layout-v1").path))
            #expect(try sourceState(fixture.root) == before)
        }
    }

    @Test func interruptionAfterEnvelopeCopyCleansStageAndAllowsRetry() async throws {
        try await withCommittedWAL { fixture, key, _, stage in
            let before = try sourceState(fixture.root)
            let envelope = try Data(contentsOf: fixture.recoveryURL)
            let stagedEnvelope = stage.appending(path: "recovery.bin")
            #expect(throws: Stop.self) {
                try ShippingDatabaseSnapshot.stage(from: relocationSource(fixture), in: stage, key: key) {
                    #expect(fileSize(stage.appending(path: "halo.db-wal")) > 32)
                    try #require(try Data(contentsOf: stagedEnvelope) == envelope)
                    throw Stop()
                }
            }
            #expect(!FileManager.default.fileExists(atPath: stage.path))
            #expect(try sourceState(fixture.root) == before)
            let snapshot = try ShippingDatabaseSnapshot.stage(from: relocationSource(fixture), in: stage, key: key)
            #expect(FileManager.default.fileExists(atPath: snapshot.path))
            #expect(try Data(contentsOf: stagedEnvelope) == envelope)
            #expect(try sourceState(fixture.root) == before)
        }
    }

    @Test func wrongKeyLeavesNoStagedDatabase() async throws {
        try await withCommittedWAL { fixture, key, _, stage in
            let before = try sourceState(fixture.root)
            let wrongKey = Data(key.map { $0 ^ 0xFF })
            #expect(throws: StoreError.wrongKey) {
                try ShippingDatabaseSnapshot.stage(
                    from: relocationSource(fixture), in: stage, key: wrongKey)
            }
            #expect(!FileManager.default.fileExists(atPath: stage.path))
            #expect(try sourceState(fixture.root) == before)
        }
    }

    @Test func snapshotAcceptsOlderRegisteredPrefixWithoutMigratingIt() async throws {
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        let store = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v4-library-views")
        try await store.open()
        let key = try #require(await fixture.keys.databaseKey())
        await store.close()
        let before = try sourceState(fixture.root)
        #expect(before["recovery.bin"] == nil)
        let stage = fixture.support.appending(path: "relocation-stage", directoryHint: .isDirectory)
        let snapshot = try ShippingDatabaseSnapshot.stage(from: relocationSource(fixture), in: stage, key: key)
        #expect(try FileManager.default.contentsOfDirectory(atPath: stage.path) == ["halo.db"])
        let db = try connection(snapshot, key: key)
        let migrations = try await db.read {
            try String.fetchAll($0, sql: "SELECT identifier FROM grdb_migrations ORDER BY rowid")
        }
        #expect(migrations == ["v1", "v2", "v3", "v4-library-views"])
        #expect(try sourceState(fixture.root) == before)
    }

    @Test func refusesFutureMigration() async throws {
        try await expectRefusal(["v1", "v2", "v3", "v4-library-views", "v5-personalization", "v99-future"])
    }

    @Test func refusesFutureMigrationCommittedOnlyInWAL() async throws {
        try await withCommittedWAL { fixture, key, _, stage in
            let writer = try connection(fixture.databaseURL, key: key, readonly: false)
            defer { try? writer.close() }
            let checkpointed = try Data(contentsOf: fixture.databaseURL)
            let wal = fixture.root.appending(path: "halo.db-wal")
            let walSize = fileSize(wal)
            try writer.write { db in
                try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v99-future')")
            }
            try #require(try Data(contentsOf: fixture.databaseURL) == checkpointed)
            try #require(fileSize(wal) > walSize)
            let before = try sourceState(fixture.root)
            #expect(throws: StoreError.cipherMismatch) {
                try ShippingDatabaseSnapshot.stage(from: relocationSource(fixture), in: stage, key: key)
            }
            #expect(!FileManager.default.fileExists(atPath: stage.path))
            #expect(!FileManager.default.fileExists(atPath: fixture.support.appending(path: "storage-layout-v1").path))
            #expect(try sourceState(fixture.root) == before)
        }
    }

    @Test func refusesGapInMigrationHistory() async throws {
        try await expectRefusal(["v1", "v3"])
    }

    @Test func refusesReorderedMigrationHistory() async throws {
        try await expectRefusal(["v2", "v1"])
    }

    @Test func refusesEmptyMigrationHistory() async throws {
        try await expectRefusal([])
    }

    @Test func inventoriesAudioAndRecoveryWithWALWhileSkippingTransientFiles() async throws {
        try await withCommittedWAL { fixture, key, _, stage in
            let audio = "00000000-0000-0000-0000-000000000001.haloaudio"
            let journal = "00000000-0000-0000-0000-000000000002.haloaudio"
            let audioPath = fixture.root.appending(path: "Audio/\(audio)")
            let journalPath = fixture.root.appending(path: "Staging/\(journal)")
            let export = fixture.root.appending(path: "Exports.tmp/unfinished")
            let marker = Data([0x41, 0x42])
            for file in [audioPath, journalPath, export] { try marker.write(to: file) }
            let before = try sourceState(fixture.root)
            let source = try relocationSource(fixture)
            #expect(source.files == ["Audio/\(audio)", "Staging/\(journal)", "halo.db", "halo.db-wal", "recovery.bin"])
            _ = try ShippingDatabaseSnapshot.stage(from: source, in: stage, key: key)
            let stagedFiles = try FileManager.default.contentsOfDirectory(atPath: stage.path).sorted()
            #expect(stagedFiles == ["halo.db", "recovery.bin"])
            #expect(try sourceState(fixture.root) == before)
            for file in [audioPath, journalPath, export] {
                #expect(try Data(contentsOf: file) == marker)
            }
        }
    }

    @Test func ignoresDebugLibraryWhenProductionIsAbsent() throws {
        let debug = StoreFixture()
        defer { debug.remove() }
        try makeInventoryFixture(debug)
        let before = try sourceState(debug.root)
        #expect(try ShippingRelocationSource.open(in: debug.support) == nil)
        #expect(try sourceState(debug.root) == before)
    }

    @Test func refusesIncompleteProductionLibrary() throws {
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: true)
        #expect(throws: StoreError.invalidPath) {
            try ShippingRelocationSource.open(in: fixture.support)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).isEmpty)
    }

    @Test func refusesSymlinkedProductionComponents() throws {
        for redirectParent in [true, false] {
            let fixture = StoreFixture(bundleIdentifier: Self.productionID)
            defer { fixture.remove() }
            let target = StoreLocation.root(applicationSupport: fixture.support, bundleIdentifier: "other")
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            let file = target.appending(path: "halo.db")
            let marker = Data([0x41])
            try marker.write(to: file)
            let link = redirectParent ? fixture.root.deletingLastPathComponent() : fixture.root
            let destination = redirectParent ? target.deletingLastPathComponent() : target
            try FileManager.default.createDirectory(
                at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: destination)
            #expect(throws: StoreError.invalidPath) {
                try ShippingRelocationSource.open(in: fixture.support)
            }
            #expect(try Data(contentsOf: file) == marker)
        }
    }

    @Test func refusesUnexpectedLibraryAndJournalNames() throws {
        for path in [
            "Attachments", "Audio/not-a-recording.haloaudio", "Staging/FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF.haloaudio",
        ] {
            let fixture = StoreFixture(bundleIdentifier: Self.productionID)
            defer { fixture.remove() }
            try makeInventoryFixture(fixture)
            let item = fixture.root.appending(path: path)
            try FileManager.default.createDirectory(
                at: item.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: item)
            #expect(throws: StoreError.invalidPath) {
                try ShippingRelocationSource.open(in: fixture.support)
            }
            #expect(try Data(contentsOf: item).isEmpty)
        }
    }

    @Test func refusesNonregularAndLinkedItems() throws {
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        try makeInventoryFixture(fixture)
        let manager = FileManager.default
        let sidecar = fixture.root.appending(path: "halo.db-wal")
        let marker = Data([0x41])
        let other = fixture.support.appending(path: "other.db")
        try marker.write(to: other)
        try manager.linkItem(at: other, to: sidecar)
        try expectUnsafeInventory(fixture)
        try manager.removeItem(at: sidecar)
        guard mkfifo(sidecar.path, 0o600) == 0 else { throw StoreError.fileSystem }
        try expectUnsafeInventory(fixture)
        try manager.removeItem(at: sidecar)
        try manager.createSymbolicLink(at: sidecar, withDestinationURL: fixture.support.appending(path: "missing"))
        try expectUnsafeInventory(fixture)
        try manager.removeItem(at: sidecar)
        let exports = fixture.root.appending(path: "Exports.tmp")
        try manager.createSymbolicLink(at: exports, withDestinationURL: fixture.support)
        try expectUnsafeInventory(fixture)
        #expect(try Data(contentsOf: other) == marker)
    }

    @Test func databaseAndRecoveryCopiesUseTheInventoriedDirectoryAfterRename() async throws {
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await store.insertDictation(
            rawText: "original library", cleanedText: nil, bundleID: nil, createdAt: Date())
        let key = try #require(await fixture.keys.databaseKey())
        let audioKey = try #require(await fixture.keys.audioKey())
        let secret = try #require(await fixture.keys.recoverySecret())
        await store.close()
        let originalEnvelope = try Data(contentsOf: fixture.recoveryURL)
        let source = try relocationSource(fixture)
        let original = fixture.support.appending(path: "original", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: fixture.root, to: original)
        try makeInventoryFixture(fixture)
        try Data("different envelope".utf8).write(to: fixture.recoveryURL)
        // The replacement directory can be leased while the original inode remains leased at its new name.
        #expect(try relocationSource(fixture).files == ["halo.db", "recovery.bin"])
        let before = try sourceState(fixture.root)
        let stage = fixture.support.appending(path: "relocation-stage", directoryHint: .isDirectory)
        let snapshot = try ShippingDatabaseSnapshot.stage(from: source, in: stage, key: key)
        let stagedEnvelope = stage.appending(path: "recovery.bin")
        #expect(mode(of: stagedEnvelope) == 0o600)
        let bytes = try Data(contentsOf: stagedEnvelope)
        #expect(bytes == originalEnvelope)
        let recovered = try RecoverySecret.open(envelope: bytes, secret: secret)
        let databaseKeyMatches = recovered.database == key
        let audioKeyMatches = recovered.audio == audioKey
        #expect(databaseKeyMatches)
        #expect(audioKeyMatches)
        let db = try connection(snapshot, key: key)
        let text = try await db.read {
            try String.fetchOne($0, sql: "SELECT raw_text FROM dictation WHERE id = ?", arguments: [id])
        }
        #expect(text == "original library")
        #expect(try sourceState(fixture.root) == before)
    }

    private func makeInventoryFixture(_ fixture: StoreFixture) throws {
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: true)
        try Data("fixture database".utf8).write(to: fixture.databaseURL)
    }

    private func expectUnsafeInventory(_ fixture: StoreFixture) throws {
        #expect(throws: StoreError.invalidPath) {
            try ShippingRelocationSource.open(in: fixture.support)
        }
    }

    private func expectRefusal(_ identifiers: [String]) async throws {
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let key = try #require(await fixture.keys.databaseKey())
        await store.close()
        let db = try connection(fixture.databaseURL, key: key, readonly: false)
        try await db.write { db in
            try db.execute(sql: "DELETE FROM grdb_migrations")
            for id in identifiers {
                try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES (?)", arguments: [id])
            }
        }
        try db.close()
        let before = try sourceState(fixture.root)
        let stage = fixture.support.appending(path: "relocation-stage", directoryHint: .isDirectory)
        #expect(throws: StoreError.cipherMismatch) {
            try ShippingDatabaseSnapshot.stage(from: relocationSource(fixture), in: stage, key: key)
        }
        #expect(!FileManager.default.fileExists(atPath: stage.path))
        #expect(try sourceState(fixture.root) == before)
    }

    private func withCommittedWAL(
        _ body: (StoreFixture, Data, String, URL) throws -> Void
    ) async throws {
        let fixture = StoreFixture(bundleIdentifier: Self.productionID)
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        do {
            _ = try await store.walTruncateCounts()
            let key = try #require(await fixture.keys.databaseKey())
            let checkpointed = try Data(contentsOf: fixture.databaseURL)
            let id = try await store.insertDictation(
                rawText: "WAL-only relocation marker", cleanedText: nil, bundleID: nil, createdAt: Date())
            try #require(try Data(contentsOf: fixture.databaseURL) == checkpointed)
            try #require(fileSize(fixture.root.appending(path: "halo.db-wal")) > 32)
            // The writer is idle and remains open only to keep the committed WAL from being checkpointed on close.
            try body(fixture, key, id, fixture.support.appending(path: "relocation-stage", directoryHint: .isDirectory))
        } catch {
            await store.close()
            throw error
        }
        await store.close()
    }

    private struct FileState: Equatable {
        let bytes: Data
        let mode: Int
    }

    private func sourceState(_ root: URL) throws -> [String: FileState] {
        var state = [".": FileState(bytes: Data(), mode: mode(of: root))]
        for file in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            let bytes = file.hasDirectoryPath ? Data() : try Data(contentsOf: file)
            state[file.lastPathComponent] = FileState(bytes: bytes, mode: mode(of: file))
        }
        return state
    }

    private func connection(_ url: URL, key: Data, readonly: Bool = true) throws -> DatabaseQueue {
        var configuration = Configuration()
        configuration.readonly = readonly
        configuration.prepareDatabase {
            try LocalStore.prepareCipher($0, key: key)
        }
        return try DatabaseQueue(path: url.path, configuration: configuration)
    }
}
