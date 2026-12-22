import Foundation
import HaloCore

/// Priority class for work on the resident models (synthesis D9, D10).
public enum LLMRequestKind: Sendable {
    /// Command Mode, Ask turns and other owner-waiting work.
    case interactive
    /// Summaries, checks and other background prefill.
    case background
}

/// Owns every model in `HaloLLM.xpc` (add-llm-service D6, D8, D10, D12). One actor holds all MLX state; nothing MLX
/// leaves it.
///
/// One scheduler token: every path that touches a model (generate, activate, unload, the checks, the borrow return
/// and critical pressure) runs while holding it. Model-changing paths get it first, then interactive work, then
/// background work, in arrival order within a class. A background job yields the token at its next step boundary
/// while higher-priority work waits or memory pressure pauses background work, keeps its KV cache and resumes first
/// among background jobs. A path that unloads a model first cancels the jobs bound to it, so no job resumes against
/// a released model; jobs that had not started run on the model loaded when they start.
///
/// Interactive jobs share the token round robin (add-ask D5): at a step boundary a job that has run its quantum
/// (one prefill step or 16 decode steps since it last acquired) yields to another waiting interactive job and
/// requeues at the back of its class, keeping its own KV cache. Each admitted generation reserves its peak until it
/// ends, and admission subtracts the part of other reservations not yet allocated, so concurrent streams never
/// overcommit; an interactive job that waits for memory while another interactive job runs waits without the token.
public actor ModelManager {
    public struct Environment: Sendable {
        public var loader: any ModelLoading
        public var verifier: ServiceVerifier
        public var memory: any MemoryProbe
        public var transaction: any TransactionHook
        public var gate: GPUGate
        public var mlx: MLXMemoryHooks
        public var machine: MachineInfo
        /// The service's own defaults: calibration seeds and `lastExit` (D17).
        public var defaults: ServiceDefaults
        public var now: @Sendable () -> ContinuousClock.Instant
        public var sleep: @Sendable (Duration) async throws -> Void
        public var exit: @Sendable (Int32) -> Void
        public var thermalState: @Sendable () -> ProcessInfo.ThermalState
        var generationDiagnostic: (@Sendable (String) -> Void)? = nil
        #if DEBUG
            /// Gets each generation's tokens and timings as it ends; only `LatencyBench` sets it.
            var generationObserver: (@Sendable (GenerationOutput) -> Void)? = nil
        #endif

        public init(
            loader: any ModelLoading, verifier: ServiceVerifier, memory: any MemoryProbe,
            transaction: any TransactionHook, gate: GPUGate, mlx: MLXMemoryHooks = MLXMemoryHooks(),
            machine: MachineInfo, defaults: ServiceDefaults,
            now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
            sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
            exit: @escaping @Sendable (Int32) -> Void = { Darwin.exit($0) },
            thermalState: @escaping @Sendable () -> ProcessInfo.ThermalState = {
                ProcessInfo.processInfo.thermalState
            }
        ) {
            self.loader = loader
            self.verifier = verifier
            self.memory = memory
            self.transaction = transaction
            self.gate = gate
            self.mlx = mlx
            self.machine = machine
            self.defaults = defaults
            self.now = now
            self.sleep = sleep
            self.exit = exit
            self.thermalState = thermalState
        }
    }

    /// A borrowing second model returns the main slot after this long without a request (D6).
    public static let borrowReturn: Duration = .seconds(300)
    /// A background check that does not fit beside the main model waits for the main slot to idle this long (D12).
    public static let mainIdle: Duration = .seconds(300)
    /// Background work resumes after this long of normal pressure (D10).
    public static let normalResume: Duration = .seconds(10)
    /// The drain before a critical-pressure exit (D10).
    public static let criticalDrain: Duration = .milliseconds(300)
    /// An interactive generation waits this long for memory (D6).
    public static let interactiveMemoryWait: Duration = .seconds(30)
    /// A check waits this long for memory once nothing is loaded. Half of `interactiveMemoryWait`, because a question
    /// can wait for another model's check first and then for its own.
    static let checkMemoryWait: Duration = .seconds(15)
    static let memoryPoll: Duration = .seconds(1)
    /// Decode steps an interactive job runs before it yields to another waiting interactive job (add-ask D5).
    static let decodeQuantum = 16
    /// The longest reply a request may ask for: the catalog models' 262,144-token context.
    static let maxReplyTokens = 262_144
    public static let lastExitKey = "llm.lastExit"
    /// The embedding model unloads after this long without a request.
    public static let embedderIdle: Duration = .seconds(120)
    /// What the last Ask prompts left goes this long, at the latest, after the last Ask request that began to read its
    /// prompt with it ended (speed-up-answers D6). The Privacy Policy names this time: change both together.
    static let reuseIdle: Duration = .seconds(300)
    /// A kept state's bytes beside its attention keys and values: the linear layers' fixed state, rounded up.
    static let keptStateFixedBytes: Int64 = 64 << 20

    private enum Priority: Int, Comparable {
        case background, interactive, control

        static func < (lhs: Priority, rhs: Priority) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    private struct Waiter {
        let id: UUID
        let priority: Priority
        let front: Bool
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct Job {
        let cancel: @Sendable () -> Void
        /// The epoch of the model a started job runs on.
        var epoch: Int?
        /// A streaming generation's event sink (add-ask D4).
        var events: (@Sendable (LLMStreamEvent.Kind) -> Void)?
        /// The progress when the job last acquired the token; its quantum counts from here (add-ask D5).
        var quantumMark = GenerationProgress()
    }

    /// An admitted generation's memory (add-ask D5): its predicted peak, of which `allocated` is already in use.
    private struct Reservation {
        let peak: Int64
        let kvBytesPerToken: Int64
        let interactive: Bool
        var allocated: Int64 = 0
    }

    private struct Loaded {
        let model: any ResidentModel
        let epoch: Int
        let loadMilliseconds: Int
        /// Parameter bytes per second of the load, paused time excluded.
        let loadBytesPerSecond: Double
        var spec: ModelSpec { model.spec }
    }

    private let env: Environment
    private let calibration: Calibration
    /// Why the previous service process ended (D10); read once at start.
    public let lastExit: LLMLastExit

    private var holder: UUID?
    private var waiters: [Waiter] = []
    private var jobs: [UUID: Job] = [:]
    /// Cancels that arrived before their job: the request takes more hops to get here than its cancel does.
    private var earlyCancels: [UUID: ContinuousClock.Instant] = [:]
    /// How long an early cancel waits for its job.
    static let earlyCancelLifetime = Duration.seconds(30)
    private var reservations: [UUID: Reservation] = [:]
    private var backgroundPaused = false
    private var normalTimer: Task<Void, Never>?

    private var selection: ModelSpec?
    private var main: Loaded?
    private var second: Loaded?
    /// The second model borrowed the main slot; the selection returns later.
    private var borrowing = false
    private var borrowTimer: Task<Void, Never>?
    /// A model loaded only for a background check.
    private var checking: Loaded?
    private var loadingID: (id: String, slot: ModelSlot)?
    /// The embedding model, beside the language models and gone soon after its last use (add-context-retrieval D8).
    private var embedder: (spec: ModelSpec, model: any ResidentEmbedder, epoch: Int)?
    private var embedderTimer: Task<Void, Never>?
    /// Embedding jobs ended to give their memory to a language model.
    private var evictedJobs: Set<UUID> = []
    /// What the last Ask prompts left for the next one, for every loaded model (speed-up-answers D3). The owner's text
    /// as numbers: never logged, never written to disk.
    private let reuse = PromptReuse<any RunnerCheckpoint>()
    private var reuseTimer: Task<Void, Never>?
    /// Ask requests that began to read their prompt with `reuse`. Only these may have kept or used a state, so only
    /// these start the five minutes again when they end; one cancelled before its turn does not, and neither does one
    /// whose count of removals is out of date by then (D6).
    private var reuseReaders: Set<UUID> = []
    private var embeddingMsPerToken = StepSizer.targetMilliseconds / Double(StepSizer.maximumTokens)
    private var epochs = 0
    private var lastMainActivity: ContinuousClock.Instant
    private var lastSecondRequest: ContinuousClock.Instant
    private var transactionOpen = false

    public init(environment: Environment) {
        env = environment
        calibration = Calibration(defaults: environment.defaults)
        lastExit = environment.defaults.defaults.string(forKey: Self.lastExitKey).flatMap(LLMLastExit.init) ?? .none
        environment.defaults.defaults.removeObject(forKey: Self.lastExitKey)
        lastMainActivity = environment.now()
        lastSecondRequest = environment.now()
    }

    // MARK: The scheduler token

    /// Runs `job` holding the scheduler token: after in-flight work and after higher-priority queued work.
    public func submit<T: Sendable>(
        _ kind: LLMRequestKind, _ job: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let id = UUID()
        try await acquire(id, kind == .interactive ? .interactive : .background)
        defer { release(id) }
        return try await job()
    }

    private func acquire(_ id: UUID, _ priority: Priority, front: Bool = false) async throws {
        if holder == nil, waiters.isEmpty, priority != .background || !isPaused(id) {
            holder = id
            return
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waiters.append(Waiter(id: id, priority: priority, front: front, continuation: continuation))
                grantNext()
            }
        } onCancel: {
            Task { await self.dropWaiter(id) }
        }
    }

    private func dropWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    /// Releases the token if `id` holds it and grants it to the next waiter.
    private func release(_ id: UUID) {
        guard holder == id else { return }
        holder = nil
        grantNext()
    }

    private func grantNext() {
        guard holder == nil else { return }
        let eligible = waiters.indices.filter { waiters[$0].priority != .background || !isPaused(waiters[$0].id) }
        let next = eligible.min { a, b in
            let x = waiters[a]
            let y = waiters[b]
            if x.priority != y.priority { return x.priority > y.priority }
            if x.front != y.front { return x.front }
            return a < b
        }
        guard let next else { return }
        let waiter = waiters.remove(at: next)
        holder = waiter.id
        waiter.continuation.resume()
    }

    /// Whether a memory warning holds the background job `id`. Never a check that loaded its own model: it gives the
    /// memory back by finishing, and paused it would keep the warning up.
    private func isPaused(_ id: UUID) -> Bool {
        guard backgroundPaused, let checking else { return backgroundPaused }
        return jobs[id]?.epoch != checking.epoch
    }

    /// Called by a running job at each step boundary. A background job yields the token while higher-priority work
    /// waits or background work is paused, then waits for it again ahead of other background work. An interactive
    /// job yields when another interactive job waits and its quantum is used, then waits at the back of its class
    /// (add-ask D5). Either is cancelled if its model was unloaded meanwhile.
    private func yieldIfPreempted(jobID: UUID, background: Bool, progress: GenerationProgress) async throws -> Bool {
        if let reservation = reservations[jobID] {
            reservations[jobID]?.allocated = reservation.kvBytesPerToken * Int64(progress.tokens)
        }
        if background {
            guard isPaused(jobID) || waiters.contains(where: { $0.priority > .background }) else { return false }
            // No step count: each decode step is one token of the owner's notes.
            HaloLog.llm.notice("llm preempted background")
            jobs[jobID]?.events?(.phase(.waitingForTurn))
            release(jobID)
            try await acquire(jobID, .background, front: true)
        } else {
            guard waiters.contains(where: { $0.priority == .interactive }), let mark = jobs[jobID]?.quantumMark,
                progress.prefillSteps > mark.prefillSteps
                    || progress.decodeSteps - mark.decodeSteps >= Self.decodeQuantum
            else { return false }
            jobs[jobID]?.events?(.phase(.waitingForTurn))
            release(jobID)
            try await acquire(jobID, .interactive)
            jobs[jobID]?.quantumMark = progress
        }
        guard let epoch = jobs[jobID]?.epoch, isResident(epoch) else { throw CancellationError() }
        if background { HaloLog.llm.notice("llm resumed") }
        return true
    }

    /// Reserved bytes not yet allocated, of every admitted generation but `id`.
    private func outstandingReservations(excluding id: UUID?) -> Int64 {
        reservations.reduce(0) { sum, entry in
            entry.key == id ? sum : sum + max(0, entry.value.peak - entry.value.allocated)
        }
    }

    /// The sum of admitted generations' peaks; tests check it never exceeds free memory minus the margin.
    var reservedBytes: Int64 { reservations.values.reduce(0) { $0 + $1.peak } }

    /// Jobs waiting for the token; tests wait for a queue to form.
    var waitingJobs: Int { waiters.count }

    /// No Ask prompt left anything for the next one.
    var keepsNothing: Bool { reuse.isEmpty }

    /// Runs `body` as a cancellable job, tracked for `cancel`, unload, pressure and the XPC transaction.
    private func runJob<T: Sendable>(id: UUID, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        let task = Task { try await body() }
        jobs[id] = Job(cancel: { task.cancel() })
        forgetExpiredCancels()
        if earlyCancels.removeValue(forKey: id) != nil { task.cancel() }
        updateTransaction()
        defer {
            jobs[id] = nil
            updateTransaction()
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Runs a model-changing path holding the token at the highest priority, once the guard is open.
    private func control<T: Sendable>(
        _ body: @escaping @Sendable () async throws -> T
    ) async -> Result<T, LLMServiceError> {
        let id = UUID()
        do {
            return .success(try await runJob(id: id) { [self] in try await holdingControl(id, body) })
        } catch let error as LLMServiceError {
            return .failure(error)
        } catch {
            return .failure(.cancelled)
        }
    }

    private func holdingControl<T: Sendable>(_ id: UUID, _ body: @Sendable () async throws -> T) async throws -> T {
        try await acquire(id, .control)
        defer { release(id) }
        await env.gate.waitUntilOpen()
        try Task.checkCancellation()
        return try await body()
    }

    private func cancelJobs(where condition: (Job) -> Bool) {
        for job in jobs.values where condition(job) { job.cancel() }
    }

    private func cancelJobs(boundTo epoch: Int) {
        cancelJobs { $0.epoch == epoch }
    }

    private func isResident(_ epoch: Int) -> Bool {
        embedder?.epoch == epoch || [main, second, checking].contains { $0?.epoch == epoch }
    }

    /// Begins the XPC transaction when a model is resident or a job is queued; ends it when neither remains.
    private func updateTransaction() {
        let active = main != nil || second != nil || checking != nil || embedder != nil || !jobs.isEmpty
        guard active != transactionOpen else { return }
        transactionOpen = active
        if active { env.transaction.begin() } else { env.transaction.end() }
    }

    // MARK: Status and generation

    public func status() async -> LLMServiceStatus {
        var residency: [LLMResidency] = []
        if let main {
            residency.append(
                LLMResidency(modelID: main.spec.id, slot: .main, state: .resident(bytes: main.model.bytes)))
        }
        for loaded in [second, checking].compactMap(\.self) {
            residency.append(
                LLMResidency(modelID: loaded.spec.id, slot: .second, state: .resident(bytes: loaded.model.bytes)))
        }
        if let loadingID {
            residency.append(LLMResidency(modelID: loadingID.id, slot: loadingID.slot, state: .loading(fraction: 0)))
        }
        return LLMServiceStatus(
            memoryBytes: env.memory.memoryBytes, workingSetBytes: env.memory.workingSetBytes,
            freeBytes: env.memory.freeBytes(), residency: residency, guardHeld: await env.gate.isHeld,
            pressure: backgroundPaused ? .warning : .normal, lastExit: lastExit)
    }

    /// Generates one reply. Cancellation (by `cancel`, an unload, critical pressure or the caller) returns finish
    /// `.cancelled`. `events`, when set, gets the phase changes and the text as it is written (add-ask D4). With
    /// tools, only text outside calls is sent, and the result holds the calls (add-agent-tools D2).
    public func generate(
        _ request: LLMRequest, privateDiagnostics: Bool = false,
        events: (@Sendable (LLMStreamEvent.Kind) -> Void)? = nil
    ) async throws -> LLMResult {
        try await generate(
            request, render: { tokenizer in try Self.prompt(request, tokenizer: tokenizer) },
            privateDiagnostics: privateDiagnostics, events: events)
    }

    /// The prompt's tokens: the chat template with its generation prompt. A last assistant message without calls is
    /// the start of the reply, not a finished turn: its text follows the generation prompt, and the model writes on
    /// from there (add-voice-commands, `CommandPrompt.replyStart`).
    static func prompt(_ request: LLMRequest, tokenizer: any ChatTemplateTokenizer) throws -> [Int] {
        var messages = request.messages
        var start = ""
        if messages.count > 1, let last = messages.last, last.role == .assistant, last.calls == nil {
            start = last.content
            messages.removeLast()
        }
        let rendered = try messages.map { message in
            var rendered: [String: any Sendable] = ["role": message.role.rawValue, "content": message.content]
            if let calls = message.calls { rendered["tool_calls"] = try calls.templateValue() }
            return rendered
        }
        let tools = try (request.tools ?? []).map { tool in try tool.templateValue() }
        let tokens = try tokenizer.render(rendered, tools: tools.isEmpty ? nil : tools)
        return start.isEmpty ? tokens : tokens + tokenizer.encode(text: start, addSpecialTokens: false)
    }

    /// Generates one reply to the prompt `render` builds on the model's tokenizer. The gate runner (D15) renders
    /// its own tool schemas and tool turns this way and reads the calls itself.
    func generate(
        _ request: LLMRequest, render: @escaping @Sendable (any ChatTemplateTokenizer) throws -> [Int],
        privateDiagnostics: Bool = false,
        events: (@Sendable (LLMStreamEvent.Kind) -> Void)? = nil
    ) async throws -> LLMResult {
        switch request.role {
        case .embeddings, .cleanup: throw LLMServiceError.unsupportedRole
        case .agent, .rewrite, .notes: break
        }
        if let removals = request.removals, removals > reuse.removals { textRemoved(count: removals) }
        defer {
            // One from before a removal cannot have used or left anything of what is kept now, so it does not hold it.
            if reuseReaders.remove(request.id) != nil, request.removals == reuse.removals { scheduleReuseExpiry() }
        }
        do {
            return try await runJob(id: request.id) { [self] in
                try await generateHoldingToken(
                    request, render: render, privateDiagnostics: privateDiagnostics, events: events)
            }
        } catch is CancellationError {
            return .cancelled(modelID: selection?.id ?? "")
        }
    }

    /// Cancels the job for `requestID`, or the job that registers under it within `earlyCancelLifetime`.
    public func cancel(requestID: UUID) {
        if let job = jobs[requestID] {
            job.cancel()
        } else {
            forgetExpiredCancels()
            earlyCancels[requestID] = env.now()
        }
    }

    private func forgetExpiredCancels() {
        let now = env.now()
        earlyCancels = earlyCancels.filter { now - $0.value < Self.earlyCancelLifetime }
    }

    private func generateHoldingToken(
        _ request: LLMRequest, render: (any ChatTemplateTokenizer) throws -> [Int],
        privateDiagnostics: Bool,
        events: (@Sendable (LLMStreamEvent.Kind) -> Void)?
    ) async throws -> LLMResult {
        let interactive = request.role.isInteractive
        jobs[request.id]?.events = events
        if holder != nil || !waiters.isEmpty { events?(.phase(.waitingForTurn)) }
        try await acquire(request.id, interactive ? .interactive : .background)
        defer {
            reservations[request.id] = nil
            release(request.id)
        }
        if request.role == .agent, request.maxTokens == 0, let id = request.expectedModelID {
            try await loadEarly(id)
            return LLMResult(text: "", finish: .length, stats: LLMStats(modelID: id))
        }
        let loadStart = env.now()
        let willLoad: () -> Void = { events?(.phase(.loading(fraction: 0))) }
        let (target, loaded): (Loaded, Bool)
        if request.role == .agent, let expected = request.expectedModelID {
            (target, loaded) = try await askModel(id: expected, willLoad: willLoad)
        } else {
            if let expected = request.expectedModelID, expected != (main?.spec.id ?? selection?.id) {
                throw LLMServiceError.loadFailed("model changed")
            }
            (target, loaded) = try await model(for: request.role, willLoad: willLoad)
        }
        if let expected = request.expectedModelID, target.spec.id != expected {
            throw LLMServiceError.loadFailed("model changed")
        }
        let loadMilliseconds = loaded ? (env.now() - loadStart).milliseconds : 0
        jobs[request.id]?.epoch = target.epoch
        let format = target.model.toolCallFormat
        if request.tools != nil, format == nil { throw LLMServiceError.toolsUnsupported }
        let prompt = try render(target.model.tokenizer)
        let step = interactive ? Generator.interactiveStepTokens : StepSizer.maximumTokens
        // The client's reply limit is bounded here, so the context sum and its bytes cannot overflow.
        let maxTokens = min(max(request.maxTokens, 0), Self.maxReplyTokens)
        let context = prompt.count + maxTokens
        let kv = target.model.kvBytesPerToken
        var peak =
            kv * Int64(context) + FitEstimator.prefillTransient(stepTokens: step, context: context, kvBytesPerToken: kv)
        var removals = request.role == .agent ? request.removals : nil
        if removals != nil {
            // Two states may be kept. They are a convenience: without room for both, this request runs without.
            let withStates = peak + 2 * (kv * Int64(prompt.count) + Self.keptStateFixedBytes)
            let free = env.memory.freeBytes() - outstandingReservations(excluding: request.id)
            if Admission.admits(freeBytes: free, peakBytes: withStates, memoryBytes: env.memory.memoryBytes) {
                peak = withStates
            } else {
                clearReuse()
                removals = nil
            }
        }
        try await admit(
            peak: peak, interactive: interactive, id: request.id, reservingKVBytesPerToken: kv)
        guard isResident(target.epoch) else { throw CancellationError() }
        // Whatever was cleared while this prompt ran, its own buffers held too; they go when it has ended.
        let clears = reuse.clears
        defer { if reuse.clears != clears || (request.removals ?? .max) < reuse.removals { env.mlx.clearCache() } }

        let parameters = GenerationParameters(
            maxTokens: maxTokens, stopTokens: target.model.stopTokens, role: request.role,
            stepTokens: interactive ? Generator.interactiveStepTokens : nil,
            seedMsPerToken: calibration.seed(for: target.spec)?.prefillMsPerToken ?? Generator.defaultSeedMsPerToken)
        env.mlx.resetPeak()
        let tokenizer = target.model.tokenizer
        let stream = events.map { events in
            var send = events
            if let tools = request.tools, let format {
                let filter = ToolCallFilter(format: format, tools: tools, send: events)
                send = { filter.pass($0) }
            }
            return GenerationStream(decode: { tokenizer.decode(tokenIds: $0, skipSpecialTokens: false) }, send: send)
        }
        if removals != nil, maxTokens > 0 { reuseReaders.insert(request.id) }
        let output = try await generator(jobID: request.id, background: !interactive).run(
            runner: target.model.makeRunner(temperature: request.temperature), prompt: prompt, parameters: parameters,
            stream: stream, reuse: removals.map { (reuse, model: target.epoch, removals: $0) },
            privateDiagnostics: privateDiagnostics)
        #if DEBUG
            env.generationObserver?(output)
        #endif
        if prompt.count > MemoryPolicy.clearCacheAbovePromptTokens { env.mlx.clearCache() }
        noteActivity(on: target)

        let stats = LLMStats(
            modelID: target.spec.id, promptTokens: prompt.count, generatedTokens: output.tokens.count,
            loadMilliseconds: loadMilliseconds,
            timeToFirstTokenMilliseconds: output.timeToFirstTokenMilliseconds,
            prefillTokensPerSecond: output.prefillTokensPerSecond, decodeTokensPerSecond: output.decodeTokensPerSecond,
            peakBytes: env.mlx.peakBytes(), preemptions: output.preemptions, guardWaits: output.guardWaits)
        if !privateDiagnostics {
            let line =
                "llm generate model=\(target.spec.id) role=\(request.role.rawValue) finish=\(output.finish.rawValue) "
                + "promptTokens=\(prompt.count) generatedTokens=\(output.tokens.count) "
                + "ttftMs=\(stats.timeToFirstTokenMilliseconds) preemptions=\(output.preemptions) guardWaits=\(output.guardWaits)"
            env.generationDiagnostic?(line)
            HaloLog.llm.notice("\(line, privacy: .public)")
        }
        if output.finish == .cancelled { throw CancellationError() }
        let text = target.model.tokenizer.decode(tokenIds: output.tokens, skipSpecialTokens: false)
        guard let tools = request.tools, let format else {
            return LLMResult(text: text, finish: output.finish, stats: stats)
        }
        var reader = ToolCallReader(format: format, tools: tools)
        let visible = reader.read(text) + reader.finish()
        return LLMResult(
            text: visible, finish: output.finish, stats: stats, calls: reader.calls.map { LLMToolCall($0) },
            malformedCalls: reader.malformed)
    }

    private func generator(jobID: UUID, background: Bool) -> Generator {
        var generator = Generator(
            gate: env.gate,
            yieldIfPreempted: { [weak self] progress in
                try await self?.yieldIfPreempted(jobID: jobID, background: background, progress: progress) ?? false
            }, now: env.now, thermalState: env.thermalState)
        generator.generationDiagnostic = env.generationDiagnostic
        return generator
    }

    /// An Ask request for no tokens loads its model while the owner types (speed-up-answers D2). It must stay harmless:
    /// it waits for dictation, and it throws rather than wait for memory or unload anything, the search model included.
    /// The question itself may do both. One race is accepted: `load` reads the free memory again, so when another app
    /// took some in between, the search model can still go. Holds the token.
    private func loadEarly(_ id: ModelSpec.ID) async throws {
        if main?.spec.id == id || second?.spec.id == id { return }
        await env.gate.waitUntilOpen()
        try Task.checkCancellation()
        guard second == nil, checking == nil else { throw LLMServiceError.loadFailed("model busy") }
        let chosen = main?.spec ?? selection
        guard let spec = chosen?.id == id ? chosen : ModelRegistry.languageModels.first(where: { $0.id == id }) else {
            throw LLMServiceError.loadFailed("model changed")
        }
        let memoryBytes = env.memory.memoryBytes
        let free = env.memory.freeBytes() - outstandingReservations(excluding: nil)
        let needed = predictedBytes(spec, context: 0)
        let beside =
            chosen == nil || chosen == spec
            || ResidencyPlanner.plan(
                memoryBytes: memoryBytes,
                budgetBytes: LLMBudget.bytes(memoryBytes: memoryBytes, workingSetBytes: env.memory.workingSetBytes),
                mainBytes: main.map { predictedBytes($0.spec, context: FitEstimator.notesContext) } ?? 0,
                secondBytes: predictedBytes(spec, context: FitEstimator.agentContext), freeBytes: free) == .beside
        guard beside, Admission.admits(freeBytes: free, peakBytes: needed, memoryBytes: memoryBytes) else {
            throw LLMServiceError.notEnoughMemory(neededBytes: needed, freeBytes: free)
        }
        _ = try await askModel(id: id, willLoad: {})
    }

    /// Resolve and bind a qualified Ask request while holding the scheduler token, not in a separate RPC.
    private func askModel(id: ModelSpec.ID, willLoad: () -> Void) async throws -> (Loaded, Bool) {
        if second?.spec.id == id { return try await model(for: .agent, willLoad: willLoad) }
        if main == nil, selection == nil,
            let spec = ModelRegistry.languageModels.first(where: { $0.id == id })
        {
            selection = spec
        }
        if id == (main?.spec.id ?? selection?.id) {
            if borrowing, let epoch = second?.epoch, jobs.values.contains(where: { $0.epoch == epoch }) {
                throw LLMServiceError.loadFailed("model busy")
            }
            return try await model(for: .agent, preferSecond: false, willLoad: willLoad)
        }
        guard let spec = ModelRegistry.languageModels.first(where: { $0.id == id }) else {
            throw LLMServiceError.loadFailed("model changed")
        }
        try await evictCheck()
        clearReuse()
        let memoryBytes = env.memory.memoryBytes
        let free = env.memory.freeBytes() + embedderBytes - outstandingReservations(excluding: nil)
        let mainBytes = main.map { predictedBytes($0.spec, context: FitEstimator.notesContext) } ?? 0
        let secondBytes = predictedBytes(spec, context: FitEstimator.agentContext)
        let plan = ResidencyPlanner.plan(
            memoryBytes: memoryBytes,
            budgetBytes: LLMBudget.bytes(memoryBytes: memoryBytes, workingSetBytes: env.memory.workingSetBytes),
            mainBytes: mainBytes, secondBytes: secondBytes, freeBytes: free)
        let borrow = borrowing || (plan == .borrow && main != nil)
        let evicted = [second, borrow ? main : nil].compactMap { $0?.epoch }
        guard !jobs.values.contains(where: { $0.epoch.map(evicted.contains) == true }) else {
            throw LLMServiceError.loadFailed("model busy")
        }
        let needed = predictedBytes(spec, context: 0)
        let available = free + (borrow ? main?.model.bytes ?? 0 : 0)
        guard plan != .refused, Admission.admits(freeBytes: available, peakBytes: needed, memoryBytes: memoryBytes)
        else { throw LLMServiceError.notEnoughMemory(neededBytes: needed, freeBytes: available) }
        willLoad()
        _ = try await loadSecond(spec, borrow: borrow, initiator: .owner)
        guard let second else { throw LLMServiceError.loadFailed("no matching model") }
        return (second, true)
    }

    /// The model a role runs on: `agent` uses a second model when one is active; everything else the main slot,
    /// ending a borrow and loading the selection when needed. Holds the token. True when it loaded; `willLoad` runs
    /// before a load of the selection starts.
    private func model(
        for role: ModelRole, preferSecond: Bool = true, willLoad: () -> Void = {}
    ) async throws -> (Loaded, Bool) {
        if role == .agent, preferSecond, let second {
            lastSecondRequest = env.now()
            return (second, false)
        }
        if borrowing { try await returnMainHoldingToken() }
        if let main { return (main, false) }
        guard let selection else { throw LLMServiceError.loadFailed("no main model") }
        try await evictCheck()
        willLoad()
        try await admit(peak: predictedBytes(selection, context: 0), interactive: true, id: nil)
        await env.gate.waitUntilOpen()
        try Task.checkCancellation()
        let loaded = try await load(selection, slot: .main, initiator: .owner)
        main = loaded
        lastMainActivity = env.now()
        updateTransaction()
        return (loaded, true)
    }

    private func noteActivity(on target: Loaded) {
        if target.epoch == main?.epoch { lastMainActivity = env.now() }
        if target.epoch == second?.epoch { lastSecondRequest = env.now() }
    }

    private func predictedBytes(_ spec: ModelSpec, context: Int) -> Int64 {
        env.loader.predictedBytes(
            spec: spec, directory: ModelStoreLocation.installDirectory(for: spec, root: env.verifier.root),
            context: context)
    }

    /// Waits until free plus inactive memory, less the unallocated part of other generations' reservations, covers
    /// `peak` plus the margin; interactive work gives up after `wait`. Background work (`id` set) waits without the
    /// token, so interactive and control work run meanwhile; so does an interactive generation while another
    /// interactive generation holds a reservation, which keeps writing (add-ask D5). With
    /// `reservingKVBytesPerToken`, an admitted generation reserves `peak` until it ends.
    private func admit(
        peak: Int64, interactive: Bool, id: UUID?, wait: Duration = interactiveMemoryWait,
        reservingKVBytesPerToken kv: Int64? = nil
    ) async throws {
        let deadline = env.now() + wait
        var announced = false
        var evicted = false
        while true {
            let free = env.memory.freeBytes() - outstandingReservations(excluding: id)
            if Admission.admits(freeBytes: free, peakBytes: peak, memoryBytes: env.memory.memoryBytes) {
                if let id, let kv {
                    reservations[id] = Reservation(peak: peak, kvBytesPerToken: kv, interactive: interactive)
                }
                return
            }
            if clearReuse() { continue }
            // Only when it makes room, and once for background work: indexing would load it again at every poll.
            if interactive || !evicted,
                Admission.admits(
                    freeBytes: free + embedderBytes, peakBytes: peak, memoryBytes: env.memory.memoryBytes),
                await evictEmbedder()
            {
                evicted = true
                continue
            }
            if interactive, env.now() >= deadline {
                throw LLMServiceError.notEnoughMemory(neededBytes: peak, freeBytes: free)
            }
            if let id, !announced {
                announced = true
                jobs[id]?.events?(.phase(.waitingForMemory))
            }
            if let id, !interactive {
                try await waitWithoutToken(Self.memoryPoll, id: id)
            } else if let id, reservations.contains(where: { $0.key != id && $0.value.interactive }) {
                try await waitWithoutToken(Self.memoryPoll, id: id, priority: .interactive)
            } else {
                try await env.sleep(Self.memoryPoll)
            }
            try Task.checkCancellation()
        }
    }

    // MARK: What the last Ask prompts left (speed-up-answers D3 to D6)

    /// The app removed text from what Ask may read, for the `count`th time. Drops whatever was read before it, also what
    /// a running request would leave, and gives MLX's buffers back.
    public func textRemoved(count: Int) {
        reuse.removed(count)
        env.mlx.clearCache()
    }

    /// The app's connection ended, so it can no longer say that text was removed. Also a prompt that is being read
    /// keeps nothing when it ends.
    func dropKept() { clearReuse() }

    /// Drops what is kept and frees its memory, and a prompt that is being read keeps nothing when it ends. True when
    /// something was kept.
    @discardableResult
    private func clearReuse() -> Bool {
        let held = !reuse.isEmpty
        reuse.clear()
        if held { env.mlx.clearCache() }
        return held
    }

    private func scheduleReuseExpiry() {
        reuseTimer?.cancel()
        guard !reuse.isEmpty else { return }
        let sleep = env.sleep
        reuseTimer = Task { [weak self] in
            do { try await sleep(Self.reuseIdle) } catch { return }
            await self?.expireReuse()
        }
    }

    /// Five minutes after the last request that began to read its prompt with `reuse` ended (a reply, or a question
    /// stopped or failed while it read), even while a question waits for its turn or for dictation; a prompt being read
    /// then keeps nothing. Such a request that ends sooner starts the time again.
    private func expireReuse() {
        guard !Task.isCancelled else { return }
        clearReuse()
    }

    // MARK: Embedding

    /// Turns texts into vectors. A query goes ahead of background work; passages yield the token between steps of
    /// about 80 ms, and no step starts while dictation holds the gate. Throws `notEnoughMemory` when a language model
    /// needs the memory, and `cancelled` for every other end.
    public func embed(_ request: EmbeddingRequest) async throws -> EmbeddingReply {
        guard Self.isWellFormed(request.spec), request.dimensions > 0,
            (1...EmbeddingRequest.maximumTexts).contains(request.texts.count)
        else { throw LLMServiceError.malformedSpec }
        defer { evictedJobs.remove(request.id) }
        do {
            return try await runJob(id: request.id) { [self] in try await embedHoldingToken(request) }
        } catch is CancellationError {
            guard !evictedJobs.contains(request.id) else {
                throw LLMServiceError.notEnoughMemory(
                    neededBytes: request.spec.totalBytes, freeBytes: env.memory.freeBytes())
            }
            throw LLMServiceError.cancelled
        }
    }

    private func embedHoldingToken(_ request: EmbeddingRequest) async throws -> EmbeddingReply {
        let interactive = request.purpose == .query
        try await acquire(request.id, interactive ? .interactive : .background)
        defer { release(request.id) }
        let target = try await embeddingModel(request.spec, interactive: interactive, id: request.id)
        defer { scheduleEmbedderUnload() }
        jobs[request.id]?.epoch = target.epoch
        let inputs = request.texts.map { target.model.tokens($0, purpose: request.purpose) }
        var sizer = StepSizer(seedMsPerToken: embeddingMsPerToken)
        var vectors: [[Float]] = []
        var progress = GenerationProgress()
        while vectors.count < inputs.count {
            await env.gate.waitUntilOpen()
            try Task.checkCancellation()
            let budget = interactive ? Generator.interactiveStepTokens : sizer.nextTokens()
            var step: [[Int]] = []
            var width = 0
            for input in inputs[vectors.count...] {
                let wider = max(width, input.count)
                guard step.isEmpty || wider * (step.count + 1) <= budget else { break }
                step.append(input)
                width = wider
            }
            let thermal = env.thermalState()
            let start = env.now()
            vectors += try target.model.embed(step, dimensions: request.dimensions)
            let tokens = width * step.count
            sizer.record(
                tokens: tokens, milliseconds: (env.now() - start).seconds * 1_000,
                thermalRose: env.thermalState().rawValue > thermal.rawValue)
            progress.prefillSteps += 1
            progress.prefilledTokens += tokens
            if vectors.count < inputs.count {
                _ = try await yieldIfPreempted(jobID: request.id, background: !interactive, progress: progress)
            }
        }
        embeddingMsPerToken = sizer.millisecondsPerToken
        return EmbeddingReply(vectors: vectors, dimensions: request.dimensions)
    }

    private func embeddingModel(
        _ spec: ModelSpec, interactive: Bool, id: UUID
    ) async throws -> (spec: ModelSpec, model: any ResidentEmbedder, epoch: Int) {
        embedderTimer?.cancel()
        if let embedder, embedder.spec == spec { return embedder }
        embedder = nil
        // A question has word search to fall back on, so it does not wait for memory.
        try await admit(
            peak: predictedBytes(spec, context: 0), interactive: interactive, id: id,
            wait: interactive ? .zero : Self.interactiveMemoryWait)
        // Waiting for memory gives up the token, so another request may have loaded it meanwhile.
        if let embedder, embedder.spec == spec { return embedder }
        await env.gate.waitUntilOpen()
        try Task.checkCancellation()
        let directory = try await env.verifier.verifiedDirectory(for: spec)
        let start = env.now()
        let model: any ResidentEmbedder
        do {
            model = try await env.loader.loadEmbedder(
                spec: spec, directory: directory, initiator: interactive ? .owner : .background, isolation: self)
        } catch let error as LLMServiceError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LLMServiceError.loadFailed(spec.id)
        }
        epochs += 1
        let loaded = (spec: spec, model: model, epoch: epochs)
        embedder = loaded
        updateTransaction()
        HaloLog.llm.notice(
            "llm load model=\(spec.id, privacy: .public) slot=embedding ms=\((self.env.now() - start).milliseconds)")
        return loaded
    }

    private func scheduleEmbedderUnload() {
        embedderTimer?.cancel()
        guard let epoch = embedder?.epoch else { return }
        let sleep = env.sleep
        embedderTimer = Task { [weak self] in
            do { try await sleep(Self.embedderIdle) } catch { return }
            await self?.unloadEmbedder(epoch)
        }
    }

    private func unloadEmbedder(_ epoch: Int) {
        guard embedder?.epoch == epoch, !jobs.values.contains(where: { $0.epoch == epoch }) else { return }
        embedder = nil
        env.mlx.clearCache()
        updateTransaction()
        HaloLog.llm.notice("llm unloaded slot=embedding")
    }

    /// What the embedding model gives back when a language model needs it.
    private var embedderBytes: Int64 { embedder?.spec.totalBytes ?? 0 }

    /// Unloads the embedding model for a language model that does not fit beside it. Holds the token, so each job
    /// using it waits for a turn and ends here, which frees the weights. True when there was one to unload.
    private func evictEmbedder() async -> Bool {
        guard let epoch = embedder?.epoch else { return false }
        evictedJobs.formUnion(jobs.filter { $0.value.epoch == epoch }.keys)
        cancelJobs(boundTo: epoch)
        while jobs.values.contains(where: { $0.epoch == epoch }) { await Task.yield() }
        unloadEmbedder(epoch)
        return true
    }

    // MARK: The switch transaction

    /// Chooses the main model or a second model (D6).
    public func activate(_ request: ActivateRequest) async -> SwitchOutcome {
        let spec = request.spec
        guard Self.isWellFormed(spec) else { return .refused(.malformedSpec) }
        let directory = ModelStoreLocation.installDirectory(for: spec, root: env.verifier.root)
        if let modelType = await env.loader.unsupportedArchitecture(spec: spec, directory: directory) {
            return .refused(.unsupportedArchitecture(modelType))
        }
        if spec != (request.slot == .main ? main : second)?.spec { clearReuse() }
        let free = env.memory.freeBytes() + embedderBytes
        let memoryBytes = env.memory.memoryBytes
        let needed = predictedBytes(spec, context: 0)

        switch request.slot {
        case .main:
            if main?.spec == spec { return .ready(loadMilliseconds: 0, beside: false) }
            // Only an idle service records a selection outside the token: a switch or lazy load in flight has
            // main == nil too, and would leave a different model resident than the one selected.
            if main == nil, !request.loadNow, holder == nil, waiters.isEmpty {
                selection = spec
                HaloLog.llm.notice("llm selected model=\(spec.id, privacy: .public)")
                return .selected
            }
            let freeAfterUnload = free + (main?.model.bytes ?? 0)
            guard Admission.admits(freeBytes: freeAfterUnload, peakBytes: needed, memoryBytes: memoryBytes) else {
                return .queued(neededBytes: needed, freeBytes: freeAfterUnload)
            }
            return outcome(await control { [self] in try await switchMain(to: spec, initiator: request.initiator) })

        case .second:
            if second?.spec == spec { return .ready(loadMilliseconds: 0, beside: !borrowing) }
            let secondBytes = predictedBytes(spec, context: FitEstimator.agentContext)
            let plan = ResidencyPlanner.plan(
                memoryBytes: memoryBytes,
                budgetBytes: LLMBudget.bytes(memoryBytes: memoryBytes, workingSetBytes: env.memory.workingSetBytes),
                mainBytes: main.map { predictedBytes($0.spec, context: FitEstimator.notesContext) } ?? 0,
                secondBytes: secondBytes, freeBytes: free)
            if plan == .refused { return .refused(.notEnoughMemory(neededBytes: secondBytes, freeBytes: free)) }
            let borrow = plan == .borrow && main != nil
            let available = free + (borrow ? main?.model.bytes ?? 0 : 0)
            guard Admission.admits(freeBytes: available, peakBytes: needed, memoryBytes: memoryBytes) else {
                return .queued(neededBytes: needed, freeBytes: available)
            }
            let result = await control { [self] in
                try await loadSecond(spec, borrow: borrow, initiator: request.initiator)
            }
            if case .success(let milliseconds) = result {
                return .ready(loadMilliseconds: milliseconds, beside: !borrow)
            }
            return outcome(result)
        }
    }

    private func outcome(_ result: Result<Int, LLMServiceError>) -> SwitchOutcome {
        switch result {
        case .success(let milliseconds): .ready(loadMilliseconds: milliseconds, beside: false)
        // The memory went while the switch waited for its turn; nothing was unloaded for it.
        case .failure(.notEnoughMemory(let needed, let free)): .queued(neededBytes: needed, freeBytes: free)
        case .failure(let error): .refused(error)
        }
    }

    private func requireMemory(_ needed: Int64, free: Int64) throws {
        guard Admission.admits(freeBytes: free, peakBytes: needed, memoryBytes: env.memory.memoryBytes) else {
            throw LLMServiceError.notEnoughMemory(neededBytes: needed, freeBytes: free)
        }
    }

    /// Steps 6 to 8 of the switch, holding the token: stamp-check and unload the previous main model, load the new
    /// one, and on a failure load the previous one again. `activate` tested the memory before its turn, when a check
    /// may still have been reading its weights, so it is tested again first.
    private func switchMain(to spec: ModelSpec, initiator: LoadInitiator) async throws -> Int {
        try await evictCheck()
        clearReuse()
        try requireMemory(
            predictedBytes(spec, context: 0),
            free: env.memory.freeBytes() + embedderBytes + (main?.model.bytes ?? 0))
        let previous = main
        var previousVerified = false
        if let previous {
            cancelJobs(boundTo: previous.epoch)
            previousVerified = (try? await env.verifier.verifiedDirectory(for: previous.spec)) != nil
            main = nil
            env.mlx.clearCache()
        }
        do {
            let loaded = try await load(spec, slot: .main, initiator: initiator)
            main = loaded
            selection = spec
            lastMainActivity = env.now()
            updateTransaction()
            return loaded.loadMilliseconds
        } catch {
            if let previous, previousVerified {
                main = try? await load(previous.spec, slot: .main, initiator: initiator)
            }
            updateTransaction()
            HaloLog.llm.notice("llm switch refused model=\(spec.id, privacy: .public)")
            throw error
        }
    }

    /// Loads the second model, in place of the main one with `borrow`. Tests the memory first, as `switchMain` does.
    private func loadSecond(_ spec: ModelSpec, borrow: Bool, initiator: LoadInitiator) async throws -> Int {
        try await evictCheck()
        clearReuse()
        try requireMemory(
            predictedBytes(spec, context: 0),
            free: env.memory.freeBytes() + embedderBytes + (borrow ? main?.model.bytes ?? 0 : 0))
        if let second {
            cancelJobs(boundTo: second.epoch)
            self.second = nil
        }
        if borrow, let main {
            cancelJobs(boundTo: main.epoch)
            self.main = nil
            env.mlx.clearCache()
        }
        do {
            let loaded = try await load(spec, slot: .second, initiator: initiator)
            second = loaded
            borrowing = borrow
            lastSecondRequest = env.now()
            if borrow { scheduleBorrowReturn() }
            updateTransaction()
            return loaded.loadMilliseconds
        } catch {
            if borrow, let selection {
                main = try? await load(selection, slot: .main, initiator: initiator)
            }
            updateTransaction()
            throw error
        }
    }

    private func scheduleBorrowReturn() {
        borrowTimer?.cancel()
        let sleep = env.sleep
        borrowTimer = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = await self?.borrowReturnWait() else { return }
                if wait > .zero {
                    do { try await sleep(wait) } catch { return }
                    continue
                }
                _ = await self?.control { [weak self] in try await self?.returnMainHoldingToken() }
                return
            }
        }
    }

    /// Time left before a borrow ends; nil when nothing borrows. When none is left, the timer returns the main slot
    /// itself, so it is forgotten here and the return does not cancel its own reload.
    private func borrowReturnWait() -> Duration? {
        guard borrowing else { return nil }
        let wait = Self.borrowReturn - (env.now() - lastSecondRequest)
        if wait <= .zero { borrowTimer = nil }
        return wait
    }

    /// Unloads the borrowing second model and loads the selected main model again. Holds the token.
    private func returnMainHoldingToken() async throws {
        guard borrowing else { return }
        if let second {
            cancelJobs(boundTo: second.epoch)
            self.second = nil
        }
        borrowing = false
        borrowTimer?.cancel()
        borrowTimer = nil
        reuse.clear()
        env.mlx.clearCache()
        updateTransaction()
        if let selection, main == nil {
            try await evictCheck()
            await env.gate.waitUntilOpen()
            try Task.checkCancellation()
            main = try await load(selection, slot: .main, initiator: .background)
            lastMainActivity = env.now()
            updateTransaction()
        }
        HaloLog.llm.notice("llm borrow returned")
    }

    /// Unloads every model and clears MLX's cache; the selection stays and loads on the next request.
    public func unload() async {
        cancelJobs { $0.epoch != nil }
        _ = await control { [self] in await unloadAllHoldingToken() }
    }

    private func unloadAllHoldingToken() {
        main = nil
        second = nil
        checking = nil
        embedder = nil
        borrowing = false
        borrowTimer?.cancel()
        borrowTimer = nil
        reuse.clear()
        env.mlx.clearCache()
        updateTransaction()
        HaloLog.llm.notice("llm unloaded")
    }

    /// Verifies (stamp first), loads, warms up and calibrates on the first load per engine. Holds the token.
    private func load(_ spec: ModelSpec, slot: ModelSlot, initiator: LoadInitiator) async throws -> Loaded {
        loadingID = (spec.id, slot)
        defer { loadingID = nil }
        let fits = Admission.admits(
            freeBytes: env.memory.freeBytes(), peakBytes: predictedBytes(spec, context: 0),
            memoryBytes: env.memory.memoryBytes)
        if !fits { _ = await evictEmbedder() }
        let directory = try await env.verifier.verifiedDirectory(for: spec)
        let signposter = HaloLog.signposter
        let start = env.now()
        let heldBefore = await env.gate.heldDuration
        let loadInterval = signposter.beginInterval("modelLoad", id: signposter.makeSignpostID())
        let model: any ResidentModel
        do {
            defer { signposter.endInterval("modelLoad", loadInterval) }
            model = try await env.loader.load(spec: spec, directory: directory, initiator: initiator, isolation: self)
        } catch let error as LLMServiceError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LLMServiceError.loadFailed(spec.id)
        }
        let elapsed = env.now() - start
        let active = elapsed - (await env.gate.heldDuration - heldBefore)

        let warmInterval = signposter.beginInterval("warmUp", id: signposter.makeSignpostID())
        do {
            defer { signposter.endInterval("warmUp", warmInterval) }
            let filler = model.fillerTokens(count: Calibration.prefillTokens + 1)
            guard !filler.isEmpty else { throw LLMServiceError.loadFailed(spec.id) }
            // A cancelled wait returns at once, so each wait is followed by a cancellation check (D9).
            let gate = env.gate
            await gate.waitUntilOpen()
            try Task.checkCancellation()
            _ = try model.makeRunner(temperature: 0).decode(after: filler[0])
            _ = try await calibration.seed(
                for: spec, makeRunner: { try model.makeRunner(temperature: 0) }, prompt: filler, now: env.now,
                pause: {
                    await gate.waitUntilOpen()
                    try Task.checkCancellation()
                })
        } catch let error as LLMServiceError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LLMServiceError.loadFailed(spec.id)
        }

        epochs += 1
        let rate = active > .zero ? Double(model.bytes) / active.seconds : 0
        HaloLog.llm.notice(
            "llm load model=\(spec.id, privacy: .public) slot=\(slot.rawValue, privacy: .public) initiator=\(initiator.rawValue, privacy: .public) bytes=\(model.bytes) ms=\(elapsed.milliseconds)"
        )
        return Loaded(model: model, epoch: epochs, loadMilliseconds: elapsed.milliseconds, loadBytesPerSecond: rate)
    }

    /// A 40-character lowercase hex revision, a SHA-256 for every file (D6 step 1), and a repository and file paths
    /// that stay inside the install directory: relative, with no empty, `.` or `..` component.
    static func isWellFormed(_ spec: ModelSpec) -> Bool {
        let hex = Set("0123456789abcdef")
        guard spec.revision.count == 40, spec.revision.allSatisfy(hex.contains), !spec.files.isEmpty else {
            return false
        }
        let contained = { (path: String) in
            path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
                !$0.isEmpty && $0 != "." && $0 != ".."
            }
        }
        guard contained(spec.repo) else { return false }
        return spec.files.allSatisfy {
            contained($0.path) && $0.sha256.count == 64 && $0.sha256.allSatisfy(hex.contains)
        }
    }

    // MARK: Background checks

    /// The quick check (D13): B0 the load within admission, B the template on the tokenizer, C the protocol smoke
    /// test. Stage times leave out time the guard held.
    public func quickCheck(_ spec: ModelSpec) async throws -> QuickCheckResult {
        guard Self.isWellFormed(spec) else { throw LLMServiceError.malformedSpec }
        let id = UUID()
        do {
            return try await runJob(id: id) { [self] in try await quickCheckHoldingToken(spec, id: id) }
        } catch is CancellationError {
            throw LLMServiceError.cancelled
        }
    }

    private func quickCheckHoldingToken(_ spec: ModelSpec, id: UUID) async throws -> QuickCheckResult {
        try await acquire(id, .background)
        defer { release(id) }
        var stages: [String: Int] = [:]
        var timer = PausedTimer(gate: env.gate, now: env.now)
        await timer.start()
        let target = try await checkTarget(spec, id: id)
        defer { endCheck(target.epoch) }
        jobs[id]?.epoch = target.epoch
        stages["B0"] = await timer.lap()
        if let failure = QuickCheck.stageB(tokenizer: target.model.tokenizer, stopTokens: target.model.stopTokens) {
            stages["B"] = await timer.lap()
            HaloLog.llm.notice("llm quickCheck model=\(spec.id, privacy: .public) passed=false stage=B")
            return QuickCheckResult(passed: false, failure: failure, stages: stages)
        }
        stages["B"] = await timer.lap()
        let prompt = try target.model.tokenizer.render([["role": "user", "content": QuickCheck.prompt]], tools: nil)
        let output = try await generator(jobID: id, background: true).run(
            runner: target.model.makeRunner(temperature: 0), prompt: prompt,
            parameters: GenerationParameters(
                maxTokens: QuickCheck.maxTokens + 1, stopTokens: target.model.stopTokens, role: .notes))
        if output.finish == .cancelled { throw CancellationError() }
        let text = target.model.tokenizer.decode(tokenIds: output.tokens, skipSpecialTokens: false)
        stages["C"] = await timer.lap()
        let failure = QuickCheck.stageC(text: text, finish: output.finish, generatedTokens: output.tokens.count)
        HaloLog.llm.notice(
            "llm quickCheck model=\(spec.id, privacy: .public) passed=\(failure == nil, privacy: .public)")
        return QuickCheckResult(passed: failure == nil, failure: failure, stages: stages)
    }

    /// The speed check (D14).
    public func speedCheck(_ spec: ModelSpec) async throws -> SpeedMeasurement {
        guard Self.isWellFormed(spec) else { throw LLMServiceError.malformedSpec }
        let id = UUID()
        do {
            return try await runJob(id: id) { [self] in try await speedCheckHoldingToken(spec, id: id) }
        } catch is CancellationError {
            throw LLMServiceError.cancelled
        }
    }

    private func speedCheckHoldingToken(_ spec: ModelSpec, id: UUID) async throws -> SpeedMeasurement {
        try await acquire(id, .background)
        defer { release(id) }
        let target = try await checkTarget(spec, id: id)
        defer { endCheck(target.epoch) }
        jobs[id]?.epoch = target.epoch
        let generator = generator(jobID: id, background: true)
        let prompt = target.model.fillerTokens(count: SpeedCheck.promptTokens)
        let warmUp = try await generator.run(
            runner: target.model.makeRunner(temperature: 0), prompt: Array(prompt.prefix(64)),
            parameters: GenerationParameters(maxTokens: 1, stopTokens: [], role: .notes))
        if warmUp.finish == .cancelled { throw CancellationError() }
        env.mlx.resetPeak()
        let summary = try await SpeedCheck.measure {
            let output = try await generator.run(
                runner: target.model.makeRunner(temperature: 0), prompt: prompt, parameters: SpeedCheck.parameters)
            if output.finish == .cancelled { throw CancellationError() }
            return SpeedCheck.Run(output)
        }
        let peak = env.mlx.peakBytes()
        HaloLog.llm.notice(
            "llm speedCheck model=\(spec.id, privacy: .public) runs=\(summary.runs) prefillTokPerSec=\(summary.prefillTokensPerSecond, privacy: .public) decodeTokPerSec=\(summary.decodeTokensPerSecond, privacy: .public) peakBytes=\(peak)"
        )
        return SpeedMeasurement(
            modelID: spec.id, chip: env.machine.chip, memoryGB: env.machine.memoryGB,
            onCharger: env.machine.onCharger(), lowPower: env.machine.lowPower(),
            loadSeconds: Double(target.loadMilliseconds) / 1_000, loadBytesPerSecond: target.loadBytesPerSecond,
            prefillTokPerSec: summary.prefillTokensPerSecond, decodeTokPerSec: summary.decodeTokensPerSecond,
            spreadPercent: summary.spreadPercent, peakBytes: peak, date: Date())
    }

    /// Makes `spec` resident for a check without ever borrowing the main slot (D12). A resident model is used as
    /// is. Otherwise it loads into `checking` when it fits beside the resident models or nothing is resident;
    /// else it waits, without the token, until the main slot has been idle for 5 minutes, then unloads the idle
    /// main model (it loads again when needed). With nothing resident it waits `checkMemoryWait` for memory, then
    /// throws `notEnoughMemory`. Holds the token.
    private func checkTarget(_ spec: ModelSpec, id: UUID) async throws -> Loaded {
        let needed = predictedBytes(spec, context: 0)
        var evicted = false
        var deadline: ContinuousClock.Instant?
        while true {
            try Task.checkCancellation()
            // Looked at on every turn: it may have loaded while the check waited.
            if let main, main.spec == spec { return main }
            if let second, second.spec == spec { return second }
            clearReuse()
            let free = env.memory.freeBytes()
            let memoryBytes = env.memory.memoryBytes
            let fits = Admission.admits(freeBytes: free, peakBytes: needed, memoryBytes: memoryBytes)
            // As in `admit`: only when it makes room, and once, or indexing loads it again at every poll.
            if !fits, !evicted,
                Admission.admits(freeBytes: free + embedderBytes, peakBytes: needed, memoryBytes: memoryBytes),
                await evictEmbedder()
            {
                evicted = true
                continue
            }
            if main == nil, second == nil {
                if fits { break }
                // Waiting on would hold up a question and every other model's check; the app asks again later.
                let end = deadline ?? env.now() + Self.checkMemoryWait
                deadline = end
                guard env.now() < end else {
                    throw LLMServiceError.notEnoughMemory(neededBytes: needed, freeBytes: free)
                }
                try await waitWithoutToken(Self.memoryPoll, id: id)
                continue
            }
            deadline = nil
            let budget = LLMBudget.bytes(memoryBytes: memoryBytes, workingSetBytes: env.memory.workingSetBytes)
            let residentBytes = [main, second].compactMap(\.self).reduce(Int64(0)) {
                $0 + predictedBytes($1.spec, context: FitEstimator.notesContext)
            }
            if let budget, fits, needed + residentBytes + Admission.margin(memoryBytes: memoryBytes) <= budget {
                break
            }
            let idle = env.now() - lastMainActivity
            let busy = jobs.contains { $0.key != id && $0.value.epoch != nil }
            if idle >= Self.mainIdle, !busy, !borrowing, second == nil {
                HaloLog.llm.notice("llm unloaded idle main model for a check")
                main = nil
                env.mlx.clearCache()
                updateTransaction()
                continue
            }
            try await waitWithoutToken(max(Self.mainIdle - idle, Self.memoryPoll), id: id)
        }
        await env.gate.waitUntilOpen()
        try Task.checkCancellation()
        let loaded = try await load(spec, slot: .second, initiator: .background)
        checking = loaded
        updateTransaction()
        return loaded
    }

    /// Releases the token for `duration`, then waits for it again: background work ahead of other background work,
    /// interactive work at the back of its class (add-ask D5).
    private func waitWithoutToken(_ duration: Duration, id: UUID, priority: Priority = .background) async throws {
        release(id)
        try await env.sleep(duration)
        try await acquire(id, priority, front: priority == .background)
    }

    /// Unloads the model loaded only for the check on `epoch`; a model the check found resident stays.
    private func endCheck(_ epoch: Int) {
        guard checking?.epoch == epoch else { return }
        checking = nil
        env.mlx.clearCache()
        updateTransaction()
    }

    /// Ends a running check that loaded its own model and waits until its job has let go of it, before another model
    /// loads; the app runs the check again later. Holds the token, so the check's job waits for a turn and ends here.
    private func evictCheck() async throws {
        guard let epoch = checking?.epoch else { return }
        HaloLog.llm.notice("llm cancelled a check for another model")
        cancelJobs(boundTo: epoch)
        while jobs.values.contains(where: { $0.epoch == epoch }) { await Task.yield() }
        endCheck(epoch)
        await env.gate.waitUntilOpen()
        try Task.checkCancellation()
    }

    // MARK: Memory pressure

    /// The shedding ladder (D10). A warning clears MLX's cache and pauses background work, except a check that loaded
    /// its own model, until 10 s of normal pressure. A critical notice cancels all work, unloads (when the token frees
    /// within 300 ms), records `lastExit`, ends the transaction, drains for 300 ms and exits; the next request
    /// relaunches the service.
    public func handlePressure(_ level: LLMPressure) async {
        HaloLog.llm.notice("llm pressure level=\(level.rawValue, privacy: .public)")
        switch level {
        case .warning:
            // A running step keeps its own reference; its job ends at the next boundary and is sent again later.
            embedder = nil
            reuse.clear()
            updateTransaction()
            env.mlx.clearCache()
            backgroundPaused = true
            normalTimer?.cancel()
            normalTimer = nil
        case .normal:
            guard backgroundPaused, normalTimer == nil else { return }
            let sleep = env.sleep
            normalTimer = Task { [weak self] in
                do { try await sleep(Self.normalResume) } catch { return }
                await self?.resumeBackground()
            }
        case .critical:
            cancelJobs { _ in true }
            // Cancelled jobs end at their next step boundary. A load reading weights or parked on the guard cannot
            // stop, so the token is awaited for one drain at most; without it, the exit itself frees the memory.
            let id = UUID()
            let token = Task { try await acquire(id, .control) }
            let timeout = Task { [sleep = env.sleep] in
                try? await sleep(Self.criticalDrain)
                token.cancel()
            }
            if (try? await token.value) != nil {
                unloadAllHoldingToken()
            } else {
                HaloLog.llm.notice("llm critical token busy")
            }
            timeout.cancel()
            env.defaults.defaults.set(LLMLastExit.memoryPressure.rawValue, forKey: Self.lastExitKey)
            if transactionOpen {
                transactionOpen = false
                env.transaction.end()
            }
            HaloLog.llm.notice("llm critical drain ms=\(Self.criticalDrain.milliseconds)")
            try? await env.sleep(Self.criticalDrain)
            HaloLog.llm.notice("llm exit reason=memoryPressure")
            env.exit(0)
            release(id)
        }
    }

    private func resumeBackground() {
        normalTimer = nil
        backgroundPaused = false
        HaloLog.llm.notice("llm background resumed")
        grantNext()
    }
}

/// A stage timer that leaves out time the dictation guard held (D13, D14).
struct PausedTimer {
    let gate: GPUGate
    let now: @Sendable () -> ContinuousClock.Instant
    private var last: ContinuousClock.Instant?
    private var held: Duration = .zero

    init(gate: GPUGate, now: @escaping @Sendable () -> ContinuousClock.Instant) {
        self.gate = gate
        self.now = now
    }

    mutating func start() async {
        last = now()
        held = await gate.heldDuration
    }

    /// Milliseconds since the last lap, paused time excluded.
    mutating func lap() async -> Int {
        let current = now()
        let currentHeld = await gate.heldDuration
        let elapsed = (current - (last ?? current)) - (currentHeld - held)
        last = current
        held = currentHeld
        return max(0, elapsed.milliseconds)
    }
}
