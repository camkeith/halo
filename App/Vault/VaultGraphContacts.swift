import Contacts
import Foundation

nonisolated enum VaultContactsAccess: Equatable, Sendable {
    case notDetermined, denied, limited, full

    var canRead: Bool { self == .limited || self == .full }
}

/// Only name components are requested. The store and queried contact objects never leave the utility queue.
nonisolated struct VaultGraphContacts: Sendable {
    let access: @Sendable () -> VaultContactsAccess
    let request: @Sendable () async throws -> Void
    let names: @Sendable (@escaping @Sendable () throws -> Void) async throws -> [String]

    static let changeNotification = Notification.Name.CNContactStoreDidChange
    private static let queue = DispatchQueue(label: "halo.vault.contacts", qos: .utility)

    static let live = Self(
        access: {
            switch CNContactStore.authorizationStatus(for: .contacts) {
            case .notDetermined: .notDetermined
            case .authorized: .full
            case .limited: .limited
            case .restricted, .denied: .denied
            @unknown default: .denied
            }
        },
        request: { _ = try await CNContactStore().requestAccess(for: .contacts) },
        names: { check in
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    continuation.resume(with: Result { try namesOnQueue(check: check) })
                }
            }
        })

    private static func namesOnQueue(check: @Sendable () throws -> Void) throws -> [String] {
        let request = CNContactFetchRequest(keysToFetch: [
            CNContactGivenNameKey as NSString, CNContactMiddleNameKey as NSString, CNContactFamilyNameKey as NSString,
        ])
        let formatter = PersonNameComponentsFormatter()
        var names: [String] = []
        var failure: (any Error)?
        try check()
        try CNContactStore().enumerateContacts(with: request) { contact, stop in
            do {
                try check()
                var components = PersonNameComponents()
                components.givenName = contact.givenName
                components.middleName = contact.middleName
                components.familyName = contact.familyName
                let name = formatter.string(from: components).trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty, !name.contains("@"), name.utf8.count <= 1024 { names.append(name) }
            } catch {
                failure = error
                stop.pointee = true
            }
        }
        if let failure { throw failure }
        try check()
        return names
    }
}
