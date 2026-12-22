import Foundation
import HaloCore
import Observation
import Synchronization

/// Where one model stands, as the app and the onboarding UI see it (add-model-store design.md D9).
public enum ModelReadiness: Sendable, Equatable {
    case missing
    /// Waiting in the download queue; `position` counts the queued downloads ahead of it, the running one included,
    /// so 0 means it starts next (add-llm-service D12).
    case queued(position: Int)
    case downloading(completedBytes: Int64, totalBytes: Int64)
    /// In the download queue but paused; `completedBytes` are the bytes kept in staging.
    case paused(completedBytes: Int64, totalBytes: Int64)
    case verifying
    case ready(URL)
    /// The failure; verified staged bytes are kept (`stagedByteCount(_:)`) and `resume(_:)` continues from them.
    case failed(ModelStoreFailure)
}

/// The app's one dictation guard (add-llm-service D9), readable from any thread so the store's hashing can poll it.
private final class GuardState: Sendable {
    let machine = Mutex(DictationGuard())
    let now: @Sendable () -> ContinuousClock.Instant

    init(now: @escaping @Sendable () -> ContinuousClock.Instant) {
        self.now = now
    }

    func isHeld() -> Bool {
        let instant = now()
        return machine.withLock { $0.isHeld(at: instant) }
    }
}

/// The readiness of every model, on the main actor. Hashing and downloads run in `ModelStore`, off the main actor.
/// It also holds the download queue and the app-wide dictation guard that background work yields to
/// (add-llm-service D9, D12).
@MainActor @Observable public final class ResourceCoordinator {
    public private(set) var readiness: [ModelSpec.ID: ModelReadiness]
    /// How many installs of each model completed as `.ready` in this process: a fresh install, a repair, or a
    /// Re-download. `refresh()` and `verify(_:)` never change it, nor does `install(_:)` returning early for a model
    /// that is already ready (add-model-self-test D6).
    public private(set) var installCompletions: [ModelSpec.ID: Int] = [:]

    /// One queued download; `paused` entries wait for `resume(_:)`.
    private struct QueueEntry: Codable, Equatable {
        let id: ModelSpec.ID
        var paused: Bool
    }

    private enum RemovalResult: Sendable { case finished, revoked }

    /// The `UserDefaults` key of the persisted queue (D12, D17).
    public static let queueKey = "models.downloadQueue"

    /// True while the dictation guard is held; the store's hashing polls it between 4 MiB reads (D9, D11).
    public nonisolated let shouldPause: @Sendable () -> Bool

