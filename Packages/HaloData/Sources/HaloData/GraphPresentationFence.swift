import Foundation

/// Synchronously retire visible graph content before a destructive store operation.
/// Observers must not wait for the store, which holds exclusive admission during callbacks.
@MainActor public final class GraphPresentationFence {
    public private(set) var presentationID: UUID? = UUID()
    private var depth = 0
    private var observers: [UUID: @MainActor (UUID?) -> Void] = [:]

    nonisolated init() {}

    public func observe(_ handler: @escaping @MainActor (UUID?) -> Void) -> UUID {
        let id = UUID()
        observers[id] = handler
        handler(presentationID)
        return id
    }

    public func removeObserver(_ id: UUID) {
        observers[id] = nil
    }

    func begin() {
        depth += 1
        if depth == 1 { publish(nil) }
    }

    func end() {
        precondition(depth > 0)
        depth -= 1
        if depth == 0 { publish(UUID()) }
    }

    private func publish(_ id: UUID?) {
        presentationID = id
        for handler in Array(observers.values) { handler(id) }
    }
}

extension LocalStore {
    #if DEBUG
        /// Hosted tests pause after native withdrawal and before the store changes.
        public func setGraphWithdrawalProbeForTesting(_ probe: (@Sendable () async -> Void)?) {
            graphWithdrawalProbe = probe
        }
    #endif

    func withGraphPresentationWithdrawal<T: Sendable>(_ body: () async throws -> T) async rethrows -> T {
        await graphPresentationFence.begin()
        #if DEBUG
            await graphWithdrawalProbe?()
        #endif
        do {
            let result = try await body()
            await graphPresentationFence.end()
            return result
        } catch {
            await graphPresentationFence.end()
            throw error
        }
    }

    func exclusiveWithGraphWithdrawal<T: Sendable>(
        _ owner: StaticString = #function, when needed: Bool = true, _ body: () async throws -> T
    ) async throws -> T {
        try await exclusive(owner) {
            guard needed else { return try await body() }
            return try await self.withGraphPresentationWithdrawal(body)
        }
    }
}
