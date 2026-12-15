import Foundation
import Synchronization

nonisolated final class AskWebProviderRevision: Sendable {
    struct Permit: Sendable {
        fileprivate let source: AskWebProviderRevision
        fileprivate let token: UUID

        /// Runs a synchronous start against the same revision as its prepared request.
        func withCurrent<Result>(_ start: () throws -> Result) rethrows -> Result? {
            try source.token.withLock { current in
                guard current == token else { return nil }
                return try start()
            }
        }
    }

    private let token = Mutex(UUID())

    func permit() -> Permit {
        token.withLock { Permit(source: self, token: $0) }
    }

    /// A write reports whether it changed the configuration. A failed write preserves the revision.
    @discardableResult func write(_ update: () throws -> Bool) rethrows -> Bool {
        try token.withLock { current in
            guard try update() else { return false }
            current = UUID()
            return true
        }
    }
}
