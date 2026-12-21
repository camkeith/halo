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

    public init(gate: any ChunkGate) {
        self.gate = gate
    }

    public func unsupportedArchitecture(spec: ModelSpec, directory: URL) async -> String? {
        guard let data = try? Data(contentsOf: directory.appending(path: "config.json")),
            let base = try? JSONDecoder.json5().decode(BaseConfiguration.self, from: data)
        else { return nil }
        return await LLMTypeRegistry.shared.contains(base.modelType) ? nil : base.modelType
    }

    public func predictedBytes(spec: ModelSpec, directory: URL, context: Int) -> Int64 {
        let config = try? Data(contentsOf: directory.appending(path: "config.json"))
        // Lookup tables stay in the file, so they take no memory the Mac cannot have back.
        let tables = config.map { LookupTable.bytes(spec: spec, directory: directory, config: $0) } ?? 0
        let weights = spec.files.filter { $0.path.hasSuffix(".safetensors") }.reduce(-tables) { $0 + $1.size }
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
        let options: LoaderOptions = initiator == .owner ? .ownerInitiated : .background
        let loaded = try await HaloLoader(options: options, gate: gate).load(spec: spec, from: directory)
        let tokenizer: TokenizerBridge
        do { tokenizer = try await TokenizerBridge.load(from: directory) } catch {
            throw LLMServiceError.loadFailed("tokenizer.json")
        }
        let config = try? Data(contentsOf: directory.appending(path: "config.json"))
        return MLXResidentModel(
            spec: spec, loaded: loaded, tokenizer: tokenizer,
            kvBytesPerToken: config.map(KVGeometry.bytesPerToken) ?? 0)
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
    let bytes: Int64
    let kvBytesPerToken: Int64
    let stopTokens: Set<Int>

    /// Neutral text for calibration, warm-up and the speed check.
    static let filler =
        "The committee reviewed the quarterly schedule, the venue options and the travel budget, and agreed to "
        + "meet again after the site visits to compare the notes each member had collected. "

    init(spec: ModelSpec, loaded: LoadedModel, tokenizer: TokenizerBridge, kvBytesPerToken: Int64) {
        self.spec = spec
        self.loaded = loaded
        self.bridge = tokenizer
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
/// greedy at temperature 0. Every MLX call runs inside `withError`.
final class MLXStepRunner: StepRunner {
    let model: any LanguageModel
    let temperature: Float
    var cache: [KVCache]
    var state: LMOutput.State?
    /// The model looks rows up in its weight file.
    let readsTables: Bool
    /// `prepare` built the next step; only its evaluation is left.
    private var isPrepared = false
    /// The next decode step, built on the last one's token and not submitted yet.
    private var nextToken: MLXArray?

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
    /// makes views.
    func checkpoint() throws -> (any RunnerCheckpoint)? {
        try withError {
            let copy = cache.map { $0.copy() }
            eval(copy)
            return Checkpoint(cache: copy, state: state)
        }
    }

    func restore(_ checkpoint: any RunnerCheckpoint) throws {
        guard let checkpoint = checkpoint as? Checkpoint else { throw LLMServiceError.loadFailed("checkpoint") }
        try withError { cache = checkpoint.cache.map { $0.copy() } }
        state = checkpoint.state
    }

    /// Builds the step after this one while the GPU runs this one, which the CPU would otherwise only wait for. The
    /// GPU gets that step in the next call, after the caller looked at the guard, so a key press never waits for more
    /// than one step. `token` must be the last call's result.
    func decode(after token: Int) throws -> Int {
        try withError {
            let current = nextToken ?? buildDecode(MLXArray([Int32(token)]))
            asyncEval(current)
            nextToken = buildDecode(current.asType(.int32))
            return current.item(Int.self)
        }
    }

    private func buildDecode(_ token: MLXArray) -> MLXArray {
        let input = LMInput.Text(tokens: token[.newAxis])
        let output = model(input, cache: cache.isEmpty ? nil : cache, state: state)
        state = output.state
        let logits = output.logits[0..., -1, 0...]
        return temperature > 0
            ? MLXRandom.categorical(logits * (1 / temperature)) : argMax(logits, axis: -1)
    }
}
