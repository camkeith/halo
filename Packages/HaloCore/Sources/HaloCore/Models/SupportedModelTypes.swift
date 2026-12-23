/// The `model_type` values Halo's language model engine registers (add-model-browser D4).
///
/// Copied from `LLMTypeRegistry.shared` in mlx-swift-lm at the pinned engine commit
/// (`EngineVersion.current.mlxSwiftLM`), without two of its entries:
///
/// - `nemotron_labs_diffusion` is not a left-to-right text model, so Halo's generator cannot drive it.
/// - `gpt_oss` writes channel marks around every answer, which Halo does not read, so it would fail the quick check
///   after a download of several gigabytes.
///
/// A review refuses a repository whose `model_type` is not here, before any weight file is asked for.
/// `SupportedModelTypesTests` in `HaloLLMEngineTests` fails when an entry is no longer registered.
public enum SupportedModelTypes {
    public static let all: Set<String> = [
        "acereason",
        "afmoe",
        "apertus",
        "baichuan_m1",
        "bailing_moe",
        "bitnet",
        "cohere",
        "deepseek_v2",
        "deepseek_v3",
        "ernie4_5",
        "exaone4",
        "falcon_h1",
        "gemma",
        "gemma2",
        "gemma3",
        "gemma3_text",
        "gemma3n",
        "gemma4",
        "gemma4_text",
        "gemma4_unified",
        "glm4",
        "glm4_moe",
        "glm4_moe_lite",
        "granite",
        "granitemoehybrid",
        "helium",
        "hunyuan_v1_dense",
        "internlm2",
        "jamba",
        "lfm2",
        "lfm2_moe",
        "lfm3",
        "lille-130m",
        "llama",
        "mamba2",
        "mellum",
        "mimo",
        "mimo_v2_flash",
        "minicpm",
        "minimax",
        "mistral",
        "mistral3",
        "mixtral",
        "nanbeige",
        "nanochat",
        "nemotron_h",
        "nemotron_h_puzzle",
        "olmo2",
        "olmo3",
        "olmoe",
        "openelm",
        "phi",
        "phi3",
        "phimoe",
        "prism_hadamard_qwen35",
        "qwen2",
        "qwen3",
        "qwen3_5",
        "qwen3_5_moe",
        "qwen3_5_text",
        "qwen3_8",
        "qwen3_8_moe",
        "qwen3_8_text",
        "qwen3_moe",
        "qwen3_next",
        "qwen4_exp",
        "qwen4_moe",
        "qwen4_moe_text",
        "ricursive",
        "smollm3",
        "starcoder2",
    ]

    /// Model types whose lookup tables Halo's engine reads from the file instead of memory, so a memory estimate
    /// made before the download is an upper bound (D5).
    public static let lookupTablesOnDisk: Set<String> = ["qwen4_exp", "qwen4_moe", "qwen4_moe_text"]
}
