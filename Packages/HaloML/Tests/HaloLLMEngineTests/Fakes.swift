import Foundation
import HaloCore
import Synchronization
import Testing

import enum MLXLMCommon.ToolCallFormat

@testable import HaloLLMEngine

/// The fixture tokenizer (byte-level, one token per byte; `<|im_end|>` is 258), shared by the fakes.
enum FixtureTokenizer {
    static let imEnd = 258

    static func load() async throws -> TokenizerBridge {
        try await TokenizerBridge.load(from: Bundle.module.resourceURL!.appending(path: "Fixtures/tiny-tokenizer"))
    }

    static func tokens(_ text: String) -> [Int] { text.utf8.map(Int.init) }
}

/// A clock the test moves by hand. `sleep` returns once the clock passes its deadline, or throws when cancelled.
final class ManualClock: Sendable {
    private struct Sleeper {
        let deadline: ContinuousClock.Instant
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let state = Mutex<(now: ContinuousClock.Instant, sleepers: [UUID: Sleeper])>((.now, [:]))

    var now: @Sendable () -> ContinuousClock.Instant { { self.state.withLock { $0.now } } }

    var sleep: @Sendable (Duration) async throws -> Void { { try await self.wait($0) } }

    var sleeperCount: Int { state.withLock { $0.sleepers.count } }

    func wait(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let resumeNow = state.withLock { state in
                    let deadline = state.now + duration
                    if deadline <= state.now || Task.isCancelled { return true }
                    state.sleepers[id] = Sleeper(deadline: deadline, continuation: continuation)
                    return false
                }
                if resumeNow {
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        continuation.resume()
                    }
                }
            }
        } onCancel: {
            state.withLock { $0.sleepers.removeValue(forKey: id) }?.continuation.resume(throwing: CancellationError())
        }
    }

    func advance(by duration: Duration) {
        let due = state.withLock { state in
            state.now += duration
            let now = state.now
            let due = state.sleepers.filter { $0.value.deadline <= now }
            for id in due.keys { state.sleepers[id] = nil }
            return due.values.map(\.continuation)
        }
        for continuation in due { continuation.resume() }
    }
}

/// Records every step of every runner, tagged by the runner's creation number.
final class StepLog: Sendable {
    enum Step: Equatable {
        case prefill(runner: Int, tokens: Int)
        case decode(runner: Int)

        var runner: Int {
            switch self {
            case .prefill(let runner, _), .decode(let runner): runner
            }
        }
    }

    private let steps = Mutex<[Step]>([])
    private let created = Mutex(0)
    /// Called at the start of every step with the runner number and the step count so far; tests block in it.
    let onStep = Mutex<(@Sendable (Int, Int) -> Void)?>(nil)
    /// Seconds each step blocks its thread, so steps take real time.
    let stepSeconds = Mutex(0.0)
    /// Copies of a runner's state made and started from: the work kept prompt states cost.
    let checkpoints = Mutex(0)
    let restores = Mutex(0)

    var all: [Step] { steps.withLock { $0 } }

    func newRunner() -> Int {
        created.withLock {
            $0 += 1
            return $0
        }
    }

    var runnerCount: Int { created.withLock { $0 } }

    func record(_ step: Step) {
        let count = steps.withLock {
            $0.append(step)
            return $0.count
        }
        onStep.withLock { $0 }?(step.runner, count)
        let seconds = stepSeconds.withLock { $0 }
        if seconds > 0 { Thread.sleep(forTimeInterval: seconds) }
    }

    func steps(of runner: Int) -> [Step] { all.filter { $0.runner == runner } }
}

/// Decodes `reply` then the turn end, recording every step.
final class FakeRunner: StepRunner {
    let number: Int
    let log: StepLog
    let reply: [Int]
    /// What the runner has read, a restored start included.
    private(set) var read: [Int] = []
    private var decoded = 0

    init(log: StepLog, reply: [Int]) {
        self.log = log
        self.reply = reply
        number = log.newRunner()
    }

    func prefill(_ tokens: ArraySlice<Int>) throws {
        log.record(.prefill(runner: number, tokens: tokens.count))
        read += tokens
    }

    func decode(after token: Int) throws -> Int {
        log.record(.decode(runner: number))
        read.append(token)
        defer { decoded += 1 }
        return decoded < reply.count ? reply[decoded] : FixtureTokenizer.imEnd
    }

    private final class Checkpoint: RunnerCheckpoint {
        let read: [Int]
        init(read: [Int]) { self.read = read }
    }

    func checkpoint() -> (any RunnerCheckpoint)? {
        log.checkpoints.withLock { $0 += 1 }
        return Checkpoint(read: read)
    }

    func restore(_ checkpoint: any RunnerCheckpoint) {
        log.restores.withLock { $0 += 1 }
        read = (checkpoint as! Checkpoint).read
    }
}

