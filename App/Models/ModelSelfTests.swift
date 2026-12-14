import Foundation
import HaloCore
import HaloModels
import HaloPlatform
import Observation
import os

/// Where one model's self-test stands, as the ledger, Try it and Settings read it (add-model-self-test D1).
enum ModelCheckPhase: Equatable, Sendable {
    /// Waiting for its turn: the engine is not loading for it yet, or another sample run goes first.
    case queued
    /// Its own work runs: the service loads this model, or its sample run started, at `since`.
    case checking(since: Date)
    /// A nil time means the model loaded but no sample could be made (D2 step 4); the engine is nil for S1-mini.
    case passed(milliseconds: Int?, engine: SpeechEngineID?)
    case failed(ModelSelfTestFailure)

    init(_ outcome: ModelSelfTestRecord.Outcome) {
        switch outcome {
        case .passed(let milliseconds, let engine): self = .passed(milliseconds: milliseconds, engine: engine)
        case .failed(let failure): self = .failed(failure)
        }
    }

    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    var isPassed: Bool {
        if case .passed = self { return true }
        return false
    }
}

/// The way around a failed speech model (add-model-self-test D8, D9), for its ledger row and Settings row.
enum CheckRoute: Equatable, Sendable {
    case none
    /// The user chose this engine in Settings, so dictation still uses it.
    case pinned
    /// Dictation routes around it to `engine`, whose check passed in `seconds` (nil when nothing was measured, or for
    /// an Apple Speech that serves another language unchecked).
    case routed(engine: SpeechEngineID, seconds: Double?)
    /// The fallback's check runs since `since`; nil while it waits for its turn.
    case fallbackChecking(engine: SpeechEngineID, since: Date?)
    /// The fallback button: "Use Parakeet v2" or "Use Apple Speech".
    case offer(SpeechEngineID)
    /// The next engine in routing order failed its check too.
    case alsoFailed(SpeechEngineID)
}

/// The store's readiness and install completions as `ResourceCoordinator` publishes them; tests pass a fake.
@MainActor protocol SelfTestInstalls: AnyObject {
    var readiness: [ModelSpec.ID: ModelReadiness] { get }
    var installCompletions: [ModelSpec.ID: Int] { get }
}

extension ResourceCoordinator: SelfTestInstalls {}

/// The speech service as a check uses it (D2, D4, D5): `finish` ends a `.selfTest` session, and `cleanup` is the
/// client's call itself, never the app's gated `DictationCleaner` (D10), so Check Again can reach the model.
struct SelfTestService: Sendable {
    var prepare: @Sendable () async throws -> SpeechServiceStatus
    var status: @Sendable () async throws -> SpeechServiceStatus
    var begin: @Sendable (SpeechSessionRequest) async throws -> SpeechEngineID
    var append: @Sendable (UUID, [Float]) async -> Void
    var finish: @Sendable (UUID) async throws -> Transcript
    var cancel: @Sendable (UUID) async -> Void
    var cleanup: @Sendable (CleanupModelRequest) async throws -> CleanupModelReply

    static func live(_ client: SpeechServiceClient) -> SelfTestService {
        SelfTestService(
            prepare: { try await client.prepare() },
            status: { try await client.status() },
            begin: { try await client.beginSession($0) },
            append: { await client.appendAudio(sessionID: $0, samples: $1) },
            finish: { try await client.finishSession(sessionID: $0, kind: .selfTest) },
            cancel: { await client.cancelSession(sessionID: $0) },
            cleanup: { try await client.cleanup($0) })
    }
}

/// Proves each installed model runs on this Mac (add-model-self-test D1, D2, D4, D6, D7, D9, D10): after an install
/// completes, at launch for a model with no result or a stale stamp, and on Check Again or a fallback, it waits for
/// the engine with one shared status poll, waits for quiet, runs the fixed sample through the model one model at a
/// time, and publishes and stores the result. Logs carry codes and milliseconds only (D12).
@MainActor @Observable final class ModelSelfTests {
    /// The latest check of each model, keyed by model id (and `apple-speech-en` for the Apple Speech fallback).
    private(set) var checks: [String: ModelCheckPhase] = [:]
    /// The speech service's latest status from a `prepare()` or the poll; nil until one answers.
    private(set) var speechStatus: SpeechServiceStatus? {
        didSet { if let speechStatus { onStatus(speechStatus) } }
    }
    /// Called with every status the checks read, so the notch and the menu know when an engine is ready.
    @ObservationIgnored var onStatus: @MainActor (SpeechServiceStatus) -> Void = { _ in }
    /// How long each model's latest engine wait took, in milliseconds (the `selfTest load` figure; the probe, D13).
    @ObservationIgnored private(set) var loadMilliseconds: [String: Int] = [:]

