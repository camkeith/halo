import Darwin
import Foundation
import HaloCore
import MLX
import MLXLLM
import MLXLMCommon
import MLXNN

/// Parks a loader thread between chunks while dictation holds the GPU (add-llm-service D7, D9). Called on Halo's
/// loader threads, never on a Swift concurrency thread, so blocking is allowed.
public protocol ChunkGate: Sendable {
    func waitWhileHeld()
}

/// A gate that never holds.
public struct OpenChunkGate: ChunkGate {
    public init() {}
    public func waitWhileHeld() {}
}

/// Reads one byte span of a weight file into memory the loader owns.
public protocol WeightReader: Sendable {
    func read(_ url: URL, offset: Int64, count: Int, into buffer: UnsafeMutableRawPointer) throws
}

/// `pread` on a descriptor opened for each chunk.
public struct PreadWeightReader: WeightReader {
    struct ShortRead: Error {}

    public init() {}

    public func read(_ url: URL, offset: Int64, count: Int, into buffer: UnsafeMutableRawPointer) throws {
        let descriptor = open(url.path(percentEncoded: false), O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw ShortRead() }
        defer { close(descriptor) }
        var done = 0
        while done < count {
            let result = pread(descriptor, buffer + done, count - done, off_t(offset) + off_t(done))
            if result < 0, errno == EINTR { continue }
            guard result > 0 else { throw ShortRead() }
            done += result
        }
    }
}

/// Threads, QoS and chunk size of one load (D7). Background loads (checks, catalog runs) use 2 threads at
/// utility; owner-initiated loads use 4 at userInitiated. A held guard lets each thread finish at most one chunk, or
/// the one use of a tensor it had started (`mapDevice`).
public struct LoaderOptions: Sendable {
    public static let maxChunkBytes = 32 << 20
    public static let background = LoaderOptions(threads: 2, qos: .utility)
    public static let ownerInitiated = LoaderOptions(threads: 4, qos: .userInitiated)

    public var threads: Int
    public var qos: QualityOfService
    public var chunkBytes: Int
    /// The device that uses each tensor once as soon as it is read, so that the first step does not map them all
    /// (`ReadPool.map`). Language models pass `.gpu`.
    public var mapDevice: DeviceType?
    /// Told on a loader thread how long each of those uses took, which is what a key press may wait for.
    public var onMap: (@Sendable (Duration) -> Void)?

    public init(threads: Int, qos: QualityOfService, chunkBytes: Int = LoaderOptions.maxChunkBytes) {
        self.threads = max(1, threads)
        self.qos = qos
        self.chunkBytes = min(max(1, chunkBytes), LoaderOptions.maxChunkBytes)
    }
}

/// A model with its weights in place and `_load`'s wiring rebuilt (D7 step 6). It holds MLX state, so it never
/// leaves the actor that loaded it.
public struct LoadedModel {
    public let model: any LanguageModel
    /// EOS ids, stop strings and the tool-call format.
    public let configuration: ModelConfiguration

    public func messageGenerator(tokenizer: any MLXLMCommon.Tokenizer) -> any MessageGenerator {
        (model as? any LLMModel)?.messageGenerator(tokenizer: tokenizer) ?? DefaultMessageGenerator()
    }
}

/// Halo's bounded loader (D7). mlx-swift-lm's `loadWeights` maps every file and evaluates in one call that cannot
/// pause; this loader reads only the tensors that survive `sanitize`, on its own threads at a chosen QoS, in chunks
/// of at most 32 MiB into page-aligned buffers that MLX wraps without a copy, and checks the gate between chunks.
/// It opens only files listed in the `ModelSpec`. The caller verifies those files first (D6 step 7).
public struct HaloLoader: Sendable {
    public var options: LoaderOptions
    public var gate: any ChunkGate
    public var reader: any WeightReader
    public var registry: ModelTypeRegistry<LanguageModel>

    public init(
        options: LoaderOptions, gate: any ChunkGate = OpenChunkGate(), reader: any WeightReader = PreadWeightReader(),
        registry: ModelTypeRegistry<LanguageModel> = LLMTypeRegistry.shared
    ) {
        self.options = options
        self.gate = gate
        self.reader = reader
        self.registry = registry
    }