/// How many fake models anything still refers to, and the most at one time.
final class ModelsInMemory: Sendable {
    private let state = Mutex((now: 0, most: 0))
    var most: Int { state.withLock { $0.most } }
    func change(by count: Int) {
        state.withLock {
            $0.now += count
            $0.most = max($0.most, $0.now)
        }
    }
}

final class FakeResidentModel: ResidentModel {
    let spec: ModelSpec
    let bytes: Int64
    let kvBytesPerToken: Int64 = 1_000
    let tokenizer: any ChatTemplateTokenizer
    let stopTokens: Set<Int> = [FixtureTokenizer.imEnd]
    let log: StepLog
    let reply: [Int]
    let toolCallFormat: ToolCallFormat?
    let inMemory: ModelsInMemory

    init(
        spec: ModelSpec, tokenizer: any ChatTemplateTokenizer, log: StepLog, reply: [Int],
        toolCallFormat: ToolCallFormat?, inMemory: ModelsInMemory
    ) {
        self.inMemory = inMemory
        inMemory.change(by: 1)
        self.spec = spec
        self.tokenizer = tokenizer
        self.log = log
        self.reply = reply
        self.toolCallFormat = toolCallFormat
        bytes = spec.files.reduce(0) { $0 + $1.size }
    }

    deinit { inMemory.change(by: -1) }

    func makeRunner(temperature: Double) -> any StepRunner { FakeRunner(log: log, reply: reply) }

    func fillerTokens(count: Int) -> [Int] { (0..<count).map { 97 + $0 % 26 } }
}

/// Loads `FakeResidentModel`s. Predicted bytes are the manifest's byte count; a model id in `failing` fails.
final class FakeLoader: ModelLoading {
    let tokenizer: TokenizerBridge
    let log: StepLog
    let reply = Mutex(FixtureTokenizer.tokens("OK"))
    /// The fixture's template teaches no calls, so tests that need them name the dialect here.
    let toolCallFormat = Mutex<ToolCallFormat?>(nil)
    let failing = Mutex<Set<String>>([])
    let loads = Mutex<[String]>([])
    let inMemory = ModelsInMemory()
    /// Called when a load starts, with the model's id.
    let willLoad = Mutex<@Sendable (String) async -> Void>({ _ in })
    let architectureChecks = Recorder<String>()
    let embedSteps = Recorder<[Int]>()
    let willEmbedStep = Mutex<@Sendable () -> Void>({})

    init(tokenizer: TokenizerBridge, log: StepLog) {
        self.tokenizer = tokenizer
        self.log = log
    }

    func unsupportedArchitecture(spec: ModelSpec, directory: URL) async -> String? {
        architectureChecks.append(spec.id)
        return nil
    }

    func predictedBytes(spec: ModelSpec, directory: URL, context: Int) -> Int64 {
        spec.files.reduce(0) { $0 + $1.size }
    }

    func tokenizer(directory: URL) async throws -> any ChatTemplateTokenizer { tokenizer }

    func load(
        spec: ModelSpec, directory: URL, initiator: LoadInitiator, isolation: isolated (any Actor)?
    ) async throws -> any ResidentModel {
        if failing.withLock({ $0.contains(spec.id) }) { throw LLMServiceError.loadFailed(spec.id) }
        loads.withLock { $0.append(spec.id) }
        await willLoad.withLock { $0 }(spec.id)
        return FakeResidentModel(
            spec: spec, tokenizer: tokenizer, log: log, reply: reply.withLock { $0 },
            toolCallFormat: toolCallFormat.withLock { $0 }, inMemory: inMemory)
    }

    func loadEmbedder(
        spec: ModelSpec, directory: URL, initiator: LoadInitiator, isolation: isolated (any Actor)?
    ) async throws -> any ResidentEmbedder {
        if failing.withLock({ $0.contains(spec.id) }) { throw LLMServiceError.loadFailed(spec.id) }
        loads.withLock { $0.append(spec.id) }
        return FakeEmbedder { [weak self] lengths in
            self?.willEmbedStep.withLock { $0 }()
            self?.embedSteps.append(lengths)
        }
    }
}

/// Each text's vector is its UTF-8 length, then zeros. `onStep` sees every step's input lengths.
final class FakeEmbedder: ResidentEmbedder {
    private let onStep: @Sendable ([Int]) -> Void

    init(onStep: @escaping @Sendable ([Int]) -> Void) { self.onStep = onStep }

    func tokens(_ text: String, purpose: EmbeddingPurpose) -> [Int] { FixtureTokenizer.tokens(text) }

    func embed(_ inputs: [[Int]], dimensions: Int) throws -> [[Float]] {
        onStep(inputs.map(\.count))
        return inputs.map { [Float($0.count)] + [Float](repeating: 0, count: dimensions - 1) }
    }
}

