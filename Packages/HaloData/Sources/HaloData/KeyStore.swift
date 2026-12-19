import CryptoKit
import Darwin
import Foundation
import HaloCore
import Security

/// The database key, the audio key, and the pending recovery secret.
/// The database key is not `Codable` and does not live in `HaloCore`.
public protocol KeyStore: Sendable {
    func databaseKey() async throws -> Data?
    func audioKey() async throws -> Data?
    func libraryKeys() async throws -> (database: Data?, audio: Data?)
    func recoverySecret() async throws -> Data?
    func saveDatabaseKey(_ data: Data) async throws
    func saveAudioKey(_ data: Data) async throws
    func installRecoveredKeys(database: Data, audio: Data) async throws
    func saveRecoverySecret(_ data: Data) async throws
    /// Called under the library's recovery write serialization, after durable confirmation.
    func retireRecoverySecret(matching secret: Data) async throws
    func removeDatabaseKey() async throws
    func removeAudioKey() async throws
}

extension KeyStore {
    public func libraryKeys() async throws -> (database: Data?, audio: Data?) {
        try await (databaseKey(), audioKey())
    }
}

public actor MemoryKeyStore: KeyStore {
    private var database: Data?
    private var audio: Data?
    private var recovery: Data?

    public init() {}

    public func databaseKey() async -> Data? { database }
    public func audioKey() async -> Data? { audio }
    public func libraryKeys() async -> (database: Data?, audio: Data?) { (database, audio) }
    public func recoverySecret() async -> Data? { recovery }

    public func saveDatabaseKey(_ data: Data) async { database = data }
    public func saveAudioKey(_ data: Data) async { audio = data }
    public func installRecoveredKeys(database: Data, audio: Data) async throws {
        guard database.count == 32, audio.count == 32 else { throw StoreError.wrongKey }
        self.database = database
        self.audio = audio
    }
    public func saveRecoverySecret(_ data: Data) async { recovery = data }
    public func retireRecoverySecret(matching secret: Data) async {
        if recovery == secret { recovery = nil }
    }
    public func removeDatabaseKey() async { database = nil }
    public func removeAudioKey() async { audio = nil }
}

/// Login-keychain items for the app. Tests use `query` and do not construct a value that talks to the keychain.
///
/// A file-based login keychain does not store `kSecAttrAccessible` unless the item is synchronizable or
/// `kSecUseDataProtectionKeychain` is set. ThisDeviceOnly cannot be synchronizable, and the data protection
/// flag returns a missing entitlement without a provisioning profile. The stored bytes are an AES-GCM envelope
/// sealed to this Mac's host UUID, so a copy of the item does not open on another Mac.
public struct LoginKeychainStore: KeyStore, Sendable {
    public static let databaseAccount = "k-db"
    public static let audioAccount = "k-audio"
    public static let recoveryAccount = "recovery-pending"
    private static let recoveryInstallAccount = "recovery-key-install"
    private static let keyMutation = NSLock()

    public let bundleIdentifier: String

    public init(bundleIdentifier: String) {
        self.bundleIdentifier = bundleIdentifier
    }