    public func load(
        spec: ModelSpec, from directory: URL, isolation: isolated (any Actor)? = #isolation
    ) async throws -> LoadedModel {
        // Step 1: the model from config.json, through the registry the factory uses.
        guard spec.files.contains(where: { $0.path == "config.json" }) else { throw LLMServiceError.malformedSpec }
        let configData = try readManifestFile("config.json", in: directory)
        let base: BaseConfiguration
        do {
            base = try JSONDecoder.json5().decode(BaseConfiguration.self, from: configData)
        } catch { throw LLMServiceError.loadFailed("config.json") }
        let model: any LanguageModel
        do {
            model = try await registry.createModel(configuration: configData, modelType: base.modelType)
        } catch ModelFactoryError.unsupportedModelType {
            throw LLMServiceError.unsupportedArchitecture(base.modelType)
        } catch { throw LLMServiceError.loadFailed("config.json") }

        // Steps 2 and 4: validated headers, placeholders, sanitize; a computed tensor needs a conversion.
        let plan = try plan(model: model, base: base, config: configData, spec: spec, directory: directory)

        // Step 3: read the surviving tensors. Lookup tables stay in their file.
        var weights = try await read(plan.jobs).arrays

        // Step 5: quantization, verified update, the model's own preparation, evaluation per layer group. On the
        // CPU: `prepare` joins projections, and a key press would wait for that work on the GPU. The only GPU work of a
        // load is one addition per tensor while it is read (`ReadPool.map`).
        try withError {
            try Device.withDefaultDevice(.cpu) {
                for (path, table) in plan.tables { weights["\(path).weight"] = table.weight }
                try Self.replace(plan.tables, in: model)
                if let perLayer = plan.quantization {
                    quantize(model: model) { path, _ in
                        weights["\(path).scales"] != nil ? perLayer.quantization(layer: path)?.asTuple : nil
                    }
                }
                try model.update(parameters: ModuleParameters.unflattened(weights), verify: [.all])
                weights = [:]
                try model.prepare()
                let groups = Dictionary(grouping: model.parameters().flattened()) { Self.layerGroup($0.0) }
                for group in groups.values { eval(group.map(\.1)) }
            }
        }

        // Step 6: EOS ids, stop strings and the tool-call format, as `LLMModelFactory._load` builds them.
        var eosTokenIds = Set(base.eosTokenIds?.values ?? [])
        if let text = try? JSONDecoder.json5().decode(TextConfigEOS.self, from: configData) {
            eosTokenIds.formUnion(text.textConfig?.eosTokenIds?.values ?? [])
        }
        var stopStrings = Set<String>()
        if spec.files.contains(where: { $0.path == "generation_config.json" }) {
            let data = try readManifestFile("generation_config.json", in: directory)
            if let generation = try? JSONDecoder.json5().decode(GenerationConfigFile.self, from: data) {
                if let ids = generation.eosTokenIds?.values { eosTokenIds = Set(ids) }
                stopStrings = generation.stopStrings
            }
        }
        let configuration = ModelConfiguration(
            directory: directory, stopStrings: stopStrings, eosTokenIds: eosTokenIds,
            toolCallFormat: model.toolCallFormat)
        return LoadedModel(model: model, configuration: configuration)
    }

    struct TextConfigEOS: Decodable {
        struct Text: Decodable {
            var eosTokenIds: IntOrIntArray?
            enum CodingKeys: String, CodingKey { case eosTokenIds = "eos_token_id" }
        }
        var textConfig: Text?
        enum CodingKeys: String, CodingKey { case textConfig = "text_config" }
    }

    private func readManifestFile(_ path: String, in directory: URL) throws -> Data {
        do { return try Data(contentsOf: directory.appending(path: path)) } catch {
            throw LLMServiceError.loadFailed(path)
        }
    }

    /// What a load does with the checkpoint: the tensors to read, the lookup tables to map (by module path) and the
    /// quantization settings `prepareCheckpoint` returned.
    struct Plan {
        var jobs: [ReadJob]
        var tables: [String: FileBackedEmbedding]
        var quantization: BaseConfiguration.PerLayerQuantization?
    }