final class FakeMemory: MemoryProbe {
    let memoryBytes: UInt64
    let workingSetBytes: UInt64
    let free: Mutex<Int64>

    init(gibibytes: UInt64, free: Int64 = 1 << 40) {
        memoryBytes = gibibytes * HardwareModelTiers.gibibyte
        workingSetBytes = memoryBytes * 3 / 4
        self.free = Mutex(free)
    }

    func freeBytes() -> Int64 { free.withLock { $0 } }
}

final class FakeTransaction: TransactionHook {
    let events = Recorder<String>()
    func begin() { events.append("begin") }
    func end() { events.append("end") }
}

/// An append-only list shared across tasks.
final class Recorder<Element: Sendable>: Sendable {
    private let items = Mutex<[Element]>([])
    var all: [Element] { items.withLock { $0 } }
    func append(_ item: Element) { items.withLock { $0.append(item) } }
}

/// Something a test sets later for the fakes to call.
final class Hook: Sendable {
    let run = Mutex<@Sendable () -> Void>({})
}

/// A model spec with one weight file of `bytes` and well-formed hashes; the fake verifier never reads it.
func fakeSpec(_ name: String, bytes: Int64) -> ModelSpec {
    ModelSpec(
        id: "test/\(name)", repo: "test/\(name)", revision: String(repeating: "a", count: 40),
        files: [ModelFile(path: "model.safetensors", size: bytes, sha256: String(repeating: "0", count: 64))],
        license: "Apache-2.0", attribution: "test")
}

/// A manager over fakes. The verifier finds no stamp and its hash always passes.
final class Harness: @unchecked Sendable {  // Immutable after init; UserDefaults is thread-safe.
    let log: StepLog
    let loader: FakeLoader
    let memory: FakeMemory
    let transaction: FakeTransaction
    let gate: GPUGate
    let defaults: UserDefaults
    let exits: Recorder<Int32>
    /// One entry each time the manager cleared MLX's cache.
    let cacheClears: Recorder<Bool>
    /// Called when the manager clears MLX's cache, so a test can hand out the memory that frees.
    let onCacheClear: Hook
    let generationDiagnostics = Recorder<String>()
    let manager: ModelManager

    init(
        gibibytes: UInt64 = 48, clock: ManualClock? = nil, verifier: ServiceVerifier? = nil,
        loader: FakeLoader? = nil, guardNow: (@Sendable () -> ContinuousClock.Instant)? = nil,
        onExit: @escaping @Sendable () -> Void = {}
    ) async throws {
        let tokenizer = try await FixtureTokenizer.load()
        let log = StepLog()
        self.log = log
        let transaction = FakeTransaction()
        self.transaction = transaction
        let exits = Recorder<Int32>()
        self.exits = exits
        let memory = FakeMemory(gibibytes: gibibytes)
        self.memory = memory
        var now: @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
        var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        if let clock {
            now = clock.now
            sleep = clock.sleep
        }
        let gate = GPUGate(now: guardNow ?? now, watchdogInterval: nil)
        self.gate = gate
        let defaults = UserDefaults(suiteName: "HaloLLMEngineTests-\(UUID())")!
        self.defaults = defaults
        let loader = loader ?? FakeLoader(tokenizer: tokenizer, log: log)
        self.loader = loader
        let cacheClears = Recorder<Bool>()
        self.cacheClears = cacheClears
        let onCacheClear = Hook()
        self.onCacheClear = onCacheClear
        var environment = ModelManager.Environment(
            loader: loader,
            verifier: verifier
                ?? ServiceVerifier(
                    root: FileManager.default.temporaryDirectory.appending(path: "HaloLLMEngineTests-\(UUID())"),
                    hash: { _, _, _ in }),
            memory: memory, transaction: transaction, gate: gate,
            mlx: MLXMemoryHooks(clearCache: {
                cacheClears.append(true)
                onCacheClear.run.withLock { $0 }()
            }),
            machine: MachineInfo(chip: "Test", memoryGB: 48),
            defaults: ServiceDefaults(defaults), now: now, sleep: sleep,
            exit: { code in
                onExit()
                exits.append(code)
            })
        environment.generationDiagnostic = { [generationDiagnostics] in generationDiagnostics.append($0) }
        manager = ModelManager(environment: environment)
    }

    func residency() async -> [String: ModelSlot] {
        var result: [String: ModelSlot] = [:]
        for entry in await manager.status().residency {
            if case .resident = entry.state { result[entry.modelID] = entry.slot }
        }
        return result
    }
}

func eventually(
    _ message: String = "condition never became true", _ condition: @Sendable () async -> Bool
) async {
    let deadline = ContinuousClock.now + waitLimit(.seconds(10))
    while ContinuousClock.now < deadline {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    Issue.record(Comment(rawValue: message))
}

func userMessage(_ text: String) -> [LLMMessage] { [LLMMessage(role: .user, content: text)] }
