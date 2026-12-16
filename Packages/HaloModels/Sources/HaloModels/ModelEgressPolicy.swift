import Foundation
import Observation
import Synchronization

/// The app owns one instance. Transports receive it rather than reading defaults or choosing their own Offline state.
public final class ModelEgressPolicy: Sendable {
    enum Refusal: Error, Equatable { case offline }

    public struct Permit: Sendable {
        fileprivate let generation: UUID
    }

    private struct State {
        var offline: Bool
        var generation = UUID()
        var active: [UUID: @Sendable () -> Void] = [:]

        func check(_ permit: Permit) throws {
            guard generation == permit.generation else { throw CancellationError() }
            guard !offline else { throw Refusal.offline }
        }
    }

    public final class OfflineObservation {}

    private struct OfflineObserver {
        weak var lifetime: OfflineObservation?
        let notify: @MainActor (Bool) -> Void
    }

    private let state: Mutex<State>
    @MainActor private var offlineObservers: [OfflineObserver] = []

    init(isOffline: Bool) { state = Mutex(State(offline: isOffline)) }

    public var isOffline: Bool { state.withLock { $0.offline } }

    /// Retain the observation while a producer needs synchronous Offline updates.
    @MainActor public func observeOffline(_ notify: @escaping @MainActor (Bool) -> Void) -> OfflineObservation {
        let lifetime = OfflineObservation()
        offlineObservers.removeAll { $0.lifetime == nil }
        offlineObservers.append(OfflineObserver(lifetime: lifetime, notify: notify))
        return lifetime
    }

    @MainActor func setOffline(_ offline: Bool) {
        let cancellations: [@Sendable () -> Void]? = state.withLock { state in
            guard state.offline != offline else { return nil }
            state.offline = offline
            state.generation = UUID()
            let cancellations = Array(state.active.values)
            state.active.removeAll()
            return cancellations
        }
        guard let cancellations else { return }
        offlineObservers.removeAll { $0.lifetime == nil }
        for observer in offlineObservers where observer.lifetime != nil { observer.notify(offline) }
        for cancel in cancellations { cancel() }
    }

    /// Reuse the permit across a multi-request operation so reopening admission cannot revive it.
    public func permit() -> Permit { state.withLock { Permit(generation: $0.generation) } }

    public func request<Value: Sendable>(
        _ permit: Permit, perform: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        let id = UUID()
        let task: Task<Value, any Error> = try state.withLock { state in
            try state.check(permit)
            let task = Task {
                try Task.checkCancellation()
                try self.check(permit)
                return try await perform()
            }
            state.active[id] = { task.cancel() }
            return task
        }
        defer { state.withLock { _ = $0.active.removeValue(forKey: id) } }
        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            task.cancel()
        }
        try Task.checkCancellation()
        try check(permit)
        return try result.get()
    }

    func admits(_ permit: Permit) -> Bool {
        state.withLock { !$0.offline && $0.generation == permit.generation }
    }

    /// Call immediately before dispatch and again before continuing a network request.
    public func check(_ permit: Permit) throws {
        guard admits(permit) else { throw CancellationError() }
    }

    func checkAdmission(_ permit: Permit) throws {
        try state.withLock { try $0.check(permit) }
    }

    /// Order a synchronous commit against Offline revocation. False means the commit did not run.
    public func commitIfAdmitted(_ permit: Permit, _ commit: () throws -> Void) rethrows -> Bool {
        try state.withLock { state in
            guard !Task.isCancelled, (try? state.check(permit)) != nil else { return false }
            try commit()
            return true
        }
    }

    /// Order the one staging rename against Offline revocation. Preparation and verification run outside the lock.
    func commitPromotion(_ permit: Permit, rename: () throws -> Void) throws {
        try state.withLock { state in
            try Task.checkCancellation()
            try state.check(permit)
            try rename()
        }
    }
}

/// Startup reads the preference before creating any model producer. UI writes must use this object.
@MainActor @Observable public final class ModelEgressSettings {
    private static let key = "network.offline"
    private let defaults: UserDefaults
    public let policy: ModelEgressPolicy

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        policy = ModelEgressPolicy(isOffline: defaults.bool(forKey: Self.key))
    }

    public var isOffline: Bool {
        access(keyPath: \.isOffline)
        return policy.isOffline
    }

    public func setOffline(_ offline: Bool) {
        guard offline != policy.isOffline else { return }
        withMutation(keyPath: \.isOffline) {
            policy.setOffline(offline)
            defaults.set(offline, forKey: Self.key)
        }
    }
}
