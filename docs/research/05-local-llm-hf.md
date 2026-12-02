# 05. Native local LLM inference with any Hugging Face model (Swift, macOS, Apple Silicon)

Research date: 2026-11-30. Scope: how Halo (native Swift/SwiftUI app) runs a second local LLM for summarization, next steps, an MCP-tool-using agent and dictation cleanup, where the user can pick any Hugging Face (HF) model, plus a local embedding model for the context graph.

Confidence legend: **[H]** verified directly in source code, release metadata or vendor docs; **[M]** consistent secondary sources or a single credible measurement; **[L]** estimate, extrapolation or vendor marketing not independently verified. Vendor benchmark numbers are always marked as vendor-reported.

Everything with a version has a date. "HF createdAt" means the repository creation timestamp from the HF API, which can precede the public announcement by days.

---

## 0. Executive summary

1. **Toolchain blocker on the dev machine [H].** The dev Mac runs macOS 26.1 + Xcode 26.0.1 (Swift 6.2), verified locally. Every mlx-swift release since 0.31.5 (2026-06-30) declares `swift-tools-version: 6.3`, and mlx-swift-lm 3.32.x/3.33.x depend on mlx-swift 0.32/0.33. Xcode 26.4 (Swift 6.3) needs macOS 26.2+, Xcode 27 (Swift 6.4, shipped 2026-09-14) needs macOS 26.6+. AnyLanguageModel also needs Swift 6.3+. **Upgrade macOS to 26.6+ (or 27) and Xcode to 27.x before writing LLM code.**
2. **Primary engine: `ml-explore/mlx-swift-lm` 3.33.0 (2026-11-17, MIT) [H].** It is the fastest native path on Apple Silicon, pure SwiftPM, and in 2026 gained most of what Halo needs: 69 registered LLM `model_type`s + 24 VLM types, tool-call parsing for 14 dialects (Qwen, Llama 3, Gemma 3/4, Mistral, GPT-OSS Harmony, LFM, GLM, Kimi, MiniMax...; a 15th, Inkling, is on `main`), grammar-constrained JSON (`MLXGuidedGeneration`, vendored XGrammar), typed KV-cache quantization, wired-memory tickets, model memory reporting, MTP speculative decoding, embeddings (`MLXEmbedders`) and rerankers, LoRA, and an on-device `convert` API that quantizes raw safetensors repos (added 2026-06-19).
3. **Coverage reality [H, measured 2026-11-30].** Of the top 1,000 MLX text-generation repos by downloads, mlx-swift-lm 3.33.0 has an implementation for **75.8% of repos (89.3% download-weighted)**; the misses are mostly 100B+ models (Qwen3.8-Flash-Next, DeepSeek V4, Kimi, GLM-5) that do not fit a 48 GB Mac anyway. llama.cpp covers **97.5%** of the top 1,000 GGUF text-generation repos and ~184 architecture names, and GGUF has ~228k repos vs ~30.5k MLX repos. **GGUF/llama.cpp covers the largest share of HF; MLX covers almost everything that matters on a laptop and is faster.**
4. **Recommended strategy: MLX first, convert second, GGUF fallback third.** (a) MLX-format repo with a supported `model_type`: load directly. (b) Original bf16/fp16 safetensors with a supported `model_type`: quantize on device with `LLMModelFactory.convert`. (c) Otherwise, a GGUF of the same base model via llama.cpp (`mattt/llama.swift` 3.0.0, which wraps llama.cpp v1.0.0 XCFramework). (d) Otherwise show "unsupported architecture" with the reason. Put all three behind a thin Halo `LocalLLMEngine` protocol.
5. **Speed [M].** For Qwen3.5-35B-A3B on M4 Max, MLX decodes ~1.6 to 1.9x faster than llama.cpp in 2026 third-party tests (≈126-132 vs ≈70-72 tok/s), and a May 2026 M4 Max measurement shows mlx-swift-lm at parity with Python mlx-lm (117 vs 114 tok/s decode). An open mlx-swift-lm issue (#124) about MoE slowness is not reproducible on current builds per that measurement.
6. **llama.cpp from Swift is a lower-level path [H].** The official XCFramework is built with `LLAMA_BUILD_COMMON=OFF`, so it has no Jinja chat templates, no tool-call parsers and no JSON-schema-to-grammar converter; you get `llama.h` (GBNF grammar sampler, KV/state APIs) and `mtmd`. Halo would have to supply templating (swift-jinja) and parsing. `huggingface/AnyLanguageModel` 1.4.1 (2026-11-20) already does this work and exposes MLX and llama.cpp behind one Foundation-Models-shaped API.
7. **HF Hub integration [H].** Use `huggingface/swift-huggingface` 1.0.1 (2026-11-18): model search (`listModels`), snapshot download with size-weighted progress, resumable downloads into a Python-compatible cache (Range + If-Range on `.incomplete` blobs), OAuth with Keychain storage, and gated-repo access requests. HF OAuth supports public (no secret) PKCE apps and a `gated-repos` scope.
8. **Run ASR on the Neural Engine, LLM on the GPU [M].** Parakeet via FluidAudio (Core ML, ANE, Apache-2.0) keeps ASR off the GPU, so MLX generation does not contend with streaming dictation. MLX core gained thread-safety support in 0.31.2 (issue closed 2026-04-24), but serialize each model's generation through one actor anyway.
9. **Default models, Nov 2026 [M].** Summary + next steps + agent share one resident model per tier: **Qwen3.5-4B (16 GB)**, **Qwen3.5-9B (32 GB)**, **Qwen3.6-35B-A3B (48 GB+, fast MoE)** with **Qwen3.8-27B** as the 48 GB quality option. Dictation cleanup: **Qwen3.5-0.8B / 2B / 4B** with thinking disabled (pick by chip bandwidth, not only RAM). Embeddings: **EmbeddingGemma 2** (Apache-2.0, 2026-09-14, text path 270M, 768-d with MRL to 256-d, supported in MLXEmbedders 3.33.0); fallback **Qwen3-Embedding-0.6B**.
10. **Hybrid-attention models matter for meetings [H, computed].** Qwen3.5/3.6/3.8 (Gated DeltaNet), Gemma 4 (sliding + global) and LFM3 (short-conv + attention) need roughly 12 to 64 KiB of KV cache per token vs ~144 KiB for a classic dense 8B (Qwen3-8B). A 2-hour meeting (~24k tokens) costs ≤1.5 GiB of KV on the recommended models.

---

## 1. Toolchain and platform prerequisites

| Item | Fact | Source | Conf. |
|---|---|---|---|
| Dev machine | macOS 26.1 (25B78), Xcode 26.0.1 (17A400), Swift 6.2, Apple M4 Max, 48 GiB, `iogpu.wired_limit_mb: 0` (system default) | local `sw_vers`, `xcodebuild -version`, `sysctl` | H |
| mlx-swift tools version | 0.31.5 (2026-06-30) and later, including 0.33.0 (2026-10-27): `// swift-tools-version: 6.3;(experimentalCGen)`. 0.31.4 and earlier: 5.12 | `gh api repos/ml-explore/mlx-swift/contents/Package.swift?ref=<tag>` | H |
| mlx-swift-lm deps | 3.33.0 → mlx-swift `.upToNextMinor(from: "0.33.0")`, tools 6.2; 3.32.3 → 0.32.3; 3.31.3 (2026-04-15) → 0.31.3 (last pairing buildable on Swift 6.2, but lacks Qwen3.8, LFM3, guided generation, EmbeddingGemma 2) | Package.swift at tags | H |
| Xcode 26.4 | Swift 6.3; "requires a Mac running macOS Tahoe 26.2 or later" | [Xcode 26.4 release notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-26_4-release-notes) | H |
| Xcode 27 / 27.1 | Swift 6.4, SDKs for macOS 27; "requires a Mac running macOS Tahoe 26.6 or later"; Xcode 27 dated 2026-09-14 | [Xcode 27 release notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-27-release-notes), [27.1 notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-27_1-release-notes) | H |
| Metal shaders | "SwiftPM (command line) cannot build the Metal shaders so the ultimate build has to be done via Xcode"; use `xcodebuild` for CLI/CI | [mlx-swift README](https://github.com/ml-explore/mlx-swift) | H |
| MLXFoundationModels | Bridges MLX into Apple `FoundationModels.LanguageModel`; requires the macOS 27 SDK and a macOS 27 runtime | [mlx-swift-lm README](https://github.com/ml-explore/mlx-swift-lm) | H |
| Core AI | Apple's new framework (WWDC 2026); models exported to `.aimodel` with Python recipes; needs macOS 27 + Xcode 27 | [apple/coreai-models](https://github.com/apple/coreai-models) (BSD-3-Clause, created 2026-06-08) | H |

Implication: target **macOS 26 as deployment minimum** (mlx-swift-lm itself only needs macOS 14), build with **Xcode 27.x**, and treat macOS-27-only features (MLXFoundationModels, Core AI) as optional `#available` paths.

---

## 2. Option landscape (as of 2026-11-30)

| Option | Latest (date) | License | Formats | Architecture coverage | Speed on M-series | Tools / JSON | Build complexity | Verdict |
|---|---|---|---|---|---|---|---|---|
| **mlx-swift-lm** (+ mlx-swift) | 3.33.0 (2026-11-17); mlx-swift 0.33.0 (2026-10-27) | MIT | MLX safetensors (affine 2-8 bit, mxfp4, mxfp8, nvfp4, DWQ, mixed per-layer); converts raw safetensors | 69 LLM + 24 VLM `model_type` keys; 75.8% of top-1000 MLX text-gen repos | Fastest native option [M] | 14 tool dialects (15 on `main`); XGrammar JSON Schema/EBNF; reasoning channel | SwiftPM, Xcode build for metallib, Swift 6.3+ | **Primary** |
| **llama.cpp** via XCFramework / `mattt/llama.swift` | llama.cpp v1.1.0 (2026-11-26), nightly b12887 (2026-12-01 UTC); llama.swift 3.0.0 (2026-11-18) wraps v1.0.0 | MIT / MIT | GGUF (all K/IQ quants, FP8 KV) | ~184 arch names; 97.5% of top-1000 GGUF text-gen repos | ~0.55-0.65x MLX decode on Qwen3.5-35B-A3B [M] | GBNF in `llama.h`; **no** Jinja, tool parsers, schema→grammar in the XCFramework | Binary target, C API | **Fallback** |
| **huggingface/AnyLanguageModel** | 1.4.1 (2026-11-20) | Apache-2.0 | MLX (trait), GGUF (trait, via llama.swift), Core ML, Foundation Models, Ollama/remote | Inherits backends | Inherits backends | `@Generable` guided generation and `Tool` on MLX + llama.cpp | Swift 6.3+; Xcode needs a shim package for traits; SPM trait-resolution bug workaround | **Strong candidate for the GGUF path**, optional for all |
| tattn/LocalLLMClient | 0.5.0 (2026-04-25), README says "experimental" | MIT | GGUF + MLX + FoundationModels | Inherits | Inherits | Experimental tools | branch `main` install | Not recommended (stale, experimental) |
| Apple Foundation Models (macOS 26+) | OS framework | Apple | Apple on-device model only | n/a | ANE/GPU | Tools + `@Generable` | Trivial | Optional zero-download fallback; **cannot run HF models** on macOS 26 |
| Core AI (macOS 27+) | 2026 | Apple + BSD-3 recipes | `.aimodel` exports | Curated recipes | ANE capable | n/a | Python export per model | Not for "any HF model"; watch |
| Core ML via swift-transformers | 1.4.0 (2026-11-02) | Apache-2.0 | `.mlpackage` | Per-model export | Slow for LLMs historically [M] | Template rendering only | Python export | No |
| Python `mlx-lm` sidecar | v0.32.2 (2026-10-16) | MIT | MLX | ~120 model files (widest MLX coverage, day-0 support) | Same as Swift (parity, §4) | Full | Bundling Python + process mgmt + signing | Optional power-user path only |
| External local servers (Ollama, LM Studio, llama-server) | Ollama MLX engine preview since v0.19 (2026-03-27) | MIT / proprietary / MIT | Their own | Theirs | Theirs | OpenAI-compatible | User installs separately | Optional "bring your own local server" setting |

Sources: release metadata via `gh release list` for each repo; [AnyLanguageModel README](https://github.com/huggingface/AnyLanguageModel); [llama.swift README](https://github.com/mattt/llama.swift); [LocalLLMClient README](https://github.com/tattn/LocalLLMClient); [Ollama MLX coverage](https://cloudnews.tech/ollama-nearly-doubles-llm-speed-on-mac-with-mlx-but-theres-a-catch/).

---

## 3. Which approach covers the largest share of HF models?

### 3.1 Raw repo counts (HF model listing `numTotalItems`, queried 2026-11-30) [H]

| Filter | Repos |
|---|---|
| `library=gguf` | 227,954 |
| `library=gguf&pipeline_tag=text-generation` | 44,949 |
| `apps=llama.cpp` | 215,565 |
| `library=mlx` | 30,525 |
| `library=mlx&pipeline_tag=text-generation` (= `apps=mlx-lm`) | 13,585 |
| `library=mlx&pipeline_tag=image-text-to-text` | 5,647 |
| `pipeline_tag=text-generation` (all formats) | 445,493 |

Note: most 2026 frontier "LLMs" (Qwen3.5+, Gemma 4, Qwen3.8) are tagged `image-text-to-text` or `any-to-any`, not `text-generation`. **The in-app browser must include both pipeline tags** or it will hide the best models.

### 3.2 Architecture coverage of what people actually download [H, measured]

Method: top 1,000 repos by downloads with `expand[]=config` / `expand[]=gguf`, `model_type` / `gguf.architecture` checked against the registries at the stated versions. Scripts and raw JSON in the scratchpad were not committed.

| Population | Supported | Notes |
|---|---|---|
| Top 1,000 MLX `text-generation` repos vs mlx-swift-lm 3.33.0 (LLM + VLM registries) | **75.8% of repos, 89.3% download-weighted** | Top misses: `qwen4_exp` (Qwen3.8-Flash-Next, 180B), `deepseek_v4/v41`, `kimi_k2/k3`, `glm_moe_dsa`, `inkling2_loop` (added on `main` 2026-11-30, unreleased), `seed_oss`, `minimax_m2`; `qwen3_5_mtp` entries are draft heads, not standalone models; 51 repos had no `model_type` |
| Top 1,000 MLX `image-text-to-text` repos vs mlx-swift-lm 3.33.0 | 65.3% of repos, 85.8% download-weighted | Misses dominated by huge or brand-new models |
| Top 1,000 GGUF `text-generation` repos vs llama.cpp master `llama-arch.cpp` | **97.5%** | Misses: exotic forks (`strata-ple`, `controlvector`, `gigachat4`) |
| Python mlx-lm model files vs Swift | ~120 files (some are helpers) vs 69 Swift LLM keys | Swift lags Python by weeks to months for new architectures |

Missing in Swift but present in llama.cpp and relevant to laptops: Llama 4 (`llama4`), Mistral Small 4 (`mistral4`), Cohere2, Seed-OSS, MiniMax-M2, GPT-NeoX family, Exaone-MoE, Granite-MoE (non-hybrid). Most of these are too large for 48 GB at 4-bit anyway.

### 3.3 What "any HF model" can honestly mean

"Any" is impossible in the literal sense: repos with `trust_remote_code` Python architectures, brand-new architectures before a port lands, non-LLM checkpoints and 100B+ models will not run in a native app. A defensible product promise is: **"any HF text/vision LLM whose architecture is supported by MLX Swift or llama.cpp, and which fits in your Mac's memory"**, with an explicit per-repo compatibility verdict before download (§6.3).

Coverage ladder Halo should implement:

1. **MLX-ready repo** (`library_name == mlx` or `config.json` has `quantization`/`quantization_config`, `model_type` registered): load directly. [H]
2. **Raw safetensors repo** (bf16/fp16, `model_type` registered): download, then `LLMModelFactory.shared.convert(from:configuration:to:options:)` to 4/8-bit (Swift port of `mlx_lm.convert`, added in PR #318 on 2026-06-19; PyTorch `.bin` explicitly out of scope; throws `sourceAlreadyQuantized` for quantized sources). Caveat: needs disk for both copies and enough RAM to hold the source tensors during conversion; gate this on RAM ≥ 2x the bf16 size until measured. [H for API, L for memory behavior]
3. **Find a sibling quantization**: query `filter=base_model:quantized:<base-id>` + `filter=mlx` (or `gguf`) to offer MLX or GGUF variants of the same base model (verified working, §6.1). [H]
4. **GGUF via llama.cpp** for architectures MLX Swift lacks. [H]
5. Otherwise: "unsupported architecture `<model_type>`", with a link to the upstream port tracker.

---

## 4. Performance on Apple Silicon

### 4.1 Measured numbers (third-party, treat as indicative) [M]

| Model / setup | Hardware | Result | Source |
|---|---|---|---|
| Qwen3.5-35B-A3B 4-bit; MLX (Python) vs llama.cpp (Unsloth Q4_K_XL) vs Ollama (Q4_K_M), short prompt, 10 runs each, 2026-03-18 | M4 Max 128 GB, macOS 26.3 | Decode: MLX ≈126-132 tok/s, llama.cpp ≈70-72, Ollama ≈42-48. Different quant formats, so not like-for-like | [antekapetanovic.com](https://antekapetanovic.com/blog/qwen3.5-apple-silicon-benchmark/) |
| Same model, mlx-swift-lm (mlx-swift 0.31.3) vs Python mlx-lm 0.31.2, 2026-05-01 | M4 Max 96 GB | Swift prefill 540 vs 512 tok/s, decode **117.3 vs 114.1 tok/s**, peak GPU 18.7 vs 19.7 GB | [mlx-swift-lm issue #124 comment](https://github.com/ml-explore/mlx-swift-lm/issues/124) |
| Original issue report (older build, 2026-02-28) | M4 Max 96 GB | Swift 11.7 vs Python 85 tok/s (MoE); dense Qwen3-8B 52.8 vs 70.2 | same issue (still OPEN) |
| Ollama MLX engine preview v0.19 vs its llama.cpp engine, Qwen3.5-35B-A3B NVFP4 | M5 Max | Prefill 1,154 → 1,810 tok/s; decode 58 → 112 tok/s (vendor numbers) | [cloudnews.tech summary](https://cloudnews.tech/ollama-nearly-doubles-llm-speed-on-mac-with-mlx-but-theres-a-catch/) |

Conclusion [M]: MLX is the faster runtime on M-series for decode and prefill in 2026; Swift and Python MLX are at parity on current builds. The benchmark agent should re-measure on the dev machine.

### 4.2 Bandwidth arithmetic for planning [L]

Decode is memory-bandwidth bound: ceiling ≈ bandwidth / bytes read per token (≈ active weight bytes). Real-world is typically 55-75% of ceiling.

| Chip | Bandwidth | Source |
|---|---|---|
| M4 | 120 GB/s | [Engadget M5 coverage](https://www.engadget.com/computing/apples-m5-chip-pushes-ai-performance-with-new-neural-accelerators-193745702.html) |
| M5 | 153 GB/s | [Apple newsroom 2025-10-15](https://www.apple.com/newsroom/2025/10/apple-unleashes-m5-the-next-big-leap-in-ai-performance-for-apple-silicon/) |
| M4 Max 14C/32G (36 GB) | 410 GB/s | [Mac Studio specs](https://www.apple.com/me/mac-studio/specs/) |
| M4 Max 16C/40G (48 GB+, the dev machine) | 546 GB/s | same |

Example ceilings on the dev M4 Max (546 GB/s): Qwen3.5-0.8B-4bit (0.63 GB) ≈ 860 tok/s; Qwen3.5-2B-4bit (1.72 GB) ≈ 320; Qwen3.5-4B-4bit (3.03 GB) ≈ 180; Qwen3.5-9B-4bit (5.95 GB) ≈ 92; Qwen3.8-27B-4bit (16.05 GB) ≈ 34 (MTP drafting can raise effective throughput); Qwen3.6-35B-A3B-4bit ≈ 3B active, measured ≈117 (§4.1). On a base M4 (120 GB/s) divide by ~4.5: a 4B model is ~40 tok/s ceiling, which is too slow for interactive dictation cleanup. **Choose the cleanup model by chip bandwidth class, not only RAM.**

---

## 5. mlx-swift-lm deep dive (3.33.0)

### 5.1 Packages and products [H]

`ml-explore/mlx-swift-lm` products: `MLXLMCommon` (shared API), `MLXLLM`, `MLXVLM`, `MLXEmbedders`, `MLXRerankers`, `MLXGuidedGeneration` (+ internal `MLXCXGrammar`), `MLXFoundationModels` (macOS 27), `MLXHuggingFace` (macros), `MLXScriptedLM` (test doubles, no weights). The 3.x line decoupled download/tokenization into protocols (`Downloader`, `Tokenizer`, `TokenizerLoader`); the built-in integration is `MLXHuggingFace` macros on top of `huggingface/swift-huggingface` (downloads) and `huggingface/swift-transformers` `Tokenizers` (tokenizer + swift-jinja chat templates). README recommends `.upToNextMinor` pinning. [README](https://github.com/ml-explore/mlx-swift-lm), [using.md](https://github.com/ml-explore/mlx-swift-lm/blob/main/Libraries/MLXLMCommon/Documentation.docc/using.md)

`ml-explore/mlx-swift-examples` (last tagged 2.29.1 on 2025-10-16, still updated 2026-11) now only hosts sample apps (LLMBasic, LLMEval, MLXChatExample, LoRATrainingExample, llm-tool) on top of mlx-swift-lm. Useful as reference UI code. [H]

### 5.2 Loading an arbitrary HF repo ID [H]

- `loadModel(from: downloader, using: tokenizerLoader, id: "org/repo")` or `LLMModelFactory.shared.loadContainer(from:using:configuration: ModelConfiguration(id:))`. `LLMRegistry` entries are conveniences only: "A repository with the same architecture, compatible files, and matching weights can also be loaded with an explicit configuration." [model-compatibility.md](https://github.com/ml-explore/mlx-swift-lm/blob/main/Libraries/MLXLMCommon/Documentation.docc/model-compatibility.md)
- Selection is by `config.json` `model_type` via `LLMTypeRegistry` (VLM: `VLMModelFactory`; embeddings: `EmbedderModelFactory`). `ModelTypeRegistry.contains(_:configuration:)` (new in 3.33.0) lets Halo test support **before** download from a fetched `config.json`.
- Downloads `*.safetensors`, `*.json`, `*.jinja` (`modelDownloadPatterns` in `ModelFactory.swift`). Repos that ship only `tokenizer.model` (SentencePiece) without `tokenizer.json` will fail tokenizer loading; validate that up front. [H]
- Load-time validation added in 3.33.0: factories call `model.validate(tokenizer:)`; strict tensor-name/shape checks; vision towers of VLM checkpoints are skipped for text use or loaded on first media use (Qwen 3.5/3.8, LFM2-VL), saving memory when Halo uses VLM repos for text. `ModelConfiguration.modelSubdirectory` loads from a repo subfolder. Weight loading reports per-byte progress through `LoadProgressHandlers(download:weights:)`. [release notes 3.33.0](https://github.com/ml-explore/mlx-swift-lm/releases/tag/3.33.0)
- "The package does not execute arbitrary Python model code from a repository." [model-compatibility.md]

### 5.3 Quantization formats [H]

mlx-swift `QuantizationMode`: `affine`, `mxfp4`, `mxfp8`, `nvfp4` (`Source/MLX/Ops.swift`). Per-layer mixed precision checkpoints load (regression tests added in 3.32.x). Hadamard-rotated ternary packs (PrismML Bonsai) and ParoQuant are supported for specific families. Community formats such as "OptiQ" or "oQ4e" ship extra sidecar files (`optiq_metadata.json`, `kv_config.json`, separate vision safetensors) and are **not guaranteed** to load in Swift; Halo should prefer plain `mlx-community` / `lmstudio-community` / vendor `*-MLX-*bit` repos. [L for OptiQ compatibility; untested]

Affine 4-bit with group size 64 costs ≈4.5 bits/weight (4-bit values + fp16 scale and bias per 64 weights), comparable to GGUF Q4_K_M (~4.8-4.9 bpw). [M]

### 5.4 Generation API and streaming [H]

- `ChatSession` (high level): `respond(to:)`, `streamResponse(to:)` (text), `streamDetails(...)` (events), `observe(to:using:)`, `interrupt(response:)`, mid-turn `steer(...)`, `fork(history:)` (copies KV cache into a new conversation), `saveCache(to:)`, `cacheStatus()`, `clear()`. Properties: `instructions`, `tools`, `toolDispatch`, `additionalContext` (template variables such as `enable_thinking`), `generateParameters`.
- `Generation` events: `.chunk(String)`, `.reasoning(String)` (thinking streamed separately since 3.33.0; string APIs no longer include thinking text), `.toolCall(ToolCall)`, `.rejectedToolCall`, `.info(GenerateCompletionInfo)` (tokens/sec, reasoning vs answer token counts, evicted tokens), `.steering`.
- Sampling defaults come from the repo's `generation_config.json` via `ModelContainer.defaultGenerateParameters`; `suppress_tokens` honored.
- Qwen 3.5 and Muse Glimmer honor a hard thinking budget; Gemma 4 thinking is toggled by `<|think|>` in the system prompt ([Gemma 4 model card](https://gemma.ai/models/gemma-4/model-card/)).
- Speculative decoding: MTP drafters (Qwen 3.5/3.6/3.8 via `SpeculativeDecodingConfig(mtpDrafter:blockSize:)`, Gemma 4 "assistant" drafters), LFM2 DSpark drafter. `mlx-community/Qwen3.8-27B-MTP-4bit` is a 0.24 GB drafter. [H for API; L for speedup on M4 Max, community reports range from none to ~2.2x]

### 5.5 Other capabilities relevant to Halo [H]

- `MLXEmbedders`: types `bert`, `roberta`, `distilbert`, `nomic_bert`, `qwen3`, `gemma3`/`gemma3_text`/`gemma3n` (EmbeddingGemma 1), `embedding_gemma2`/`embedding_gemma2_text`, `lfm2` (bidirectional). Registry includes `mlx-community/embeddinggemma-2-bf16`, `mlx-community/Qwen3-Embedding-0.6B-4bit-DWQ`, `mlx-community/LFM2.5-Embedding-350M-*`, bge, nomic, MiniLM, mxbai. `EmbedderModelContainer.memory()`.
- `MLXRerankers`: Jina reranker v3 MLX, bge-reranker-v2-m3. Useful for context-graph retrieval re-ranking.
- LoRA / DoRA training and PEFT adapters on quantized models: a future path for personalizing the dictation-cleanup model on device.
- `ModelContainer.memory()` and `KVCacheStatus.memoryBytes` (3.33.0); `container.estimator(parameters:)` to predict KV bytes for a context length; "Estimate what generation will need before it runs" (#748) landed on `main` 2026-11-30 (unreleased).

---

## 6. Hugging Face Hub integration inside the app

### 6.1 Search and browse via the HF API [H]

Endpoint: `GET https://huggingface.co/api/models` (Swift: `HubClient.listModels(search:author:filter:sort:direction:limit:full:config:...:pipelineTag:cardData:fetchConfig:)` in swift-huggingface; raw URLSession also fine).

Verified query patterns (2026-11-30):

| Goal | Query |
|---|---|
| MLX chat models | `?filter=mlx&pipeline_tag=text-generation&sort=downloads&direction=-1&limit=50` and repeat with `pipeline_tag=image-text-to-text` |
| GGUF chat models | `?filter=gguf&pipeline_tag=text-generation...` (+ `image-text-to-text`) |
| Trending | `sort=trendingScore` |
| Quantized variants of one base | `?filter=base_model:quantized:Qwen/Qwen3.5-9B&filter=mlx` (or `&filter=gguf`) |
| Free text | `search=qwen3.5` |
| By org | `author=mlx-community`, `author=lmstudio-community`, `author=unsloth`, `author=ggml-org` |
| Metadata in the list call | `expand[]=config` (gives `model_type`, `quantization`), `expand[]=gguf` (gives `architecture`, `context_length`, `chat_template`, `total` params, `totalFileSize`), `expand[]=gated`, `expand[]=downloads`, `expand[]=lastModified`, `expand[]=safetensors`, `expand[]=tags`, `expand[]=cardData` |
| File sizes before download | `GET /api/models/{id}?blobs=true` (siblings with `size`) or `GET /api/models/{id}/tree/main` (size, LFS oid, xetHash) |

Gotchas [H]:
- `num_parameters=min:...,max:...` did not filter correctly in testing; filter client-side.
- `safetensors.total` for MLX-quantized repos counts packed `U32` elements, not real parameters; use file sizes for memory estimates.
- Pagination is cursor-based via the `Link: <...>; rel="next"` header.
- Rate limits per 5-minute window: anonymous 500 API / 3,000 resolver calls per IP, free users 1,000 / 5,000, PRO 2,500 / 12,000; 429 with `RateLimit` / `RateLimit-Policy` headers. Debounce search-as-you-type and cache list results. [HF rate limits](https://huggingface.co/docs/hub/rate-limits)

### 6.2 Download with progress and resume [H]

Use `huggingface/swift-huggingface` 1.0.1 (2026-11-18, Apache-2.0, macOS 13+):

- `HubClient.downloadSnapshot(of:kind:to:revision:matching:progressHandler:)`: glob filtering, **size-weighted progress** ("units correspond to bytes" when tree sizes are known).
- `downloadFile(at:from:to:progress:)` and `resumeDownloadFile(resumeData:to:progress:)`.
- Source-verified resume logic (`HubClient+Files.swift`): bytes stream into an `.incomplete` blob, so "a cancellation or a killed process leaves a resumable file"; on retry it sends `Range: bytes=<offset>-` plus `If-Range` with the ETag, handles 416, validates size and ETag before atomically moving into `blobs/`.
- `HubClient` "doesn't support background sessions" (a background `URLSession` is replaced with a regular one). Downloads stop when Halo quits and resume from the incomplete blob on relaunch. Halo should persist a download queue and re-issue on launch.
- Optional `Xet` package trait (swift-xet) for HF's Xet storage transport; plain HTTPS resolve works without it.
- mlx-swift-lm wires this up via `#hubDownloader(hub)`; Halo can also write its own `Downloader` conformance (4-method protocol) to control patterns, revision pinning and progress UI.

### 6.3 Compatibility validation before download (recommended pipeline)

All from metadata calls, no weights downloaded:

1. `GET /api/models/{id}?expand[]=config&expand[]=gguf&expand[]=gated&expand[]=cardData&expand[]=library_name&expand[]=pipeline_tag&expand[]=tags` and `?blobs=true` for sizes.
2. **Format**: MLX (`library_name == "mlx"` or `config.quantization`), raw safetensors (`*.safetensors`, no quantization), GGUF (`gguf` present), else unsupported.
3. **Architecture**: MLX/raw → `LLMTypeRegistry.shared` / `VLMModelFactory` / `ModelTypeRegistry.contains(_:configuration:)` with the fetched `config.json` (some VLM repos nest `text_config.model_type`). GGUF → `gguf.architecture` vs the architectures compiled into the linked llama.cpp.
4. **Required files**: `config.json`, all shards listed in `model.safetensors.index.json`, `tokenizer.json`, a chat template (`chat_template.jinja` or `tokenizer_config.json.chat_template`), optional `generation_config.json`. Flag `auto_map` / `custom_code` tags as "may need Python code".
5. **Quantization**: mode/bits in the supported set (§5.3); warn on unknown sidecar formats.
6. **Memory fit**: `weights = Σ safetensors sizes` (docs show file totals within ~0.01% of resident bytes, [wired-memory.md](https://github.com/ml-explore/mlx-swift-lm/blob/main/Libraries/MLXLMCommon/Documentation.docc/wired-memory.md)); `kv = bytesPerToken × targetContext` from config geometry (§9); budget = `GPU.maxRecommendedWorkingSetBytes()` minus resident ASR/embedding/cleanup models minus 1-2 GB margin. Show green / amber / red.
7. **Capabilities**: tools if the chat template references `tools`; dialect via `ToolCallFormat.inferred(fromChatTemplate:)` or `tool_parser_type`; thinking if the template has `enable_thinking`, `<think>`, `reasoning_effort`; vision if `processor_config.json` exists.
8. **Gating and license**: `gated` (`false` / `"auto"` / `"manual"`), `cardData.license` (e.g. `apache-2.0`, `gemma`, `other` + `license_name: lfm1.0`). Show license before download.
9. **Pin a revision**: record the commit SHA from the API (`sha` field) and load with `ModelConfiguration(id:revision:)` (the `revision` parameter exists in 3.33.0, default `"main"`), so a model never silently changes under the user.

### 6.4 Disk cache location [H]

swift-huggingface cache resolution: `HF_HUB_CACHE` → `HF_HOME/hub` → non-sandboxed macOS `~/.cache/huggingface/hub`, sandboxed apps `Library/Caches/huggingface/hub` (app-scoped). Layout is Python-compatible (`models--org--name/{blobs,snapshots/<sha>,refs}`), so the HF CLI and llama.cpp share files. Override with `HubClient(host:bearerToken:cache: HubCache(location: .fixed(directory:)))`. [swift-huggingface README](https://github.com/huggingface/swift-huggingface)

Recommendation [M]: store Halo-managed models in `~/Library/Application Support/Halo/Models/hub` (a fixed `HubCache`), not `Caches`, because caches are treated as purgeable by the OS under storage pressure. If Halo ships non-sandboxed (Developer ID), offer to import from the existing `~/.cache/huggingface/hub` (the dev machine already has 5.9 GB there). Provide a "Storage" UI listing snapshots with size and last-used date, and delete via the cache layout (remove snapshot, then unreferenced blobs).

### 6.5 Gated models and HF tokens [H]

- Personal access token: store with Security framework (`kSecClassGenericPassword`, service e.g. `ai.halo.huggingface`, `kSecAttrAccessibleAfterFirstUnlock`), never in UserDefaults or logs; pass via `HubClient(host:bearerToken:)` or a custom `TokenProvider`. `TokenProvider.environment` reads `HF_TOKEN`, `HUGGING_FACE_HUB_TOKEN`, `HF_TOKEN_PATH`, `$HF_HOME/token`, `~/.cache/huggingface/token`; for a GUI app, only import the CLI token with explicit user consent.
- **Sign in with Hugging Face**: `HuggingFaceOAuth` product (`HuggingFaceAuthenticationManager`, macOS 14+) stores tokens in the Keychain (`keychainService`, `keychainAccount`). HF supports **public OAuth apps without a client secret** using PKCE and loopback redirects on any port. Scopes include `gated-repos` ("Read the content of public gated repos the user has been granted access to") and `request-gated-repos`. [HF OAuth docs](https://huggingface.co/docs/hub/oauth)
- Flow: if `gated != false` and no access, call `HubClient.requestModelAccess(...)` (needs `request-gated-repos`) or deep-link to the model page; `"manual"` gating needs author approval. Retry download after approval.
- Note: several 2026 defaults are **not gated** (Qwen3.5/3.6/3.8 Apache-2.0, Gemma 4 Apache-2.0, EmbeddingGemma 2 Apache-2.0). EmbeddingGemma-300m (2025) and Llama repos remain gated (`gated: manual` verified for `google/embeddinggemma-300m`).

---

## 7. Tool / function calling

### 7.1 Dialects used by major families and how mlx-swift-lm handles them [H]

`ToolCallFormat` cases in 3.33.0 (`Libraries/MLXLMCommon/Tool/ToolCallFormat.swift`), parsers mirror [mlx-lm tool_parsers](https://github.com/ml-explore/mlx-lm/tree/main/mlx_lm/tool_parsers):

| Family | Dialect | `ToolCallFormat` |
|---|---|---|
| Qwen2.5 / Qwen3 (Hermes JSON) | `<tool_call>{"name":..., "arguments":{...}}</tool_call>` | `.json` |
| Qwen3-Coder, Qwen3-Next, Nemotron | `<tool_call><function=name><parameter=k>v</parameter></function></tool_call>` | `.xmlFunction` |
| Qwen 3.5 / 3.6 / 3.8 | XML function format, sometimes falls back to Hermes JSON in the same frame | `.qwen35` |
| Llama 3.x | `<|python_tag|>{"name":..., "parameters":{...}}` | `.llama3` |
| Gemma 3 / FunctionGemma | `<start_function_call>call:name{k:<escape>v<escape>}<end_function_call>` | `.gemma` |
| Gemma 4 | `<|tool_call>call:name{key:<|"|>value<|"|>}<tool_call|>` | `.gemma4` |
| Mistral (tokenizer v11+), Ministral 3 | `[TOOL_CALLS]name[ARGS]{...}` | `.mistral` |
| GPT-OSS | Harmony frames `<|channel|>commentary to=functions.name<|message|>{...}<|call|>` | `.gptOSS` |
| LFM2 / LFM2.5 | `<|tool_call_start|>[func(arg='v')]<|tool_call_end|>` (Pythonic) | `.lfm2` |
| GLM-4 / 4.5+ | `<arg_key>/<arg_value>` and GLM-4-0414 markerless | `.glm4` |
| Kimi K2, MiniMax M2, MiniCPM5, Muse Glimmer (ATEM), Inkling 2 | model-specific | `.kimiK2`, `.minimaxM2`, `.miniCPM5`, `.atem`; `.inkling` only on `main` (2026-11-30), not in 3.33.0 |

Format selection: model-declared conventions (`ChatConventionsProviding`), a checkpoint's `tool_parser_type` (mlx-lm names), or inference from the chat template (`ToolCallFormat.inferred(fromChatTemplate:)`), which works for unknown fine-tunes as long as the template teaches a recognized dialect.

### 7.2 API shape [H]

- `ToolSpec = [String: any Sendable]` in OpenAI function format (`{"type":"function","function":{"name","description","parameters":<JSON Schema>}}`); `Tool<Input: Codable, Output: Codable>` wraps a schema plus handler. `$defs` are hoisted to the envelope root (fix #434).
- `ChatSession.tools` + optional `toolDispatch: (ToolCall) async throws -> String` for automatic multi-round loops; or consume `.toolCall` events from `streamDetails` and run tools yourself (better for user confirmation UI).
- `GenerateParameters.toolCallPolicy` (default: "conservative recovery and permissive argument validation"), `ToolSchemaValidator`, `RejectedToolCall` events for undeclared tools or invalid args.
- **MCP mapping**: an MCP tool's `name`, `description`, `inputSchema` map 1:1 to a `ToolSpec` dictionary at runtime, which suits MCP's dynamic tool lists. Foundation-Models-style APIs (AnyLanguageModel `Tool`) use `@Generable` argument types; dynamic MCP schemas there need `GenerationSchema`/`GeneratedContent` plumbing [L, verify]. Official MCP Swift SDK: `modelcontextprotocol/swift-sdk` 0.12.1 (2026-05-07; license transitioning MIT → Apache-2.0).

### 7.3 Practical guidance [M]

- Thinking models (Qwen 3.5+) emit reasoning before calls; mlx-swift-lm now routes it to `.reasoning`, and `ChatSession` replays it as `reasoning_content` across tool rounds (#663).
- Keep tool count small per turn (≤10-15) for 4B-9B models; route by intent first.
- llama.cpp path: tool parsing is not in the XCFramework; reuse mlx-swift-lm's parsers (they live in `MLXLMCommon`, which Halo links anyway) or use AnyLanguageModel's `LlamaLanguageModel`, which "depends on the model's chat format".

---

## 8. Structured / JSON output

| Path | Mechanism | Notes |
|---|---|---|
| **MLXGuidedGeneration** (mlx-swift-lm 3.32.3+) | Token-mask constrained decoding with vendored [XGrammar](https://github.com/mlc-ai/xgrammar) (Apache-2.0); JSON Schema, EBNF, XGrammar structural tags; macOS 14+ | "`GuidedGenerationLoop.run` can block for hundreds of milliseconds on a cold grammar compile... Don't call it from `@MainActor`"; pre-warm schemas on a background task. 3.33.0 puts the schema into the prompt and generates properties in declared order. [README](https://github.com/ml-explore/mlx-swift-lm/blob/main/Libraries/MLXGuidedGeneration/README.md) [H] |
| MLXFoundationModels + `@Generable` | Apple FM API on MLX models | macOS 27 only [H] |
| AnyLanguageModel `@Generable` | Guided generation on MLX and llama.cpp backends | Swift 6.3+ [H] |
| llama.cpp | `llama_sampler_init_grammar` (GBNF) and lazy-pattern grammars in `llama.h` | JSON Schema → GBNF converter is in `common` (not shipped in the XCFramework); port it (MIT) or use XGrammar [H] |

Halo use: action items / next steps / meeting metadata as a JSON Schema (`[{title, owner?, due?, sourceSpan}]`) through MLXGuidedGeneration with thinking disabled (or a structural tag that permits a `<think>` block first). Keep a non-constrained fallback with JSON repair for models where the grammar vocabulary extraction fails.

---

## 9. Context length and KV cache

### 9.1 KV bytes per token for candidate models [H for geometry, computed]

fp16 KV, full/global-attention layers only (linear-attention / short-conv layers keep a small fixed state; sliding-window layers are capped by the window). Geometry from each repo's `config.json` (`layer_types`, `num_key_value_heads`, `head_dim`, `global_head_dim`). Gemma 4 values are upper bounds (possible K/V sharing not modeled).

| Model | Native context | Full-attn layers / total | KV per token | KV @ 32k tokens |
|---|---|---|---|---|
| Qwen3.5-0.8B / 2B | 262,144 | 6 / 24 | 12 KiB | 384 MiB |
| Qwen3.5-4B / 9B | 262,144 | 8 / 32 | 32 KiB | 1.0 GiB |
| Qwen3.6-35B-A3B | 262,144 | 10 / 40 | 20 KiB | 640 MiB |
| Qwen3.8-27B | 262,144 | 16 / 64 | 64 KiB | 2.0 GiB |
| Gemma 4 12B | 262,144 | 8 global / 48 (+40 sliding, window 1024) | 16 KiB + ~320 MiB fixed | ~0.8 GiB |
| Gemma 4 26B-A4B | 262,144 | 5 global / 30 (+25 sliding) | 20 KiB + ~200 MiB fixed | ~0.8 GiB |
| LFM3-1.7B | 262,144 | 6 / 24 (+5 sliding, window 256) | 12 KiB | 384 MiB |
| Qwen3-8B (classic dense, for contrast) | 32,768 native | 36 / 36, 8 KV heads × 128 | 144 KiB | 4.5 GiB |

Meeting sizing [L]: ~150 spoken words/min ≈ 200 tokens/min, so 1 h ≈ 12k tokens, 2 h ≈ 24k tokens. All recommended models handle a 2-hour transcript in one pass with ≤1.5 GiB KV (Qwen3.8-27B: ~1.5 GiB). Qwen recommends ≥128k context to "preserve thinking capabilities" for long reasoning tasks ([Qwen3.5-9B card](https://huggingface.co/Qwen/Qwen3.5-9B)); for summaries with thinking off, 32k-64k is enough.

### 9.2 KV-cache controls in mlx-swift-lm [H]

- `GenerateParameters(kvCache: KVCacheConfiguration(strategy: .affine(...) | .turboQuant(.balanced)))`; TurboQuant uses Walsh-Hadamard rotation and asymmetric K/V precision. Prefill stays fp16, compression starts at decode. Rotating (bounded) caches are not compressible; choose `.allowPartial` / `.requireAtLeastOneLayer` / `.requireAllLayers`. [kv-cache-quantization.md](https://github.com/ml-explore/mlx-swift-lm/blob/main/Libraries/MLXLMCommon/Documentation.docc/kv-cache-quantization.md)
- Prompt-prefix reuse: `ChatSession.fork`, `saveCache(to:)` / prompt-cache restore, system-segment checkpoint (#845 on `main`). For dictation cleanup, prefill the fixed system prompt + few-shot examples once and fork per utterance, so time-to-first-token is dominated by the utterance itself.
- `RotatingKVCache` with `rewindCapacity`; MLX buffer cache cleared after each prefill chunk (3.33.0); balanced chunked prefill (`PrefillParameters`).

---

## 10. Running ASR + LLM simultaneously without memory blowups

### 10.1 Facts

- MLX buffer pool: "By the end of a long inference run, you may see several GB of cached memory"; control with `Memory.cacheLimit` / `Memory.set(cacheLimit:)`, `Memory.memoryLimit`, `Memory.clearCache()`, `Memory.snapshot()`; GPU budget via `GPU.maxRecommendedWorkingSetBytes()`. [H, `Source/MLX/Memory.swift`, `GPU+Metal.swift`]
- Wired memory: `WiredMemoryManager` + tickets (`WiredSumPolicy`, `WiredMaxPolicy`, `WiredFixedPolicy`), reservation tickets for resident weights, admission control that suspends work until capacity frees. Changing the OS wired limit needs macOS 15+. [H, MLXLMCommon README and wired-memory.md]
- Default GPU working-set cap is commonly reported as ~75% of RAM on larger Macs; it can only be raised with the undocumented `sudo sysctl iogpu.wired_limit_mb`, which a shipped app must not rely on. [M, [MLX docs](https://ml-explore.github.io/mlx/build/html/python/_autosummary/mlx.core.set_wired_limit.html) + community]
- MLX thread safety: maintainers said in Jan 2026 "it will be a while before we can provide true thread safety", then closed the issue 2026-04-24: "MLX has thread safety support in 0.31.2 now". mlx-swift-lm still documents an eval lock and per-container serialization. [H, [mlx#3078](https://github.com/ml-explore/mlx/issues/3078)]
- FluidAudio (Apache-2.0, v0.18.5 on 2026-11-29) runs Parakeet TDT v3 and others on the ANE via Core ML, "avoiding GPU/MPS entirely". [H, [FluidAudio](https://github.com/FluidInference/FluidAudio)]. The ASR report (separate) owns the ASR choice; this report only assumes ASR can live off the GPU.

### 10.2 Recommended runtime policy [M]

1. **Split hardware**: ASR on ANE (Core ML), LLM + embeddings on GPU (MLX). If ASR must run on MLX (e.g. parakeet-mlx), give it its own `ModelContainer`, keep each container's work on one serial executor, and never run two large prefills at once.
2. **One `ModelManager` actor** owns every loaded model, a memory budget (`GPU.maxRecommendedWorkingSetBytes()` minus 1.5-2 GB), measured sizes (`container.memory()`), and an LRU eviction policy. Priorities: ASR > cleanup model (latency critical, small, always resident) > embedder (small, resident or batch-loaded) > main LLM (largest; load on demand, unload after idle timeout, keep warm during meetings).
3. **Reservation tickets** for resident weights, active tickets sized from `container.estimator(...)` for each generation; `WiredSumPolicy` with a cap so admission control queues an agent run instead of over-committing during a live meeting.
4. **Cap the MLX buffer cache** (`Memory.cacheLimit` in the hundreds of MB) and call `Memory.clearCache()` after long summaries; subscribe to `DispatchSource.makeMemoryPressureSource` and evict the main LLM on `.warning`.
5. **Defer heavy work**: run summarization and embedding of a meeting after recording stops (or during silence), not concurrently with live dictation bursts.
6. **Budget examples** (resident during a live meeting with dictation; sizes from HF file listings, 2026-11-30):

| Tier | ASR (ANE) | Cleanup | Embedder | Main LLM (on demand) | KV @32k | Peak ≈ |
|---|---|---|---|---|---|---|
| 16 GB | Parakeet v3 Core ML (~0.6-1.2 GB, see ASR report) [L] | Qwen3.5-0.8B-4bit 0.63 GB (base chips) or 2B-4bit 1.72 GB | EmbeddingGemma 2 text path ~0.55 GB bf16 [L] or Qwen3-Embedding-0.6B-4bit 0.34 GB | Qwen3.5-4B-MLX-4bit 3.03 GB | 1.0 GiB | ~6-7.5 GB |
| 32 GB | same | Qwen3.5-2B-4bit 1.72 GB | EmbeddingGemma 2 | Qwen3.5-9B-4bit 5.95 GB | 1.0 GiB | ~10-11 GB |
| 48 GB+ | same | Qwen3.5-2B or 4B (1.7-3.0 GB) | EmbeddingGemma 2 | Qwen3.6-35B-A3B-4bit 20.4 GB **or** Qwen3.8-27B-4bit 16.05 GB (+0.24 GB MTP) | 0.6-2.0 GiB | ~25-27 GB |

The 48 GB row stays under the ~36 GB GPU cap with headroom for the OS and other apps; do not combine the 35B-A3B model with a second large model.

---

## 11. Default model recommendations (as of 2026-11-30)

All repos below were verified to exist on HF with the listed sizes; all `model_type`s are registered in mlx-swift-lm 3.33.0. Benchmarks are **vendor-reported** unless noted. Re-validate with Halo's own eval set (dictation cleanup fidelity, summary faithfulness, tool-call success) before locking defaults.

### 11.1 Summarization + next steps, and the tool-using agent (one shared resident model per tier)

| RAM tier | Default (MLX repo, size) | Why | Alternates |
|---|---|---|---|
| 16 GB | `mlx-community/Qwen3.5-4B-MLX-4bit` (3.03 GB). Base `Qwen/Qwen3.5-4B`, Apache-2.0, HF createdAt 2026-02-27 | Vendor: MMLU-Pro 79.1, IFEval 89.8, BFCL-V4 50.3, TAU2-Bench 79.9; 262k native context; hybrid attention (32 KiB/token) | `mlx-community/gemma-4-e4b-it-4bit` (5.15 GB, Apache-2.0, 128k ctx; vendor MMLU-Pro 69.4, Tau2 42.2); `mlx-community/Ministral-3-8B-Instruct-2512-4bit` (5.60 GB, Apache-2.0, Dec 2025) |
| 32 GB | `mlx-community/Qwen3.5-9B-4bit` (5.95 GB). Base `Qwen/Qwen3.5-9B`, Apache-2.0, 2026-02-27 | Vendor: MMLU-Pro 82.5, IFEval 91.5, BFCL-V4 66.1, TAU2 79.1 (beats GPT-OSS-20B and Qwen3-30B-A3B in the same table) | `mlx-community/gemma-4-12B-it-4bit` (6.74 GB, Apache-2.0, 2026-05-23; vendor MMLU-Pro 77.2, Tau2 69.0, 256k ctx, audio input); `lmstudio-community/granite-4.2-8b-MLX-4bit` (Apache-2.0, 2026-08); `mlx-community/gpt-oss-20b-MXFP4-Q8` (12.08 GB, Apache-2.0, 2025-08) |
| 48 GB+ (dev machine) | **Speed default**: `mlx-community/Qwen3.6-35B-A3B-4bit` (20.40 GB). Apache-2.0, 2026-04-15, MoE ~3B active | Measured ≈117 tok/s decode in Swift on M4 Max (§4.1); vendor MCP-Atlas 62.8, MCPMark 37.0, SWE-bench Verified 73.4 | **Quality option**: `mlx-community/Qwen3.8-27B-4bit` (16.05 GB, Apache-2.0, 2026-08-05; newest Qwen dense, thinking + `reasoning_effort`) with `mlx-community/Qwen3.8-27B-MTP-4bit` drafter; `mlx-community/gemma-4-26b-a4b-it-4bit` (15.34 GB, Apache-2.0; vendor MMLU-Pro 82.6, Tau2 68.2) |

Rationale for "one shared model": Halo's summarizer and agent never need different weights at the same time; sharing halves memory and load latency. Use thinking off (or low `reasoning_effort`) for summaries, thinking on for multi-step agent runs.

Watch list [L]: `thinkingmachines/Inkling-2-Mini` (Apache-2.0, released 2026-11-20, 26.4B, card targets "Apple silicon devices with 32GB or more"; Swift support merged on `main` 2026-11-30, not yet released); `nvidia/NVIDIA-Nemotron-3.5-Bolt-E4B-4GB` (2026-10-05, license "other"; `nemotron_h_puzzle` supported in 3.33.0); `microsoft/Aion-1.0-Instruct-2.3B` (MIT, 2026-11-18; `aion_instruct` not supported in Swift).

### 11.2 Dictation cleanup / formatting (fast, small, thinking disabled)

| Tier / chip class | Default | Size | Notes |
|---|---|---|---|
| 16 GB or base M-chip (100-153 GB/s) | `mlx-community/Qwen3.5-0.8B-4bit` | 0.63 GB | Ceiling ~150-240 tok/s on base chips [L]; quality risk on complex rewrites, so use a length/edit-distance guard and fall back to the raw transcript |
| 32 GB or Pro chips | `mlx-community/Qwen3.5-2B-4bit` | 1.72 GB | Same family and template as the main model, simplifies prompts |
| 48 GB+ / Max chips | `mlx-community/Qwen3.5-2B-4bit` default; `mlx-community/Qwen3.5-4B-MLX-4bit` as "higher quality" | 1.72 / 3.03 GB | 4B ceiling ~180 tok/s on M4 Max; benchmark end-to-end latency for a 60-word utterance before choosing |
| Alternate (all tiers) | `LiquidAI/LFM3-1.7B-MLX-4bit` | 0.97 GB | 2026-10-23, 256k ctx, "post-trained for agentic harnesses"; **LFM Open License v1.0: commercial use only below US$10M annual revenue** |

Implementation notes [M]: pass `additionalContext: ["enable_thinking": false]` for Qwen 3.5 (template default is thinking on); temperature 0-0.3; `maxTokens ≈ 1.5 × input tokens + 32`; precomputed system-prompt KV prefix via `fork`; streaming insertion is optional (Wispr-style apps paste the final text). Consider LoRA fine-tuning later on user corrections (mlx-swift-lm supports LoRA on quantized models).

Optional zero-download fallback: Apple Foundation Models on-device model (macOS 26+), clearly labeled as not swappable.

### 11.3 Local embedding model for the context graph

| Choice | Repo | License / date | Specs | Swift support |
|---|---|---|---|---|
| **Default** | `google/embeddinggemma-2` (MLX: `mlx-community/embeddinggemma-2-bf16`, 1.49 GB on disk incl. vision/audio encoders) | Apache-2.0, 2026-09-14 | 740M total; text path 270M (130M transformer + 140M embedder); vision 170M and audio 300M "selectively loadable"; 768-d with MRL 512/256/128; 8,192-token context; vendor MTEB multilingual v2 61.36 (60.41 at 256-d), MTEB eng v2 68.46, MTEB code 78.68; task prefixes required (`task: search result \| query: ...`, `title: ... \| text: ...`) | `embedding_gemma2` / `embedding_gemma2_text` in MLXEmbedders 3.33.0 [H] |
| Fallback (smaller, older OSes / earlier mlx-swift-lm) | `mlx-community/Qwen3-Embedding-0.6B-4bit-DWQ` (0.34 GB) | Apache-2.0, 2025-06 | 1024-d, MRL 32-1024, 32k context, instruction-aware | `qwen3` embedder [H] |
| Not recommended as default | `LiquidAI/LFM2.5-Embedding-350M` | LFM Open License v1.0 (revenue cap) | 512-token max | supported |
| OS fallback | Apple `NLContextualEmbedding` | Apple | zero download | NaturalLanguage framework |

Store `(modelID, revision, dimension, prefixScheme)` with every vector; changing the embedder requires a background re-embed job. Use 256-d MRL vectors for the graph index (vendor table shows small quality loss vs 768-d) and keep full 768-d only if storage allows. Optional reranker: `MLXRerankers` with Jina reranker v3 MLX.

---

## 12. Proposed Halo LLM layer (sketch, verify against 3.33 APIs)

```swift
// Halo-owned abstraction; MLX implementation first, llama.cpp second.
protocol LocalLLMEngine: Sendable {
    func validate(_ repo: HubRepoInfo) async -> CompatibilityVerdict   // §6.3, no weights
    func load(_ spec: ModelSpec, progress: @Sendable (LoadPhase, Double) -> Void) async throws -> LoadedModelHandle
    func stream(_ request: ChatRequest, on model: LoadedModelHandle) -> AsyncThrowingStream<LLMEvent, Error>
    func unload(_ model: LoadedModelHandle) async
}
enum LLMEvent: Sendable { case text(String), reasoning(String), toolCall(name: String, argumentsJSON: String), done(stats: GenerationStats) }
```

MLX backend wiring (names verified in source; exact argument labels may differ):

```swift
import HuggingFace; import Tokenizers; import MLXHuggingFace; import MLXLLM; import MLXLMCommon

let cache = HubCache(location: .fixed(directory: haloModelsDir))      // Application Support, §6.4
let hub = HubClient(host: HubClient.defaultHost, bearerToken: keychainToken, cache: cache)
let container = try await LLMModelFactory.shared.loadContainer(
    from: #hubDownloader(hub),
    using: #huggingFaceTokenizerLoader(),
    configuration: ModelConfiguration(id: "mlx-community/Qwen3.5-9B-4bit"))
let session = ChatSession(container)            // set instructions, tools (MCP → ToolSpec), additionalContext
for try await event in session.streamDetails(to: prompt) { /* .chunk / .reasoning / .toolCall / .info */ }
```

GGUF backend options: (a) `AnyLanguageModel` with only the `Llama` trait (`LlamaLanguageModel(modelId: "org/repo-GGUF:Q4_K_M")` downloads into the shared HF cache), or (b) `mattt/llama.swift` directly plus swift-jinja templates and MLXLMCommon tool parsers. Option (a) is less code; option (b) gives full control. Known llama.cpp gotcha: the Metal backend can assert at process exit while a model is resident; AnyLanguageModel registers an exit handler and documents `GGML_METAL_NO_RESIDENCY=1` as the guaranteed workaround (at the cost of unwired memory between requests). [H, AnyLanguageModel README]

---

## 13. Risks and mitigations

| Risk | Mitigation |
|---|---|
| Toolchain mismatch blocks MLX builds (Swift 6.2 vs 6.3+) | Upgrade to macOS 26.6+/Xcode 27 first; record in CLAUDE.md |
| mlx-swift-lm API churn (3.x breaking changes in every minor: enum cases, `throws`, deprecations) | Pin `.upToNextMinor`, wrap behind `LocalLLMEngine`, upgrade deliberately with integration tests (MLXScriptedLM for unit tests) |
| New architectures appear in Python mlx-lm before Swift | GGUF fallback; show "supported soon" from compatibility check; optional Python mlx-lm sidecar for power users |
| Grammar compile stalls UI | Run guided generation off the main actor; pre-warm schemas |
| Memory over-commit during meetings | ModelManager actor, wired tickets, cache limits, ANE for ASR, deferred summarization |
| Model license surprises (LFM revenue cap, Gemma 3-era terms, Llama community license) | Show `cardData.license` and gating before download; only ship Apache-2.0/MIT defaults |
| Community MLX conversions with exotic sidecars fail to load | Prefer `mlx-community`/`lmstudio-community`/vendor repos; validate files list; catch load errors and suggest a sibling quant |
| HF rate limits / egress allowance | Debounce, cache API responses, encourage sign-in; resumable downloads |

---

## 14. Facts worth keeping in CLAUDE.md / README (kept current)

The user asked for a CLAUDE.md and README that stay up to date. This report does not edit them; these are the LLM-layer facts that belong there:

- Build requires macOS 26.6+ and Xcode 27.x (Swift 6.4); mlx-swift ≥0.31.5 needs Swift tools 6.3. Use `xcodebuild`, not `swift build`, for anything linking MLX (Metal shaders).
- LLM stack: mlx-swift-lm 3.33.x (`.upToNextMinor`), swift-huggingface 1.0.x, swift-transformers 1.4.x; optional AnyLanguageModel 1.4.x (`Llama` trait) or llama.swift 3.x for GGUF.
- Model cache: `~/Library/Application Support/Halo/Models/hub` (HF cache layout); tokens only in Keychain.
- Default model IDs per tier (§11) and the embedder ID + dimension (re-embed on change).
- Compatibility rule: MLX direct → on-device convert → GGUF → unsupported.

---

## 15. Open questions

1. Will Halo be sandboxed / Mac App Store, or Developer ID? This decides cache sharing with `~/.cache/huggingface` and OAuth redirect style.
2. Minimum supported macOS: 26 (recommended) vs 15? mlx-swift-lm allows macOS 14, Foundation Models fallback needs 26.
3. Should the agent support GGUF-only architectures at launch, or ship MLX-only first and add llama.cpp later? (Recommendation: MLX-only for v1, keep the protocol seam.)
4. Accept LFM Open License models as user-selectable (yes) but never as defaults (recommended)?
5. On-device conversion memory profile for 9B-27B bf16 sources on 16-32 GB Macs is unmeasured.
6. Real end-to-end cleanup latency on base M-series chips needs measurement (benchmark agent).
7. Gemma 4 K/V sharing details may make §9.1 Gemma numbers smaller; verify with `container.estimator`.

---

## 16. Sources

Code and releases (queried 2026-11-30 with `gh`/HF API):
- mlx-swift-lm: https://github.com/ml-explore/mlx-swift-lm (releases 3.33.0 2026-11-17, 3.32.3 2026-09-30, 3.31.4 2026-06-30, 3.31.3 2026-04-15); docs: [using.md](https://github.com/ml-explore/mlx-swift-lm/blob/main/Libraries/MLXLMCommon/Documentation.docc/using.md), [model-compatibility.md](https://github.com/ml-explore/mlx-swift-lm/blob/main/Libraries/MLXLMCommon/Documentation.docc/model-compatibility.md), [wired-memory.md](https://github.com/ml-explore/mlx-swift-lm/blob/main/Libraries/MLXLMCommon/Documentation.docc/wired-memory.md), [kv-cache-quantization.md](https://github.com/ml-explore/mlx-swift-lm/blob/main/Libraries/MLXLMCommon/Documentation.docc/kv-cache-quantization.md), [MLXGuidedGeneration README](https://github.com/ml-explore/mlx-swift-lm/blob/main/Libraries/MLXGuidedGeneration/README.md), [MLXEmbedders README](https://github.com/ml-explore/mlx-swift-lm/blob/main/Libraries/MLXEmbedders/README.md), source files `LLMModelFactory.swift`, `ModelConversion.swift`, `Tool/ToolCallFormat.swift`, `Tool/ToolCallFormatInference.swift`, `ChatSession.swift`, `ModelFactory.swift`
- mlx-swift: https://github.com/ml-explore/mlx-swift (0.33.0 2026-10-27; `Package.swift` per tag; `Source/MLX/Memory.swift`, `GPU+Metal.swift`, `Ops.swift`)
- mlx-swift-examples: https://github.com/ml-explore/mlx-swift-examples
- mlx-lm (Python): https://github.com/ml-explore/mlx-lm (v0.32.2 2026-10-16)
- MLX thread safety: https://github.com/ml-explore/mlx/issues/3078
- Swift vs Python perf: https://github.com/ml-explore/mlx-swift-lm/issues/124
- swift-huggingface: https://github.com/huggingface/swift-huggingface (1.0.1 2026-11-18; `HubClient.swift`, `HubClient+Files.swift`, `TokenProvider.swift`)
- swift-transformers: https://github.com/huggingface/swift-transformers (1.4.0 2026-11-02)
- swift-jinja: https://github.com/huggingface/swift-jinja (3.2.1 2026-11-17)
- AnyLanguageModel: https://github.com/huggingface/AnyLanguageModel (1.4.1 2026-11-20)
- llama.cpp: https://github.com/ggml-org/llama.cpp (v1.0.0 2026-11-13, v1.1.0 2026-11-26; `build-xcframework.sh`, `include/llama.h`, `src/llama-arch.cpp`, [docs/xcframework.md](https://github.com/ggml-org/llama.cpp/blob/master/docs/xcframework.md))
- llama.swift: https://github.com/mattt/llama.swift (3.0.0 2026-11-18)
- LocalLLMClient: https://github.com/tattn/LocalLLMClient (0.5.0 2026-04-25)
- FluidAudio: https://github.com/FluidInference/FluidAudio (v0.18.5 2026-11-29)
- XGrammar: https://github.com/mlc-ai/xgrammar (Apache-2.0)
- MCP Swift SDK: https://github.com/modelcontextprotocol/swift-sdk (0.12.1 2026-05-07)
- Core AI models: https://github.com/apple/coreai-models

Apple:
- Xcode 26.4 notes: https://developer.apple.com/documentation/xcode-release-notes/xcode-26_4-release-notes
- Xcode 27 notes: https://developer.apple.com/documentation/xcode-release-notes/xcode-27-release-notes ; 27.1: https://developer.apple.com/documentation/xcode-release-notes/xcode-27_1-release-notes
- M5 bandwidth: https://www.apple.com/newsroom/2025/10/apple-unleashes-m5-the-next-big-leap-in-ai-performance-for-apple-silicon/ ; M4 Max: https://www.apple.com/me/mac-studio/specs/ ; M4 120 GB/s: https://www.engadget.com/computing/apples-m5-chip-pushes-ai-performance-with-new-neural-accelerators-193745702.html

Hugging Face:
- API listing counts and metadata: https://huggingface.co/models?library=gguf , https://huggingface.co/api/models (queried 2026-11-30)
- OAuth: https://huggingface.co/docs/hub/oauth ; Rate limits: https://huggingface.co/docs/hub/rate-limits ; Egress: https://huggingface.co/docs/hub/download-analytics
- Model cards: [Qwen3.5-9B](https://huggingface.co/Qwen/Qwen3.5-9B), [Qwen3.5-4B](https://huggingface.co/Qwen/Qwen3.5-4B), [Qwen3.6-35B-A3B](https://huggingface.co/Qwen/Qwen3.6-35B-A3B), [Qwen3.6-27B](https://huggingface.co/Qwen/Qwen3.6-27B), [Qwen3.8-27B](https://huggingface.co/Qwen/Qwen3.8-27B), [Gemma 4 model card](https://gemma.ai/models/gemma-4/model-card/), [Gemma 4 launch blog](https://blog.google/innovation-and-ai/technology/developers-tools/gemma-4/), [EmbeddingGemma 2](https://huggingface.co/google/embeddinggemma-2), [Qwen3-Embedding-0.6B](https://huggingface.co/Qwen/Qwen3-Embedding-0.6B), [LFM3-1.7B](https://huggingface.co/LiquidAI/LFM3-1.7B) and its LICENSE, [LFM2.5-Embedding-350M](https://huggingface.co/LiquidAI/LFM2.5-Embedding-350M), [Inkling-2-Mini](https://huggingface.co/thinkingmachines/Inkling-2-Mini), [Ministral-3-8B](https://huggingface.co/mistralai/Ministral-3-8B-Instruct-2512), [granite-4.2-8b](https://huggingface.co/ibm-granite/granite-4.2-8b)

Third-party benchmarks / coverage (indicative only):
- https://antekapetanovic.com/blog/qwen3.5-apple-silicon-benchmark/ (2026-03-18)
- https://cloudnews.tech/ollama-nearly-doubles-llm-speed-on-mac-with-mlx-but-theres-a-catch/
- MLX wired limit docs: https://ml-explore.github.io/mlx/build/html/python/_autosummary/mlx.core.set_wired_limit.html

---

## Independent verification

Adversarial re-check performed 2026-11-30 by a separate agent using primary sources only (GitHub API via `gh`, HF API via curl, Apple release-notes JSON, local `swift`/`xcodebuild`, a local SwiftPM resolution test, and a full re-run of the coverage measurement). Verdicts: **confirmed**, **refuted**, **outdated**, **unverifiable**. No claim was refuted; several need corrections or caveats, listed per row.

### Verdict table

| # | Claim (short) | Verdict | Evidence (primary) | Correction / caveat |
|---|---|---|---|---|
| 1 | mlx-swift 0.31.5+ (incl. 0.33.0) is tools 6.3; Swift 6.2 cannot build it; Xcode 26.4 needs macOS 26.2+, Xcode 27 needs 26.6+ | confirmed | `Package.swift` at tags 0.31.5, 0.31.6, 0.32.2, 0.32.3, 0.33.0 all read `// swift-tools-version: 6.3;(experimentalCGen)`; 0.31.4 reads 5.12. Local test: a 6.3 manifest fails on this Mac with "using Swift tools version 6.3.0 but the installed version is 6.2.0". Apple notes JSON: Xcode 26.4 and 26.6 "requires a Mac running macOS Tahoe 26.2 or later" (Swift 6.3); Xcode 27, 27.1, 27.2 "requires ... macOS Tahoe 26.6 or later" (Swift 6.4) | The **minimum** path is macOS 26.2+ with Xcode 26.4 to 26.6 (26.6 released 2026-06-25, Swift 6.3.3); Xcode 27.x is only required for macOS 27 SDK features (MLXFoundationModels, Core AI). Latest stable is **Xcode 27.2 (2026-10-29, Swift 6.4.2)**; 27.3 beta 2 is 2026-11-16 ([xcodereleases.com data](https://xcodereleases.com/data.json)). Also: a SwiftPM resolve on this Mac of `mlx-swift .upToNextMinor(from: "0.31.3")` picked **0.31.4** and skipped the 6.3 manifests, so mlx-swift-lm **3.31.4** (2026-06-30, pins 0.31.4) also resolves on Swift 6.2, not only 3.31.3 as §1 says (resolution verified, full compile not tested) |
| 2 | mlx-swift-lm 3.33.0 (2026-11-17) selects by `model_type` (69 LLM + 24 VLM keys), never runs repo Python, `ModelTypeRegistry.contains` allows a pre-download check | confirmed | Counted keys in `LLMTypeRegistry.shared` (69) and `VLMTypeRegistry.shared` (24) at tag 3.33.0. `model-compatibility.md`: "The package does not execute arbitrary Python model code from a repository." `Registries/ModelTypeRegistry.swift` has `contains(_:)` and `contains(_:configuration:)`; release notes list the latter as new (#778) | "Loads any repo whose `model_type` is registered" is overstated: the same doc lists tensor names/shapes, quantization mode, tokenizer files and memory as further conditions. `ModelTypeRegistry` is an `actor`, so calls need `await`. `contains(_:)` already existed in 3.32.3; only the `configuration:` overload is new |
| 3 | Coverage: 75.8% of top-1000 MLX text-gen repos (89.3% download-weighted); llama.cpp 97.5% of top-1000 GGUF; ~228k GGUF vs ~30.5k MLX repos | confirmed (numbers), with corrections | Re-ran with `filter=mlx`/`filter=gguf`, `expand[]=config`/`gguf`: MLX text-gen 758/1000 = **75.8%**, **89.3%** download-weighted, 51 without `model_type` (exact match); MLX image-text-to-text 65.3% / 85.8% (match). `models-json?...&withCount=true`: gguf 227,965; mlx 30,524; gguf+text-gen 44,951; mlx+text-gen 13,584 (matches within a few repos). `LLM_ARCH_NAMES` in `src/llama-arch.cpp` has 184 names | **GGUF uses a different denominator**: 964/1000 = **96.4%** (93.8% download-weighted) when the 11 repos with no `gguf.architecture` count as unsupported, as they did for MLX; 97.5% is 964/989. **"Misses are mostly 100B+" holds by count only.** By downloads the biggest misses fit a laptop: `bailing_hybrid` (rapid-mlx/Ling-3.0-tiny-MLX-4bit, 4.4 GB), `seed_oss` (Seed-OSS-36B), `ernie4_5_moe` (ERNIE-4.5-21B-A3B), `flint` (22.6 GB), `inkling2_loop` (Inkling-2-Mini), `glm4v` (GLM-4.6V-Flash, 7.1 GB), `lfm3_vl` (LFM3-VL-2B), `paddleocr_vl` |
| 4 | MLX ~1.6 to 1.9x faster decode than llama.cpp on M4 Max for Qwen3.5-35B-A3B (~126-132 vs ~70-72 tok/s); mlx-swift-lm at parity with Python (117 vs 114 tok/s, May 2026) | confirmed (as reported by sources); confidence medium | [antekapetanovic.com appendix](https://antekapetanovic.com/blog/qwen3.5-apple-silicon-benchmark/) (2026-03-18, M4 Max 128 GB, macOS 26.3): mlx-py native 126.4-131.8, llama.cpp native 70.4-72.4. [mlx-swift-lm #124 comment](https://github.com/ml-explore/mlx-swift-lm/issues/124) by john-rocky (2026-05-01, M4 Max 96 GB): decode 117.31 vs 114.07, prefill 540 vs 512 | Native ratio is **1.75 to 1.87x**; 1.6x appears only with client wall-clock numbers. Different quants (MLX affine 4-bit vs Unsloth Q4_K_XL), Python mlx-lm rather than Swift, one short prompt, MoE only, and March builds that predate llama.cpp v1.0/v1.1 (2026-11). The parity figure is one contributor's 3-trial run; another contributor measured a ~1.75x Swift decode deficit on M1 Ultra (2026-03-21), and the issue is still OPEN. Many web summaries of the gap are secondary sites quoting one another. Re-measure on the dev Mac |
| 5 | Official llama.cpp XCFramework is `LLAMA_BUILD_COMMON=OFF`: no Jinja, no tool parsers, no schema-to-grammar; only `llama.h` (GBNF, built-in template list) and mtmd | confirmed | `build-xcframework.sh` (master): `LLAMA_BUILD_COMMON=OFF`, `LLAMA_BUILD_TOOLS=OFF`; only `llama.h`, ggml headers, `gguf.h`, `mtmd.h`, `mtmd-helper.h` are copied. `llama.h`: `llama_chat_apply_template` "does not use a jinja parser. It only support a pre-defined list of template"; `llama_sampler_init_grammar` and `..._lazy_patterns` present | The v1.0.0 and v1.1.0 GitHub releases ship **no** XCFramework asset (v1.1.0 has only `nightly-tag.txt` pointing to `b12774`). The XCFramework comes with the `bNNNNN` tags (llama.swift 3.0.0 pins `b12359` = v1.0.0 with a checksum), so pin by b-tag and checksum |
| 6 | 14 tool-call dialects in 3.33.0, dialect inferred from the chat template, OpenAI-style `ToolSpec` maps 1:1 to MCP `inputSchema` | confirmed | `ToolCallFormat.swift` at 3.33.0 has 14 cases: json, lfm2, xmlFunction, qwen35, glm4, gemma, gemma4, kimiK2, minimaxM2, miniCPM5, atem, mistral, llama3, gptOSS. `Tool.swift`: `public typealias ToolSpec = [String: any Sendable]` built as `{"type":"function","function":{...,"parameters":...}}` | Template inference is the **last resort**: a model-declared convention or an explicit `tool_parser_type` comes first. Harmony/Onyx are never guessed from the template (`ToolCallFormatInference.swift`). `ToolSchemaValidator` is partial and "fails open" on unsupported JSON Schema keywords. MCP `outputSchema`, `annotations` and `title` have no `ToolSpec` equivalent |
| 7 | MLXGuidedGeneration (vendored XGrammar, Apache-2.0) constrains any MLX model to JSON Schema/EBNF on macOS 14+; cold compile blocks hundreds of ms | confirmed | `Libraries/MLXGuidedGeneration/README.md` at 3.33.0 (verbatim WARNING about cold compile, "Don't call it from `@MainActor`", pre-warm with a throwaway `GrammarConstraint`). XGrammar repo license: Apache-2.0 (latest v0.2.9, 2026-11-09) | Vendored with a renamed C++ namespace, so it can coexist with another XGrammar copy. The C++ only compiles when `MLXGuidedGeneration` (or MLXFoundationModels with its trait) is linked |
| 8 | swift-huggingface 1.0.1: resumable `.incomplete` blobs with Range + If-Range, size-weighted progress, Python-compatible cache, `HubCache(.fixed)`, no background URLSession | confirmed | `HubClient+Files.swift` at 1.0.1: streams into `incompleteBlobPath`, sets `Range: bytes=<offset>-`, handles 416, checks size before moving into `blobs/`. README: "Snapshot progress uses size-weighted units". `CacheLocationProvider.swift`: `HF_HUB_CACHE`, then `HF_HOME/hub`, then `~/.cache/huggingface/hub` (non-sandboxed) or `Library/Caches/huggingface/hub` (sandboxed); `.fixed(directory:)`. `HubClient.swift`: "`HubClient` doesn't support background sessions" | **If-Range is skipped for weight shards.** HF answers LFS/Xet files with `X-Linked-ETag` and `X-Repo-Commit` (checked with a HEAD request on `mlx-community/Qwen3.5-4B-MLX-4bit`), and the code sends If-Range only for non-linked, non-weak ETags. It also drops If-Range on cross-host redirects. For weights, resume safety comes from the commit hash. The final check covers size and ETag only, with no SHA-256 content hash |
| 9 | HF OAuth: public apps without secret (PKCE, loopback any port), `gated-repos` and `request-gated-repos` scopes; swift-huggingface stores OAuth tokens in Keychain | confirmed | [hub-docs `docs/hub/oauth.md`](https://huggingface.co/docs/hub/oauth) (last change 2026-11-12): "Public OAuth apps (no secret)", loopback `http` URIs accept any port per RFC 8252, scope list includes both. `HuggingFaceAuthenticationManager.swift`: `kSecClassGenericPassword` storage; `OAuthClient.swift`: PKCE S256 | The any-port rule applies only to `http` loopback (`localhost`, `127.0.0.1` and `[::1]` match separately). swift-huggingface's manager uses `ASWebAuthenticationSession` with a custom-scheme redirect, which needs an exact match. Its `Scope` enum has **no** `gated-repos` case, so use `.other("gated-repos")`. HF also supports the device-code flow for public apps |
| 10 | MLX core thread safety in 0.31.2 (issue closed 2026-04-24); FluidAudio runs Parakeet on ANE via Core ML without the GPU | confirmed, with correction | mlx#3078 closed 2026-04-24 by zcbenz: "MLX has thread safety support in 0.31.2 now"; MLX v0.31.2 notes (2026-04-22): "MLX can be used by multiple threads for independent computations". FluidAudio README: "avoiding GPU/MPS entirely"; `ASR/Parakeet/SlidingWindow/TDT/AsrModels.swift`: Parakeet encoder defaults to `.cpuAndNeuralEngine`, preprocessor CPU-only | **mlx-swift version numbers do not track MLX core.** Submodule pointers show mlx-swift 0.31.2 to 0.31.6 all bundle MLX core **v0.31.1**. mlx-swift 0.32.2/0.32.3 bundle v0.32.2, and 0.33.0 bundles v0.32.4. Core thread safety therefore reaches Swift only with **mlx-swift 0.32.2+ (2026-09-28)**, never on a Swift-6.2-compatible stack. FluidAudio's Parakeet GPU encoder is opt-in (code comment: ~24% faster on GPU). Phonon-2.5 runs its encoder on the GPU by default |
| 11 | Defaults Qwen3.5-4B (3.03 GB), Qwen3.5-9B (5.95 GB), Qwen3.6-35B-A3B (20.4 GB), Apache-2.0, 262k ctx, hybrid attention; EmbeddingGemma 2 (Apache-2.0, 768-d, MRL to 256-d, 8k) in MLXEmbedders 3.33.0 | confirmed | HF API `?blobs=true`: safetensors 3.03 / 5.95 / 20.40 GB; all `apache-2.0`, not gated. Base `config.json`: `max_position_embeddings` 262144; 8 of 32 full-attention layers × 4 KV heads × 256 = 32 KiB/token (4B, 9B); 10 of 40 × 2 × 256 = 20 KiB/token (35B-A3B). `google/embeddinggemma-2` card: 768-d output, 8,192-token context, Apache-2.0, created 2026-09-14. `MLXEmbedders/ModelFactory.swift` registers `embedding_gemma2` and `embedding_gemma2_text` | MRL goes down to **128-d** (768/512/256/128). The card calls it near-lossless to 256-d and degraded at 128-d. Text `config.json` lists `max_position_embeddings` 262144, but the card's usable context is 8,192 tokens shared across modalities. Vendor benchmark scores were not re-verified. No newer small Qwen dense models exist after Qwen3.5 (newest Qwen LLMs: Qwen3.8-27B 2026-08-05, Qwen3.8-Flash-Next 2026-08-24) |
| 12 | LFM Open License v1.0 permits commercial use only below US$10M annual revenue | confirmed | `LiquidAI/LFM3-1.7B` LICENSE: "Threshold" = "annual revenue of 10 million United States dollars ($10,000,000) or more"; s.5(a) conditions commercial rights on not exceeding it. `cardData.license_name: lfm1.0` on LFM3-1.7B, LFM3-1.7B-MLX-4bit, LFM2.5-1.2B-Instruct and LFM2.5-Embedding-350M | Non-profits are exempt for non-commercial or research use (s.5(c)). The cap applies to each licensee, so an end user's commercial use counts too, not only Halo's |

### Missed or under-stated items

1. **The HF `/api/models` endpoint ignores `library=`.** `library=mlx&pipeline_tag=text-generation` returned `openai-community/gpt2` and other `transformers` repos. Use `filter=mlx` / `filter=gguf` there. The web `models-json` endpoint does honour `library=`, but returns `numTotalItems` only with `withCount=true`. The in-app browser must use `filter=`.
2. **Cheaper toolchain fix:** macOS 26.2 + Xcode 26.6 (Swift 6.3.3) is enough to build mlx-swift-lm 3.33 without MLXFoundationModels. Choose Xcode 27.2 only if macOS 27 SDK features are wanted now.
3. **Traits in Xcode:** mlx-swift-lm 3.33.0 turns on the `FoundationModelsIntegration` trait by default, and Xcode cannot toggle package traits. This is harmless unless Halo links `MLXFoundationModels` while building against an SDK older than macOS 27.
4. **Unequal coverage denominators** (row 3). Excluding unknown `model_type` too, MLX would be 758/949 = 79.9%.
5. **Laptop-sized gaps in Swift today:** Ling-3.0-tiny (`bailing_hybrid`), ERNIE-4.5-21B-A3B, Seed-OSS-36B, GLM-4.6V-Flash (`glm4v`), LFM3-VL-2B (`lfm3_vl`), Inkling-2-Mini (on `main` only). The GGUF fallback or a port tracker matters more than the executive summary implies.
6. **Pin llama.cpp by b-tag:** v1.x release pages carry no binaries (row 5).
7. **Download integrity:** swift-huggingface checks only size and ETag on completion. Halo could optionally hash LFS files against `X-Linked-ETag` (the sha256) for corruption detection.
8. **Thread safety:** the thread-safety and toolchain questions are coupled (row 10). Halo should still serialize generation per model actor, as the report recommends.

Overall reliability of the report: **high**. All 12 decision-critical claims held up against primary sources; the corrections above are refinements and caveats, not reversals.
