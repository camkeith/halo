import Foundation
import HaloCore
import MLX
import MLXLLM
import MLXLMCommon

/// The production loader (D7): Halo's bounded loader plus the tokenizer bridge, over MLX. Owner-initiated loads use
/// 4 threads at userInitiated, background loads 2 at utility; loader threads park between chunks while the guard
/// is held.
public struct MLXModelLoader: ModelLoading {
    public var gate: any ChunkGate
    /// The latency bench's look at how long each tensor of a language model took to map (`LoaderOptions.onMap`).
    public var onMap: (@Sendable (Duration) -> Void)?

    public init(gate: any ChunkGate) {
        self.gate = gate
    }

    public func unsupportedArchitecture(spec: ModelSpec, directory: URL) async -> String? {
        guard let data = try? Data(contentsOf: directory.appending(path: "config.json")),
            let base = try? JSONDecoder.json5().decode(BaseConfiguration.self, from: data)
        else { return nil }
        return await LLMTypeRegistry.shared.contains(base.modelType) ? nil : base.modelType
    }

    /// The bytes of the vision tower that the other builds carry and Halo never loads. Counting them covers what the
    /// service needs beyond MLX's own peak, so a build without one adds them (upgrade-llm-engine D7).
    static let visionTowerBytes: Int64 = 900_000_000

    public func predictedBytes(spec: ModelSpec, directory: URL, context: Int) -> Int64 {
        let config = try? Data(contentsOf: directory.appending(path: "config.json"))
        // Lookup tables stay in the file, so they take no memory the Mac cannot have back.
        let tables = config.map { LookupTable.bytes(spec: spec, directory: directory, config: $0) } ?? 0
        let cushion = tables > 0 && LookupTable.isTextOnly(spec: spec, directory: directory) ? Self.visionTowerBytes : 0
        let weights = spec.files.filter { $0.path.hasSuffix(".safetensors") }.reduce(cushion - tables) {
            $0 + $1.size
        }
        let geometry = ModelGeometry(
            textWeightBytes: weights, decodeBytesPerToken: weights,
            kvBytesPerToken: config.map(KVGeometry.bytesPerToken) ?? 0, fixedStateBytes: 0, maxContext: context)
        return FitEstimator.resident(geometry: geometry, context: context)
    }

    public func tokenizer(directory: URL) async throws -> any ChatTemplateTokenizer {
        do { return try await TokenizerBridge.load(from: directory) } catch {
            throw LLMServiceError.loadFailed("tokenizer.json")
        }
    }

    public func load(
        spec: ModelSpec, directory: URL, initiator: LoadInitiator, isolation: isolated (any Actor)?
    ) async throws -> any ResidentModel {
        let loaded = try await HaloLoader(options: options(initiator), gate: gate).load(spec: spec, from: directory)
        let tokenizer: TokenizerBridge
        do { tokenizer = try await TokenizerBridge.load(from: directory) } catch {
            throw LLMServiceError.loadFailed("tokenizer.json")
        }
        let config = try? Data(contentsOf: directory.appending(path: "config.json"))
        return MLXResidentModel(
            spec: spec, loaded: loaded, tokenizer: tokenizer, toolCallFormat: ToolCallFormat.prompted(in: directory),
            kvBytesPerToken: config.map(KVGeometry.bytesPerToken) ?? 0)
    }

    /// How a language model loads: its tensors are mapped for the GPU as they are read.
    func options(_ initiator: LoadInitiator) -> LoaderOptions {
        var options: LoaderOptions = initiator == .owner ? .ownerInitiated : .background
        options.mapDevice = .gpu
        options.onMap = onMap
        return options
    }
}

extension MLXModelLoader {
    public func loadEmbedder(
        spec: ModelSpec, directory: URL, initiator: LoadInitiator, isolation: isolated (any Actor)?
    ) async throws -> any ResidentEmbedder {
        let options: LoaderOptions = initiator == .owner ? .ownerInitiated : .background
        let loaded = try await HaloLoader(options: options, gate: gate).load(spec: spec, from: directory)
        guard let model = loaded.model as? Qwen3Model else { throw LLMServiceError.unsupportedRole }
        do {
            return QwenEmbedder(model: model, tokenizer: try await TokenizerBridge.load(from: directory))
        } catch { throw LLMServiceError.loadFailed("tokenizer.json") }
    }
}

/// Qwen3-Embedding: the text model without its output head. The vector is the last token's final state, where the
/// last token is the end-of-text mark.
final class QwenEmbedder: ResidentEmbedder {
    /// Enough for a 600-character passage in any script.
    static let window = 640
    private static let endOfText = 151_643
    private static let instruction =
        "Instruct: Given a question, retrieve passages from personal notes that answer it\nQuery:"