    /// Validates every listed safetensors header, runs `prepareCheckpoint` (and so `sanitize`) over unevaluated
    /// placeholders of the declared shapes and dtypes, and maps each surviving key to the span it passes through
    /// unchanged.
    func plan(
        model: any LanguageModel, base: BaseConfiguration, config: Data, spec: ModelSpec, directory: URL
    ) throws -> Plan {
        let excluded = model.excludedCheckpointNamespaces.map { $0 + "." }
        var placeholders: [String: MLXArray] = [:]
        var sources: [ObjectIdentifier: ReadJob] = [:]
        var metadata: [String: String] = [:]
        // Every placeholder stays alive until the mapping is done, so no object identifier is reused.
        var keepAlive: [MLXArray] = []
        for file in spec.files where file.path.hasSuffix(".safetensors") {
            let url = directory.appending(path: file.path)
            let header = try SafetensorsHeader.read(url, label: file.path)
            if metadata.isEmpty { metadata = header.metadata }
            for (name, tensor) in header.tensors where !excluded.contains(where: name.hasPrefix) {
                let placeholder = try withError { MLXArray.zeros(tensor.shape, dtype: tensor.dtype.mlx) }
                keepAlive.append(placeholder)
                placeholders[name] = placeholder
                sources[ObjectIdentifier(placeholder)] = ReadJob(key: name, url: url, label: file.path, tensor: tensor)
            }
        }
        let checkpoint = try withError {
            try model.prepareCheckpoint(
                ModelCheckpoint(
                    weights: placeholders, metadata: metadata, perLayerQuantization: base.perLayerQuantization))
        }
        var jobs: [String: ReadJob] = [:]
        for (key, value) in checkpoint.weights {
            guard var job = sources[ObjectIdentifier(value)] else { throw LLMServiceError.needsConversion }
            job.key = key
            jobs[key] = job
        }
        withExtendedLifetime(keepAlive) {}

        var tables: [String: FileBackedEmbedding] = [:]
        let vocabularySize = LookupTable.vocabularySize(config)
        if jobs.values.contains(where: { LookupTable.contains($0.tensor, vocabularySize: vocabularySize) }) {
            for (path, module) in model.namedModules() {
                let parts = LookupTable.parts.compactMap { jobs["\(path).\($0)"] }
                guard let module = module as? Embedding, parts.count == LookupTable.parts.count,
                    parts.allSatisfy({ LookupTable.contains($0.tensor, vocabularySize: vocabularySize) }),
                    let quantization = checkpoint.perLayerQuantization?.quantization(layer: path)
                else { continue }
                tables[path] = try withError {
                    try FileBackedEmbedding(replacing: module, tensors: parts, quantization: quantization)
                }
                for part in LookupTable.parts { jobs["\(path).\(part)"] = nil }
            }
        }
        return Plan(jobs: Array(jobs.values), tables: tables, quantization: checkpoint.perLayerQuantization)
    }

    /// Replaces the modules at `tables`' paths, each through its closest parent module: an update of the whole model
    /// refuses an array whose first elements do not change.
    static func replace(_ tables: [String: FileBackedEmbedding], in model: Module) throws {
        let modules = Dictionary(model.namedModules(), uniquingKeysWith: { first, _ in first })
        var updates: [String: [(String, Module)]] = [:]
        for (path, table) in tables {
            var parent = path.split(separator: ".")
            repeat { parent.removeLast() } while !parent.isEmpty && modules[parent.joined(separator: ".")] == nil
            let name = path.split(separator: ".").dropFirst(parent.count).joined(separator: ".")
            updates[parent.joined(separator: "."), default: []].append((name, table))
        }
        for (path, update) in updates {
            try (path.isEmpty ? model : modules[path])?.update(
                modules: ModuleChildren.unflattened(update), verify: .none)
        }
    }

    /// `model.layers.3.mlp.up_proj.weight` evaluates with `model.layers.3`; keys without an index by their first part.
    static func layerGroup(_ key: String) -> String {
        let parts = key.split(separator: ".")
        if let index = parts.firstIndex(where: { $0.allSatisfy(\.isNumber) }) {
            return parts[...index].joined(separator: ".")
        }
        return String(parts.first ?? "")
    }

    private func read(_ jobs: [ReadJob], isolation: isolated (any Actor)? = #isolation) async throws -> ReadArrays {
        guard !jobs.isEmpty else { return ReadArrays(arrays: [:]) }
        let options = options
        let gate = gate
        let reader = reader
        return try await withCheckedThrowingContinuation { continuation in
            let threadCount = min(options.threads, jobs.count)
            let pool = ReadPool(
                jobs: jobs, threads: threadCount, options: options, gate: gate, reader: reader,
                continuation: continuation)
            for _ in 0..<threadCount {
                let thread = Thread { pool.run() }
                thread.qualityOfService = options.qos
                thread.name = "halo.llm.loader"
                thread.start()
            }
        }
    }
}

struct ReadJob: Sendable {
    var key: String
    var url: URL
    var label: String
    var tensor: SafetensorsHeader.Tensor
}

