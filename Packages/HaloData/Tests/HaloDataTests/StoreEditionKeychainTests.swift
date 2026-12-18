import Foundation
import HaloCore
import Security
import Testing

@testable import HaloData

/// The two editions may carry one bundle id, so their login keychain items must never meet (add-macos-testflight D8).
@Suite struct StoreEditionKeychainNameTests {
    @Test(arguments: [
        "io.github.camkeith.halo.store.io.github.camkeith.halo", "io.github.camkeith.halo.ask-web",
    ])
    func theEditionsNamesDifferAndTheDirectOneIsUnchanged(base: String) {
        #expect(HaloEdition.keychainService(base, isAppStore: false) == base)
        #expect(HaloEdition.keychainService(base, isAppStore: true) == base + ".appstore")
    }

    @Test func theQueryUsesThisEditionsName() {
        let service = LoginKeychainStore.query(account: "k-db", bundleIdentifier: "test.halo")[kSecAttrService]
        let base = "io.github.camkeith.halo.store.test.halo"
        #expect(service as? String == (HaloEdition.isAppStore ? base + ".appstore" : base))
    }
}

#if HALO_APP_STORE
    /// `make test-store` runs this against the login keychain, under a bundle id made for the run and removed after it.
    @Suite struct StoreEditionFirstLaunchTests {
        private struct Item: Equatable {
            var data: Data
            var modified: Date
        }

        private static func query(_ service: String, _ account: String) -> [CFString: Any] {
            [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        }

        private static func read(_ service: String, _ account: String) throws -> Item? {
            var query = query(service, account)
            query[kSecReturnData] = true
            query[kSecReturnAttributes] = true
            var result: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
            let item = try #require(result as? [CFString: Any])
            return Item(
                data: try #require(item[kSecValueData] as? Data),
                modified: try #require(item[kSecAttrModificationDate] as? Date))
        }

        @Test func aFirstLaunchIgnoresTheDirectEditionsItems() async throws {
            let id = "test.halo.\(UUID().uuidString.lowercased())"
            let direct = "io.github.camkeith.halo.store.\(id)"
            let store = direct + ".appstore"
            let accounts = ["k-db", "k-audio", "recovery-pending", "recovery-key-install"]
            let root = FileManager.default.temporaryDirectory.appending(path: id, directoryHint: .isDirectory)
            defer {
                for service in [direct, store] {
                    for account in accounts { SecItemDelete(Self.query(service, account) as CFDictionary) }
                }
                try? FileManager.default.removeItem(at: root)
            }
            // Not a key and not an envelope: reading any of these makes the store fail to open.
            let sentinel = Data("direct edition".utf8)
            for account in accounts {
                var item = Self.query(direct, account)
                item[kSecValueData] = sentinel
                try #require(SecItemAdd(item as CFDictionary, nil) == errSecSuccess)
            }
            let before = try accounts.map { try Self.read(direct, $0) }
            // Keychain dates have whole seconds, so a write would show.
            try await Task.sleep(for: .milliseconds(1_100))

            let library = LocalStore(root: root, keys: LoginKeychainStore(bundleIdentifier: id))
            try await library.open()
            await library.close()
            let again = LocalStore(root: root, keys: LoginKeychainStore(bundleIdentifier: id))
            try await again.open()
            await again.close()

            #expect(try accounts.map { try Self.read(direct, $0) } == before)
            #expect(before.allSatisfy { $0?.data == sentinel })
            for account in ["k-db", "k-audio", "recovery-pending"] {
                #expect(try Self.read(store, account) != nil, "\(account)")
            }
        }
    }
#endif
