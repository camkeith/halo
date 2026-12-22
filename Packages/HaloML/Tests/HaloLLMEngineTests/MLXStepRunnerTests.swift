import Foundation
import HaloCore
import MLX
import MLXLLM
import MLXLMCommon
import MLXNN
import Synchronization
import Testing

@testable import HaloLLMEngine

/// The production runner builds the next decode step while the last one runs (speed-up-answers D8): it may change no
/// token, and it may submit nothing before the boundary of that step. MLX runs on its CPU device.
@Suite(.serialized, .timeLimit(.minutes(2))) struct MLXStepRunnerTests {
    static func tiny(_ type: String, _ config: String) async throws -> any LanguageModel {
        MLXRandom.seed(7)
        let model = try await LLMTypeRegistry.shared.createModel(configuration: Data(config.utf8), modelType: type)
        eval(model.parameters().flattened().map(\.1))
        return model
    }

    /// The same tokens and the same model state, bit for bit, as decoding one step at a time with the model itself.
    @Test(
        .enabled(if: MLXCPUCompile.available, "MLX cannot compile a CPU kernel on this machine"),
        arguments: GeneratorTests.tinyModels)
    func aStepBuiltAheadChangesNoToken(type: String, config: String) async throws {
        try await withError {
            try await Device.withDefaultDevice(.cpu) {
                let model = try await Self.tiny(type, config)
                let prompt = (0..<40).map { 3 + $0 * 7 % 100 }

                let cache = try model.newCache(parameters: nil)
                var state: LMOutput.State?
                func feed(_ tokens: [Int]) -> MLXArray {
                    let input = LMInput.Text(tokens: MLXArray(tokens.map(Int32.init))[.newAxis])
                    let output = model(input, cache: cache, state: state)
                    state = output.state
                    return output.logits[0..., -1, 0...]
                }
                _ = feed(Array(prompt.dropLast()))
                eval(cache)
                var expected: [Int] = []
                // One step more than the runner returns: its cache counts the step built after the last token.
                for _ in 0..<13 {
                    expected.append(argMax(feed([expected.last ?? prompt[39]]), axis: -1).item(Int.self))
                }

                let runner = try MLXStepRunner(model: model, temperature: 0)
                try runner.prefill(prompt.dropLast())
                #expect(runner.nextStep == nil)
                var token = prompt[39]
                var tokens: [Int] = []
                for _ in 0..<12 {
                    token = try runner.decode(after: token)
                    tokens.append(token)
                    #expect(runner.nextStep != nil)
                }
                #expect(tokens == Array(expected.dropLast()))
                #expect(runner.nextStep?.item(Int.self) == expected.last)
                expectEqual(runner.cache, cache)
            }
        }
    }

    /// A restored state drops the step built after the tokens it rolls back, and no copy is made of a cache that holds
    /// such a step.
    @Test(
        .enabled(if: MLXCPUCompile.available, "MLX cannot compile a CPU kernel on this machine"),
        arguments: GeneratorTests.tinyModels)
    func restoringDropsTheStepBuiltAhead(type: String, config: String) async throws {
        try await withError {
            try await Device.withDefaultDevice(.cpu) {
                let model = try await Self.tiny(type, config)
                let runner = try MLXStepRunner(model: model, temperature: 0)
                try runner.prefill([3, 17, 42, 99, 5, 61, 7, 8])
                let checkpoint = try #require(try runner.checkpoint())
                func reply(after first: Int, _ runner: MLXStepRunner) throws -> [Int] {
                    var tokens = [first]
                    for _ in 0..<5 { tokens.append(try runner.decode(after: tokens[tokens.count - 1])) }
                    return tokens
                }
                _ = try reply(after: 11, runner)
                #expect(runner.nextStep != nil)
                #expect(try runner.checkpoint() == nil)

                try runner.restore(checkpoint)
                #expect(runner.nextStep == nil)
                let again = try reply(after: 23, runner)
                let fresh = try MLXStepRunner(model: model, temperature: 0)
                try fresh.restore(checkpoint)
                #expect(try reply(after: 23, fresh) == again)
                expectEqual(runner.cache, fresh.cache)
            }
        }
    }

    /// Two replies that take turns after every step, as a preempted one and the one that goes first do, write what each
    /// writes alone: the step one of them has built waits unharmed while the other runs.
    @Test(
        .enabled(if: MLXCPUCompile.available, "MLX cannot compile a CPU kernel on this machine"),
        arguments: GeneratorTests.tinyModels)
    func repliesThatTakeTurnsWriteWhatTheyWriteAlone(type: String, config: String) async throws {
        try await withError {
            try await Device.withDefaultDevice(.cpu) {
                let model = try await Self.tiny(type, config)
                let prompts = [[3, 17, 42, 99, 5], [61, 7, 8, 23, 11, 90, 14]]
                func runner(_ prompt: [Int]) throws -> MLXStepRunner {
                    let runner = try MLXStepRunner(model: model, temperature: 0)
                    try runner.prefill(prompt.dropLast())
                    return runner
                }
                let alone = try prompts.map { prompt in
                    let runner = try runner(prompt)
                    var tokens = [prompt[prompt.count - 1]]
                    for step in 0..<8 { tokens.append(try runner.decode(after: tokens[step])) }
                    return tokens
                }
                let runners = try prompts.map(runner)
                var replies = prompts.map { [$0[$0.count - 1]] }
                for step in 0..<8 {
                    for (index, runner) in runners.enumerated() {
                        replies[index].append(try runner.decode(after: replies[index][step]))
                    }
                }
                #expect(replies == alone)
            }
        }
    }

    /// At every boundary of a reply, the model has run exactly the steps before it: the next one is built, not
    /// submitted, so a key pressed there waits for nothing more. A stopped reply never runs the step it had built.
    @Test func noStepIsSubmittedBeforeItsBoundary() async throws {
        try await withError {
            try await Device.withDefaultDevice(.cpu) {
                let model = ProbeModel()
                let runner = try MLXStepRunner(model: model, temperature: 0)
                let steps = 5
                let seen = Mutex<[[Int]]>([])
                let probes = model.probes
                let generator = Generator(
                    gate: GPUGate(watchdogInterval: nil),
                    yieldIfPreempted: { progress in
                        // Work submitted early would end here, and free the buffer that its step reads.
                        try await probes.settle(at: progress.decodeSteps)
                        seen.withLock { $0.append([progress.decodeSteps, probes.built, probes.ran]) }
                        if progress.decodeSteps == steps { throw CancellationError() }
                        return false
                    })
                let output = try await generator.run(
                    runner: runner, prompt: [1],
                    parameters: GenerationParameters(maxTokens: 100, stopTokens: [], role: .agent, stepTokens: 512))
                #expect(output.finish == .cancelled)
                #expect(output.tokens.count == steps)
                // Before the first step nothing is built; from then on one step more is built than has run.
                #expect(seen.withLock { $0 } == (0...steps).map { [$0, $0 == 0 ? 0 : $0 + 1, $0] })
            }
        }
    }

    func expectEqual(_ a: [KVCache], _ b: [KVCache]) {
        let (a, b) = (a.flatMap(\.state), b.flatMap(\.state))
        #expect(a.count == b.count)
        #expect(!a.isEmpty)
        eval(a + b)
        for (a, b) in zip(a, b) {
            #expect(a.shape == b.shape && a.dtype == b.dtype)
            #expect(a.shape == b.shape && arrayEqual(a, b).item(Bool.self))
        }
    }
}

