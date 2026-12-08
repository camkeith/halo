import Foundation
import HaloCore

/// One model's forward passes over one KV cache (add-llm-service D8). Production runs the model and evaluates the
/// cache on the GPU; tests use a fake. It holds MLX state, so it never leaves the actor that made it.
public protocol StepRunner: AnyObject {
    /// Feeds prompt tokens into the cache and evaluates it (one prefill step).
    func prefill(_ tokens: ArraySlice<Int>) throws
    /// Feeds one token and returns the next one (one decode step).
    func decode(after token: Int) throws -> Int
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
    public var prefillSteps: [Int] = []
    public var prefillSeconds = 0.0
    public var decodeSeconds = 0.0
    public var timeToFirstTokenMilliseconds = 0
    public var preemptions = 0
    public var guardWaits = 0

    public var prefillTokensPerSecond: Double {
        prefillSeconds > 0 ? Double(promptTokens) / prefillSeconds : 0
    }

    public var decodeTokensPerSecond: Double {
        decodeSeconds > 0 ? Double(tokens.count) / decodeSeconds : 0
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
    /// Called at each boundary once the gate is open, with the number of steps already run; yields the scheduler
    /// while preempted and returns true when it did. Throws to cancel.
    public var yieldIfPreempted: @Sendable (Int) async throws -> Bool
    public var now: @Sendable () -> ContinuousClock.Instant
    public var thermalState: @Sendable () -> ProcessInfo.ThermalState

    public init(
        gate: GPUGate, yieldIfPreempted: @escaping @Sendable (Int) async throws -> Bool = { _ in false },
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        thermalState: @escaping @Sendable () -> ProcessInfo.ThermalState = { ProcessInfo.processInfo.thermalState }
    ) {
        self.gate = gate
        self.yieldIfPreempted = yieldIfPreempted
        self.now = now
        self.thermalState = thermalState
    }

    /// Runs the prompt and decodes. Cancellation ends with finish `.cancelled` and the tokens so far; runner
    /// errors are thrown.
    public func run(
        runner: any StepRunner, prompt: [Int], parameters: GenerationParameters,
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> GenerationOutput {
        var output = GenerationOutput()
        output.promptTokens = prompt.count
        guard let last = prompt.last, parameters.maxTokens > 0 else { return output }
        let start = now()
        let signposter = HaloLog.signposter
        let role = parameters.role.rawValue
        var sizer = StepSizer(seedMsPerToken: parameters.seedMsPerToken)
        var thermal = thermalState()

        // Prefill every token but the last; the first decode step feeds the last and yields the first new token.
        var position = 0
        let body = prompt.dropLast()
        while position < body.count {
            guard await boundary(&output) else { return output }
            let count = min(parameters.stepTokens ?? sizer.nextTokens(), body.count - position)
            let stepStart = now()
            let interval = signposter.beginInterval(
                "llmStep", id: signposter.makeSignpostID(), "role=\(role, privacy: .public) tokens=\(count)")
            try runner.prefill(body[position..<(position + count)])
            signposter.endInterval("llmStep", interval)
            let seconds = (now() - stepStart).seconds
            output.prefillSeconds += seconds
            output.prefillSteps.append(count)
            position += count
            let current = thermalState()
            sizer.record(tokens: count, milliseconds: seconds * 1_000, thermalRose: current.rawValue > thermal.rawValue)
            thermal = current
        }

        var token = last
        while output.tokens.count < parameters.maxTokens {
            guard await boundary(&output) else { return output }
            let stepStart = now()
            let interval = signposter.beginInterval(
                "llmStep", id: signposter.makeSignpostID(), "role=\(role, privacy: .public) tokens=1")
            let next = try runner.decode(after: token)
            signposter.endInterval("llmStep", interval)
            output.decodeSeconds += (now() - stepStart).seconds
            if output.tokens.isEmpty && !parameters.stopTokens.contains(next) {
                output.timeToFirstTokenMilliseconds = (now() - start).milliseconds
                signposter.emitEvent("llmFirstToken", "role=\(role, privacy: .public)")
            }
            if parameters.stopTokens.contains(next) {
                output.finish = .stop
                return output
            }
            output.tokens.append(next)
            token = next
        }
        output.finish = .length
        return output
    }

    /// Waits until the step may run: not cancelled, guard open, not preempted. False means cancelled.
    private func boundary(
        _ output: inout GenerationOutput, isolation: isolated (any Actor)? = #isolation
    ) async -> Bool {
        while true {
            if Task.isCancelled { break }
            if await gate.waitUntilOpen() {
                output.guardWaits += 1
                continue
            }
            do {
                if try await yieldIfPreempted(output.prefillSteps.count + output.tokens.count) {
                    output.preemptions += 1
                    continue
                }
            } catch { break }
            if Task.isCancelled { break }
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
