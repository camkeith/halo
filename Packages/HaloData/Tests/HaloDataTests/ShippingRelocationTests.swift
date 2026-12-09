import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct ShippingRelocationTests {
    private struct Stop: Error {}

    @Test func snapshotKeepsCommittedWALRowsWithoutChangingSource() async throws {
        try await withCommittedWAL { fixture, key, id, stage in
            let before = try sourceState(fixture.root)
            let snapshot = try ShippingDatabaseSnapshot.stage(from: fixture.databaseURL, in: stage, key: key)
            #expect(snapshot == stage.appending(path: "halo.db"))
            #expect(mode(of: stage) == 0o700)
            #expect(mode(of: snapshot) == 0o600)
            #expect(try Data(contentsOf: snapshot).prefix(16) != Data("SQLite format 3\0".utf8))
            let db = try reader(snapshot, key: key)
            let text = try db.read {
                try String.fetchOne($0, sql: "SELECT raw_text FROM dictation WHERE id = ?", arguments: [id])
            }
            #expect(text == "WAL-only relocation marker")
            #expect(try FileManager.default.contentsOfDirectory(atPath: stage.path) == ["halo.db"])
            #expect(!FileManager.default.fileExists(atPath: fixture.support.appending(path: "storage-layout-v1").path))
            #expect(try sourceState(fixture.root) == before)
        }
    }

    @Test func interruptionCleansStageAndAllowsRetry() async throws {
        try await withCommittedWAL { fixture, key, _, stage in
            let before = try sourceState(fixture.root)
            #expect(throws: Stop.self) {
                try ShippingDatabaseSnapshot.stage(from: fixture.databaseURL, in: stage, key: key) {
                    #expect(fileSize(stage.appending(path: "halo.db-wal")) > 32)
                    throw Stop()
                }
            }
            #expect(!FileManager.default.fileExists(atPath: stage.path))
            #expect(try sourceState(fixture.root) == before)
            let snapshot = try ShippingDatabaseSnapshot.stage(from: fixture.databaseURL, in: stage, key: key)
            #expect(FileManager.default.fileExists(atPath: snapshot.path))
            #expect(try sourceState(fixture.root) == before)
        }
    }

    @Test func wrongKeyLeavesNoStagedDatabase() async throws {
        try await withCommittedWAL { fixture, key, _, stage in
            let before = try sourceState(fixture.root)
            let wrongKey = Data(key.map { $0 ^ 0xFF })
            #expect(throws: StoreError.wrongKey) {
                try ShippingDatabaseSnapshot.stage(
                    from: fixture.databaseURL, in: stage, key: wrongKey)
            }
            #expect(!FileManager.default.fileExists(atPath: stage.path))
            #expect(try sourceState(fixture.root) == before)
        }
    }

    private func withCommittedWAL(
        _ body: (StoreFixture, Data, String, URL) throws -> Void
    ) async throws {
        let fixture = StoreFixture()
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

    private func reader(_ url: URL, key: Data) throws -> DatabaseQueue {
        var configuration = Configuration()
        configuration.readonly = true
        configuration.prepareDatabase {
            try $0.execute(sql: "PRAGMA cipher_default_hmac_algorithm = HMAC_SHA256")
            try $0.useRawKey(key)
        }
        return try DatabaseQueue(path: url.path, configuration: configuration)
    }
}
