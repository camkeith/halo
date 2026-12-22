import Foundation

/// KV cache bytes per token from a model's `config.json` (add-llm-service D5): two float16 tensors per attention
/// layer of `num_key_value_heads x head_dim`. Hybrid models (Qwen3.5) keep a KV cache only on every
/// `full_attention_interval`-th layer. Qwen4's sparse attention adds one float16 indexer key per attention layer and
/// its pooled copy.
///
/// The app reads this before a download, so Settings can say what an added model needs (add-model-browser D5); the
/// engine computes the same figure for a model it has loaded. The two agree on Halo's own models: the figures here
/// equal `App/Resources/ModelCatalog.json` for Qwen3.5-4B, Qwen3.5-9B and Qwen3.6-35B-A3B.
public enum KVGeometry {
    /// The fields of `config.json`, or of its `text_config`, that decide the cache's size.
    public struct Text: Decodable, Sendable {
        public var numHiddenLayers: Int?
        public var numKeyValueHeads: Int?
        public var numAttentionHeads: Int?
        public var headDim: Int?
        public var hiddenSize: Int?
        public var fullAttentionInterval: Int?
        public var indexerHeadDim: Int?
        public var indexerCompressRatio: Int?
        public var maxPositionEmbeddings: Int?
        /// A mixture of experts states its expert count under one of three names.
        public var numExperts: Int?
        public var numLocalExperts: Int?
        public var routedExperts: Int?

        enum CodingKeys: String, CodingKey {
            case numHiddenLayers = "num_hidden_layers"
            case numKeyValueHeads = "num_key_value_heads"
            case numAttentionHeads = "num_attention_heads"
            case headDim = "head_dim"
            case hiddenSize = "hidden_size"
            case fullAttentionInterval = "full_attention_interval"
            case indexerHeadDim = "indexer_head_dim"
            case indexerCompressRatio = "indexer_compress_ratio"
            case maxPositionEmbeddings = "max_position_embeddings"
            case numExperts = "num_experts"
            case numLocalExperts = "num_local_experts"
            case routedExperts = "n_routed_experts"
        }
    }

    struct Config: Decodable {
        var textConfig: Text?
        enum CodingKeys: String, CodingKey { case textConfig = "text_config" }
    }

    /// The text part of a configuration: its `text_config` when it has one, else the configuration itself. Nil when
    /// the bytes are not a JSON object.
    public static func text(_ data: Data) -> Text? {
        let decoder = JSONDecoder.modelConfig()
        guard let root = try? decoder.decode(Text.self, from: data) else { return nil }
        return (try? decoder.decode(Config.self, from: data))?.textConfig ?? root
    }

    /// KV cache bytes per token, or 0 when the configuration does not state its layer or head counts.
    public static func bytesPerToken(_ data: Data) -> Int64 {
        guard let text = text(data) else { return 0 }
        return bytesPerToken(text)
    }

    /// KV cache bytes per token of an already decoded text configuration; 0 without layer or head counts.
    public static func bytesPerToken(_ text: Text) -> Int64 {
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

extension JSONDecoder {
    /// Model configurations in the wild use JSON5 spellings such as `Infinity`. Kept internal, so it cannot become
    /// ambiguous with the engine's own `json5()` where both modules are imported.
    static func modelConfig() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.allowsJSON5 = true
        return decoder
    }
}