/// How many forward passes of `ProbeModel` were built, and how many have run.
final class ForwardProbes: Sendable {
    private let builtCount = Atomic<Int>(0)
    private let ranCount = Atomic<Int>(0)

    var built: Int { builtCount.load(ordering: .sequentiallyConsistent) }
    var ran: Int { ranCount.load(ordering: .sequentiallyConsistent) }

    /// An array that only the graph of one forward pass holds: MLX frees it when that pass has run.
    func array() -> MLXArray {
        builtCount.add(1, ordering: .sequentiallyConsistent)
        // One whole page, because MLX copies and frees at once a buffer that Metal does not take.
        let size = vm_size_t(16_384)
        var address: vm_address_t = 0
        guard vm_allocate(mach_task_self_, &address, size, VM_FLAGS_ANYWHERE) == KERN_SUCCESS,
            let pointer = UnsafeMutableRawPointer(bitPattern: UInt(address))
        else { fatalError("no memory for a probe") }
        return MLXArray(rawPointer: pointer, [4_096], dtype: .float32) {
            vm_deallocate(mach_task_self_, address, size)
            self.ranCount.add(1, ordering: .sequentiallyConsistent)
        }
    }

    /// Waits until `count` passes have run and everything submitted so far is done.
    func settle(at count: Int) async throws {
        let deadline = ContinuousClock.now + waitLimit(.seconds(10))
        while ran < count, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        MLX.Stream.cpu.synchronize()
        try await Task.sleep(for: .milliseconds(20))
    }
}

/// A model without a cache or weights whose every forward pass reads a probe.
private final class ProbeModel: Module, LLMModel {
    let probes = ForwardProbes()

    var loraLayers: [Module] { [] }

    func callAsFunction(_ inputs: MLXArray, cache: [KVCache]?) -> MLXArray {
        let value = probes.array().sum() + inputs.asType(.float32).sum()
        return MLXArray.zeros([1, inputs.dim(1), 8]) + value
    }

    func newCache(parameters: GenerateParameters?) -> [KVCache] { [] }
}
