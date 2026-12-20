import Foundation
import HaloCore
import MLX
import MLXLLM
import MLXLMCommon
import Synchronization
import Testing

@testable import HaloLLMEngine

/// Halo's prefill loop and decode over a fake runner (add-llm-service D8, task 6.2).
@Suite(.timeLimit(.minutes(1))) struct GeneratorTests {
    let log = StepLog()
    let gate = GPUGate(watchdogInterval: nil)

    func prompt(_ count: Int) -> [Int] { (0..<count).map { 97 + $0 % 26 } }

    @Test func interactivePrefillsInStepsOf512ThenDecodesUntilTheStopToken() async throws {
        let runner = FakeRunner(log: log, reply: FixtureTokenizer.tokens("OK"))
        let output = try await Generator(gate: gate).run(
            runner: runner, prompt: prompt(1_200),
            parameters: GenerationParameters(
                maxTokens: 10, stopTokens: [FixtureTokenizer.imEnd], role: .agent, stepTokens: 512))
        #expect(output.prefillSteps == [512, 512, 175])
        #expect(output.tokens == FixtureTokenizer.tokens("OK"))
        #expect(output.finish == .stop)
        #expect(output.promptTokens == 1_200)
        let steps = log.all
        #expect(steps.count == 3 + 3)
        #expect(
            steps.prefix(3) == [
                .prefill(runner: 1, tokens: 512), .prefill(runner: 1, tokens: 512), .prefill(runner: 1, tokens: 175),
            ])
    }

    /// The next step of a turn continues from the last whole step of the last prompt; the next question from the whole
    /// steps the two before it had in common. Whatever it starts from, the model has read exactly the prompt, in the steps
    /// of a fresh run.
    @Test func aPromptContinuesFromWhatAnEarlierOneAlreadyPrefilled() async throws {
        let kept = PromptReuse<any RunnerCheckpoint>()
        let parameters = GenerationParameters(maxTokens: 1, stopTokens: [], role: .agent, stepTokens: 512)
        func run(_ prompt: [Int]) async throws -> GenerationOutput {
            let runner = FakeRunner(log: log, reply: FixtureTokenizer.tokens("OK"))
            let output = try await Generator(gate: gate).run(
                runner: runner, prompt: prompt, parameters: parameters, reuse: (kept, model: 1, removals: 0))
            #expect(runner.read == prompt)
            #expect(output.progress.prefilledTokens == prompt.count - 1)
            return output
        }
        /// A question after 1,000 tokens of system prompt and tools.
        func question(_ first: Int, _ count: Int) -> [Int] { prompt(1_000) + Array(repeating: first, count: count) }

        let first = try await run(question(1, 100))
        #expect(first.reusedTokens == 0)
        #expect(first.prefillSteps == [512, 512, 75])
        let step = try await run(question(1, 800))
        #expect(step.reusedTokens == 1_024)
        #expect(step.prefillSteps == [512, 263])
        #expect(step.promptTokens == 1_800)
        #expect(try await run(question(1, 800)).prefillSteps == [263])

        // Another question: its prefill stops once at the common part, the last whole step before token 1,000.
        #expect(try await run(question(2, 100)).prefillSteps == [512, 512, 75])
        let next = try await run(question(3, 100))
        #expect(next.reusedTokens == 512)
        #expect(next.prefillSteps == [512, 75])
        // Steps sized as they go would read a prompt in other steps than a fresh run, so they keep and use nothing.
        let sized = try await Generator(gate: gate).run(
            runner: FakeRunner(log: log, reply: FixtureTokenizer.tokens("OK")), prompt: question(3, 100),
            parameters: GenerationParameters(maxTokens: 1, stopTokens: [], role: .agent),
            reuse: (kept, model: 1, removals: 0))
        #expect(sized.reusedTokens == 0)
    }

    /// Task 2.10's longest step: a prompt that may keep nothing copies and restores no state, and one that may keeps at
    /// most the two states, never one per step.
    @Test func onlyAPromptThatMayKeepCopiesAState() async throws {
        let long = prompt(8_000)
        let fixed = GenerationParameters(maxTokens: 1, stopTokens: [], role: .agent, stepTokens: 512)
        let sized = GenerationParameters(maxTokens: 1, stopTokens: [], role: .agent)
        func run(_ parameters: GenerationParameters, _ reuse: PromptReuse<any RunnerCheckpoint>?) async throws
            -> (copies: Int, restores: Int)
        {
            let (copies, restores) = (log.checkpoints.withLock { $0 }, log.restores.withLock { $0 })
            let runner = FakeRunner(log: log, reply: FixtureTokenizer.tokens("OK"))
            _ = try await Generator(gate: gate).run(
                runner: runner, prompt: long, parameters: parameters, reuse: reuse.map { ($0, model: 1, removals: 0) })
            #expect(runner.read == long)
            return (log.checkpoints.withLock { $0 } - copies, log.restores.withLock { $0 } - restores)
        }

        for _ in 0..<2 {
            #expect(try await run(fixed, nil) == (0, 0))
            #expect(try await run(sized, nil) == (0, 0))
        }
        let kept = PromptReuse<any RunnerCheckpoint>()
        for _ in 0..<2 { #expect(try await run(sized, kept) == (0, 0)) }
        #expect(kept.isEmpty)
        #expect(kept.clears == 0)

        // Fifteen whole steps, one copy: the last of them, which stands in for the common part too.
        #expect(try await run(fixed, kept) == (1, 0))
        #expect(try await run(fixed, kept) == (0, 1))
    }

    /// The copy belongs to the step it follows: a dictation key press may have to wait for both.
    @Test func keepingAStateCountsIntoItsStep() async throws {
        final class CopyingRunner: StepRunner {
            final class Checkpoint: RunnerCheckpoint {}
            let clock: ManualClock
            init(clock: ManualClock) { self.clock = clock }
            func prefill(_ tokens: ArraySlice<Int>) throws { clock.advance(by: .milliseconds(30)) }
            func decode(after token: Int) throws -> Int {
                clock.advance(by: .milliseconds(10))
                return 7
            }
            func checkpoint() throws -> (any RunnerCheckpoint)? {
                clock.advance(by: .milliseconds(50))
                return Checkpoint()
            }
        }
        let clock = ManualClock()
        let parameters = GenerationParameters(maxTokens: 1, stopTokens: [], role: .agent, stepTokens: 100)
        let kept = PromptReuse<any RunnerCheckpoint>()
        let output = try await Generator(gate: gate, now: clock.now).run(
            runner: CopyingRunner(clock: clock), prompt: prompt(301), parameters: parameters,
            reuse: (kept, model: 1, removals: 0))
        #expect(output.longestStepSeconds == 0.08)
        #expect(output.prefillSteps == [100, 100, 100])
        #expect(!kept.isEmpty)
        let plain = try await Generator(gate: gate, now: clock.now).run(
            runner: CopyingRunner(clock: clock), prompt: prompt(301), parameters: parameters)
        #expect(plain.longestStepSeconds == 0.03)
    }

    /// Dictation that starts during the last prefill step waits for that step and its copy, and for nothing more.
    @Test func noStepFollowsTheCopyWhileTheGuardIsHeld() async throws {
        let entered = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        log.onStep.withLock {
            $0 = { _, count in
                if count == 2 {
                    entered.signal()
                    proceed.wait()
                }
            }
        }
        let (gate, log) = (gate, log)
        let task = Task {
            let reuse = PromptReuse<any RunnerCheckpoint>()
            let output = try await Generator(gate: gate).run(
                runner: FakeRunner(log: log, reply: FixtureTokenizer.tokens("OK")), prompt: prompt(1_025),
                parameters: GenerationParameters(
                    maxTokens: 10, stopTokens: [FixtureTokenizer.imEnd], role: .agent, stepTokens: 512),
                reuse: (reuse, model: 1, removals: 0))
            #expect(!reuse.isEmpty)
            return output
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                entered.wait()
                continuation.resume()
            }
        }
        await gate.setGuard(held: true, sequence: 1)
        proceed.signal()
        try await Task.sleep(for: .milliseconds(200))
        #expect(log.all.count == 2)
        await gate.setGuard(held: false, sequence: 2)
        let output = try await task.value
        #expect(output.finish == .stop)
        #expect(output.guardWaits == 1)
    }

    @Test func maxTokensEndsWithLength() async throws {
        let runner = FakeRunner(log: log, reply: Array(repeating: 120, count: 50))
        let output = try await Generator(gate: gate).run(
            runner: runner, prompt: prompt(10),
            parameters: GenerationParameters(maxTokens: 4, stopTokens: [FixtureTokenizer.imEnd], role: .agent))
        #expect(output.tokens.count == 4)
        #expect(output.finish == .length)
    }

    /// A step's reads are not part of it: Halo can still stop between them and the GPU work.
    @Test func stopsBetweenAStepsReadsAndItsGPUWork() async throws {
        final class ReadingRunner: StepRunner {
            let clock: ManualClock
            var steps: [String] = []

            init(clock: ManualClock) { self.clock = clock }

            func prepare(_ tokens: ArraySlice<Int>) throws -> Bool {
                steps.append("read \(tokens.count)")
                clock.advance(by: .seconds(2))
                return true
            }

            func prefill(_ tokens: ArraySlice<Int>) throws {
                steps.append("prefill \(tokens.count)")
                clock.advance(by: .milliseconds(90))
            }

            func decode(after token: Int) throws -> Int { 7 }
        }
        let clock = ManualClock()
        let runner = ReadingRunner(clock: clock)
        let boundaries = Mutex(0)
        // The second boundary is the one between the first step's reads and its GPU work.
        let output = try await Generator(
            gate: gate,
            yieldIfPreempted: { _ in
                let second = boundaries.withLock {
                    $0 += 1
                    return $0 == 2
                }
                if second { throw CancellationError() }
                return false
            }, now: clock.now
        ).run(
            runner: runner, prompt: prompt(600),
            parameters: GenerationParameters(maxTokens: 1, stopTokens: [], role: .agent, stepTokens: 512))
        #expect(output.finish == .cancelled)
        #expect(runner.steps == ["read 512"])

        runner.steps = []
        _ = try await Generator(gate: gate, now: clock.now).run(
            runner: runner, prompt: prompt(600),
            parameters: GenerationParameters(maxTokens: 1, stopTokens: [], role: .agent, stepTokens: 512))
        #expect(runner.steps == ["read 512", "prefill 512", "read 87", "prefill 87"])
    }

    /// The latency bench reports both; a dictation key press waits for at most the longest step.
    @Test func recordsTheLongestStepAndTheFirstToken() async throws {
        let clock = ManualClock()
        let start = clock.now()
        // 600 prompt tokens are two prefill steps, then one decode step per token.
        let milliseconds = [30, 90, 10, 40]
        log.onStep.withLock { $0 = { _, count in clock.advance(by: .milliseconds(milliseconds[count - 1])) } }
        let output = try await Generator(gate: gate, now: clock.now).run(
            runner: FakeRunner(log: log, reply: FixtureTokenizer.tokens("OK")), prompt: prompt(600),
            parameters: GenerationParameters(maxTokens: 2, stopTokens: [], role: .agent, stepTokens: 512))
        #expect(output.longestStepSeconds == 0.09)
        #expect(output.firstTokenAt == start + .milliseconds(130))
    }

    @Test func backgroundStepsFollowTheStepSizer() async throws {
        // A 2 ms per token seed gives 40-token steps.
        let runner = FakeRunner(log: log, reply: [])
        let output = try await Generator(gate: gate).run(
            runner: runner, prompt: prompt(101),
            parameters: GenerationParameters(
                maxTokens: 1, stopTokens: [FixtureTokenizer.imEnd], role: .notes, seedMsPerToken: 2))
        #expect(output.prefillSteps.first == 40)
        #expect(output.prefillSteps.reduce(0, +) == 100)
    }

    @Test func cancellationEndsCancelled() async throws {
        log.stepSeconds.withLock { $0 = 0.01 }
        let gate = gate
        let log = log
        let task = Task {
            try await Generator(gate: gate).run(
                runner: FakeRunner(log: log, reply: Array(repeating: 120, count: 1_000)), prompt: [1, 2, 3],
                parameters: GenerationParameters(maxTokens: 1_000, stopTokens: [], role: .notes))
        }
        await eventually { log.all.count >= 5 }
        task.cancel()
        let output = try await task.value
        #expect(output.finish == .cancelled)
        #expect(output.tokens.count < 1_000)
    }

    @Test func aClosedGateStopsAfterTheCurrentStep() async throws {
        let entered = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        log.onStep.withLock {
            $0 = { _, count in
                if count == 2 {
                    entered.signal()
                    proceed.wait()
                }
            }
        }
        let gate = gate
        let log = log
        let task = Task {
            try await Generator(gate: gate).run(
                runner: FakeRunner(log: log, reply: FixtureTokenizer.tokens("OK")), prompt: prompt(2_000),
                parameters: GenerationParameters(
                    maxTokens: 10, stopTokens: [FixtureTokenizer.imEnd], role: .agent, stepTokens: 512))
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                entered.wait()
                continuation.resume()
            }
        }
        await gate.setGuard(held: true, sequence: 1)
        proceed.signal()
        try await Task.sleep(for: .milliseconds(200))
        #expect(log.all.count == 2)
        await gate.setGuard(held: false, sequence: 2)
        let output = try await task.value
        #expect(output.finish == .stop)
        #expect(output.guardWaits == 1)
        #expect(output.prefillSteps == [512, 512, 512, 463])
    }

    @Test func notesRecheckTheGuardAfterTheSchedulerCallback() async throws {
        let gate = gate
        let log = log
        let task = Task {
            try await Generator(
                gate: gate,
                yieldIfPreempted: { progress in
                    if progress.steps == 1 { await gate.setGuard(held: true, sequence: 1) }
                    return false
                }
            ).run(
                runner: FakeRunner(log: log, reply: FixtureTokenizer.tokens("O")), prompt: [1, 2],
                parameters: GenerationParameters(maxTokens: 1, stopTokens: [], role: .notes))
        }
        defer { task.cancel() }
        await eventually { await gate.isHeld }
        // Leave the guard held while the generator reaches its next step boundary.
        try await Task.sleep(for: .milliseconds(200))
        #expect(log.all == [.prefill(runner: 1, tokens: 1)])
        await gate.setGuard(held: false, sequence: 2)
        let output = try await task.value
        #expect(output.tokens == FixtureTokenizer.tokens("O"))
        #expect(output.guardWaits == 1)
    }

    @Test func preemptionYieldsAtABoundaryAndCounts() async throws {
        let yields = Mutex(0)
        let output = try await Generator(
            gate: gate,
            yieldIfPreempted: { _ in
                yields.withLock { count in
                    count += 1
                    return count == 2
                }
            }
        ).run(
            runner: FakeRunner(log: log, reply: []), prompt: prompt(1_000),
            parameters: GenerationParameters(
                maxTokens: 1, stopTokens: [FixtureTokenizer.imEnd], role: .notes, stepTokens: 512))
        #expect(output.preemptions == 1)
        #expect(output.finish == .stop)
    }

    /// Text streams as stable suffixes (add-ask D4). The fake tokenizer is byte level, so every multi-byte
    /// character is split across tokens; each step moves the fake clock 10 ms.
    @Test func streamedTextIsTheFinalDecodeInWholeCharactersAtMostEvery50Milliseconds() async throws {
        let clock = ManualClock()
        log.onStep.withLock { $0 = { _, _ in clock.advance(by: .milliseconds(10)) } }
        let reply = Array(
            "Caf\u{E9} na\u{EF}ve, \u{1F44B} \u{4F60}\u{597D}! e\u{301}t\u{E9} r\u{E9}sum\u{E9} done.".utf8
        ).map(Int.init)
        let decode: ([Int]) -> String = { String(decoding: $0.map(UInt8.init), as: UTF8.self) }
        let events = Recorder<(kind: LLMStreamEvent.Kind, at: ContinuousClock.Instant)>()
        let output = try await Generator(gate: gate, now: clock.now).run(
            runner: FakeRunner(log: log, reply: reply), prompt: prompt(600),
            parameters: GenerationParameters(
                maxTokens: 200, stopTokens: [FixtureTokenizer.imEnd], role: .agent, stepTokens: 512),
            stream: GenerationStream(decode: decode, send: { events.append(($0, clock.now())) }))

        #expect(output.finish == .stop)
        let texts = events.all.compactMap { event -> (String, ContinuousClock.Instant)? in
            if case .text(let text) = event.kind { return (text, event.at) }
            return nil
        }
        #expect(texts.count > 2)
        #expect(texts.map(\.0).joined() == decode(output.tokens))
        for (text, _) in texts {
            #expect(!text.isEmpty)
            #expect(!text.unicodeScalars.contains("\u{FFFD}"))
        }
        // Every event but the final flush comes at least 50 ms after the one before it.
        for index in texts.indices.dropFirst().dropLast() {
            #expect(texts[index].1 - texts[index - 1].1 >= .milliseconds(50))
        }
        let phases = events.all.compactMap { event -> LLMPhase? in
            if case .phase(let phase) = event.kind { return phase }
            return nil
        }
        #expect(phases == [.prefill, .writing])
    }

    @Test func phasesFollowTheGuardAndPreemption() async throws {
        let events = Recorder<LLMStreamEvent.Kind>()
        let yields = Mutex(0)
        await gate.setGuard(held: true, sequence: 1)
        let gate = gate
        let release = Task {
            while !events.all.contains(.phase(.pausedForDictation)) { try await Task.sleep(for: .milliseconds(5)) }
            await gate.setGuard(held: false, sequence: 2)
        }
        let output = try await Generator(
            gate: gate,
            yieldIfPreempted: { _ in
                yields.withLock { count in
                    count += 1
                    return count == 2
                }
            }
        ).run(
            runner: FakeRunner(log: log, reply: FixtureTokenizer.tokens("OK")), prompt: prompt(1_000),
            parameters: GenerationParameters(
                maxTokens: 10, stopTokens: [FixtureTokenizer.imEnd], role: .agent, stepTokens: 512),
            stream: GenerationStream(
                decode: { String(decoding: $0.map(UInt8.init), as: UTF8.self) }, send: { events.append($0) }))
        try await release.value

        #expect(output.guardWaits == 1)
        #expect(output.preemptions == 1)
        #expect(
            events.all == [
                .phase(.prefill), .phase(.pausedForDictation), .phase(.prefill), .phase(.prefill), .phase(.writing),
                .text("O"), .text("K"),
            ])
    }

    /// Both layer kinds of the Qwen models, linear and full attention, with Qwen4's key blocks and token history: a prompt
    /// that continues from a kept state leaves the model exactly where a fresh run of it does, bit for bit, so its
    /// tokens cannot differ (speed-up-answers D3). Comparing tokens alone missed the Qwen4 difference of task 2.10.
    @Test(
        .enabled(if: MLXCPUCompile.available, "MLX cannot compile a CPU kernel on this machine"),
        arguments: tinyModels)
    func continuingFromAKeptStateEndsBitForBitLikeAFreshRun(type: String, config: String) async throws {
        try await withError {
            try await Device.withDefaultDevice(.cpu) {
                MLXRandom.seed(7)
                let model = try await LLMTypeRegistry.shared.createModel(
                    configuration: Data(config.utf8), modelType: type)
                eval(model.parameters().flattened().map(\.1))
                let kept = PromptReuse<any RunnerCheckpoint>()
                let parameters = GenerationParameters(maxTokens: 6, stopTokens: [], role: .agent, stepTokens: 16)
                func run(_ prompt: [Int], _ kept: PromptReuse<any RunnerCheckpoint>?) async throws -> (
                    GenerationOutput, [MLXArray]
                ) {
                    let runner = try MLXStepRunner(model: model, temperature: 0)
                    let output = try await Generator(gate: gate).run(
                        runner: runner, prompt: prompt, parameters: parameters,
                        reuse: kept.map { ($0, model: 1, removals: 0) })
                    let state = runner.cache.flatMap(\.state)
                    eval(state)
                    return (output, state)
                }
                // A reply's next step, then other questions after the same opening, ending inside and on a step.
                let opening = prompt(50)
                let prompts = [
                    prompt(40), prompt(45), prompt(45), prompt(70), opening + [5, 6, 7], opening + [8, 9],
                    opening + Array(repeating: 10, count: 14), opening + [11],
                ]
                var reused = 0
                for prompt in prompts {
                    let (resumed, resumedState) = try await run(prompt, kept)
                    let (fresh, freshState) = try await run(prompt, nil)
                    reused += resumed.reusedTokens
                    #expect(resumed.tokens == fresh.tokens)
                    #expect(resumedState.count == freshState.count)
                    for (a, b) in zip(resumedState, freshState) {
                        #expect(a.shape == b.shape && a.dtype == b.dtype)
                        #expect(arrayEqual(a, b).item(Bool.self))
                    }
                }
                #expect(reused > 0)
            }
        }
    }

    static let tinyModels = [
        (
            "qwen3_5_text",
            #"""
            {"model_type": "qwen3_5_text", "hidden_size": 64, "intermediate_size": 64, "num_hidden_layers": 4,
            "num_attention_heads": 2, "num_key_value_heads": 1, "head_dim": 32, "vocab_size": 128,
            "full_attention_interval": 2, "linear_num_value_heads": 2, "linear_num_key_heads": 2,
            "linear_key_head_dim": 32, "linear_value_head_dim": 32, "linear_conv_kernel_dim": 4, "rms_norm_eps": 1e-6,
            "tie_word_embeddings": true, "max_position_embeddings": 4096}
            """#
        ),
        (
            "qwen4_exp",
            #"""
            {"model_type": "qwen4_exp", "text_config": {"hidden_size": 64, "num_hidden_layers": 4,
            "num_attention_heads": 4, "num_key_value_heads": 2, "head_dim": 32, "vocab_size": 128, "rms_norm_eps": 1e-6,
            "full_attention_interval": 4, "num_experts": 8, "num_experts_per_tok": 2, "moe_intermediate_size": 32,
            "shared_expert_intermediate_size": 32, "linear_num_key_heads": 2, "linear_num_value_heads": 4,
            "linear_key_head_dim": 16, "linear_value_head_dim": 16, "linear_conv_kernel_dim": 4, "hc_count": 4,
            "hc_lowrank": 16, "indexer_n_heads": 2, "indexer_kv_heads": 1, "indexer_head_dim": 16, "indexer_budget": 8,
            "indexer_compress_ratio": 4, "ngram_size": 3, "heads_per_ngram": 2, "ngram_vocab_size_base": 101,
            "ple_embed_dim": 128, "ple_layer_ids": [1, 2], "eos_token_id": [1, 2],
            "rope_parameters": {"rope_theta": 10000000, "partial_rotary_factor": 0.25}}}
            """#
        ),
    ]

    /// The production runner drives a tiny random `qwen3` model on MLX's CPU device to the same greedy tokens as
    /// mlx-swift-lm's `TokenIterator`. Skipped where MLX cannot build a CPU kernel (`MLXCPUCompile`).
    @Test(.enabled(if: MLXCPUCompile.available, "MLX cannot compile a CPU kernel on this machine"))
    func mlxRunnerMatchesTheLibraryIterator() async throws {
        let config = Data(
            HaloLoaderTests.config.replacingOccurrences(
                of: #", "quantization": {"group_size": 64, "bits": 4}"#, with: ""
            ).utf8)
        try await withError {
            try await Device.withDefaultDevice(.cpu) {
                MLXRandom.seed(7)
                let model = try await LLMTypeRegistry.shared.createModel(configuration: config, modelType: "qwen3")
                eval(model.parameters().flattened().map(\.1))
                let prompt = [3, 17, 42, 99, 5, 61, 7]
                var iterator = try TokenIterator(
                    input: LMInput(tokens: MLXArray(prompt.map(Int32.init))), model: model, processor: nil,
                    sampler: ArgMaxSampler(), prefill: .init(stepSize: 512), maxTokens: 6)
                var expected: [Int] = []
                while let token = iterator.next() { expected.append(token) }

                let output = try await Generator(gate: gate).run(
                    runner: MLXStepRunner(model: model, temperature: 0), prompt: prompt,
                    parameters: GenerationParameters(maxTokens: 6, stopTokens: [], role: .agent, stepTokens: 512))
                #expect(output.tokens == expected)
            }
        }
    }
}

/// Whether MLX's CPU backend can build a fused kernel here. It compiles each fused kernel by running the host C++
/// compiler (`g++` through `xcrun`), which fails on a hosted CI runner whose default Xcode differs from
/// `DEVELOPER_DIR` (PR #39). The probe fuses the same sigmoid and multiply that `silu` uses in the model.
enum MLXCPUCompile {
    static let available: Bool = {
        do {
            return try withError {
                Device.withDefaultDevice(.cpu) {
                    let silu = compile(shapeless: true) { x in x * sigmoid(x) }
                    eval(silu(MLXArray([1, 2, 3, 4] as [Float])))
                    return true
                }
            }
        } catch {
            return false
        }
    }()
}
