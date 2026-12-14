import Foundation
import LocalAuthentication
import Security

/// Reads an existing item from the app's explicitly provisioned Data Protection access group.
public enum ShippingKeychainReader {
    public struct Item: Sendable {
        let accessGroup: String
        let service: String
        let account: String

        public init(accessGroup: String, service: String, account: String) {
            self.accessGroup = accessGroup
            self.service = service
            self.account = account
        }
    }

    public enum Failure: Error, Equatable {
        case absent
        case locked
        case missingEntitlement
        case malformed
        case failed(OSStatus)
    }

    /// An unavailable or invalid item throws before a caller can compose a library from its bytes.
    public static func read(_ item: Item) throws -> Data {
        try read(item) { query in
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            return (status, result)
        }
    }

    static func read(
        _ item: Item, copyMatching: ([CFString: Any]) -> (status: OSStatus, result: CFTypeRef?)
    ) throws -> Data {
        guard !item.accessGroup.isEmpty, !item.service.isEmpty, !item.account.isEmpty else {
            throw Failure.malformed
        }
        let authentication = LAContext()
        authentication.interactionNotAllowed = true
        let (status, result) = copyMatching([
            kSecClass: kSecClassGenericPassword,
            kSecAttrAccessGroup: item.accessGroup,
            kSecAttrService: item.service,
            kSecAttrAccount: item.account,
            kSecAttrSynchronizable: false,
            kSecUseDataProtectionKeychain: true,
            kSecUseAuthenticationContext: authentication,
            kSecMatchLimit: kSecMatchLimitOne,
            kSecReturnAttributes: true,
            kSecReturnData: true,
        ])
        switch status {
        case errSecSuccess: break
        case errSecItemNotFound: throw Failure.absent
        case errSecInteractionNotAllowed: throw Failure.locked
        case errSecMissingEntitlement: throw Failure.missingEntitlement
        default: throw Failure.failed(status)
        }

        guard let attributes = result as? [CFString: Any],
            (attributes[kSecAttrAccessGroup] as? String) == item.accessGroup,
            (attributes[kSecAttrService] as? String) == item.service,
            (attributes[kSecAttrAccount] as? String) == item.account,
            (attributes[kSecAttrAccessible] as? String) == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String),
            let data = attributes[kSecValueData] as? Data, !data.isEmpty
        else { throw Failure.malformed }

        // The query constrains these two attributes even when Security omits them from the result.
        if let itemClass = attributes[kSecClass], (itemClass as? String) != (kSecClassGenericPassword as String) {
            throw Failure.malformed
        }
        if let synchronizable = attributes[kSecAttrSynchronizable], (synchronizable as? Bool) != false {
            throw Failure.malformed
        }
        return data
    }
}
