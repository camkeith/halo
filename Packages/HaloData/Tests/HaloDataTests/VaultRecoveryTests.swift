import Foundation
import HaloData
import Testing

@Suite struct VaultRecoveryTests {
    @Test func aMissingDatabaseDoesNotReplaceKeysOrCreateALibrary() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.close()
        let secret = try #require(await fixture.keys.recoverySecret())
        try FileManager.default.removeItem(at: fixture.databaseURL)
        let existingDatabase = Data(repeating: 3, count: 32)
        let existingAudio = Data(repeating: 4, count: 32)
        await fixture.keys.saveDatabaseKey(existingDatabase)
        await fixture.keys.saveAudioKey(existingAudio)

        await #expect(throws: StoreError.recoveryRequired) { try await store.unlock(secret: secret) }
        #expect(await fixture.keys.databaseKey() == existingDatabase)
        #expect(await fixture.keys.audioKey() == existingAudio)
        #expect(!FileManager.default.fileExists(atPath: fixture.databaseURL.path))
    }

    @Test(arguments: [false, true])
    func aRecoveryEnvelopeWithWrongLibraryKeysDoesNotReplaceThem(wrongAudioKey: Bool) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = UUID()
        try await beginJournal(store, id: id)
        try await appendInChunks(store, id: id, samples: sineSamples(16_000))
        try await store.finishDictationJournal(id: id, text: textFields("restore fixture"))
        await store.close()

        let database = try #require(await fixture.keys.databaseKey())
        let audio = try #require(await fixture.keys.audioKey())
        let secret = try #require(await fixture.keys.recoverySecret())
        let other = Data(repeating: 7, count: 32)
        let envelope = try RecoverySecret.seal(
            databaseKey: wrongAudioKey ? database : other, audioKey: wrongAudioKey ? other : audio, secret: secret)
        try envelope.write(to: fixture.recoveryURL)
        let bytes = try Data(contentsOf: fixture.databaseURL)

        await #expect(throws: StoreError.wrongKey) { try await store.unlock(secret: secret) }
        #expect(await fixture.keys.databaseKey() == database)
        #expect(await fixture.keys.audioKey() == audio)
        #expect(try Data(contentsOf: fixture.databaseURL) == bytes)
        #expect(try await store.vaultRecoveryStatus() == .locked)
    }

    @Test func confirmingTheActiveEnvelopeRetiresOnlyItsPendingKey() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        #expect(try await store.vaultRecoveryStatus() == .locked)
        try await store.open()
        #expect(try await store.vaultRecoveryStatus() == .unconfirmedWithPendingKey)
        let pending = try #require(await fixture.keys.recoverySecret())
        let database = try #require(await fixture.keys.databaseKey())
        let audio = try #require(await fixture.keys.audioKey())
        let envelope = try Data(contentsOf: fixture.recoveryURL)

        await #expect(throws: StoreError.wrongRecoverySecret) {
            try await store.confirmVaultRecovery(key: RecoverySecret.text(from: Data(repeating: 0, count: 16)))
        }
        #expect(await fixture.keys.recoverySecret() == pending)

        try await store.confirmVaultRecovery(key: RecoverySecret.text(from: pending))
        #expect(await fixture.keys.recoverySecret() == nil)
        #expect(await fixture.keys.databaseKey() == database)
        #expect(await fixture.keys.audioKey() == audio)
        #expect(try Data(contentsOf: fixture.recoveryURL) == envelope)
        await store.close()

        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await reopened.vaultRecoveryStatus() == .confirmed)
    }

    @Test func aKnownKeyCanConfirmAnOpenLibraryWithoutAPendingCopy() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let pending = try #require(await fixture.keys.recoverySecret())
        await fixture.keys.retireRecoverySecret(matching: pending)
        #expect(try await store.vaultRecoveryStatus() == .unconfirmedWithoutPendingKey)
        try await store.confirmVaultRecovery(key: RecoverySecret.text(from: pending))
        #expect(try await store.vaultRecoveryStatus() == .confirmed)
    }

    @Test(arguments: [false, true])
    func reopenRetriesRetirementOnlyForTheActiveEnvelope(wrongPendingKey: Bool) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let key = try #require(await fixture.keys.recoverySecret())
        try await store.confirmVaultRecovery(key: RecoverySecret.text(from: key))
        await store.close()

        let pending = wrongPendingKey ? Data(repeating: 0, count: 16) : key
        await fixture.keys.saveRecoverySecret(pending)
        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await reopened.vaultRecoveryStatus() == .confirmed)
        #expect(await fixture.keys.recoverySecret() == (wrongPendingKey ? pending : nil))
    }

    @Test func anEnvelopeForDifferentKeysCannotConfirmTheOpenLibrary() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let secret = try #require(await fixture.keys.recoverySecret())
        let original = try Data(contentsOf: fixture.recoveryURL)
        let other = try RecoverySecret.seal(
            databaseKey: Data(repeating: 1, count: 32), audioKey: Data(repeating: 2, count: 32), secret: secret)
        try other.write(to: fixture.recoveryURL)
        #expect(try await store.vaultRecoveryStatus() == .unconfirmedWithoutPendingKey)
        await #expect(throws: StoreError.wrongKey) {
            try await store.confirmVaultRecovery(key: RecoverySecret.text(from: secret))
        }
        #expect(await fixture.keys.recoverySecret() == secret)

        try original.write(to: fixture.recoveryURL)
        try await store.confirmVaultRecovery(key: RecoverySecret.text(from: secret))
        try other.write(to: fixture.recoveryURL)
        #expect(try await store.vaultRecoveryStatus() == .unconfirmedWithoutPendingKey)
    }
}