    /// False only while S1-mini's latest check ended in a lasting failure; the app's `DictationCleaner` reads it (D10).
    nonisolated let cleanupModelAllowed: @Sendable () -> Bool
    /// Called with a model's id when its check ends in a failure that says something lasting about the model, so the
    /// app can show one in-app notice (D11). A lost connection or a load that outlasted the wait does not call it.
    @ObservationIgnored var onFailure: @MainActor (String) -> Void = { _ in }

    enum Reason: String {
        case install, missing, stale, retry, fallback
    }

    private enum Subject {
        case speech(SpeechEngineID)
        case cleanup
    }

    /// A check waiting for its engine to load (D2 step 2).
    private struct LoadWait {
        var token = UUID()
        var prepared = false
        var elapsed: () -> Duration
    }

    /// The one sample run in flight (D6). `dropped` is set when the gate is held during it; `removed` when the model
    /// was removed.
    private struct Run {
        let token = UUID()
        let id: String
        var sessionID: UUID?
        var appending = false
        var dropped = false
        var removed = false
    }

    private enum RunEnd {
        /// `persist` is false for a result that says nothing lasting about the model (D6): a lost connection, a load
        /// that outlasted the wait, or a speech pass with no sample. It shows now and the next launch checks again.
        case finished(ModelSelfTestRecord.Outcome, detail: String? = nil, persist: Bool = true)
        case requeue
        /// S1-mini answered after its deadline, or the speech sample timed out or came back empty, on a busy Mac: no
        /// result yet; it runs again after a growing wait.
        case slow
        case gone
    }

    private enum FinishResult: Sendable {
        case transcript(Transcript)
        case failed(ModelSelfTestFailure)
    }

    /// The service's load order (`SpeechEngine.startLoads`), then the Apple Speech fallback.
    private static let order = [
        ModelRegistry.parakeetUltra.id, ModelRegistry.parakeetV2.id, ModelRegistry.s1MiniQ4KM.id,
        ModelSelfTestStore.appleSpeechID,
    ]
    /// English routing order (`SpeechServiceStatus.engine(for:)`).
    private static let speechOrder: [SpeechEngineID] = [.ultra, .parakeetV2, .appleSpeech]
    /// Further tries after a sample that timed out or came back empty, before the check passes without a time (D2).
    private static let sampleRetries = 2

    @ObservationIgnored private let installs: any SelfTestInstalls
    @ObservationIgnored private let service: SelfTestService
    @ObservationIgnored private let store: ModelSelfTestStore
    @ObservationIgnored private let quiet: QuietGate
    @ObservationIgnored private var tryIt: QuietGate
    @ObservationIgnored private let speechPin: @MainActor () -> SpeechEngineID?
    /// The dictation language, which Try it shares; the routes answer for it (D9).
    @ObservationIgnored private let language: @MainActor () -> DictationLanguage
    @ObservationIgnored private let makeSample: @MainActor () async throws -> [Float]
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private let loadTimeout: Duration
    @ObservationIgnored private let finishCeiling: Duration
    @ObservationIgnored private let slowRetryDelay: Duration
    @ObservationIgnored private let allowed: OSAllocatedUnfairLock<Bool>

    @ObservationIgnored private var started = false
    @ObservationIgnored private var loading: [String: LoadWait] = [:]
    /// Parakeet models whose engine wait is the Core ML recompile after a macOS update (D16).
    @ObservationIgnored private var recompiling: Set<String> = []
    @ObservationIgnored private var runnable: Set<String> = []
    @ObservationIgnored private var running: Run?
    /// The fallback the user chose runs before anything else (D9); observed, so the ledger's fallback row follows.
    private var priority: String?
    @ObservationIgnored private var seenInstalls: [String: Int] = [:]
    @ObservationIgnored private var deferredLogged: Set<String> = []
    @ObservationIgnored private var poll: Task<Void, Never>?
    @ObservationIgnored private var quietListener: Task<Void, Never>?
    @ObservationIgnored private var tryItListener: Task<Void, Never>?
    /// S1-mini's waits after an answer that missed its deadline (a busy Mac), and how many it has had.
    @ObservationIgnored private var slowWaits: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var slowAttempts: [String: Int] = [:]

