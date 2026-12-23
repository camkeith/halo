import Foundation
import HaloCore
import Security

nonisolated protocol MCPSecretStore: Sendable {
    func secret(server id: String) throws -> MCPSecret?
    func save(_ secret: MCPSecret, server id: String) throws
    func remove(server id: String) throws
}

/// One login keychain item per connected server, not synchronized (add-agent-tools D12). It holds the token, the
/// sign-in or the variables of a program, and nothing else holds them.
nonisolated struct MCPKeychain: MCPSecretStore {
    enum Failure: Error { case keychain }

    let bundleIdentifier: String

    func query(server id: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: HaloEdition.keychainService(bundleIdentifier + ".mcp"),
            kSecAttrAccount: id,
            kSecAttrSynchronizable: false,
        ]
    }

    func secret(server id: String) throws -> MCPSecret? {
        var attributes = query(server: id)
        attributes[kSecReturnData] = true
        attributes[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
            let secret = try? JSONDecoder().decode(MCPSecret.self, from: data)
        else { throw Failure.keychain }
        return secret
    }

    func save(_ secret: MCPSecret, server id: String) throws {
        guard let data = try? JSONEncoder().encode(secret) else { throw Failure.keychain }
        var item = query(server: id)
        item[kSecValueData] = data
        // Keychain Access shows this name, so the owner can tell what the item is.
        item[kSecAttrLabel] = "Halo connected tool"
        var status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query(server: id) as CFDictionary, [kSecValueData: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw Failure.keychain }
    }

    func remove(server id: String) throws {
        let status = SecItemDelete(query(server: id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.keychain }
    }
}
