import Foundation
import HaloData
import Testing

@Suite struct RecoveryTests {
    @Test func decodesCanonicalRecoveryKeys() throws {
        #expect(try RecoverySecret.decode(RecoverySecret.zeroVector) == Data(repeating: 0, count: 16))
        #expect(try RecoverySecret.decode("7777-7777-7777-7777-7777-7777-74") == Data(repeating: 255, count: 16))
        let secret = Data(0..<16)
        #expect(try RecoverySecret.decode(RecoverySecret.text(from: secret)) == secret)
    }

    @Test(arguments: [
        "aaaa-aaaa-aaaa-aaaa-aaaa-aaaa-ab",
        "AAAA-AAAA-AAAA-AAAA-AAAA-AAAA-AA",
        "aaaaaaaaaaaaaaaaaaaaaaaaaa",
        "aaa-aaaaa-aaaa-aaaa-aaaa-aaaa-aa",
        "aaaa-aaaa-aaaa-aaaa-aaaa-aaaa-a0",
        "aaaa-aaaa-aaaa-aaaa-aaaa-aaaa-aa ",
    ])
    func rejectsNoncanonicalRecoveryKeys(_ text: String) {
        #expect(throws: StoreError.wrongRecoverySecret) { try RecoverySecret.decode(text) }
    }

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
        #expect(try await locked.vaultRecoveryStatus() == .confirmed)
        #expect(await fixture.keys.recoverySecret() == nil)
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

    @Test func onlyExplicitReissueReplacesAMissingRecoveryFile() async throws {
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
        #expect(!FileManager.default.fileExists(atPath: fixture.recoveryURL.path))
        #expect(try await again.vaultRecoveryStatus() == .unconfirmedWithoutPendingKey)
        #expect(await fixture.keys.databaseKey() == databaseKey)
        #expect(await fixture.keys.audioKey() == audioKey)
        let key = try await again.reissueVaultRecovery()
        let secret = try RecoverySecret.decode(key)
        #expect(await fixture.keys.recoverySecret() == secret)
        let envelope = try Data(contentsOf: fixture.recoveryURL)
        let opened = try RecoverySecret.open(envelope: envelope, secret: secret)
        #expect(opened.database == databaseKey)
        #expect(opened.audio == audioKey)
    }
}
