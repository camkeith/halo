#if DEBUG
    import Foundation
    import Security

    nonisolated protocol AskWebCredentialStore: Sendable {
        func hasExaKey() throws -> Bool
        func readExaKey() throws -> String?
        func saveExaKey(_ key: String) throws
        @discardableResult func removeExaKey() throws -> Bool
    }

    nonisolated struct AskWebKeychain: AskWebCredentialStore {
        enum Failure: Error { case keychain }

        let bundleIdentifier: String

        // A separate, non-synchronizing login Keychain item. No database or audio key shares this service.
        var query: [CFString: Any] {
            [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: bundleIdentifier + ".ask-web",
                kSecAttrAccount: "exa-api-key",
                kSecAttrSynchronizable: false,
            ]
        }

        func hasExaKey() throws -> Bool {
            let status = SecItemCopyMatching(query as CFDictionary, nil)
            if status == errSecItemNotFound { return false }
            guard status == errSecSuccess else { throw Failure.keychain }
            return true
        }

        func readExaKey() throws -> String? {
            var attributes = query
            attributes[kSecReturnData] = true
            attributes[kSecMatchLimit] = kSecMatchLimitOne
            var result: CFTypeRef?
            let status = SecItemCopyMatching(attributes as CFDictionary, &result)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess, let data = result as? Data, let key = String(data: data, encoding: .utf8)
            else { throw Failure.keychain }
            return key
        }

        func saveExaKey(_ key: String) throws {
            let data = Data(key.utf8)
            var item = query
            item[kSecValueData] = data
            let status = SecItemAdd(item as CFDictionary, nil)
            if status == errSecDuplicateItem {
                guard SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary) == errSecSuccess
                else {
                    throw Failure.keychain
                }
            } else if status != errSecSuccess {
                throw Failure.keychain
            }
        }

        @discardableResult func removeExaKey() throws -> Bool {
            let status = SecItemDelete(query as CFDictionary)
            if status == errSecItemNotFound { return false }
            guard status == errSecSuccess else { throw Failure.keychain }
            return true
        }
    }
#endif