    /// `cleanupGate` holds the S1-mini gate (D10); the app makes it before the dictation wiring, whose cleaner reads
    /// it, and passes it here.
    init(
        installs: any SelfTestInstalls,
        service: SelfTestService,
        store: ModelSelfTestStore,
        quiet: QuietGate,
        tryIt: QuietGate = .alwaysOpen(),
        speechPin: @escaping @MainActor () -> SpeechEngineID?,
        language: @escaping @MainActor () -> DictationLanguage,
        makeSample: @escaping @MainActor () async throws -> [Float] = { try await SelfTestSpeechSample.make() },
        clock: any Clock<Duration> = ContinuousClock(),
        now: @escaping @MainActor () -> Date = Date.init,
        pollInterval: Duration = .seconds(1),
        loadTimeout: Duration = .seconds(180),
        finishCeiling: Duration = .seconds(30),
        slowRetryDelay: Duration = .seconds(5),
        cleanupGate: OSAllocatedUnfairLock<Bool> = OSAllocatedUnfairLock(initialState: true)
    ) {
        self.installs = installs
        self.service = service
        self.store = store
        self.quiet = quiet
        self.tryIt = tryIt
        self.speechPin = speechPin
        self.language = language
        self.makeSample = makeSample
        self.clock = clock
        self.now = now
        self.pollInterval = pollInterval
        self.loadTimeout = loadTimeout
        self.finishCeiling = finishCeiling
        self.slowRetryDelay = slowRetryDelay
        allowed = cleanupGate
        cleanupModelAllowed = { cleanupGate.withLock { $0 } }
    }

    isolated deinit {
        for task in [poll, quietListener, tryItListener] + Array(slowWaits.values) { task?.cancel() }
    }

    // MARK: Commands

    /// Starts watching the store, after the coordinator's first `refresh()`: a model with a matching record
    /// publishes it, one with no record or a stale one is checked (D6).
    func start() {
        guard !started else { return }
        started = true
        quietListener = listen(to: quiet.heldChanges)
        tryItListener = listen(to: tryIt.heldChanges)
        watchInstalls()
        if store.records[ModelSelfTestStore.appleSpeechID] != nil { startFromRecord(ModelSelfTestStore.appleSpeechID) }
    }

    /// Try it's busy gate (listening, hands-free or transcribing), bound once onboarding creates Try it.
    func bindTryIt(_ gate: QuietGate) {
        tryIt = gate
        tryItListener?.cancel()
        tryItListener = started ? listen(to: gate.heldChanges) : nil
        pump()
    }

    /// Check Again on the ledger, in Settings or on Try it. Its `prepare()` restarts a failed load once.
    func checkAgain(_ id: String) {
        guard started, Self.subject(for: id) != nil, !isPending(id) else { return }
        if id != ModelSelfTestStore.appleSpeechID {
            guard case .ready? = installs.readiness[id] else { return }
        }
        enqueue(id, reason: .retry)
    }

    /// One status read, for Try it's languages and engines (D1); it starts no load. The poll also publishes it.
    func refreshStatus() {
        Task { [weak self] in await self?.readStatus() }
    }

    /// One status read that publishes the answer; onboarding awaits it while Try it waits for an engine to load.
    func readStatus() async {
        guard let answer = try? await service.status() else { return }
        speechStatus = answer
    }

    /// The fallback button for a failed speech model: checks the offered engine first (D9).
    func useFallback(for id: String) {
        guard let engine = fallback(for: id) else { return }
        let target = Self.modelID(for: engine)
        priority = target
        if !isPending(target) { enqueue(target, reason: .fallback) }
        pump()
    }

    /// Whether the engine dictation uses once it is ready is being prepared again after a macOS update, so a
    /// dictation now goes through another engine and may take longer (D16, magic audit T23). Read on demand by the
    /// bar and the island while a dictation is Writing.
    func gettingReadyAfterUpdate(pin: SpeechEngineID?) -> Bool {
        // With no pin or route-around, dictation's usual engine is Parakeet Ultra when it is installed, else v2.
        let usual: SpeechEngineID =
            if case .ready? = installs.readiness[ModelRegistry.parakeetUltra.id] { .ultra } else { .parakeetV2 }
        let id = Self.modelID(for: preferredEngine(pin: pin) ?? usual)
        return recompiling.contains(id) && loading[id] != nil
    }

    // MARK: Routing (D9)

    /// The engine dictation and Try it pass as preferred: the pin when the user chose one; else the engine
    /// Automatic routes around a failed check to; else nil. Parakeet v2 takes only English, so in another language a
    /// pin on it counts as Automatic, as in the service's routing table.
    func preferredEngine(pin: SpeechEngineID?) -> SpeechEngineID? {
        if let pin, pin != .parakeetV2 || language() == .en { return pin }
        return routeAround?.engine
    }

