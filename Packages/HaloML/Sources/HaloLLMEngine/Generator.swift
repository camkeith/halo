import Foundation
import HaloCore

/// A copy of a runner's state after the tokens it has read so far. Only the kind of runner that made it can use it.
public protocol RunnerCheckpoint: AnyObject {}

/// One model's forward passes over one KV cache (add-llm-service D8). Production runs the model and evaluates the
/// cache on the GPU; tests use a fake. It holds MLX state, so it never leaves the actor that made it.
public protocol StepRunner: AnyObject {
    /// Reads from disk what `prefill` of these tokens needs, before that step submits its GPU work. Returns whether
    /// it read anything, so the caller can look at the guard again. `prefill` of the same tokens must follow.
    func prepare(_ tokens: ArraySlice<Int>) throws -> Bool
    /// Feeds prompt tokens into the cache and evaluates it (one prefill step).
    func prefill(_ tokens: ArraySlice<Int>) throws
    /// Feeds one token and returns the next one (one decode step). After the first call, `token` must be the one the
    /// last call returned, and only `restore` may lead back to `prefill`: the step that feeds it may be built already.
    /// It must not submit work for a later step.
    func decode(after token: Int) throws -> Int
    /// A copy of the state so far, or nil when the runner cannot make one, as after a `decode`.
    func checkpoint() throws -> (any RunnerCheckpoint)?
    /// Starts a new runner from a copy that a runner of the same model made. The copy can be used again.
    func restore(_ checkpoint: any RunnerCheckpoint) throws
}

extension StepRunner {
    public func prepare(_ tokens: ArraySlice<Int>) throws -> Bool { false }
    public func checkpoint() throws -> (any RunnerCheckpoint)? { nil }
    public func restore(_ checkpoint: any RunnerCheckpoint) throws {}
}

/// What a generation needs besides its runner and prompt.
public struct GenerationParameters: Sendable {
    public var maxTokens: Int
    /// Token ids that end the turn. Empty decodes exactly `maxTokens` tokens (the speed check).
    public var stopTokens: Set<Int>
    public var role: ModelRole
    /// Fixed prefill step; nil sizes background steps closed-loop with `StepSizer`.
    public var stepTokens: Int?
    /// The calibration seed for `StepSizer`.
    public var seedMsPerToken: Double

    public init(
        maxTokens: Int, stopTokens: Set<Int>, role: ModelRole, stepTokens: Int? = nil,
        seedMsPerToken: Double = Generator.defaultSeedMsPerToken
    ) {
        self.maxTokens = maxTokens
        self.stopTokens = stopTokens
        self.role = role
        self.stepTokens = stepTokens
        self.seedMsPerToken = seedMsPerToken
    }
}

/// The tokens and timings of one generation. Rates use step time only, so time parked on the guard or
/// preempted is excluded.
public struct GenerationOutput: Sendable {
    public var tokens: [Int] = []
    public var finish: LLMFinish = .stop
    public var promptTokens = 0
    /// Prompt tokens that were not read again, because an earlier prompt's state held them.
    public var reusedTokens = 0
    public var prefillSteps: [Int] = []
    public var prefillSeconds = 0.0
    public var decodeSeconds = 0.0
    public var timeToFirstTokenMilliseconds = 0
    /// When the first token that does not end the turn was ready.
    public var firstTokenAt: ContinuousClock.Instant?
    /// The longest step: the GPU work a key press may have to wait for. An engine that submits work ahead of a
    /// boundary must count that work here too.
    public var longestStepSeconds = 0.0
    public var preemptions = 0
    public var guardWaits = 0
    public var progress = GenerationProgress()

    public var prefillTokensPerSecond: Double {
        prefillSeconds > 0 ? Double(promptTokens - reusedTokens) / prefillSeconds : 0
    }

    public var decodeTokensPerSecond: Double {
        decodeSeconds > 0 ? Double(tokens.count) / decodeSeconds : 0
    }
}

/// How far a generation has run, passed at each step boundary. The scheduler measures an interactive job's quantum
/// and its reservation's allocated KV from it (add-ask D5).
public struct GenerationProgress: Sendable, Equatable {
    public var prefillSteps = 0
    public var prefilledTokens = 0
    public var decodeSteps = 0

    public var steps: Int { prefillSteps + decodeSteps }
    /// Tokens in the KV cache so far.
    public var tokens: Int { prefilledTokens + decodeSteps }
}

