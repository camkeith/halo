import Foundation
import HaloData
import Testing

@Suite struct RecoveryTests {
    @Test func unlockRestoresTheRow() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await store.insertDictation(
            rawText: "restored", cleanedText: nil, bundleID: nil, createdAt: Date())
        let secret = try #require(await fixture.keys.recoverySecret())
        await store.close()
        await fixture.keys.removeDatabaseKey()
        await fixture.keys.removeAudioKey()
        let locked = fixture.store()
        await #expect(throws: StoreError.recoveryRequired) {
            try await locked.open()
        }
        try await locked.unlock(secret: secret)
        #expect(try await locked.dictationRawText(id: id) == "restored")
    }

    @Test func wrongSecretWritesNothing() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.close()
        let before = try Data(contentsOf: fixture.databaseURL)
        await fixture.keys.removeDatabaseKey()
        await fixture.keys.removeAudioKey()
        let locked = fixture.store()
        await #expect(throws: StoreError.wrongRecoverySecret) {
            try await locked.unlock(secret: Data(repeating: 1, count: 16))
        }
        #expect(await fixture.keys.databaseKey() == nil)
        #expect(await fixture.keys.audioKey() == nil)
        #expect(try Data(contentsOf: fixture.databaseURL) == before)
    }

    @Test func missingRecoveryFileIsSealedFromTheSameKeys() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await store.insertDictation(
            rawText: "kept", cleanedText: nil, bundleID: nil, createdAt: Date())
        let databaseKey = try #require(await fixture.keys.databaseKey())
        let audioKey = try #require(await fixture.keys.audioKey())
        await store.close()
        try FileManager.default.removeItem(at: fixture.recoveryURL)
        let again = fixture.store()
        try await again.open()
        #expect(try await again.dictationRawText(id: id) == "kept")
        #expect(await fixture.keys.databaseKey() == databaseKey)
        #expect(await fixture.keys.audioKey() == audioKey)
        let secret = try #require(await fixture.keys.recoverySecret())
        let envelope = try Data(contentsOf: fixture.recoveryURL)
        let opened = try RecoverySecret.open(envelope: envelope, secret: secret)
        #expect(opened.database == databaseKey)
        #expect(opened.audio == audioKey)
    }
}
