import Foundation
import HaloCore
import MLX
import MLXLLM
import MLXLMCommon
import MLXNN
import Synchronization
import Testing

@testable import HaloLLMEngine

/// Halo's loader against mlx-swift-lm's `loadWeights` on a tiny synthetic `qwen3` model (add-llm-service D7,
/// task 5.3). MLX runs on its CPU device inside `withError`; nothing here evaluates on the GPU or reads a real model.
@Suite(.serialized) final class HaloLoaderTests {
    static let config = """
        {"model_type": "qwen3", "hidden_size": 64, "num_hidden_layers": 2, "intermediate_size": 128,
         "num_attention_heads": 4, "num_key_value_heads": 2, "head_dim": 16, "rms_norm_eps": 1e-6,
         "vocab_size": 256, "rope_theta": 1000000, "tie_word_embeddings": true, "max_position_embeddings": 512,
         "eos_token_id": 255, "quantization": {"group_size": 64, "bits": 4}}
        """
    /// Not a parameter of a tied-embedding Qwen3: `sanitize` drops it.
    static let droppedKey = "lm_head.weight"

    let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "HaloLoaderTests-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    static func spec(_ paths: [String]) -> ModelSpec {
        ModelSpec(
            id: "test/tiny", repo: "test/tiny", revision: String(repeating: "a", count: 40),
            files: paths.map { ModelFile(path: $0, size: 0, sha256: String(repeating: "0", count: 64)) },
            license: "Apache-2.0", attribution: "test")
    }

    static var tinySpec: ModelSpec { spec(["config.json", "model.safetensors"]) }

    /// Writes config.json and a quantized random model (plus the dropped tensor) into `directory`.
    func writeTinyModel() async throws {
        try Data(Self.config.utf8).write(to: directory.appending(path: "config.json"))
        try await withError {
            try await Device.withDefaultDevice(.cpu) {
                let source = try await LLMTypeRegistry.shared.createModel(
                    configuration: Data(Self.config.utf8), modelType: "qwen3")
                quantize(model: source, groupSize: 64, bits: 4)
                var arrays = Dictionary(uniqueKeysWithValues: source.parameters().flattened())
                arrays[Self.droppedKey] = MLXRandom.normal([256, 64])
                eval(Array(arrays.values))
                try save(
                    arrays: arrays, metadata: ["format": "mlx"], url: directory.appending(path: "model.safetensors"))
            }
        }
    }

    static func parameters(_ model: any LanguageModel) -> [String: MLXArray] {
        Dictionary(uniqueKeysWithValues: model.parameters().flattened())
    }

    static func bytes(_ array: MLXArray) -> Data { array.asData(access: .copy).data }

    @Test func matchesLoadWeightsBitForBit() async throws {
        try await writeTinyModel()
        try await withError {
            try await Device.withDefaultDevice(.cpu) {
                let halo = try await HaloLoader(options: .background).load(spec: Self.tinySpec, from: directory)
                let reference = try await LLMTypeRegistry.shared.createModel(
                    configuration: Data(Self.config.utf8), modelType: "qwen3")
                let base = try JSONDecoder.json5().decode(BaseConfiguration.self, from: Data(Self.config.utf8))
                try await loadWeights(
                    modelDirectory: directory, model: reference, perLayerQuantization: base.perLayerQuantization)

                let ours = Self.parameters(halo.model)
                let theirs = Self.parameters(reference)
                #expect(ours.count == theirs.count)
                #expect(ours.keys.contains { $0.hasSuffix(".scales") })
                for (key, value) in theirs {
                    let mine = try #require(ours[key], "\(key) missing")
                    #expect(mine.dtype == value.dtype, "\(key)")
                    #expect(mine.shape == value.shape, "\(key)")
                    #expect(Self.bytes(mine) == Self.bytes(value), "\(key)")
                }
                #expect(halo.configuration.eosTokenIds == [255])
            }
        }
    }

    @Test func neverReadsADroppedTensor() async throws {
        try await writeTinyModel()
        let reader = RecordingReader()
        try await withError {
            try await Device.withDefaultDevice(.cpu) {
                _ = try await HaloLoader(options: .ownerInitiated, reader: reader)
                    .load(spec: Self.tinySpec, from: directory)
            }
        }
        let header = try SafetensorsHeader.read(directory.appending(path: "model.safetensors"), label: "model")
        let dropped = try #require(header.tensors[Self.droppedKey])
        let reads = reader.reads
        #expect(!reads.isEmpty)
        for read in reads {
            let overlaps =
                read.offset < dropped.fileOffset + dropped.byteCount
                && dropped.fileOffset < read.offset + Int64(read.count)
            #expect(!overlaps)
        }
        let readBytes = reads.reduce(Int64(0)) { $0 + Int64($1.count) }
        let kept = header.tensors.filter { $0.key != Self.droppedKey }.values.reduce(Int64(0)) { $0 + $1.byteCount }
        #expect(readBytes == kept)
    }

    @Test func heldGateStopsReadsUntilReleased() async throws {
        try await writeTinyModel()
        let reader = RecordingReader()
        let gate = HoldAfterFirstChunk()
        let loader = HaloLoader(
            options: LoaderOptions(threads: 1, qos: .utility, chunkBytes: 1024), gate: gate, reader: reader)
        let spec = Self.tinySpec
        let directory = directory
        let load = Task {
            try await withError {
                try await Device.withDefaultDevice(.cpu) {
                    _ = try await loader.load(spec: spec, from: directory)
                }
            }
        }
        let deadline = ContinuousClock.now + waitLimit(.seconds(10))
        while !gate.isParked, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(gate.isParked)
        try await Task.sleep(for: .milliseconds(200))
        #expect(reader.reads.count == 1)
        gate.release()
        try await load.value
        #expect(reader.reads.count > 1)
    }

    /// Every tensor is used once after its reads, and dictation can stop that too.
    @Test func checksTheGateBeforeItMapsATensor() async throws {
        try await writeTinyModel()
        let reader = RecordingReader()
        let gate = CountingGate()
        var options = LoaderOptions.background
        options.mapDevice = .cpu
        try await withError {
            try await Device.withDefaultDevice(.cpu) {
                _ = try await HaloLoader(options: options, gate: gate, reader: reader)
                    .load(spec: Self.tinySpec, from: directory)
            }
        }
        // The tiny model's tensors are smaller than a chunk, so each has one read.
        #expect(!reader.reads.isEmpty)
        #expect(gate.count.load(ordering: .relaxed) == 2 * reader.reads.count)
    }

    /// A key pressed after a tensor's last read stops the loader before it submits the use of that tensor.
    @Test func aHeldGateStopsAMappingUntilReleased() async throws {
        try await writeTinyModel()
        let reader = RecordingReader()
        let gate = HoldAfterFirstChunk()
        let maps = CountingGate()
        var options = LoaderOptions(threads: 1, qos: .utility)
        options.mapDevice = .cpu
        options.onMap = { _ in maps.waitWhileHeld() }
        let loader = HaloLoader(options: options, gate: gate, reader: reader)
        let spec = Self.tinySpec
        let directory = directory
        let load = Task {
            try await withError {
                try await Device.withDefaultDevice(.cpu) {
                    _ = try await loader.load(spec: spec, from: directory)
                }
            }
        }
        let deadline = ContinuousClock.now + waitLimit(.seconds(10))
        while !gate.isParked, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(gate.isParked)
        // The first tensor is smaller than a chunk: it is read whole, and not used yet.
        #expect(reader.reads.count == 1)
        #expect(maps.count.load(ordering: .relaxed) == 0)
        gate.release()
        try await load.value
        #expect(maps.count.load(ordering: .relaxed) == reader.reads.count)
    }

    /// Only a language model's load maps for the GPU; the reads behave as before.
    @Test func aLanguageModelLoadsWithItsTensorsMappedOnTheGPU() {
        let loader = MLXModelLoader(gate: OpenChunkGate())
        for initiator in [LoadInitiator.owner, .background] {
            let options = loader.options(initiator)
            let base: LoaderOptions = initiator == .owner ? .ownerInitiated : .background
            #expect(options.mapDevice == .gpu)
            #expect(options.threads == base.threads)
            #expect(options.qos == base.qos)
            #expect(base.mapDevice == nil)
        }
    }

    @Test func refusesASanitizeThatComputesATensor() async throws {
        try Data(#"{"model_type": "halo_stacking"}"#.utf8).write(to: directory.appending(path: "config.json"))
        try withError {
            try Device.withDefaultDevice(.cpu) {
                try save(
                    arrays: ["a": MLXArray([1, 2, 3, 4] as [Float]), "b": MLXArray([5, 6, 7, 8] as [Float])],
                    url: directory.appending(path: "model.safetensors"))
            }
        }
        let registry = ModelTypeRegistry<LanguageModel>(creators: ["halo_stacking": { _ in StackingModel() }])
        let loader = HaloLoader(options: .background, reader: RecordingReader(), registry: registry)
        await #expect(throws: LLMServiceError.needsConversion) {
            try await withError {
                try await Device.withDefaultDevice(.cpu) {
                    _ = try await loader.load(spec: Self.tinySpec, from: directory)
                }
            }
        }
    }

    @Test func refusesAnUnregisteredArchitecture() async throws {
        try Data(#"{"model_type": "halo_unknown"}"#.utf8).write(to: directory.appending(path: "config.json"))
        await #expect(throws: LLMServiceError.unsupportedArchitecture("halo_unknown")) {
            _ = try await HaloLoader(options: .background).load(spec: Self.tinySpec, from: directory)
        }
    }

    @Test func refusesAMalformedHeaderBeforeReading() async throws {
        try Data(Self.config.utf8).write(to: directory.appending(path: "config.json"))
        var length = UInt64(1 << 20).littleEndian
        try Data(bytes: &length, count: 8).write(to: directory.appending(path: "model.safetensors"))
        let reader = RecordingReader()
        await #expect(throws: LLMServiceError.integrity("model.safetensors")) {
            try await withError {
                try await Device.withDefaultDevice(.cpu) {
                    _ = try await HaloLoader(options: .background, reader: reader)
                        .load(spec: Self.tinySpec, from: directory)
                }
            }
        }
        #expect(reader.reads.isEmpty)
    }

    @Test func groupsParametersByLayer() {
        #expect(HaloLoader.layerGroup("model.layers.3.mlp.up_proj.weight") == "model.layers.3")
        #expect(
            HaloLoader.layerGroup("language_model.model.layers.12.self_attn.q_proj.scales")
                == "language_model.model.layers.12")
        #expect(HaloLoader.layerGroup("model.embed_tokens.weight") == "model")
    }

    @Test func optionsMatchTheDesign() {
        #expect(LoaderOptions.background.threads == 2)
        #expect(LoaderOptions.background.qos == .utility)
        #expect(LoaderOptions.ownerInitiated.threads == 4)
        #expect(LoaderOptions.ownerInitiated.qos == .userInitiated)
        #expect(LoaderOptions.background.chunkBytes == 32 << 20)
        #expect(LoaderOptions(threads: 1, qos: .utility, chunkBytes: 64 << 20).chunkBytes == 32 << 20)
    }
}

