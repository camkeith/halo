#if DEBUG
    import CryptoKit
    import Foundation
    import HaloCore
    import Jinja
    import MLXLMCommon

    /// The latency bench behind `make llm-latency`, Debug only: `HaloLLM -HaloGateLatency <model id>
    /// -HaloGateRepeats <n> -HaloGateFixtures <absolute path>` (and `-HaloGateModels <store root>`, as the gate
    /// runner). It drives the service's own `ModelManager`, so a result includes rendering, scheduling, admission,
    /// prefill, decode and streaming. `-HaloGateNoKeep` sends the `ttft` scenarios without a count of removals, so they
    /// keep no prompt state: the arm that tells the cost of keeping from noise (speed-up-answers 2.10). Prints one JSON
    /// line per request: milliseconds, token counts of the committed fixtures and a digest of the greedy output tokens;
    /// never text.
    ///
    /// Each repeat unloads the model first, so nothing is kept from the repeat before and equal digests across
    /// repeats show that the output is deterministic. MLX's cache limit is the one a Mac of the model's tier gets.
    enum LatencyBench {
        static let flag = "-HaloGateLatency"
        static let noKeepFlag = "-HaloGateNoKeep"
        static let systemPrompt = "You answer questions about the owner's meetings. Use only the transcript."
        static let question = "Retell this part of the meeting in order and in detail, speaker by speaker."
        /// Target prompt tokens and the reply limit of each; the 2,000-token prompt also measures 256 decoded tokens.
        static let prompts = [(tokens: 300, reply: 32), (tokens: 2_000, reply: 256), (tokens: 8_000, reply: 32)]
        /// The Ask turn: find the meeting, read it, post to Slack, answer.
        static let askTask = "C05"
        /// Two more questions with the same system prompt and tools, asked after the turn.
        static let nextTasks = ["S03", "D01"]

        /// The smallest Mac of the tier that recommends the model, in GB.
        static let tierMemory: [String: UInt64] = [
            ModelRegistry.qwen35_4B.id: 16, ModelRegistry.qwen35_9B.id: 24,
            ModelRegistry.qwen4_35BA3B3bit.id: 32, ModelRegistry.qwen4_35BA3B.id: 48,
            ModelRegistry.qwen36_35BA3B.id: 48,
        ]

        struct Line: Encodable {
            var model: String
            /// Counts from 1.
            var `repeat`: Int
            /// `load`, `ttft300`, `ttft2000`, `ttft8000`, `ask1` to `ask4` (one model step each), `askTurn`,
            /// or `next1` and `next2` (the first step of another question).
            var scenario: String
            var promptTokens: Int
            /// Prompt tokens an earlier request's state already held.
            var reusedTokens = 0
            var generatedTokens: Int
            /// From the request to the first token, rendering and any load included.
            var ttftMs: Double?
            /// From the request to the reply.
            var wallMs: Double
            /// Tokens after the first over the time they took, streaming included; only for 256 decoded tokens.
            var decodeTokPerSec: Double?
            var loadMs: Int?
            /// The longest use of one tensor to map it for the GPU, on `load`: `longestStepMs` does not see that work.
            var longestMapMs: Double?
            var peakBytes: Int64
            var longestStepMs: Double
            /// Operations per GPU command buffer in effect for this process, or nil where MLX keeps its own default.
            var operationsPerBuffer: Int?
            var digest: String
            /// The Ask task's score, on `askTurn`.
            var passed: Bool?
        }

        /// The last generation's output and when it ended, from the manager's observer.
        final class Observer: @unchecked Sendable {
            private let lock = NSLock()
            private var last: (GenerationOutput, ContinuousClock.Instant)?

            func record(_ output: GenerationOutput) { lock.withLock { last = (output, .now) } }
            func take() -> (GenerationOutput, ContinuousClock.Instant)? {
                lock.withLock {
                    defer { last = nil }
                    return last
                }
            }
        }

        /// The longest mapping of a tensor since the last `take`, from the loader's threads.
        final class Mapping: @unchecked Sendable {
            private let lock = NSLock()
            private var longest: Duration?

            func record(_ duration: Duration) { lock.withLock { longest = max(longest ?? .zero, duration) } }
            func take() -> Duration? {
                lock.withLock {
                    defer { longest = nil }
                    return longest
                }
            }
        }

        /// The lines of one Ask turn and the tokens of its replies.
        actor AskLog {
            var lines: [Line] = []
            var tokens: [Int] = []

            func append(_ line: Line, _ reply: [Int]) {
                lines.append(line)
                tokens += reply
            }
        }

        static func run(_ arguments: [String]) async -> Int32 {
            func value(_ flag: String) -> String? {
                arguments.firstIndex(of: flag).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
            }
            guard let id = value(flag), let spec = GateRunner.specs(arguments)?.first(where: { $0.id == id }),
                let repeats = value("-HaloGateRepeats").flatMap(Int.init), repeats > 0,
                let fixtures = value("-HaloGateFixtures"), fixtures.hasPrefix("/")
            else {
                note(
                    "usage: \(flag) <model id> -HaloGateRepeats <n> -HaloGateFixtures <absolute path> "
                        + "[-HaloGateModels <root>] [-HaloGateSpec <file>] [\(noKeepFlag)]; "
                        + "models: \(ModelRegistry.languageModels.map(\.id))")
                return 2
            }
            guard GateRunner.optimized else {
                note("refused: this binary was built without optimization")
                return 2
            }
            // Must stay before any MLX GPU work in this process: MLX reads `MLX_MAX_OPS_PER_BUFFER` on its first GPU
            // operation and keeps that value, so a buffer length set after it would have no effect (speed-up-answers 3.2). It
            // emulates the buffer length of the model's tier only, not that Mac's chip default or its memory.
            MemoryPolicy.apply(memoryBytes: (tierMemory[id] ?? 48) * HardwareModelTiers.gibibyte)
            let root =
                value("-HaloGateModels").map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? ModelStoreLocation.defaultRoot()
            let suite = "io.github.camkeith.halo.latency.\(UUID().uuidString)"
            defer { UserDefaults().removePersistentDomain(forName: suite) }
            do {
                try await measure(
                    spec, repeats: repeats, root: root, keepsTTFT: !arguments.contains(noKeepFlag),
                    fixtures: try GateRunner.Fixtures(directory: URL(fileURLWithPath: fixtures, isDirectory: true)),
                    defaults: UserDefaults(suiteName: suite) ?? .standard)
                return 0
            } catch {
                note("failed: \(error)")
                return 1
            }
        }

        /// Ask sends a count, so its requests may keep a state. `load` is not an Ask request and keeps nothing anyway.
        static func removals(_ scenario: String, keepsTTFT: Bool) -> Int? {
            keepsTTFT || !scenario.hasPrefix("ttft") ? 0 : nil
        }

        static func measure(
            _ spec: ModelSpec, repeats: Int, root: URL, keepsTTFT: Bool, fixtures: GateRunner.Fixtures,
            defaults: UserDefaults
        ) async throws {
            let observer = Observer()
            let mapping = Mapping()
            let gate = GPUGate()
            var loader = MLXModelLoader(gate: gate.flag)
            loader.onMap = { mapping.record($0) }
            var environment = ModelManager.Environment.production(gate: gate, defaults: defaults, root: root)
            environment.loader = loader
            environment.generationObserver = { observer.record($0) }
            let manager = ModelManager(environment: environment)

            let directory = ModelStoreLocation.installDirectory(for: spec, root: root)
            let tokenizer = try await TokenizerBridge.load(from: directory)
            let chats = try prompts.map { try chat(tokens: $0.tokens, fixtures.notesDevice.transcript, tokenizer) }
            let probe = AskProbe(
                toolbox: fixtures.toolbox, world: fixtures.world,
                format: ToolCallFormat.prompted(in: directory) ?? .json)
            guard let task = fixtures.askDevice.tasks.first(where: { $0.id == askTask }) else {
                throw GateFixtureError.unreadable("ask-device.json")
            }

            // Not measured: the first load calibrates the engine, which a Mac does once.
            let activation = await manager.activate(
                ActivateRequest(spec: spec, slot: .main, initiator: .owner, loadNow: true))
            guard case .ready = activation else { throw GateRunError.notLoaded(spec.id, "\(activation)") }

            /// One streamed request, as Ask sends it. `load` is not an Ask request, so it leaves no prompt for `ttft300`,
            /// which has the same text, to continue from.
            @Sendable func request(
                _ scenario: String, _ index: Int, _ messages: [[String: any Sendable]], tools: [Value]?, maxTokens: Int
            ) async throws -> (Line, LLMResult, [Int]) {
                var request = LLMRequest(
                    role: scenario == "load" ? .rewrite : .agent, messages: [], maxTokens: maxTokens)
                request.removals = removals(scenario, keepsTTFT: keepsTTFT)
                let start = ContinuousClock.now
                let result = try await manager.generate(
                    request,
                    render: { try $0.render(messages, tools: tools) }, events: { _ in })
                let wall = ContinuousClock.now - start
                guard let (output, end) = observer.take(), result.finish != .cancelled else {
                    throw CancellationError()
                }
                var line = Line(
                    model: spec.id, repeat: index, scenario: scenario, promptTokens: output.promptTokens,
                    reusedTokens: output.reusedTokens, generatedTokens: output.tokens.count,
                    ttftMs: output.firstTokenAt.map { ($0 - start).seconds * 1_000 }, wallMs: wall.seconds * 1_000,
                    peakBytes: result.stats.peakBytes, longestStepMs: output.longestStepSeconds * 1_000,
                    operationsPerBuffer: MemoryPolicy.operationsPerBufferInEffect, digest: digest(output.tokens))
                if scenario == "load" { line.loadMs = result.stats.loadMilliseconds }
                if output.tokens.count == 256, let first = output.firstTokenAt {
                    line.decodeTokPerSec = 255 / (end - first).seconds
                }
                return (line, result, output.tokens)
            }

            for index in 1...repeats {
                await manager.unload()
                _ = mapping.take()
                var load = try await request("load", index, chats[0], tools: nil, maxTokens: 1).0
                load.longestMapMs = mapping.take().map { $0.seconds * 1_000 }
                try emit(load)
                for (prompt, messages) in zip(prompts, chats) {
                    let scenario = "ttft\(prompt.tokens)"
                    try emit(try await request(scenario, index, messages, tools: nil, maxTokens: prompt.reply).0)
                }
                let log = AskLog()
                let start = ContinuousClock.now
                let outcome = try await probe.run(task) { messages, tools, maxTokens in
                    let step = await log.lines.count + 1
                    let (line, result, tokens) = try await request(
                        "ask\(step)", index, messages, tools: tools, maxTokens: maxTokens)
                    await log.append(line, tokens)
                    return GateReply(text: result.text, finish: result.finish)
                }
                let wall = ContinuousClock.now - start
                let steps = await log.lines
                for line in steps { try emit(line) }
                try emit(
                    Line(
                        model: spec.id, repeat: index, scenario: "askTurn", promptTokens: steps.last?.promptTokens ?? 0,
                        generatedTokens: steps.reduce(0) { $0 + $1.generatedTokens }, wallMs: wall.seconds * 1_000,
                        peakBytes: steps.map(\.peakBytes).max() ?? 0,
                        longestStepMs: steps.map(\.longestStepMs).max() ?? 0,
                        operationsPerBuffer: MemoryPolicy.operationsPerBufferInEffect, digest: digest(await log.tokens),
                        passed: outcome.passed))
                let tools = try fixtures.toolbox.names(for: task).compactMap { fixtures.toolbox.rendered[$0] }
                for (number, id) in nextTasks.enumerated() {
                    guard let next = fixtures.askDevice.tasks.first(where: { $0.id == id }) else {
                        throw GateFixtureError.unreadable("ask-device.json")
                    }
                    let messages: [[String: any Sendable]] = [
                        ["role": "system", "content": AskProbe.systemPrompt], ["role": "user", "content": next.prompt],
                    ]
                    try emit(try await request("next\(number + 1)", index, messages, tools: tools, maxTokens: 32).0)
                }
            }
            await manager.unload()
        }

        /// A question over as many words of the transcript as fit in `tokens` rendered tokens. The size comes first, so the
        /// three prompts share only the system prompt.
        static func chat(
            tokens: Int, _ transcript: String, _ tokenizer: any ChatTemplateTokenizer
        ) throws -> [[String: any Sendable]] {
            let words = transcript.split(separator: " ")
            func messages(_ count: Int) -> [[String: any Sendable]] {
                [
                    ["role": "system", "content": systemPrompt],
                    [
                        "role": "user",
                        "content": "Part \(tokens).\n" + words.prefix(count).joined(separator: " ") + "\n\n" + question,
                    ],
                ]
            }
            var low = 1
            var high = words.count
            while low < high {
                let middle = (low + high + 1) / 2
                if try tokenizer.render(messages(middle), tools: nil).count <= tokens {
                    low = middle
                } else {
                    high = middle - 1
                }
            }
            return messages(low)
        }

        static func digest(_ tokens: [Int]) -> String {
            let data = Data(tokens.map(String.init).joined(separator: ",").utf8)
            return SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
        }

        static func emit(_ line: Line) throws {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            print(String(decoding: try encoder.encode(line), as: UTF8.self))
        }

        /// Standard output holds JSON lines only.
        static func note(_ message: String) {
            FileHandle.standardError.write(Data("llm latency \(message)\n".utf8))
        }
    }
#endif
