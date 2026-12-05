import CryptoKit
import Foundation
import Security
import Testing

@testable import HaloData

@Suite struct KeyStoreTests {
    @Test func attributesOmitTheDataProtectionKeychain() {
        let query = LoginKeychainStore.query(account: "k-db", bundleIdentifier: "io.github.camkeith.halo.dev")
        #expect(query[kSecAttrAccessible] == nil)
        #expect(query[kSecUseDataProtectionKeychain] == nil)
        #expect((query[kSecAttrSynchronizable] as? Bool) == false)
        #expect(
            query[kSecAttrService] as? String == "io.github.camkeith.halo.store.io.github.camkeith.halo.dev")
        let release = LoginKeychainStore.query(account: "k-audio", bundleIdentifier: "io.github.camkeith.halo")
        #expect(release[kSecAttrService] as? String == "io.github.camkeith.halo.store.io.github.camkeith.halo")
        #expect(query[kSecAttrService] as? String != release[kSecAttrService] as? String)
    }

    @Test func base32OfSixteenZeroBytes() {
        let zeros = Data(repeating: 0, count: 16)
        #expect(RecoverySecret.text(from: zeros) == RecoverySecret.zeroVector)
        #expect(RecoverySecret.zeroVector == "aaaa-aaaa-aaaa-aaaa-aaaa-aaaa-aa")
    }

    @Test func sealAndOpenRoundTrip() throws {
        let database = Data(repeating: 0x11, count: 32)
        let audio = Data(repeating: 0x22, count: 32)
        let secret = Data(repeating: 0x33, count: 16)
        let envelope = try RecoverySecret.seal(databaseKey: database, audioKey: audio, secret: secret)
        let opened = try RecoverySecret.open(envelope: envelope, secret: secret)
        #expect(opened.database == database)
        #expect(opened.audio == audio)
        #expect(throws: StoreError.wrongRecoverySecret) {
            try RecoverySecret.open(envelope: envelope, secret: Data(repeating: 0x44, count: 16))
        }
    }

    @Test func hkdfWrapUsesTheRecoveryLabel() throws {
        let secret = Data(repeating: 7, count: 16)
        let key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: secret),
            salt: Data("Halo recovery v1".utf8),
            info: Data("wrap".utf8),
            outputByteCount: 32
        )
        let database = Data(repeating: 9, count: 32)
        let audio = Data(repeating: 4, count: 32)
        let envelope = try RecoverySecret.seal(databaseKey: database, audioKey: audio, secret: secret)
        #expect(envelope.prefix(8) == Data("HALORK01".utf8))
        let box = try AES.GCM.SealedBox(combined: envelope.dropFirst(10))
        let opened = try AES.GCM.open(box, using: key)
        #expect(opened == database + audio)
    }

    @Test func sealedItemDoesNotOpenOnAnotherDevice() throws {
        let device = Data(repeating: 1, count: 16)
        let other = Data(repeating: 2, count: 16)
        let key = Data(repeating: 0x11, count: 32)
        let account = LoginKeychainStore.databaseAccount
        let sealed = try LoginKeychainStore.sealedItem(key, device: device, account: account)
        #expect(sealed.prefix(8) == Data("HALOKC01".utf8))
        #expect(sealed.range(of: key) == nil)
        #expect(try LoginKeychainStore.openedItem(sealed, device: device, account: account) == key)
        #expect(throws: StoreError.fileSystem) {
            try LoginKeychainStore.openedItem(sealed, device: other, account: account)
        }
        #expect(throws: StoreError.fileSystem) {
            try LoginKeychainStore.openedItem(sealed, device: device, account: LoginKeychainStore.audioAccount)
        }
        let legacy = try LoginKeychainStore.key(fromStored: key, device: device, account: account)
        #expect(legacy.reseal)
        #expect(legacy.key == key)
    }
}
