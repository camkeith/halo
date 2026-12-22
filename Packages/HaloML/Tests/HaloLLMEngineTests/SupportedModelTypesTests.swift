import Foundation
import HaloCore
import MLXLLM
import Testing

@testable import HaloLLMEngine

/// What Halo tells someone about a model before its download has to match what the engine does with it afterwards
/// (add-model-browser D4, D5). The app cannot ask the engine, so its own lists are held to it here.
@Suite struct SupportedModelTypesTests {
    /// An entry the engine no longer registers would let someone download a model that cannot load.
    @Test(arguments: SupportedModelTypes.all.sorted())
    func everyTypeIsRegistered(type: String) async {
        #expect(await LLMTypeRegistry.shared.contains(type))
    }

    /// The two entries left out on purpose are still there, so the reason written beside the list still holds.
    @Test(arguments: ["gpt_oss", "nemotron_labs_diffusion"])
    func theTypesLeftOutAreRegistered(type: String) async {
        #expect(!SupportedModelTypes.all.contains(type))
        #expect(await LLMTypeRegistry.shared.contains(type))
    }

    /// The app reads the KV cache's size from a configuration with its own copy of the engine's rule, until the rule can
    /// move to HaloCore (task 1.2).
    @Test(arguments: [
        #"{"model_type":"qwen3","num_hidden_layers":36,"num_attention_heads":32,"num_key_value_heads":8,"head_dim":128}"#,
        #"{"model_type":"llama","num_hidden_layers":28,"num_attention_heads":24,"num_key_value_heads":8,"hidden_size":3072}"#,
        #"{"model_type":"qwen3_5","text_config":{"num_hidden_layers":32,"num_attention_heads":16,"num_key_value_heads":4,"head_dim":256,"full_attention_interval":4}}"#,
        #"{"model_type":"qwen4_moe","num_hidden_layers":40,"num_attention_heads":16,"num_key_value_heads":2,"head_dim":256,"full_attention_interval":4,"indexer_head_dim":128,"indexer_compress_ratio":4,"num_experts":256}"#,
    ])
    func theAppAndTheEngineSizeTheCacheAlike(config: String) throws {
        let data = Data(config.utf8)
        let commit = String(repeating: "a", count: 40)
        let spec = ModelSpec(
            id: "example-labs/Example@\(commit)", repo: "example-labs/Example", revision: commit,
            files: [ModelFile(path: "model.safetensors", size: 1_000, sha256: String(repeating: "1", count: 64))],
            license: "", attribution: "")
        let model = try AddedModel(spec: spec, config: data, addedAt: .now)
        #expect(model.geometry.kvBytesPerToken == KVGeometry.bytesPerToken(data))
        #expect(model.geometry.kvBytesPerToken > 0)
    }
}