    private let model: Qwen3Model
    private let tokenizer: TokenizerBridge

    init(model: Qwen3Model, tokenizer: TokenizerBridge) {
        self.model = model
        self.tokenizer = tokenizer
    }

    func tokens(_ text: String, purpose: EmbeddingPurpose) -> [Int] {
        let input = purpose == .query ? Self.instruction + text : text
        return tokenizer.encode(text: input, addSpecialTokens: false).prefix(Self.window - 1) + [Self.endOfText]
    }

    func embed(_ inputs: [[Int]], dimensions: Int) throws -> [[Float]] {
        let length = inputs.map(\.count).max() ?? 0
        // Attention looks back only, so padding on the right does not change any earlier token.
        let padded = inputs.flatMap { $0.map(Int32.init) + [Int32](repeating: 0, count: length - $0.count) }
        return try withError {
            let states = model.model(MLXArray(padded, [inputs.count, length]))
            guard states.dim(-1) >= dimensions else { throw LLMServiceError.unsupportedRole }
            let last = stacked(inputs.indices.map { states[$0, inputs[$0].count - 1, 0..<dimensions] })
                .asType(.float32)
            let unit = last / maximum(sqrt((last * last).sum(axis: -1, keepDims: true)), MLXArray(Float(1e-12)))
            let values = unit.asArray(Float.self)
            return inputs.indices.map { Array(values[($0 * dimensions)..<(($0 + 1) * dimensions)]) }
        }
    }
}

/// KV cache bytes per token from `config.json` (D5): two float16 tensors per attention layer of
/// `num_key_value_heads x head_dim`. Hybrid models (Qwen3.5) keep a KV cache only on every
/// `full_attention_interval`-th layer. Qwen4's sparse attention adds one float16 indexer key per attention layer and
/// its pooled copy.
enum KVGeometry {
    struct Text: Decodable {
        var numHiddenLayers: Int?
        var numKeyValueHeads: Int?
        var numAttentionHeads: Int?
        var headDim: Int?
        var hiddenSize: Int?
        var fullAttentionInterval: Int?
        var indexerHeadDim: Int?
        var indexerCompressRatio: Int?

        enum CodingKeys: String, CodingKey {
            case numHiddenLayers = "num_hidden_layers"
            case numKeyValueHeads = "num_key_value_heads"
            case numAttentionHeads = "num_attention_heads"
            case headDim = "head_dim"
            case hiddenSize = "hidden_size"
            case fullAttentionInterval = "full_attention_interval"
            case indexerHeadDim = "indexer_head_dim"
            case indexerCompressRatio = "indexer_compress_ratio"
        }
    }

    struct Config: Decodable {
        var textConfig: Text?
        enum CodingKeys: String, CodingKey { case textConfig = "text_config" }
    }

    static func bytesPerToken(_ data: Data) -> Int64 {
        let decoder = JSONDecoder.json5()
        guard let root = try? decoder.decode(Text.self, from: data) else { return 0 }
        let text = (try? decoder.decode(Config.self, from: data))?.textConfig ?? root
        guard let layers = text.numHiddenLayers, let heads = text.numAttentionHeads ?? text.numKeyValueHeads else {
            return 0
        }
        let kvHeads = text.numKeyValueHeads ?? heads
        let headDim = text.headDim ?? (text.hiddenSize ?? 0) / max(heads, 1)
        let attentionLayers = layers / max(text.fullAttentionInterval ?? 1, 1)
        let indexerKey = text.indexerHeadDim ?? 0
        let indexer = indexerKey + indexerKey / max(text.indexerCompressRatio ?? 1, 1)
        return Int64(attentionLayers * 2 * (2 * kvHeads * headDim + indexer))
    }
}

/// A loaded MLX model and its tokenizer. It never leaves the `ModelManager` actor.
final class MLXResidentModel: ResidentModel {
    let spec: ModelSpec
    let loaded: LoadedModel
    let bridge: TokenizerBridge
    let toolCallFormat: ToolCallFormat?
    let bytes: Int64
    let kvBytesPerToken: Int64
    let stopTokens: Set<Int>

    /// Neutral text for calibration, warm-up and the speed check.
    static let filler =
        "The committee reviewed the quarterly schedule, the venue options and the travel budget, and agreed to "
        + "meet again after the site visits to compare the notes each member had collected. "