    /// Automatic's way around a failed check: the first engine that failed, up to the one the routing table uses for
    /// English now, and the first later engine whose check passed. The table already skips an engine whose load
    /// failed or still runs, so the failure is read from the checks, not from the table's answer alone. The checks
    /// speak English; another language has its own route.
    var routeAround: (failed: SpeechEngineID, engine: SpeechEngineID)? {
        let language = language()
        guard language == .en else { return routeAround(in: language) }
        let order = Self.speechOrder
        guard let used = order.firstIndex(of: speechStatus?.engine(for: .en) ?? .ultra),
            let failed = order[...used].firstIndex(where: { checks[Self.modelID(for: $0)]?.isFailed == true }),
            let engine = order[(failed + 1)...].first(where: { checks[Self.modelID(for: $0)]?.isPassed == true })
        else { return nil }
        return (order[failed], engine)
    }

    /// Outside English only Apple Speech comes after Parakeet Ultra, and no check covers it there, so it serves
    /// unchecked when it has the language and did not fail its English check. After a failure that says nothing lasting
    /// (a slow load, a lost connection), only while the routing table itself skips Ultra.
    private func routeAround(in language: DictationLanguage) -> (failed: SpeechEngineID, engine: SpeechEngineID)? {
        guard language.isUltraLanguage, let status = speechStatus, status.appleLanguages.contains(language),
            case .failed(let failure)? = checks[Self.modelID(for: .ultra)],
            checks[ModelSelfTestStore.appleSpeechID]?.isFailed != true,
            failure.isLasting || status.engine(for: language) != .ultra
        else { return nil }
        return (.ultra, .appleSpeech)
    }

    /// The fallback engine offered for a failed speech model when no later engine passed: Parakeet v2 when it is
    /// installed and its check has not finished, else Apple Speech when its English is installed and has not failed.
    /// Only for English, which is all those checks can prove; another language needs no button (`routeAround`).
    func fallback(for id: String) -> SpeechEngineID? {
        guard language() == .en, checks[id]?.isFailed == true, case .speech(let failed)? = Self.subject(for: id),
            let index = Self.speechOrder.firstIndex(of: failed)
        else { return nil }
        let later = Self.speechOrder[(index + 1)...]
        if later.contains(where: { checks[Self.modelID(for: $0)]?.isPassed == true }) { return nil }
        let v2 = ModelRegistry.parakeetV2.id
        if later.contains(.parakeetV2), case .ready? = installs.readiness[v2] {
            switch checks[v2] {
            case nil, .queued?, .checking?: return .parakeetV2
            default: break
            }
        }
        if later.contains(.appleSpeech), speechStatus?.appleLanguages.contains(.en) == true,
            checks[ModelSelfTestStore.appleSpeechID]?.isFailed != true
        {
            return .appleSpeech
        }
        return nil
    }

    /// What a failed speech model's row says about the way around it (D8, D9); `.none` for a model that did not
    /// fail its check, and for S1-mini.
    func route(for id: String, pin: SpeechEngineID?) -> CheckRoute {
        guard checks[id]?.isFailed == true, case .speech(let failed)? = Self.subject(for: id),
            let index = Self.speechOrder.firstIndex(of: failed)
        else { return .none }
        if pin == failed { return .pinned }
        if pin == nil, let routed = preferredEngine(pin: nil), routed != failed {
            var seconds: Double?
            if case .passed(let milliseconds?, _)? = checks[Self.modelID(for: routed)] {
                seconds = Double(milliseconds) / 1000
            }
            return .routed(engine: routed, seconds: seconds)
        }
        if let engine = fallback(for: id) {
            let target = Self.modelID(for: engine)
            switch checks[target] {
            case .checking(let since)?: return .fallbackChecking(engine: engine, since: since)
            case .queued? where priority == target || engine == .appleSpeech:
                return .fallbackChecking(engine: engine, since: nil)
            default: return .offer(engine)
            }
        }
        if let other = Self.speechOrder[(index + 1)...].first(where: { checks[Self.modelID(for: $0)]?.isFailed == true }
        ) {
            return .alsoFailed(other)
        }
        return .none
    }

    // MARK: Triggers (D6)

    private func watchInstalls() {
        installsChanged()
        withObservationTracking {
            _ = installs.readiness
            _ = installs.installCompletions
        } onChange: { [weak self] in
            Task { @MainActor in self?.watchInstalls() }
        }
    }

    /// Only models with a check (Parakeet Ultra, Parakeet TDT v2 and S1-mini) are tracked; another registry model, such
    /// as the word-boosting model, gets no check, no `prepare()` and no record.
    private func installsChanged() {
        for spec in ModelRegistry.all where Self.subject(for: spec.id) != nil {
            let id = spec.id
            switch installs.readiness[id] {
            case .ready?:
                let completions = installs.installCompletions[id] ?? 0
                if completions > seenInstalls[id, default: 0] {
                    seenInstalls[id] = completions
                    forget(id, deleteRecord: true)
                    enqueue(id, reason: .install)
                } else if checks[id] == nil {
                    startFromRecord(id)
                }
            case .missing?, nil:
                forget(id, deleteRecord: true)
            case .failed?:
                forget(id, deleteRecord: false)
            case .downloading?, .verifying?, .queued?, .paused?:
                break
            }
        }
    }

