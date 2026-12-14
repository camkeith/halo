import Foundation
import HaloCore
import Synchronization

/// The word-boosting model's state in the speech service (add-personalization D6): loaded only while the app says
/// the user has a dictionary (`prepareBoosting`), verified with `ModelVerifier` immediately before loading, and
/// released when disabled. Builds one boost session per dictation vocabulary.
public actor WordBoosting {
    /// `notInstalled` also means "not loaded": disabled, or never enabled.
    public private(set) var state: SpeechEngineState = .notInstalled

    private let backend: any BoostBackend
    private let spec: ModelSpec
    private let root: URL
    private var model: (any BoostModel)?
    /// Bumped by every load and unload, so a load that finishes after a later request is dropped.
    private var generation = 0
    /// The latest `prepareBoosting` value, set synchronously in message order; `reconcile()` reads it on the actor.
    private nonisolated let wanted = Mutex(false)

    public init(
        backend: any BoostBackend = CtcBoostBackend(), spec: ModelSpec = HaloCore.ModelRegistry.parakeetCtc110m,
        root: URL = ModelStoreLocation.defaultRoot()
    ) {
        self.backend = backend
        self.spec = spec
        self.root = root
    }

    /// Records `enabled` at once and reconciles in a task. Requests can reach the actor out of order, but the last
    /// one to run reads the latest value, so the final state always follows the last request.
    @discardableResult
    public nonisolated func request(enabled: Bool) -> Task<Void, Never> {
        wanted.withLock { $0 = enabled }
        return Task(priority: .utility) { await self.reconcile() }
    }

    /// Loads when wanted and not loading or ready (a failed or missing model is tried again); unloads when not
    /// wanted.
    private func reconcile() async {
        guard wanted.withLock({ $0 }) else {
            if model != nil || state != .notInstalled { HaloLog.speech.notice("boost model unloaded") }
            generation += 1
            model = nil
            state = .notInstalled
            return
        }
        switch state {
        case .loading, .ready: return
        case .notInstalled, .failed: break
        }
        generation += 1
        let mine = generation
        state = .loading
        let start = ContinuousClock.now
        let (next, loaded) = await Self.load(spec: spec, root: root, backend: backend)
        guard generation == mine else { return }
        model = loaded
        state = next
        let name =
            switch next {
            case .notInstalled: "notInstalled"
            case .loading: "loading"
            case .ready: "ready"
            case .failed: "failed"
            }
        let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
        HaloLog.speech.notice("boost model state=\(name, privacy: .public) ms=\(ms, privacy: .public)")
        if case .failed(let description) = next {
            HaloLog.speech.notice("boost model failure=\(description, privacy: .private)")
        }
    }

    /// No install directory gives `notInstalled`; a verification or load failure gives `failed`.
    private static func load(
        spec: ModelSpec, root: URL, backend: any BoostBackend
    ) async -> (SpeechEngineState, (any BoostModel)?) {
        let directory = ModelStoreLocation.installDirectory(for: spec, root: root)
        guard FileManager.default.fileExists(atPath: directory.path) else { return (.notInstalled, nil) }
        do {
            try await ParakeetBackend.onLoadQueue { try ModelVerifier.verify(spec, in: directory) }
        } catch {
            return (.failed(description: "verification failed: \(error)"), nil)
        }
        do {
            return (.ready, try await backend.load(from: directory))
        } catch {
            return (.failed(description: "load failed: \(error)"), nil)
        }
    }

    /// Builds one dictation's boost session, or nil when the model is not ready, no term tokenizes or the build
    /// fails; logs `boost ready` or `boost skipped reason=notReady` (counts only, D18).
    public func makeSession(terms: [BoostTerm]) async -> (any BoostSession)? {
        guard case .ready = state, let model else {
            HaloLog.speech.notice("\(PersonalizationLogLine.boostSkipped(.notReady), privacy: .public)")
            return nil
        }
        let start = ContinuousClock.now
        let session = try? await model.makeSession(terms: terms, thresholds: CtcBoostBackend.thresholds)
        guard let session else {
            HaloLog.speech.notice("\(PersonalizationLogLine.boostSkipped(.notReady), privacy: .public)")
            return nil
        }
        let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
        HaloLog.speech.notice(
            "\(PersonalizationLogLine.boostReady(terms: session.termCount, milliseconds: ms), privacy: .public)")
        return session
    }
}

/// One open session's boost session while it is built (add-personalization D6): `setVocabulary` starts the build,
/// promotion reads it without waiting, and a batch finish waits for it until its deadline.
public final class PendingBoost: Sendable {
    public enum Readiness: Sendable {
        case notRequested
        case building
        /// Built; nil when the model was not ready or the build gave nothing (already logged).
        case ready((any BoostSession)?)
    }

    private struct State {
        var readiness: Readiness = .notRequested
        var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
        var nextWaiter = 0
    }

    private let state = Mutex(State())

    public init() {}

    public var readiness: Readiness { state.withLock { $0.readiness } }

    /// Starts `build` unless a build was already requested; returns false then (the first vocabulary wins).
    @discardableResult
    public func start(_ build: @escaping @Sendable () async -> (any BoostSession)?) -> Bool {
        let started = state.withLock { state in
            guard case .notRequested = state.readiness else { return false }
            state.readiness = .building
            return true
        }
        guard started else { return false }
        Task(priority: .userInitiated) { self.finish(await build()) }
        return true
    }

    /// The readiness once the build is done or `deadline` has returned, whichever is first; `building` means late.
    public func wait(deadline: @escaping BoostDeadline) async -> Readiness {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let id = state.withLock { state -> Int? in
                guard case .building = state.readiness else { return nil }
                let id = state.nextWaiter
                state.nextWaiter += 1
                state.waiters[id] = continuation
                return id
            }
            guard let id else {
                continuation.resume()
                return
            }
            Task(priority: .userInitiated) {
                await deadline()
                self.state.withLock { $0.waiters.removeValue(forKey: id) }?.resume()
            }
        }
        return readiness
    }

    private func finish(_ session: (any BoostSession)?) {
        let waiters = state.withLock { state in
            state.readiness = .ready(session)
            defer { state.waiters = [:] }
            return state.waiters
        }
        for waiter in waiters.values { waiter.resume() }
    }
}
