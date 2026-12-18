import Contacts
import Foundation
import Synchronization

nonisolated enum VaultContactsAccess: Equatable, Sendable {
    case notDetermined, denied, limited, full

    var canRead: Bool { self == .limited || self == .full }
}

/// Only name components are requested. The store and queried contact objects never leave the utility queue.
nonisolated struct VaultGraphContacts: Sendable {
    let access: @Sendable () -> VaultContactsAccess
    let request: @Sendable () async throws -> Void
    let enumerate: @Sendable (@escaping (String) throws -> Void) throws -> Void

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
        enumerate: namesOnQueue)

    typealias Stage = @Sendable ([String], Int) async throws -> Void

    func stageNames(check: @escaping @Sendable () throws -> Void, stage: @escaping Stage) async throws -> Int {
        try await withCheckedThrowingContinuation { continuation in
            Self.queue.async {
                continuation.resume(
                    with: Result {
                        var batch: [String] = []
                        var count = 0
                        func flush() throws {
                            try check()
                            try Self.commit(batch, at: count, stage: stage)
                            count += batch.count
                            batch.removeAll(keepingCapacity: true)
                        }
                        try check()
                        try enumerate { name in
                            try check()
                            guard !name.isEmpty, !name.contains("@"), name.utf8.count <= 1024 else { return }
                            batch.append(name)
                            if batch.count == 32 { try flush() }
                        }
                        if !batch.isEmpty { try flush() }
                        try check()
                        return count
                    })
            }
        }
    }

    // Contacts has a synchronous visitor. Only the dedicated utility queue waits for the store.
    private static func commit(_ batch: [String], at offset: Int, stage: @escaping Stage) throws {
        let done = DispatchSemaphore(value: 0)
        let failure = Mutex<(any Error)?>(nil)
        Task {
            defer { done.signal() }
            do {
                try await stage(batch, offset)
            } catch {
                failure.withLock { $0 = error }
            }
        }
        done.wait()
        if let error = failure.withLock({ $0 }) { throw error }
    }

    private static func namesOnQueue(visit: @escaping (String) throws -> Void) throws {
        let request = CNContactFetchRequest(keysToFetch: [
            CNContactGivenNameKey as NSString, CNContactMiddleNameKey as NSString, CNContactFamilyNameKey as NSString,
        ])
        let formatter = PersonNameComponentsFormatter()
        var failure: (any Error)?
        try CNContactStore().enumerateContacts(with: request) { contact, stop in
            do {
                try autoreleasepool {
                    var components = PersonNameComponents()
                    components.givenName = contact.givenName
                    components.middleName = contact.middleName
                    components.familyName = contact.familyName
                    let name = formatter.string(from: components).trimmingCharacters(in: .whitespacesAndNewlines)
                    try visit(name)
                }
            } catch {
                failure = error
                stop.pointee = true
            }
        }
        if let failure { throw failure }
    }
}