    /// Publishes a matching record without any work, else checks the model once.
    private func startFromRecord(_ id: String) {
        guard !isPending(id) else { return }
        let record = store.records[id]
        let current = store.currentStamp(for: id)
        if let record, record.stamp == current {
            setPhase(ModelCheckPhase(record.outcome), for: id)
        } else {
            enqueue(id, reason: record == nil ? .missing : .stale)
            // A new OS build invalidates the Core ML cache, so this engine wait is a recompile (D16).
            if let record, record.stamp.osBuild != current.osBuild, case .speech(let engine)? = Self.subject(for: id),
                engine != .appleSpeech
            {
                recompiling.insert(id)
            }
        }
    }

    /// The model was removed (or its files failed): its check stops and, for a removal, its record goes.
    private func forget(_ id: String, deleteRecord: Bool) {
        if var run = running, run.id == id, !run.removed {
            if run.appending, let sessionID = run.sessionID { sendCancel(sessionID) }
            run.removed = true
            running = run
        }
        loading[id] = nil
        recompiling.remove(id)
        runnable.remove(id)
        slowWaits.removeValue(forKey: id)?.cancel()
        slowAttempts[id] = nil
        if priority == id { priority = nil }
        if checks[id] != nil { setPhase(nil, for: id) }
        if deleteRecord { store.remove(id) }
    }

    /// Some model waits for its check or is in it, so only the checks may ask the service to load (D2 step 2).
    var isChecking: Bool {
        checks.values.contains { phase in
            switch phase {
            case .queued, .checking: true
            case .passed, .failed: false
            }
        }
    }

    private func isPending(_ id: String) -> Bool {
        loading[id] != nil || runnable.contains(id) || slowWaits[id] != nil
            || (running?.id == id && running?.removed == false)
    }

    // MARK: Waiting for the engine (D2 step 2)

    private func enqueue(_ id: String, reason: Reason) {
        guard Self.subject(for: id) != nil, !isPending(id) else { return }
        recompiling.remove(id)
        log("start model=\(id) reason=\(reason.rawValue)")
        setPhase(.queued, for: id)
        let wait = LoadWait(elapsed: clock.stopwatch())
        loading[id] = wait
        let prepare = service.prepare
        Task { [weak self] in
            let status = try? await prepare()
            self?.prepared(id, token: wait.token, status: status)
        }
    }

    /// One `prepare()` per check starts any load not yet started and restarts a failed one; only then does the
    /// status poll read this check's engine, so a failed load from before Check Again is never read.
    private func prepared(_ id: String, token: UUID, status: SpeechServiceStatus?) {
        guard var wait = loading[id], wait.token == token else { return }
        guard let status else {
            loading[id] = nil
            finish(id, .failed(.connection), persist: false)
            return
        }
        speechStatus = status
        wait.prepared = true
        loading[id] = wait
        guard poll == nil else { return }
        poll = Task { [weak self, clock, pollInterval] in
            while !Task.isCancelled {
                guard await self?.pollOnce() == true else { return }
                try? await clock.sleep(for: pollInterval)
            }
        }
    }

    /// One status read for every check waiting on its engine; returns whether any is still waiting.
    private func pollOnce() async -> Bool {
        let status = try? await service.status()
        guard !Task.isCancelled else { return false }
        if let status { speechStatus = status }
        for (id, wait) in loading where wait.prepared {
            let state = status.map { Self.engineState(id, in: $0) }
            let ms = Self.milliseconds(wait.elapsed())
            switch state {
            case .ready?:
                log("load model=\(id) ms=\(ms) state=ready")
                loadMilliseconds[id] = ms
                loading[id] = nil
                runnable.insert(id)
            case .failed?:
                log("load model=\(id) ms=\(ms) state=failed")
                loadMilliseconds[id] = ms
                loading[id] = nil
                finish(id, .failed(.loadFailed))
            default:
                if wait.elapsed() >= loadTimeout {
                    log("load model=\(id) ms=\(ms) state=timeout")
                    loading[id] = nil
                    finish(id, .failed(.loadTimedOut), persist: false)
                } else if checks[id] == .queued, let status, Self.earlierLoadsDone(id, in: status) {
                    setPhase(.checking(since: now()), for: id)
                }
            }
        }
        pump()
        let waiting = loading.values.contains { $0.prepared }
        if !waiting { poll = nil }
        return waiting
    }