/// MLX arrays built on loader threads and handed over once, when every thread has finished.
struct ReadArrays: @unchecked Sendable {
    var arrays: [String: MLXArray]
}

/// The loader's work queue. Each thread takes the next tensor, reads it chunk by chunk into a 16 KiB-aligned
/// `vm_allocate` buffer (checking the gate before every chunk) and wraps it; MLX copies only a length Metal
/// declines, on this thread. The last thread to finish resumes the caller.
private final class ReadPool: @unchecked Sendable {
    private let jobs: [ReadJob]
    private let options: LoaderOptions
    private let gate: any ChunkGate
    private let reader: any WeightReader
    private let lock = NSLock()
    private var next = 0
    private var running: Int
    private var arrays: [String: MLXArray] = [:]
    private var failure: (any Error)?
    private var continuation: CheckedContinuation<ReadArrays, any Error>?

    init(
        jobs: [ReadJob], threads: Int, options: LoaderOptions, gate: any ChunkGate, reader: any WeightReader,
        continuation: CheckedContinuation<ReadArrays, any Error>
    ) {
        self.jobs = jobs
        self.running = threads
        self.options = options
        self.gate = gate
        self.reader = reader
        self.continuation = continuation
    }

    func run() {
        while let job = take() {
            do {
                let array = try read(job)
                if let device = options.mapDevice { try map(array, on: device) }
                lock.withLock { arrays[job.key] = array }
            } catch {
                lock.withLock { failure = failure ?? error }
            }
        }
        let finished: (CheckedContinuation<ReadArrays, any Error>, Result<ReadArrays, any Error>)? = lock.withLock {
            running -= 1
            guard running == 0, let continuation else { return nil }
            self.continuation = nil
            defer { arrays = [:] }
            return (continuation, failure.map { .failure($0) } ?? .success(ReadArrays(arrays: arrays)))
        }
        if let (continuation, result) = finished { continuation.resume(with: result) }
    }

    private func take() -> ReadJob? {
        lock.withLock {
            guard failure == nil, next < jobs.count else { return nil }
            defer { next += 1 }
            return jobs[next]
        }
    }

    /// macOS maps a buffer for the GPU when a command buffer first uses it. For a whole model that takes about a
    /// second of the first step, which nothing can interrupt. One addition per tensor does it while the other threads
    /// read, and the gate is checked before each.
    private func map(_ array: MLXArray, on device: DeviceType) throws {
        guard array.size > 0 else { return }
        gate.waitWhileHeld()
        let start = ContinuousClock.now
        try withError {
            let stream: StreamOrDevice = device == .gpu ? .gpu : .cpu
            let element = asStrided(array, [1], strides: [1], offset: 0, stream: stream)
            eval(add(element, element, stream: stream))
        }
        options.onMap?(.now - start)
    }

    private func read(_ job: ReadJob) throws -> MLXArray {
        let size = Int(job.tensor.byteCount)
        let rounded = vm_size_t(max(16_384, (size + 16_383) / 16_384 * 16_384))
        var address: vm_address_t = 0
        guard vm_allocate(mach_task_self_, &address, rounded, VM_FLAGS_ANYWHERE) == KERN_SUCCESS,
            let pointer = UnsafeMutableRawPointer(bitPattern: UInt(address))
        else { throw LLMServiceError.loadFailed("memory") }
        var done = 0
        do {
            while done < size {
                gate.waitWhileHeld()
                let count = min(options.chunkBytes, size - done)
                try reader.read(
                    job.url, offset: job.tensor.fileOffset + Int64(done), count: count, into: pointer + done)
                done += count
            }
        } catch {
            vm_deallocate(mach_task_self_, address, rounded)
            throw LLMServiceError.loadFailed(job.label)
        }
        return MLXArray(rawPointer: pointer, job.tensor.shape, dtype: job.tensor.dtype.mlx) {
            vm_deallocate(mach_task_self_, address, rounded)
        }
    }
}

extension SafetensorsHeader.DType {
    var mlx: DType {
        switch self {
        case .bool: .bool
        case .uint8: .uint8
        case .int8: .int8
        case .uint16: .uint16
        case .int16: .int16
        case .uint32: .uint32
        case .int32: .int32
        case .uint64: .uint64
        case .int64: .int64
        case .float16: .float16
        case .bfloat16: .bfloat16
        case .float32: .float32
        case .float64: .float64
        }
    }
}