    private let store: ModelStore
    private var models: [ModelSpec]
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let guardState: GuardState
    @ObservationIgnored private var guardStreams: [UUID: AsyncStream<Bool>.Continuation] = [:]
    @ObservationIgnored private var publishedHeld = false
    @ObservationIgnored private var releaseTask: Task<Void, Never>?
    /// Downloads in order; at most one runs at a time, and only while no other install does.
    @ObservationIgnored private var queue: [QueueEntry] = []
    @ObservationIgnored private var queueRunning: ModelSpec.ID?
    @ObservationIgnored private var offlineObservation: ModelEgressPolicy.OfflineObservation?
    /// At most one store operation runs per id. An install waits for a running verification, a removal, or the
    /// cancelled install it replaces. `refresh` skips an id that is installing or being removed. The token tells a
    /// replaced install apart. `epochs` changes when a removal starts, so an earlier verification cannot publish
    /// over the deleted files.
    @ObservationIgnored private var installs: [ModelSpec.ID: (token: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var verifications: [ModelSpec.ID: Task<InstalledState, Never>] = [:]
    @ObservationIgnored private var removals: [ModelSpec.ID: Task<RemovalResult, Never>] = [:]
    @ObservationIgnored private var epochs: [ModelSpec.ID: UUID] = [:]

    /// `defaults` persists the download queue under `queueKey` (nil keeps it in memory); a saved queue comes back
    /// with every entry paused and nothing started. `now` is the guard's clock.
    public init(
        store: ModelStore, models: [ModelSpec] = ModelRegistry.all, defaults: UserDefaults? = nil,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
        self.store = store
        self.models = models
        self.defaults = defaults
        let guardState = GuardState(now: now)
        self.guardState = guardState
        self.shouldPause = { guardState.isHeld() }
        self.readiness = Dictionary(uniqueKeysWithValues: models.map { ($0.id, .missing) })
        if let data = defaults?.data(forKey: Self.queueKey),
            let saved = try? JSONDecoder().decode([QueueEntry].self, from: data)
        {
            queue = saved.map { QueueEntry(id: $0.id, paused: true) }
            saveQueue()
            publishQueue()
        }
        offlineObservation = store.egress.observeOffline { [weak self] offline in
            if offline { self?.parkDownloads() } else { self?.clearOfflineFailures() }
        }
    }

    /// Adds specs at run time (language models and catalog builds); known ids are ignored. A matching stamp reads
    /// `.ready` without hashing; otherwise the model reads `.missing` or its saved queue state.
    public func register(_ specs: [ModelSpec]) {
        for spec in specs where !models.contains(where: { $0.id == spec.id }) {
            models.append(spec)
            if case .verified(let directory)? = store.checkStamp(spec) {
                set(.ready(directory), for: spec.id)
            } else {
                readiness[spec.id] = queuedReadiness(spec.id) ?? .missing
            }
        }
    }

    /// Checks the installed models, skipping any with an install in flight or a place in the queue. Makes no network
    /// request. A model whose stamp matches reads `.ready` without hashing; every other check starts at once, so each
    /// model reads `.verifying` from the start instead of `.missing` until its turn.
    public func refresh() async {
        var checks: [(ModelSpec, Task<InstalledState, Never>, UUID?)] = []
        for spec in models
        where installs[spec.id] == nil && removals[spec.id] == nil && !queue.contains(where: { $0.id == spec.id }) {
            if verifications[spec.id] == nil, let stamped = store.checkStamp(spec) {
                apply(stamped, to: spec.id)
            } else {
                checks.append((spec, verification(of: spec), epochs[spec.id]))
            }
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
        if store.egress.isOffline {
            if readiness[id] == .missing, installs[id] == nil, verifications[id] == nil,
                removals[id] == nil, !queue.contains(where: { $0.id == id })
            {
                set(.failed(.offline), for: id)
            }
            return nil
        }
        let previous = installs[id]?.task
        if let previous, !previous.isCancelled { return previous }
        let removal = removals[id]
        if removal == nil, case .ready = readiness[id] { return nil }
        let verification = verifications[id]
        let token = UUID()
        let store = store
        let permit = store.egress.permit()
        let task = Task {
            _ = await removal?.value
            _ = await previous?.value
            _ = await verification?.value
            guard installs[id]?.token == token else { return }
            if case .ready = self.readiness[id] {
                installs[id] = nil
                installEnded(id)
                return
            }
            let epoch = self.epochs[id]
            var outcome: ModelReadiness
            do {
                let directory = try await store.install(spec, permit: permit, shouldPause: shouldPause) {
                    completed, total in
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
            // A paused download stops like a cancelled one and reads its queue state instead of `.missing`.
            if outcome == .missing, let queued = queuedReadiness(id) { outcome = queued }
            if self.epochs[id] == epoch {
                set(outcome, for: id)
                if case .ready = outcome { installCompletions[id, default: 0] += 1 }
            }
            installEnded(id)
        }
        installs[id] = (token, task)
        return task
    }

    /// Cancels a running install and takes `id` out of the download queue. Bytes already received stay in staging;
    /// readiness returns to `.missing`.
    public func cancel(_ id: ModelSpec.ID) {
        if let index = queue.firstIndex(where: { $0.id == id }) {
            queue.remove(at: index)
            saveQueue()
            if queueRunning != id { set(.missing, for: id) }
            publishQueue()
        }
        installs[id]?.task.cancel()
    }

    // MARK: - Download queue (add-llm-service D12)

    /// Queues a download of `id` (or un-pauses its queued entry) and starts the head when nothing else installs.
    /// Returns `.insufficientSpace` and queues nothing when the bytes not yet in staging exceed the volume's free
    /// space, so a download never starts onto a full disk. Does nothing for an unknown or ready model.
    @discardableResult public func enqueue(_ id: ModelSpec.ID) -> ModelStoreFailure? {
        guard let spec = models.first(where: { $0.id == id }) else { return nil }
        if case .ready = readiness[id] { return nil }
        guard !store.egress.isOffline else { return .offline }
        let index = queue.firstIndex(where: { $0.id == id })
        if let index, !queue[index].paused { return nil }
        let remaining = max(spec.totalBytes - store.stagedByteCount(spec), 0)
        if let free = store.availableBytes(), remaining > free {
            return .insufficientSpace(requiredBytes: remaining, availableBytes: free)
        }
        if let index {
            queue[index].paused = false
        } else {
            queue.append(QueueEntry(id: id, paused: false))
        }
        saveQueue()
        publishQueue()
        pumpQueue()
        return nil
    }

    /// Pauses a queued or running download. A running one stops and keeps its staged bytes; the next entry starts.
    public func pause(_ id: ModelSpec.ID) {
        guard let index = queue.firstIndex(where: { $0.id == id }), !queue[index].paused else { return }
        queue[index].paused = true
        saveQueue()
        if queueRunning == id { installs[id]?.task.cancel() }
        publishQueue()
    }

    /// Puts a paused, failed or stopped download back in the queue; only files not yet verified are requested.
    @discardableResult public func resume(_ id: ModelSpec.ID) -> ModelStoreFailure? {
        enqueue(id)
    }

    /// What a model row's Download button does, by readiness: a ready or failed copy downloads again through
    /// staging, a queued or paused entry goes back through the queue so one download runs at a time (D12; a queued
    /// one stays in place), and anything else installs, keeping staged bytes.
    public func requestDownload(_ id: ModelSpec.ID) {
        switch readiness[id] {
        case .ready, .failed: redownload(id)
        case .queued, .paused: resume(id)
        case .missing, .downloading, .verifying, .none: install(id)
        }
    }

    private func parkDownloads() {
        for index in queue.indices { queue[index].paused = true }
        saveQueue()
        for install in installs.values { install.task.cancel() }
        publishQueue()
    }

    private func clearOfflineFailures() {
        for (id, state) in readiness where state == .failed(.offline) {
            set(.missing, for: id)
        }
    }

    /// Starts the first unpaused entry when no install runs.
    private func pumpQueue() {
        guard !store.egress.isOffline, queueRunning == nil, installs.isEmpty,
            let next = queue.first(where: { !$0.paused })?.id
        else { return }
        queueRunning = next
        if install(next) == nil {
            // Ready already: it leaves the queue.
            queueRunning = nil
            queue.removeAll { $0.id == next }
            saveQueue()
            publishQueue()
            pumpQueue()
        }
    }

    /// After any install ends: a finished or failed queue entry leaves the queue, then the next one starts.
    private func installEnded(_ id: ModelSpec.ID) {
        if queueRunning == id { queueRunning = nil }
        if let index = queue.firstIndex(where: { $0.id == id }) {
            switch readiness[id] {
            case .ready, .failed:
                queue.remove(at: index)
                saveQueue()
            default: break
            }
        }
        publishQueue()
        pumpQueue()
    }

    /// `.paused` with the staged bytes, or `.queued` with the entries ahead; nil when `id` is not queued.
    private func queuedReadiness(_ id: ModelSpec.ID) -> ModelReadiness? {
        guard let entry = queue.first(where: { $0.id == id }), let spec = models.first(where: { $0.id == id }) else {
            return nil
        }
        if entry.paused {
            return .paused(completedBytes: store.stagedByteCount(spec), totalBytes: spec.totalBytes)
        }
        let active = queue.filter { !$0.paused }.map(\.id)
        return .queued(position: active.firstIndex(of: id) ?? 0)
    }

    /// Sets the queue state of every known entry that is not running.
    private func publishQueue() {
        for entry in queue where entry.id != queueRunning && readiness[entry.id] != nil {
            guard let state = queuedReadiness(entry.id), readiness[entry.id] != state else { continue }
            set(state, for: entry.id)
        }
    }

    private func saveQueue() {
        guard let defaults else { return }
        if let data = try? JSONEncoder().encode(queue) { defaults.set(data, forKey: Self.queueKey) }
    }

    // MARK: - Dictation guard (add-llm-service D9)

    /// Whether background work should wait now: from a dictation's keyDown until 1 s after it settles.
    public var isGuardHeld: Bool { guardState.isHeld() }

    /// A dictation session started; the guard holds until 1 s after its `settled(session:at:)`.
    public func keyDown(session: UUID) {
        guardState.machine.withLock { $0.keyDown(session: session) }
        publishGuard()
    }

    /// A dictation session settled at `instant` (after insertion and its read-back). A voice command passes a
    /// `holdOver` of zero, so the model can start on its words at once (add-voice-commands D3).
    public func settled(
        session: UUID, at instant: ContinuousClock.Instant, holdOver: Duration = DictationGuard.holdOver
    ) {
        let release = guardState.machine.withLock {
            $0.settled(session: session, at: instant, holdOver: holdOver)
            return $0.releaseTime
        }
        publishGuard()
        guard let release, isGuardHeld else { return }
        releaseTask?.cancel()
        let delay = release - guardState.now()
        releaseTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.publishGuard()
        }
    }

    /// Yields true when the guard becomes held and false when it is released; no initial value.
    public func guardChanges() -> AsyncStream<Bool> {
        let (stream, continuation) = AsyncStream<Bool>.makeStream()
        let key = UUID()
        guardStreams[key] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.guardStreams[key] = nil }
        }
        return stream
    }

    private func publishGuard() {
        let held = isGuardHeld
        guard held != publishedHeld else { return }
        publishedHeld = held
        for continuation in guardStreams.values { continuation.yield(held) }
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
        await remove(id, forRedownload: nil)
    }

    private func remove(_ id: ModelSpec.ID, forRedownload permit: ModelEgressPolicy.Permit?) async {
        guard let spec = models.first(where: { $0.id == id }) else { return }
        if let running = removals[id] {
            let result = await running.value
            if result == .revoked, permit.map(store.egress.admits) ?? true {
                // An independent Remove or a fresh admitted Re-download still needs its own removal.
                if removals[id] == running { removals[id] = nil }
                await remove(id, forRedownload: permit)
            }
            return
        }
        let previous = installs[id]?.task
        previous?.cancel()
        verifications[id]?.cancel()
        if let index = queue.firstIndex(where: { $0.id == id }) {
            queue.remove(at: index)
            saveQueue()
            publishQueue()
        }
        let epoch = UUID()
        epochs[id] = epoch
        let task = Task { @MainActor () -> RemovalResult in
            _ = await previous?.value
            _ = await verifications[id]?.value
            guard self.epochs[id] == epoch else { return .finished }
            do {
                try await self.store.remove(spec, forRedownload: permit)
            } catch is CancellationError where permit != nil {
                if self.epochs[id] == epoch {
                    switch self.readiness[id] {
                    case .downloading, .verifying:
                        if case .verified(let directory)? = self.store.checkStamp(spec) {
                            self.set(.ready(directory), for: id)
                        } else {
                            self.set(.missing, for: id)
                        }
                    default: break
                    }
                }
                return .revoked
            } catch let failure as ModelStoreFailure {
                if self.epochs[id] == epoch { self.set(.failed(failure), for: id) }
                return .finished
            } catch {
                if self.epochs[id] == epoch {
                    self.set(.failed(.fileSystem(description: String(describing: error))), for: id)
                }
                return .finished
            }
            if self.epochs[id] == epoch { self.set(.missing, for: id) }
            return .finished
        }
        removals[id] = task
        _ = await task.value
        if removals[id] == task { removals[id] = nil }
    }

    /// Removes `id` and installs it again. The download leaves this Mac.
    @discardableResult public func redownload(_ id: ModelSpec.ID) -> Task<Void, Never>? {
        guard !store.egress.isOffline, models.contains(where: { $0.id == id }) else { return nil }
        let permit = store.egress.permit()
        return Task { await redownload(id, permit: permit) }
    }

    func redownload(_ id: ModelSpec.ID, permit: ModelEgressPolicy.Permit) async {
        guard store.egress.admits(permit) else { return }
        await remove(id, forRedownload: permit)
        guard store.egress.admits(permit) else { return }
        _ = await install(id)?.value
    }

    /// Bytes already in staging for `id`, for a partial download that is not currently installing.
    public func stagedByteCount(_ id: ModelSpec.ID) -> Int64 {
        guard let spec = models.first(where: { $0.id == id }) else { return 0 }
        return store.stagedByteCount(spec)
    }

    private func apply(_ state: InstalledState, to id: ModelSpec.ID) {
        switch state {
        case .notInstalled: set(queuedReadiness(id) ?? .missing, for: id)
        case .verified(let directory): set(.ready(directory), for: id)
        case .corrupt(let error): set(.failed(.integrity(error)), for: id)
        }
    }

    /// The running verification of `spec`, or a new one. It leaves the table on the main actor once the store is done.
    private func verification(of spec: ModelSpec) -> Task<InstalledState, Never> {
        if let running = verifications[spec.id] { return running }
        set(.verifying, for: spec.id)
        let store = store
        let shouldPause = shouldPause
        let task = Task {
            let state = await store.verifyInstalled(spec, shouldPause: shouldPause)
            verifications[spec.id] = nil
            return state
        }
        verifications[spec.id] = task
        return task
    }

    /// Drops an update from an install that left the task table or was replaced, so it never overwrites a newer state.
    private func progress(_ id: ModelSpec.ID, _ token: UUID, completedBytes: Int64, totalBytes: Int64) {
        guard let install = installs[id], install.token == token, !install.task.isCancelled else { return }
        set(.downloading(completedBytes: completedBytes, totalBytes: totalBytes), for: id)
    }

    private func set(_ state: ModelReadiness, for id: ModelSpec.ID) {
        let previous = readiness[id]
        readiness[id] = state
        if case .downloading = previous, case .downloading = state { return }
        HaloLog.models.notice("\(id, privacy: .public) \(Self.logName(state), privacy: .public)")
    }

    /// The state name, and for a failure its case with the repository-relative path or the error description with
    /// the home folder shown as `~` (no token is ever sent, so none can appear). A space failure logs no byte counts:
    /// the free space on the volume is a fact about the Mac that the Privacy Policy says Halo never stores.
    static func logName(_ state: ModelReadiness) -> String {
        switch state {
        case .missing: "missing"
        case .queued(let position): "queued \(position)"
        case .downloading: "downloading"
        case .paused: "paused"
        case .verifying: "verifying"
        case .ready: "ready"
        case .failed(.integrity(let error)): "failed integrity \(error)"
        case .failed(.insufficientSpace): "failed insufficientSpace"
        case .failed(.offline): "failed offline"
        case .failed(.download(let description)): "failed download \(homeAbbreviated(description))"
        case .failed(.fileSystem(let description)): "failed fileSystem \(homeAbbreviated(description))"
        }
    }

    private static func homeAbbreviated(_ text: String) -> String {
        text.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }
}
