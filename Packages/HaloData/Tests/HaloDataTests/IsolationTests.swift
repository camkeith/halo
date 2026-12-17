import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct IsolationTests {
    @Test func closeDuringOpenWaitsForTheOpen() async throws {
        let keys = GateKeyStore()
        let support = FileManager.default.temporaryDirectory.appending(
            path: "halo-gate-\(UUID().uuidString)", directoryHint: .isDirectory)
        let root = StoreLocation.root(applicationSupport: support, bundleIdentifier: "io.github.camkeith.halo.dev")
        defer { try? FileManager.default.removeItem(at: support) }
        let store = LocalStore(root: root, keys: keys)
        let opening = Task { try await store.open() }
        await keys.waitUntilKeyReadBlocks()
        let closing = Task { await store.close() }
        await keys.releaseKeyRead()
        try await opening.value
        await closing.value
        await #expect(throws: StoreError.notOpen) {
            try await store.insertDictation(rawText: "late", cleanedText: nil, bundleID: nil, createdAt: Date())
        }
    }

    @Test func busyCheckpointLeavesTheAudioFile() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let dictation = try await store.insertDictation(
            rawText: "busy", cleanedText: nil, bundleID: nil, createdAt: Date())
        let recording = try await store.writeRecording(
            subject: .dictation, subjectID: dictation, samples: [0.5], createdAt: Date())
        let audio = fixture.root.appending(path: "Audio/\(recording).haloaudio")
        let key = try #require(await fixture.keys.databaseKey())
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            try db.useRawKey(key)
        }
        let reader = try DatabasePool(path: fixture.databaseURL.path, configuration: configuration)
        let hold = ReadHold()
        let reading = Task {
            try await reader.read { db in
                _ = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM dictation")
                hold.markEntered()
                hold.block()
            }
        }
        await hold.waitUntilEntered()
        await #expect(throws: StoreError.checkpointIncomplete) {
            try await store.deleteRecording(id: recording)
        }
        #expect(FileManager.default.fileExists(atPath: audio.path))
        hold.unblock()
        try await reading.value
    }
}

private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var entered: CheckedContinuation<Void, Never>?
    private var enteredFired = false
    private var release: CheckedContinuation<Void, Never>?
    private var releaseFired = false

    func markEntered() {
        lock.lock()
        enteredFired = true
        let waiter = entered
        entered = nil
        lock.unlock()
        waiter?.resume()
    }

    func waitEntered() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if enteredFired {
                lock.unlock()
                continuation.resume()
                return
            }
            entered = continuation
            lock.unlock()
        }
    }

    func unblock() {
        lock.lock()
        releaseFired = true
        let waiter = release
        release = nil
        lock.unlock()
        waiter?.resume()
    }

    func waitUnblock() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if releaseFired {
                lock.unlock()
                continuation.resume()
                return
            }
            release = continuation
            lock.unlock()
        }
    }
}

private actor GateKeyStore: KeyStore {
    private let memory = MemoryKeyStore()
    private let gate = Gate()
    private var blocked = true

    func databaseKey() async throws -> Data? {
        if blocked {
            blocked = false
            gate.markEntered()
            await gate.waitUnblock()
        }
        return await memory.databaseKey()
    }

    func waitUntilKeyReadBlocks() async {
        await gate.waitEntered()
    }

    func releaseKeyRead() {
        gate.unblock()
    }

    func audioKey() async throws -> Data? { await memory.audioKey() }
    func recoverySecret() async throws -> Data? { await memory.recoverySecret() }
    func saveDatabaseKey(_ data: Data) async throws { await memory.saveDatabaseKey(data) }
    func saveAudioKey(_ data: Data) async throws { await memory.saveAudioKey(data) }
    func installRecoveredKeys(database: Data, audio: Data) async throws {
        try await memory.installRecoveredKeys(database: database, audio: audio)
    }
    func saveRecoverySecret(_ data: Data) async throws { await memory.saveRecoverySecret(data) }
    func retireRecoverySecret(matching secret: Data) async { await memory.retireRecoverySecret(matching: secret) }
    func removeDatabaseKey() async throws { await memory.removeDatabaseKey() }
    func removeAudioKey() async throws { await memory.removeAudioKey() }
}

private final class ReadHold: @unchecked Sendable {
    private let entered = DispatchSemaphore(value: 0)
    private let release = DispatchSemaphore(value: 0)

    func markEntered() { entered.signal() }

    func waitUntilEntered() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                self.entered.wait()
                continuation.resume()
            }
        }
    }

    func unblock() { release.signal() }
    func block() { release.wait() }
}