    init(
        spec: ModelSpec, loaded: LoadedModel, tokenizer: TokenizerBridge, toolCallFormat: ToolCallFormat?,
        kvBytesPerToken: Int64
    ) {
        self.spec = spec
        self.loaded = loaded
        self.bridge = tokenizer
        self.toolCallFormat = toolCallFormat
        self.kvBytesPerToken = kvBytesPerToken
        bytes = loaded.model.parameters().flattened().reduce(Int64(0)) { $0 + Int64($1.1.nbytes) }
        var stops = loaded.configuration.eosTokenIds
        if let eos = tokenizer.eosTokenId { stops.insert(eos) }
        for token in loaded.configuration.extraEOSTokens {
            if let id = tokenizer.convertTokenToId(token) { stops.insert(id) }
        }
        stopTokens = stops
    }

    var tokenizer: any ChatTemplateTokenizer { bridge }

    func makeRunner(temperature: Double) throws -> any StepRunner {
        try MLXStepRunner(model: loaded.model, temperature: Float(temperature))
    }

    func fillerTokens(count: Int) -> [Int] {
        let once = bridge.encode(text: Self.filler, addSpecialTokens: false)
        guard !once.isEmpty else { return [] }
        return (0..<count).map { once[$0 % once.count] }
    }
}

/// One KV cache over a model (D8): prefill evaluates the cache after each step; decode samples the next token,
/// greedy at temperature 0. While the GPU runs a decode step, the CPU builds the graph of the step after it. That one
/// reaches the GPU only in the next `decode`, after the caller's boundary checks, so a key press waits for one step at
/// most (speed-up-answers D8). Every MLX call runs inside `withError`.
final class MLXStepRunner: StepRunner {
    let model: any LanguageModel
    let temperature: Float
    var cache: [KVCache]
    var state: LMOutput.State?
    /// The model looks rows up in its weight file.
    let readsTables: Bool
    /// `prepare` built the next step; only its evaluation is left.
    private var isPrepared = false
    /// What the step after the last returned token samples: built, not submitted. The cache already counts that step.
    private(set) var nextStep: MLXArray?

    init(model: any LanguageModel, temperature: Float) throws {
        self.model = model
        readsTables = model.modules().contains { $0 is FileBackedEmbedding }
        self.temperature = temperature
        cache = try model.newCache(parameters: nil)
    }

    /// Building the step works out its row numbers and reads those rows (`FileBackedEmbedding`); the model itself runs
    /// in `prefill`.
    func prepare(_ tokens: ArraySlice<Int>) throws -> Bool {
        guard readsTables else { return false }
        try withError { build(tokens) }
        isPrepared = true
        return true
    }

    func prefill(_ tokens: ArraySlice<Int>) throws {
        try withError {
            if !isPrepared { build(tokens) }
            isPrepared = false
            eval(cache)
        }
    }

    private func build(_ tokens: ArraySlice<Int>) {
        let input = LMInput.Text(tokens: MLXArray(tokens.map(Int32.init))[.newAxis])
        state = model(input, cache: cache.isEmpty ? nil : cache, state: state).state
    }

    private final class Checkpoint: RunnerCheckpoint {
        let cache: [KVCache]
        let state: LMOutput.State?

        init(cache: [KVCache], state: LMOutput.State?) {
            self.cache = cache
            self.state = state
        }
    }

    /// The copy shares its arrays with the cache until the cache writes to them, which copies them; evaluating it only
    /// makes views. There is none once a step is built ahead: the cache holds that step, and evaluating a copy would
    /// submit it before its boundary.
    func checkpoint() throws -> (any RunnerCheckpoint)? {
        guard nextStep == nil else { return nil }
        return try withError {
            let copy = cache.map { $0.copy() }
            eval(copy)
            return Checkpoint(cache: copy, state: state)
        }
    }

    func restore(_ checkpoint: any RunnerCheckpoint) throws {
        guard let checkpoint = checkpoint as? Checkpoint else { throw LLMServiceError.loadFailed("checkpoint") }
        try withError { cache = checkpoint.cache.map { $0.copy() } }
        state = checkpoint.state
        nextStep = nil
    }

    func decode(after token: Int) throws -> Int {
        try withError {
            let sampled = nextStep ?? step(feeding: MLXArray([Int32(token)]))
            asyncEval(sampled)
            // A model that looks rows up in its file decodes one step at a time (D8).
            nextStep = readsTables ? nil : step(feeding: sampled)
            return sampled.item(Int.self)
        }
    }

    /// Builds the graph of one decode step, which feeds one token and samples the next. It submits nothing.
    private func step(feeding token: MLXArray) -> MLXArray {
        let output = model(LMInput.Text(tokens: token[.newAxis]), cache: cache.isEmpty ? nil : cache, state: state)
        state = output.state
        let logits = output.logits[0..., -1, 0...]
        return temperature > 0 ? MLXRandom.categorical(logits * (1 / temperature)) : argMax(logits, axis: -1)
    }
}
