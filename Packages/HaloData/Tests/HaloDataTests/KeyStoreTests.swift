import CryptoKit
import Foundation
import LocalAuthentication
import Security
import Testing

@testable import HaloData

@Suite struct KeyStoreTests {
    @Test func anInterruptedRecoveryInstallRetainsThePairForRetry() throws {
        let database = Data(repeating: 1, count: 32)
        let audio = Data(repeating: 2, count: 32)
        var pending: Data? = database + audio
        var items: [String: Data] = [:]
        #expect(throws: StoreError.fileSystem) {
            try LoginKeychainStore.completeRecoveredInstall(
                try #require(pending),
                write: { account, key in
                    if account == LoginKeychainStore.audioAccount { throw StoreError.fileSystem }
                    items[account] = key
                },
                retire: { pending = nil })
        }
        #expect(items[LoginKeychainStore.databaseAccount] == database)
        #expect(items[LoginKeychainStore.audioAccount] == nil)
        #expect(pending == database + audio)

        try LoginKeychainStore.completeRecoveredInstall(
            try #require(pending), write: { items[$0] = $1 }, retire: { pending = nil })
        #expect(items[LoginKeychainStore.databaseAccount] == database)
        #expect(items[LoginKeychainStore.audioAccount] == audio)
        #expect(pending == nil)
    }

    @Test func retiresOnlyTheMatchingPendingRecoverySecret() async {
        let keys = MemoryKeyStore()
        let database = Data(repeating: 1, count: 32)
        let audio = Data(repeating: 2, count: 32)
        let pending = Data(repeating: 3, count: 16)
        await keys.saveDatabaseKey(database)
        await keys.saveAudioKey(audio)
        await keys.saveRecoverySecret(pending)

        await keys.retireRecoverySecret(matching: Data(repeating: 4, count: 16))
        #expect(await keys.recoverySecret() == pending)
        await keys.retireRecoverySecret(matching: pending)
        await keys.retireRecoverySecret(matching: pending)
        #expect(await keys.recoverySecret() == nil)
        #expect(await keys.databaseKey() == database)
        #expect(await keys.audioKey() == audio)
    }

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

    private static let shippingItem = ShippingKeychainReader.Item(
        accessGroup: "APPTEAM123.example.shipping", service: "example.shipping.store", account: "fixture")
    private static let itemData = Data(repeating: 0x4a, count: 32)

    private static var shippingAttributes: [CFString: Any] {
        [
            kSecAttrAccessGroup: shippingItem.accessGroup,
            kSecAttrService: shippingItem.service,
            kSecAttrAccount: shippingItem.account,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData: itemData,
        ]
    }

    @Test(arguments: [false, true])
    func shippingReaderUsesOneNoninteractiveDataProtectionLookup(echoedQueryAttributes: Bool) throws {
        let item = Self.shippingItem
        var lookups = 0
        let read = try ShippingKeychainReader.read(item) { query in
            lookups += 1
            #expect(query.count == 10)
            #expect((query[kSecClass] as? String) == (kSecClassGenericPassword as String))
            #expect((query[kSecAttrAccessGroup] as? String) == item.accessGroup)
            #expect((query[kSecAttrService] as? String) == item.service)
            #expect((query[kSecAttrAccount] as? String) == item.account)
            #expect((query[kSecAttrSynchronizable] as? Bool) == false)
            #expect((query[kSecUseDataProtectionKeychain] as? Bool) == true)
            #expect((query[kSecUseAuthenticationContext] as? LAContext)?.interactionNotAllowed == true)
            #expect((query[kSecMatchLimit] as? String) == (kSecMatchLimitOne as String))
            #expect((query[kSecReturnAttributes] as? Bool) == true)
            #expect((query[kSecReturnData] as? Bool) == true)
            var result = Self.shippingAttributes
            if echoedQueryAttributes {
                result[kSecClass] = kSecClassGenericPassword
                result[kSecAttrSynchronizable] = false
            }
            return (errSecSuccess, result as CFDictionary)
        }
        #expect(lookups == 1)
        #expect(read == Self.itemData)
    }

    @Test(
        arguments: [
            (errSecItemNotFound, ShippingKeychainReader.Failure.absent),
            (errSecInteractionNotAllowed, .locked),
            (errSecMissingEntitlement, .missingEntitlement),
            (errSecNotAvailable, .failed(errSecNotAvailable)),
        ])
    func shippingReaderPreservesFailureReason(status: OSStatus, failure: ShippingKeychainReader.Failure) {
        var lookups = 0
        #expect(throws: failure) {
            try ShippingKeychainReader.read(Self.shippingItem) { _ in
                lookups += 1
                return (status, Self.shippingAttributes as CFDictionary)
            }
        }
        #expect(lookups == 1)
    }

    enum InvalidShippingResult: CaseIterable {
        case missingResult, bytesOnly, accessGroup, service, account, accessibility, missingAccessibility
        case itemClass, synchronizable, missingData, emptyData
    }

    @Test(arguments: InvalidShippingResult.allCases)
    func shippingReaderRejectsMalformedDataAndAttributes(invalid: InvalidShippingResult) {
        #expect(throws: ShippingKeychainReader.Failure.malformed) {
            try ShippingKeychainReader.read(Self.shippingItem) { _ in
                var result = Self.shippingAttributes
                switch invalid {
                case .missingResult: return (errSecSuccess, nil)
                case .bytesOnly: return (errSecSuccess, Self.itemData as CFData)
                case .accessGroup: result[kSecAttrAccessGroup] = "OTHERTEAM1.example.shipping"
                case .service: result[kSecAttrService] = "example.other.store"
                case .account: result[kSecAttrAccount] = "other"
                case .accessibility: result[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
                case .missingAccessibility: result[kSecAttrAccessible] = nil
                case .itemClass: result[kSecClass] = kSecClassInternetPassword
                case .synchronizable: result[kSecAttrSynchronizable] = true
                case .missingData: result[kSecValueData] = nil
                case .emptyData: result[kSecValueData] = Data()
                }
                return (errSecSuccess, result as CFDictionary)
            }
        }
    }

    @Test func shippingReaderRequiresAnExplicitItemIdentity() {
        let item = Self.shippingItem
        for missing in [
            ShippingKeychainReader.Item(accessGroup: "", service: item.service, account: item.account),
            ShippingKeychainReader.Item(accessGroup: item.accessGroup, service: "", account: item.account),
            ShippingKeychainReader.Item(accessGroup: item.accessGroup, service: item.service, account: ""),
        ] {
            #expect(throws: ShippingKeychainReader.Failure.malformed) {
                try ShippingKeychainReader.read(missing) { _ in
                    Issue.record("An incomplete item identity reached the Keychain lookup")
                    return (errSecSuccess, Self.shippingAttributes as CFDictionary)
                }
            }
        }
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