    private static func engineState(_ id: String, in status: SpeechServiceStatus) -> SpeechEngineState {
        switch subject(for: id) {
        case .speech(.appleSpeech)?: status.appleLanguages.contains(.en) ? .ready : .loading
        case .speech(let engine)?: status.engines[engine] ?? .notInstalled
        case .cleanup?: status.cleanup
        case nil: .notInstalled
        }
    }

    /// Whether every model before `id` in the service's load order is ready, failed or not installed, so the
    /// service is loading this model now (D8 `since`).
    private static func earlierLoadsDone(_ id: String, in status: SpeechServiceStatus) -> Bool {
        guard let index = order.firstIndex(of: id), id != ModelSelfTestStore.appleSpeechID else { return true }
        return order[..<index].allSatisfy { engineState($0, in: status) != .loading }
    }

    // MARK: The run queue (D6, D7)

    private func listen(to changes: AsyncStream<Bool>) -> Task<Void, Never> {
        Task { [weak self] in
            for await held in changes {
                self?.gateChanged(held: held)
            }
        }
    }

    /// A held gate cancels an appending session at once (one one-way message) and drops any other result in
    /// flight; a released gate lets the queue run.
    private func gateChanged(held: Bool) {
        guard held else { return pump() }
        guard var run = running, !run.dropped, !run.removed else { return }
        run.dropped = true
        if run.appending, let sessionID = run.sessionID {
            sendCancel(sessionID)
            log("cancelled model=\(run.id) reason=keyDown")
        }
        running = run
    }

    /// Starts the next sample run when none is running and the gates are open: the fallback the user chose, then
    /// the engine dictation routes to, then the service's load order.
    private func pump() {
        guard started, running == nil, let next = nextRunnable() else { return }
        if quiet.isHeld() || tryIt.isHeld() {
            if deferredLogged.insert(next).inserted {
                log("deferred model=\(next) reason=\(quiet.isHeld() ? "dictating" : "tryIt")")
            }
            return
        }
        deferredLogged.remove(next)
        runnable.remove(next)
        let run = Run(id: next)
        running = run
        if case .checking? = checks[next] {} else { setPhase(.checking(since: now()), for: next) }
        Task { [weak self] in
            guard let self else { return }
            let end: RunEnd
            switch Self.subject(for: next) {
            case .speech(let engine)?: end = await runSpeech(next, engine: engine, token: run.token)
            case .cleanup?: end = await runCleanup(next, token: run.token)
            case nil: end = .gone
            }
            ended(next, token: run.token, end)
        }
    }

    private func nextRunnable() -> String? {
        if let priority, runnable.contains(priority) { return priority }
        let engine = speechPin() ?? preferredEngine(pin: nil) ?? speechStatus?.engine(for: .en) ?? .ultra
        if runnable.contains(Self.modelID(for: engine)) { return Self.modelID(for: engine) }
        return Self.order.first { runnable.contains($0) }
    }

    private func ended(_ id: String, token: UUID, _ end: RunEnd) {
        guard running?.token == token else { return }
        let removed = running?.removed == true
        running = nil
        if !removed {
            switch end {
            case .finished(let outcome, let detail, let persist): finish(id, outcome, detail: detail, persist: persist)
            case .requeue: runnable.insert(id)
            case .slow: retryWhenSlow(id)
            case .gone: break
            }
        }
        pump()
    }

    /// Why the run must stop now: the model was removed, or a gate was held at any point since the run started
    /// (or is held now, before its change arrives); nil to go on.
    private func interrupted(_ token: UUID) -> RunEnd? {
        guard let run = running, run.token == token, !run.removed else { return .gone }
        return run.dropped || quiet.isHeld() || tryIt.isHeld() ? .requeue : nil
    }

    // MARK: The speech check (D2)