/// Where a streaming generation sends its events (add-ask D4): `decode` is the model's tokenizer, `send` forwards
/// one event to the client. Phases go out when they change; text in coalesced stable suffixes (`StreamingText`).
public struct GenerationStream {
    public var decode: ([Int]) -> String
    public var send: @Sendable (LLMStreamEvent.Kind) -> Void

    public init(decode: @escaping ([Int]) -> String, send: @escaping @Sendable (LLMStreamEvent.Kind) -> Void) {
        self.decode = decode
        self.send = send
    }
}

/// Halo's prefill loop and decode (D8). The prompt is fed in steps (512 tokens for interactive work, closed-loop
/// sizes for background work), then one token per step until a stop token or `maxTokens`. Between steps it checks
/// cancellation, the dictation guard and preemption, so a step is the unit of GPU work nothing interrupts. Every
/// step is one `llmStep` signpost; the first generated token emits `llmFirstToken`. Thinking off and temperature
/// are the runner's and the template's concern.
public struct Generator: Sendable {
    /// Interactive prefill step (D8, synthesis D9).
    public static let interactiveStepTokens = 512
    /// Background seed before a calibration exists: 80 tokens in the first step.
    public static let defaultSeedMsPerToken = 1.0

    public var gate: GPUGate
    /// Called at each boundary once the gate is open, with the progress so far; yields the scheduler while
    /// preempted and returns true when it did. Throws to cancel.
    public var yieldIfPreempted: @Sendable (GenerationProgress) async throws -> Bool
    public var now: @Sendable () -> ContinuousClock.Instant
    public var thermalState: @Sendable () -> ProcessInfo.ThermalState
    var generationDiagnostic: (@Sendable (String) -> Void)? = nil

    public init(
        gate: GPUGate, yieldIfPreempted: @escaping @Sendable (GenerationProgress) async throws -> Bool = { _ in false },
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        thermalState: @escaping @Sendable () -> ProcessInfo.ThermalState = { ProcessInfo.processInfo.thermalState }
    ) {
        self.gate = gate
        self.yieldIfPreempted = yieldIfPreempted
        self.now = now
        self.thermalState = thermalState
    }

