import Foundation
import HaloCore
import Observation

/// Where one model stands, as the app and the onboarding UI see it (add-model-store design.md D9).
public enum ModelReadiness: Sendable, Equatable {
    case missing
    case downloading(completedBytes: Int64, totalBytes: Int64)
    case verifying
    case ready(URL)
    case failed(ModelStoreFailure)
}

/// The readiness of every model, on the main actor. Hashing and downloads run in `ModelStore`, off the main actor.
/// Later changes add memory budgets and service footprints to this class (D2).
@MainActor @Observable public final class ResourceCoordinator {
    public private(set) var readiness: [ModelSpec.ID: ModelReadiness]

    private let store: ModelStore
    private let models: [ModelSpec]
    /// At most one store operation runs per id: an install waits for a running verification or for the cancelled
    /// install it replaces, and `refresh` skips ids with an install (D9). The token tells a replaced install apart.
    @ObservationIgnored private var installs: [ModelSpec.ID: (token: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var verifications: [ModelSpec.ID: Task<InstalledState, Never>] = [:]

    public init(store: ModelStore, models: [ModelSpec] = ModelRegistry.all) {
        self.store = store
        self.models = models
        self.readiness = Dictionary(uniqueKeysWithValues: models.map { ($0.id, .missing) })
    }

    /// Verifies the installed models, skipping any with an install in flight. Makes no network request. Every
    /// check starts at once, so each model reads `.verifying` from the start instead of `.missing` until its turn.
    public func refresh() async {
        let checks = models.filter { installs[$0.id] == nil }.map { ($0, verification(of: $0)) }
        for (spec, check) in checks {
            let state = await check.value
            guard installs[spec.id] == nil else { continue }
            apply(state, to: spec.id)
        }
    }

    /// Starts installing `id` and returns its task, which ends when the install does. Returns the running task when
    /// one is in flight, and nil when `id` is unknown or ready. After `cancel(_:)`, starts a new install that waits
    /// for the cancelled one to stop.
    @discardableResult public func install(_ id: ModelSpec.ID) -> Task<Void, Never>? {
        guard let spec = models.first(where: { $0.id == id }) else { return nil }
        let previous = installs[id]?.task
        if let previous, !previous.isCancelled { return previous }
        if case .ready = readiness[id] { return nil }
        let verification = verifications[id]
        let token = UUID()
        let store = store
        let task = Task {
            _ = await previous?.value
            _ = await verification?.value
            let outcome: ModelReadiness
            do {
                let directory = try await store.install(spec) { completed, total in
                    Task { @MainActor in self.progress(id, token, completedBytes: completed, totalBytes: total) }
                }
                outcome = .ready(directory)
            } catch let failure as ModelStoreFailure {
                outcome = .failed(failure)
            } catch {
                // `install` throws only `ModelStoreFailure` or `CancellationError`.
                outcome = .missing
            }
            guard installs[id]?.token == token else { return }
            installs[id] = nil
            set(outcome, for: id)
        }
        installs[id] = (token, task)
        return task
    }

    /// Cancels a running install. Bytes already received stay in staging; readiness returns to `.missing`.
    public func cancel(_ id: ModelSpec.ID) {
        installs[id]?.task.cancel()
    }

    /// Verifies one installed model. Makes no network request. Does nothing while that model is installing.
    public func verify(_ id: ModelSpec.ID) async {
        guard let spec = models.first(where: { $0.id == id }), installs[id] == nil else { return }
        let state = await verification(of: spec).value
        guard installs[id] == nil else { return }
        apply(state, to: spec.id)
    }

    /// Deletes the install and any staging for `id`, then sets `.missing`. A running install is cancelled first.
    public func remove(_ id: ModelSpec.ID) async {
        guard let spec = models.first(where: { $0.id == id }) else { return }
        installs[id]?.task.cancel()
        _ = await installs[id]?.task.value
        _ = await verifications[id]?.value
        guard installs[id] == nil else { return }
        do {
            try await store.remove(spec)
        } catch let failure as ModelStoreFailure {
            set(.failed(failure), for: id)
            return
        } catch {
            set(.failed(.fileSystem(description: String(describing: error))), for: id)
            return
        }
        guard installs[id] == nil else { return }
        set(.missing, for: id)
    }

    /// Removes `id` and installs it again. The download leaves this Mac.
    @discardableResult public func redownload(_ id: ModelSpec.ID) -> Task<Void, Never>? {
        guard models.contains(where: { $0.id == id }) else { return nil }
        return Task {
            await self.remove(id)
            _ = await self.install(id)?.value
        }
    }

    /// Bytes already in staging for `id`, for a partial download that is not currently installing.
    public func stagedByteCount(_ id: ModelSpec.ID) -> Int64 {
        guard let spec = models.first(where: { $0.id == id }) else { return 0 }
        return store.stagedByteCount(spec)
    }

    private func apply(_ state: InstalledState, to id: ModelSpec.ID) {
        switch state {
        case .notInstalled: set(.missing, for: id)
        case .verified(let directory): set(.ready(directory), for: id)
        case .corrupt(let error): set(.failed(.integrity(error)), for: id)
        }
    }

    /// The running verification of `spec`, or a new one. It leaves the table on the main actor once the store is done.
    private func verification(of spec: ModelSpec) -> Task<InstalledState, Never> {
        if let running = verifications[spec.id] { return running }
        set(.verifying, for: spec.id)
        let store = store
        let task = Task {
            let state = await store.verifyInstalled(spec)
            verifications[spec.id] = nil
            return state
        }
        verifications[spec.id] = task
        return task
    }

    /// Drops an update from an install that left the task table or was replaced, so it never overwrites a newer state.
    private func progress(_ id: ModelSpec.ID, _ token: UUID, completedBytes: Int64, totalBytes: Int64) {
        guard installs[id]?.token == token else { return }
        set(.downloading(completedBytes: completedBytes, totalBytes: totalBytes), for: id)
    }

    private func set(_ state: ModelReadiness, for id: ModelSpec.ID) {
        let previous = readiness[id]
        readiness[id] = state
        if case .downloading = previous, case .downloading = state { return }
        HaloLog.models.notice("\(id, privacy: .public) \(Self.logName(state), privacy: .public)")
    }

    /// The state name, and for a failure its case with the repository-relative path, the byte counts, or the
    /// error description with the home folder shown as `~` (no token is ever sent, so none can appear).
    private static func logName(_ state: ModelReadiness) -> String {
        switch state {
        case .missing: "missing"
        case .downloading: "downloading"
        case .verifying: "verifying"
        case .ready: "ready"
        case .failed(.integrity(let error)): "failed integrity \(error)"
        case .failed(.insufficientSpace(let required, let available)):
            "failed insufficientSpace required \(required) available \(available)"
        case .failed(.download(let description)): "failed download \(homeAbbreviated(description))"
        case .failed(.fileSystem(let description)): "failed fileSystem \(homeAbbreviated(description))"
        }
    }

    private static func homeAbbreviated(_ text: String) -> String {
        text.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }
}