    private func runSpeech(_ id: String, engine: SpeechEngineID, token: UUID) async -> RunEnd {
        let sample: [Float]
        do {
            sample = try await makeSample()
        } catch {
            if let stop = interrupted(token) { return stop }
            // A busy Mac can stall the synthesizer once, so a timeout or an empty stream gets two more tries; after
            // that, as with no English voice at once, the check cannot judge the model and the engine's ready state
            // is the proof (D2 step 4). A missing sample never fails a good model or leaves Try it waiting.
            let isFinal =
                error as? SelfTestSampleError == .noVoice
                || slowAttempts[id, default: 0] >= Self.sampleRetries
            guard isFinal else { return .slow }
            log("sample=unavailable")
            return .finished(.passed(milliseconds: nil, engine: engine), persist: false)
        }
        if let stop = interrupted(token) { return stop }
        let sessionID = UUID()
        running?.sessionID = sessionID
        running?.appending = true
        let request = SpeechSessionRequest(
            sessionID: sessionID, language: .en, kind: .selfTest, preferredEngine: engine)
        let served: SpeechEngineID
        do {
            served = try await service.begin(request)
        } catch let error as SpeechServiceError {
            if let stop = interrupted(token) { return stop }
            if case .noEngine = error { return .finished(.failed(.noEngine)) }
            return .finished(.failed(.sessionFailed))
        } catch {
            if let stop = interrupted(token) { return stop }
            return .finished(.failed(.connection), persist: false)
        }
        if let stop = interrupted(token) {
            sendCancel(sessionID)
            return stop
        }
        guard served == engine else {
            sendCancel(sessionID)
            return .finished(.failed(.noEngine))
        }
        let chunk = SpeechAudioFormat.sampleRate
        for start in stride(from: 0, to: sample.count, by: chunk) {
            await service.append(sessionID, Array(sample[start..<min(start + chunk, sample.count)]))
            if let stop = interrupted(token) {
                // The gate's change may not have arrived yet; a second cancel of one session is harmless.
                sendCancel(sessionID)
                return stop
            }
        }
        running?.appending = false
        let watch = clock.stopwatch()
        let result = await finishSession(sessionID)
        let ms = Self.milliseconds(watch())
        if let stop = interrupted(token) { return stop }
        switch result {
        case .transcript(let transcript):
            guard ModelSelfTestCheck.transcriptPasses(transcript.text) else {
                return .finished(.failed(.transcriptMismatch))
            }
            return .finished(.passed(milliseconds: ms, engine: engine))
        case .failed(let failure):
            return .finished(.failed(failure), persist: failure != .connection)
        }
    }

    /// `finishSession` with the 30 s ceiling; a ceiling hit or a service error is `sessionFailed`, a thrown
    /// connection error or a session lost with its service `connection`.
    private func finishSession(_ sessionID: UUID) async -> FinishResult {
        let finish = service.finish
        let clock = clock
        let ceiling = finishCeiling
        return await withCheckedContinuation { (continuation: CheckedContinuation<FinishResult, Never>) in
            let once = OSAllocatedUnfairLock<CheckedContinuation<FinishResult, Never>?>(initialState: continuation)
            let timer = Task {
                do { try await clock.sleep(for: ceiling) } catch { return }
                once.withLock { $0.take() }?.resume(returning: .failed(.sessionFailed))
            }
            Task {
                let result: FinishResult
                do {
                    result = .transcript(try await finish(sessionID))
                } catch SpeechServiceError.sessionNotFound {
                    // The service died with the session (QA RES-4), which says nothing lasting about the model.
                    result = .failed(.connection)
                } catch is SpeechServiceError {
                    result = .failed(.sessionFailed)
                } catch {
                    result = .failed(.connection)
                }
                timer.cancel()
                once.withLock { $0.take() }?.resume(returning: result)
            }
        }
    }

    // MARK: The cleanup check (D4)

    /// An untimed warm-up, then the timed run. A missed deadline is a busy Mac, not a broken model: a slow warm-up
    /// still warmed it, and a slow timed run is tried again later (`RunEnd.slow`), so it never closes the cleanup
    /// gate or raises attention. Any other answer that is not the model's decides the check.
    private func runCleanup(_ id: String, token: UUID) async -> RunEnd {
        let warm = await cleanupRequest(deadlineMilliseconds: 2_000)
        if let stop = interrupted(token) { return stop }
        if case .failed(let end) = warm { return end }
        let timed = await cleanupRequest(deadlineMilliseconds: 1_000)
        if let stop = interrupted(token) { return stop }
        switch timed {
        case .answered(let milliseconds): return .finished(.passed(milliseconds: milliseconds, engine: nil))
        case .slow: return .slow
        case .failed(let end): return end
        }
    }

    private enum CleanupAnswer {
        case answered(milliseconds: Int?)
        /// The service's deadline passed before the model answered.
        case slow
        case failed(RunEnd)
    }

    /// One run of the fixed input through `CleanupPipeline` on the model route, with the check's deadline set on
    /// the request before the client call, timed around that call.
    private func cleanupRequest(deadlineMilliseconds: Int) async -> CleanupAnswer {
        let cleanup = service.cleanup
        let clock = clock
        let call = OSAllocatedUnfairLock<(threw: Bool, elapsed: Duration?)>(initialState: (false, nil))
        let outcome = await CleanupPipeline.run(
            transcript: ModelSelfTestSample.cleanupInput, language: .en, route: .model, reason: .none,
            control: CleanupControl(style: .standard, lists: false, email: false), terminal: false
        ) { request in
            var request = request
            request.deadlineMilliseconds = deadlineMilliseconds
            let watch = sendableStopwatch(clock)
            do {
                let reply = try await cleanup(request)
                let elapsed = watch()
                call.withLock { $0.elapsed = elapsed }
                return reply
            } catch {
                call.withLock { $0.threw = true }
                return CleanupModelReply(text: nil, failure: .modelFailed, modelMilliseconds: nil)
            }
        }
        let (threw, elapsed) = call.withLock { $0 }
        if threw { return .failed(.finished(.failed(.connection), persist: false)) }
        if outcome.route == .model { return .answered(milliseconds: elapsed.map(Self.milliseconds)) }
        if outcome.reason == .deadline { return .slow }
        return .failed(.finished(.failed(.cleanupFailed), detail: "reason=\(outcome.reason.rawValue)"))
    }