    /// Runs the prompt and decodes. Cancellation ends with finish `.cancelled` and the tokens so far; runner
    /// errors are thrown. With a `stream`, phase changes and text go out as events, and the last text is flushed
    /// before this returns, cancelled or not. With `reuse`, the prompt starts from the state an earlier one left there
    /// and leaves its own (speed-up-answers D3), but only with fixed `stepTokens`; without it, the prompt uses and leaves
    /// nothing.
    public func run(
        runner: any StepRunner, prompt: [Int], parameters: GenerationParameters, stream: GenerationStream? = nil,
        reuse: (kept: PromptReuse<any RunnerCheckpoint>, model: Int, removals: Int)? = nil,
        privateDiagnostics: Bool = false, isolation: isolated (any Actor)? = #isolation
    ) async throws -> GenerationOutput {
        var output = GenerationOutput()
        output.promptTokens = prompt.count
        guard let last = prompt.last, parameters.maxTokens > 0 else { return output }
        let send = stream?.send
        var text = stream.map { StreamingText(decode: $0.decode, now: now) }
        defer {
            if let rest = text?.flush() { send?(.text(rest)) }
        }
        let start = now()
        let signposter = HaloLog.signposter
        let role = parameters.role.rawValue
        func step<T>(tokens: Int, _ run: () throws -> T) rethrows -> T {
            guard !privateDiagnostics else { return try run() }
            let interval = signposter.beginInterval(
                "llmStep", id: signposter.makeSignpostID(), "role=\(role, privacy: .public) tokens=\(tokens)")
            generationDiagnostic?("llmStep role=\(role) tokens=\(tokens)")
            defer { signposter.endInterval("llmStep", interval) }
            return try run()
        }
        var sizer = StepSizer(seedMsPerToken: parameters.seedMsPerToken)
        var thermal = thermalState()

        // Prefill every token but the last; the first decode step feeds the last and yields the first new token.
        var position = 0
        let body = prompt.dropLast()
        // Kept states lie on whole fixed steps; steps sized as they go would read a prompt otherwise than a fresh run.
        let reuse = parameters.stepTokens == nil ? nil : reuse
        var kept = reuse.map {
            $0.kept.start(prompt, model: $0.model, removals: $0.removals, step: parameters.stepTokens ?? 0)
        }
        if let entry = kept?.entry {
            try runner.restore(entry.state)
            position = entry.tokens.count
            output.reusedTokens = position
            output.progress.prefilledTokens = position
            // The runner has its own copy now, so memory pressure can free this one while the prompt runs.
            kept?.entry = nil
        }
        let commonEnd = kept?.commonEnd ?? 0
        if !body.isEmpty { send?(.phase(.prefill)) }
        while position < body.count {
            guard await boundary(&output, phase: .prefill, send: send) else { return output }
            let end = position < commonEnd ? commonEnd : body.count
            let count = min(parameters.stepTokens ?? sizer.nextTokens(), end - position)
            let chunk = body[position..<(position + count)]
            let readStart = now()
            if try runner.prepare(chunk) {
                output.prefillSeconds += (now() - readStart).seconds
                guard await boundary(&output, phase: .prefill, send: send) else { return output }
            }
            let stepStart = now()
            try step(tokens: count) { try runner.prefill(chunk) }
            // Part of the step, so `longestStepSeconds` has it: a key press waits for the copy too.
            if let reuse, let kept, reuse.kept.wantsState(of: kept, at: position + count),
                let state = try runner.checkpoint()
            {
                reuse.kept.keep(state, of: kept, at: position + count)
            }
            let seconds = (now() - stepStart).seconds
            output.prefillSeconds += seconds
            output.longestStepSeconds = max(output.longestStepSeconds, seconds)
            output.prefillSteps.append(count)
            output.progress.prefillSteps += 1
            output.progress.prefilledTokens += count
            position += count
            let current = thermalState()
            sizer.record(tokens: count, milliseconds: seconds * 1_000, thermalRose: current.rawValue > thermal.rawValue)
            thermal = current
        }

        var token = last
        send?(.phase(.writing))
        while output.tokens.count < parameters.maxTokens {
            guard await boundary(&output, phase: .writing, send: send) else { return output }
            let stepStart = now()
            let next = try step(tokens: 1) { try runner.decode(after: token) }
            let seconds = (now() - stepStart).seconds
            output.decodeSeconds += seconds
            output.longestStepSeconds = max(output.longestStepSeconds, seconds)
            output.progress.decodeSteps += 1
            if output.tokens.isEmpty && !parameters.stopTokens.contains(next) {
                let firstTokenAt = now()
                output.firstTokenAt = firstTokenAt
                output.timeToFirstTokenMilliseconds = (firstTokenAt - start).milliseconds
                if !privateDiagnostics {
                    generationDiagnostic?("llmFirstToken role=\(role)")
                    signposter.emitEvent("llmFirstToken", "role=\(role, privacy: .public)")
                }
            }
            if parameters.stopTokens.contains(next) {
                output.finish = .stop
                return output
            }
            output.tokens.append(next)
            if let piece = text?.append(next) { send?(.text(piece)) }
            token = next
        }
        output.finish = .length
        return output
    }

    /// Waits until the step may run: not cancelled, guard open, not preempted. False means cancelled. A held guard
    /// sends `pausedForDictation` before the wait; after any wait `phase` goes out again.
    private func boundary(
        _ output: inout GenerationOutput, phase: LLMPhase, send: (@Sendable (LLMStreamEvent.Kind) -> Void)?,
        isolation: isolated (any Actor)? = #isolation
    ) async -> Bool {
        while true {
            if Task.isCancelled { break }
            if let send, gate.flag.isHeld { send(.phase(.pausedForDictation)) }
            if await gate.waitUntilOpen() {
                output.guardWaits += 1
                send?(.phase(phase))
                continue
            }
            do {
                if try await yieldIfPreempted(output.progress) {
                    output.preemptions += 1
                    send?(.phase(phase))
                    continue
                }
            } catch { break }
            if Task.isCancelled { break }
            // The scheduler callback can suspend even when it reports no preemption.
            if gate.flag.isHeld { continue }
            return true
        }
        output.finish = .cancelled
        return false
    }
}

extension Duration {
    var seconds: Double {
        let (seconds, attoseconds) = components
        return Double(seconds) + Double(attoseconds) / 1e18
    }

    var milliseconds: Int { Int(seconds * 1_000) }
}
