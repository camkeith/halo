import Foundation
import Synchronization

/// A process-local owner for private relocation fixtures. Each installation publishes one complete generation.
final class ShippingKeyPairAuthority: Sendable {
    enum Failure: Error, Equatable {
        case absent, locked, busy, stale
    }

    struct Pair: Sendable {
        let database: Data
        let audio: Data

        init(database: Data, audio: Data) throws {
            guard database.count == 32, audio.count == 32 else { throw StoreError.wrongKey }
            self.database = database
            self.audio = audio
        }
    }

    struct Access: Sendable {
        fileprivate let owner: ShippingKeyPairAuthority
        fileprivate let generation: UUID

        func withPair<T>(_ operation: (Pair) async throws -> T) async throws -> T {
            let pair = try owner.state.withLock { state in
                guard !state.locked else { throw Failure.locked }
                guard let current = state.current, current.id == generation else { throw Failure.stale }
                guard !state.pinned else { throw Failure.busy }
                state.pinned = true
                return current.pair
            }
            defer { owner.state.withLock { $0.pinned = false } }
            return try await operation(pair)
        }
    }

    private struct State {
        var current: (id: UUID, pair: Pair)?
        var locked = false
        var pinned = false

        func checkAvailable() throws {
            guard !locked else { throw Failure.locked }
            guard !pinned else { throw Failure.busy }
        }
    }

    private let state = Mutex(State())

    func access() throws -> Access {
        try state.withLock { state in
            guard !state.locked else { throw Failure.locked }
            guard let current = state.current else { throw Failure.absent }
            return Access(owner: self, generation: current.id)
        }
    }

    func setLocked(_ locked: Bool) throws {
        try state.withLock { state in
            guard !state.pinned else { throw Failure.busy }
            state.locked = locked
        }
    }

    /// Prepare both keys before committing their generation. A failure leaves the previous generation selectable.
    func replace(with prepare: () throws -> Pair) throws {
        let previous = try state.withLock { state in
            try state.checkAvailable()
            return state.current?.id
        }
        let candidate = try prepare()
        try state.withLock { state in
            try state.checkAvailable()
            guard state.current?.id == previous else { throw Failure.stale }
            state.current = (UUID(), candidate)
        }
    }
}