    /// Queues a check again after 5 s, doubling to at most 5 minutes; Check Again is not needed.
    private func retryWhenSlow(_ id: String) {
        let attempt = slowAttempts[id, default: 0]
        slowAttempts[id] = attempt + 1
        let delay = min(slowRetryDelay * (1 << min(attempt, 6)), .seconds(300))
        log("deferred model=\(id) reason=slow")
        setPhase(.queued, for: id)
        slowWaits[id] = Task { [weak self, clock] in
            try? await clock.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            slowWaits[id] = nil
            runnable.insert(id)
            pump()
        }
    }

    // MARK: Results

    /// Stores the result with the current stamp, or, for a result that says nothing lasting about the model, keeps
    /// it in memory only and removes any stored one, so the next launch checks again (D6).
    private func finish(
        _ id: String, _ outcome: ModelSelfTestRecord.Outcome, detail: String? = nil, persist: Bool = true
    ) {
        slowAttempts[id] = nil
        if persist {
            store.save(ModelSelfTestRecord(modelID: id, stamp: store.currentStamp(for: id), outcome: outcome))
        } else {
            store.remove(id)
        }
        setPhase(ModelCheckPhase(outcome), for: id)
        if priority == id { priority = nil }
        if persist, case .failed = outcome { onFailure(id) }
        let engine: String
        if case .speech(let speech)? = Self.subject(for: id) { engine = speech.rawValue } else { engine = "cleanup" }
        switch outcome {
        case .passed(let milliseconds, _):
            log("result model=\(id) engine=\(engine) ok=1 ms=\(milliseconds.map(String.init) ?? "none")")
        case .failed(let failure):
            log("result model=\(id) engine=\(engine) ok=0 code=\(failure.rawValue)\(detail.map { " " + $0 } ?? "")")
        }
    }

    private func setPhase(_ phase: ModelCheckPhase?, for id: String) {
        checks[id] = phase
        if id == ModelRegistry.s1MiniQ4KM.id {
            // Only a lasting failure closes the gate: after a slow load or a lost connection the model may answer (D10).
            let allows = if case .failed(let failure)? = phase { !failure.isLasting } else { true }
            allowed.withLock { $0 = allows }
        }
    }

    private func sendCancel(_ sessionID: UUID) {
        let cancel = service.cancel
        Task { await cancel(sessionID) }
    }

    /// Every self-test line: codes, ids and milliseconds only, at `.notice` (D12).
    private func log(_ message: String) {
        HaloLog.models.notice("selfTest \(message, privacy: .public)")
    }

    // MARK: Ids

    static func installedCheckIDs(readiness: [ModelSpec.ID: ModelReadiness]) -> [ModelSpec.ID] {
        ModelRegistry.all.map(\.id).filter {
            if Self.subject(for: $0) != nil, case .ready? = readiness[$0] { return true }
            return false
        }
    }

    private static func subject(for id: String) -> Subject? {
        switch id {
        case ModelRegistry.parakeetUltra.id: .speech(.ultra)
        case ModelRegistry.parakeetV2.id: .speech(.parakeetV2)
        case ModelSelfTestStore.appleSpeechID: .speech(.appleSpeech)
        case ModelRegistry.s1MiniQ4KM.id: .cleanup
        default: nil
        }
    }

    static func modelID(for engine: SpeechEngineID) -> String {
        switch engine {
        case .ultra: ModelRegistry.parakeetUltra.id
        case .parakeetV2: ModelRegistry.parakeetV2.id
        case .appleSpeech: ModelSelfTestStore.appleSpeechID
        }
    }

    private static func milliseconds(_ duration: Duration) -> Int {
        Int((duration / .milliseconds(1)).rounded())
    }
}

/// `Clock.stopwatch()` for a nonisolated, `@Sendable` caller (the cleanup check's model closure).
private nonisolated func sendableStopwatch<C: Clock<Duration>>(_ clock: C) -> @Sendable () -> Duration {
    let start = clock.now
    return { start.duration(to: clock.now) }
}