    /// Attribute dictionary for one item. No accessibility attribute, no data-protection-keychain flag,
    /// and not synchronizable. Device binding is `KeychainSeal`, not `kSecAttrAccessible`.
    public static func query(account: String, bundleIdentifier: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: HaloEdition.keychainService("io.github.camkeith.halo.store.\(bundleIdentifier)"),
            kSecAttrAccount: account,
            kSecAttrSynchronizable: false,
        ]
    }

    static func sealedItem(_ data: Data, device: Data, account: String) throws -> Data {
        try KeychainSeal.seal(data, device: device, account: account)
    }

    static func openedItem(_ stored: Data, device: Data, account: String) throws -> Data {
        try KeychainSeal.open(stored, device: device, account: account)
    }

    static func key(fromStored stored: Data, device: Data, account: String) throws -> (key: Data, reseal: Bool) {
        try KeychainSeal.decode(stored, device: device, account: account)
    }

    public func databaseKey() async throws -> Data? { try afterRecoveredInstall { try item(Self.databaseAccount) } }
    public func audioKey() async throws -> Data? { try afterRecoveredInstall { try item(Self.audioAccount) } }
    public func libraryKeys() async throws -> (database: Data?, audio: Data?) {
        try afterRecoveredInstall { try (item(Self.databaseAccount), item(Self.audioAccount)) }
    }
    public func recoverySecret() async throws -> Data? { try item(Self.recoveryAccount) }

    public func saveDatabaseKey(_ data: Data) async throws {
        try afterRecoveredInstall { try set(Self.databaseAccount, data: data) }
    }
    public func saveAudioKey(_ data: Data) async throws {
        try afterRecoveredInstall { try set(Self.audioAccount, data: data) }
    }

    public func installRecoveredKeys(database: Data, audio: Data) async throws {
        guard database.count == 32, audio.count == 32 else { throw StoreError.wrongKey }
        try Self.keyMutation.withLock {
            try set(Self.recoveryInstallAccount, data: database + audio)
            try resumeRecoveredInstall()
        }
    }

    public func saveRecoverySecret(_ data: Data) async throws { try set(Self.recoveryAccount, data: data) }
    public func retireRecoverySecret(matching secret: Data) async throws {
        guard try item(Self.recoveryAccount) == secret else { return }
        try remove(Self.recoveryAccount)
    }

    public func removeDatabaseKey() async throws {
        try afterRecoveredInstall { try remove(Self.databaseAccount) }
    }
    public func removeAudioKey() async throws {
        try afterRecoveredInstall { try remove(Self.audioAccount) }
    }

    private func afterRecoveredInstall<T>(_ operation: () throws -> T) throws -> T {
        try Self.keyMutation.withLock {
            try resumeRecoveredInstall()
            return try operation()
        }
    }

    private func resumeRecoveredInstall() throws {
        guard var pair = try item(Self.recoveryInstallAccount) else { return }
        defer { pair.resetBytes(in: pair.startIndex..<pair.endIndex) }
        try Self.completeRecoveredInstall(
            pair, write: { try set($0, data: $1) }, retire: { try remove(Self.recoveryInstallAccount) })
    }

    /// The sealed pending item is retired only after both existing keychain accounts are updated.
    static func completeRecoveredInstall(
        _ pair: Data, write: (String, Data) throws -> Void, retire: () throws -> Void
    ) throws {
        guard pair.count == 64 else { throw StoreError.wrongKey }
        try write(databaseAccount, Data(pair.prefix(32)))
        try write(audioAccount, Data(pair.suffix(32)))
        try retire()
    }

    private func item(_ account: String) throws -> Data? {
        guard let stored = try load(account) else { return nil }
        let device = try HostDevice.identifier()
        let decoded = try KeychainSeal.decode(stored, device: device, account: account)
        if decoded.reseal {
            try store(account, data: try KeychainSeal.seal(decoded.key, device: device, account: account))
        }
        return decoded.key
    }

    private func set(_ account: String, data: Data) throws {
        let device = try HostDevice.identifier()
        try store(account, data: try KeychainSeal.seal(data, device: device, account: account))
    }

    private func load(_ account: String) throws -> Data? {
        var query = Self.query(account: account, bundleIdentifier: bundleIdentifier)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw StoreError.fileSystem }
        return data
    }

    private func store(_ account: String, data: Data) throws {
        let existing = Self.query(account: account, bundleIdentifier: bundleIdentifier)
        var probe = existing
        probe[kSecReturnData] = false
        let found = SecItemCopyMatching(probe as CFDictionary, nil)
        if found == errSecItemNotFound {
            var add = existing
            add[kSecValueData] = data
            guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { throw StoreError.fileSystem }
            return
        }
        guard found == errSecSuccess else { throw StoreError.fileSystem }
        let update = [kSecValueData: data] as CFDictionary
        guard SecItemUpdate(existing as CFDictionary, update) == errSecSuccess else { throw StoreError.fileSystem }
    }

    private func remove(_ account: String) throws {
        let status = SecItemDelete(Self.query(account: account, bundleIdentifier: bundleIdentifier) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StoreError.fileSystem }
    }
}

/// AES-GCM envelope for one login-keychain value. The wrapping key is HKDF over the host UUID.
enum KeychainSeal {
    private static let magic = Data("HALOKC01".utf8)

    static func seal(_ key: Data, device: Data, account: String) throws -> Data {
        let sealed = try AES.GCM.seal(key, using: wrappingKey(device: device, account: account))
        guard let combined = sealed.combined else { throw StoreError.fileSystem }
        var envelope = Data(magic)
        var version = UInt16(1).littleEndian
        withUnsafeBytes(of: &version) { envelope.append(contentsOf: $0) }
        envelope.append(combined)
        return envelope
    }

    static func open(_ envelope: Data, device: Data, account: String) throws -> Data {
        guard envelope.count > 10, envelope.prefix(8) == magic else { throw StoreError.fileSystem }
        let version = envelope.withUnsafeBytes { raw in
            UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: 8, as: UInt16.self))
        }
        guard version == 1 else { throw StoreError.fileSystem }
        do {
            let box = try AES.GCM.SealedBox(combined: envelope.dropFirst(10))
            return try AES.GCM.open(box, using: wrappingKey(device: device, account: account))
        } catch let error as StoreError {
            throw error
        } catch {
            throw StoreError.fileSystem
        }
    }

    static func decode(_ stored: Data, device: Data, account: String) throws -> (key: Data, reseal: Bool) {
        if stored.prefix(8) == magic {
            return (try open(stored, device: device, account: account), false)
        }
        guard stored.count == 16 || stored.count == 32 else { throw StoreError.fileSystem }
        return (stored, true)
    }

    private static func wrappingKey(device: Data, account: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: device),
            salt: Data("Halo keychain v1".utf8),
            info: Data(account.utf8),
            outputByteCount: 32
        )
    }
}

/// The 16-byte host UUID. It is not logged.
enum HostDevice {
    static func identifier() throws -> Data {
        var bytes = uuid_t(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        var wait = timespec(tv_sec: 1, tv_nsec: 0)
        guard gethostuuid(&bytes, &wait) == 0 else { throw StoreError.fileSystem }
        return withUnsafeBytes(of: bytes) { Data($0) }
    }
}
