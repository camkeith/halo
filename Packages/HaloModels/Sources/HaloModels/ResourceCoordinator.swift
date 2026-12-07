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
    /// How many installs of each model completed as `.ready` in this process: a fresh install, a repair, or a
    /// Re-download. `refresh()` and `verify(_:)` never change it, nor does `install(_:)` returning early for a model
    /// that is already ready (add-model-self-test D6).
    public private(set) var installCompletions: [ModelSpec.ID: Int] = [:]

    private let store: ModelStore
    private let models: [ModelSpec]
    /// At most one store operation runs per id. An install waits for a running verification, a removal, or the
    /// cancelled install it replaces. `refresh` skips an id that is installing or being removed. The token tells a
    /// replaced install apart. `epochs` changes when a removal starts, so an earlier verification cannot publish
    /// over the deleted files.
    @ObservationIgnored private var installs: [ModelSpec.ID: (token: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var verifications: [ModelSpec.ID: Task<InstalledState, Never>] = [:]
    @ObservationIgnored private var removals: [ModelSpec.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private var epochs: [ModelSpec.ID: UUID] = [:]

    public init(store: ModelStore, models: [ModelSpec] = ModelRegistry.all) {
        self.store = store
        self.models = models
        self.readiness = Dictionary(uniqueKeysWithValues: models.map { ($0.id, .missing) })
    }

    /// Verifies the installed models, skipping any with an install in flight. Makes no network request. Every
    /// check starts at once, so each model reads `.verifying` from the start instead of `.missing` until its turn.
    public func refresh() async {
        let checks = models.filter { installs[$0.id] == nil && removals[$0.id] == nil }.map { spec in
            (spec, verification(of: spec), epochs[spec.id])
        }
        for (spec, check, epoch) in checks {
            let state = await check.value
            guard installs[spec.id] == nil, removals[spec.id] == nil, epochs[spec.id] == epoch else { continue }
            apply(state, to: spec.id)
        }
    }

    /// Starts installing `id` and returns its task, which ends when the install does. Returns the running task when
    /// one is in flight, and nil when `id` is unknown or ready. After `cancel(_:)`, starts a new install that waits
    /// for the cancelled one to stop. A removal in progress is waited out first.
    @discardableResult public func install(_ id: ModelSpec.ID) -> Task<Void, Never>? {
        guard let spec = models.first(where: { $0.id == id }) else { return nil }
        let previous = installs[id]?.task
        if let previous, !previous.isCancelled { return previous }
        let removal = removals[id]
        if removal == nil, case .ready = readiness[id] { return nil }
        let verification = verifications[id]
        let token = UUID()
        let store = store
        let task = Task {
            _ = await removal?.value
            _ = await previous?.value
            _ = await verification?.value
            guard installs[id]?.token == token else { return }
            if case .ready = self.readiness[id] {
                installs[id] = nil
                return
            }
            let epoch = self.epochs[id]
            let outcome: ModelReadiness
            do {
                let directory = try await store.install(spec) { completed, total in
                    Task { @MainActor in
                        guard self.epochs[id] == epoch else { return }
                        self.progress(id, token, completedBytes: completed, totalBytes: total)
                    }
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
            guard self.epochs[id] == epoch else { return }
            set(outcome, for: id)
            if case .ready = outcome { installCompletions[id, default: 0] += 1 }
        }
        installs[id] = (token, task)
        return task
    }

    /// Cancels a running install. Bytes already received stay in staging; readiness returns to `.missing`.
    public func cancel(_ id: ModelSpec.ID) {
        installs[id]?.task.cancel()
    }

    /// Verifies one installed model. Makes no network request. Does nothing while that model is installing or
    /// being removed.
    public func verify(_ id: ModelSpec.ID) async {
        guard let spec = models.first(where: { $0.id == id }), installs[id] == nil, removals[id] == nil else { return }
        let epoch = epochs[id]
        let state = await verification(of: spec).value
        guard installs[id] == nil, removals[id] == nil, epochs[id] == epoch else { return }
        apply(state, to: spec.id)
    }

    /// Deletes the install and any staging for `id`, then sets `.missing`. A running install is cancelled first,
    /// and an in-flight verification cannot publish a ready state after the files are gone.
    public func remove(_ id: ModelSpec.ID) async {
        guard let spec = models.first(where: { $0.id == id }) else { return }
        if let running = removals[id] {
            await running.value
            return
        }
        let previous = installs[id]?.task
        previous?.cancel()
        verifications[id]?.cancel()
        let epoch = UUID()
        epochs[id] = epoch
        let task = Task { @MainActor in
            _ = await previous?.value
            _ = await verifications[id]?.value
            guard self.epochs[id] == epoch else { return }
            do {
                try await self.store.remove(spec)
            } catch let failure as ModelStoreFailure {
                if self.epochs[id] == epoch { self.set(.failed(failure), for: id) }
                return
            } catch {
                if self.epochs[id] == epoch {
                    self.set(.failed(.fileSystem(description: String(describing: error))), for: id)
                }
                return
            }
            guard self.epochs[id] == epoch else { return }
            self.set(.missing, for: id)
        }
        removals[id] = task
        await task.value
        if removals[id] == task { removals[id] = nil }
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