/// Never holds; counts how often it was asked.
final class CountingGate: ChunkGate {
    let count = Atomic<Int>(0)
    func waitWhileHeld() { count.add(1, ordering: .relaxed) }
}

/// Records every span the loader reads, then reads it.
final class RecordingReader: WeightReader {
    struct Read: Sendable {
        var file: String
        var offset: Int64
        var count: Int
    }

    private let log = Mutex<[Read]>([])
    var reads: [Read] { log.withLock { $0 } }

    func read(_ url: URL, offset: Int64, count: Int, into buffer: UnsafeMutableRawPointer) throws {
        log.withLock { $0.append(Read(file: url.lastPathComponent, offset: offset, count: count)) }
        try PreadWeightReader().read(url, offset: offset, count: count, into: buffer)
    }
}

/// Opens for the first chunk, then parks every loader thread until `release()`.
final class HoldAfterFirstChunk: ChunkGate {
    private let state = Mutex<(calls: Int, parked: Bool)>((0, false))
    private let released = DispatchSemaphore(value: 0)

    var isParked: Bool { state.withLock { $0.parked } }

    func waitWhileHeld() {
        let first = state.withLock { state in
            state.calls += 1
            if state.calls > 1 { state.parked = true }
            return state.calls == 1
        }
        guard !first else { return }
        released.wait()
        released.signal()
    }

    func release() { released.signal() }
}

/// A model whose `sanitize` stacks two tensors into a new one, as unconverted per-expert checkpoints do.
final class StackingModel: Module, LLMModel {
    @ParameterInfo(key: "w") var w = MLXArray.zeros([2, 4])

    var loraLayers: [Module] { [] }

    func callAsFunction(_ inputs: MLXArray, cache: [KVCache]?) -> MLXArray { inputs }

    func newCache(parameters: GenerateParameters?) -> [KVCache] { [] }

    func sanitize(weights: [String: MLXArray]) -> [String: MLXArray] {
        guard let a = weights["a"], let b = weights["b"] else { return weights }
        return ["w": stacked([a, b])]
    }
}
