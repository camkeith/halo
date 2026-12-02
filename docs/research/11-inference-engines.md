# 11. LLM / VLM inference engines for any Hugging Face model on Apple Silicon

Research date: 2026-11-30. Scope: choose the local LLM (and vision-language model) runtime for Halo, given the
hard requirement "I want this app to be snappy. So use rust or whatever is the best option and use a VLM engine to
run a huggingface model if you have to." Out of scope (covered by sibling reports): ASR engines, MCP Swift SDK,
macOS capture APIs, build/ship.

Confidence legend: **[H]** verified from primary source (repo, release, docs) or measured locally; **[M]** credible
secondary source or vendor benchmark with stated method; **[L]** anecdote, blog, or vendor marketing without method.

---

## TL;DR

1. **Primary engine: MLX, embedded in-process through `mlx-swift-lm` (Swift, MIT).** It has the best decode
   throughput on Apple Silicon in most independent tests, it is Apple's first-party path to the M5 GPU
   Neural Accelerators, it has no Python, and one package covers LLMs, VLMs (screen context), embeddings
   (context graph), grammar-constrained JSON, tool-call parsing, speculative decoding and prompt-cache reuse.
   Apple is also making MLX a first-class backend of its own Foundation Models API in macOS 27
   (`MLXLanguageModel`), which de-risks the choice. **[H]**
2. **Coverage fallback: llama.cpp (GGUF), also in-process** via the official `llama.xcframework` or the
   `llama.swift` package (MIT). It supports about 183 architectures versus about 60 to 70 in `mlx-swift-lm`, and
   Hugging Face hosts about 228,000 GGUF repos versus about 30,500 MLX repos. When a user pastes a Hugging Face
   model whose architecture MLX Swift does not support, the app resolves a GGUF build and runs it in llama.cpp.
   Together the two engines get as close to "any Hugging Face model" as anything that runs well on a Mac. **[H]**
3. **Rust is not the deciding factor for inference speed.** Tokens/s is set by GPU kernels (MLX, ggml, or candle
   Metal shaders), not by the host language. The best Rust-native engine, **mistral.rs** (MIT), has the richest
   feature list (raw safetensors loading with in-situ quantization, built-in MCP client, tool calling, 60
   architectures), but its Metal path has historically trailed MLX and llama.cpp, its crates.io release lags
   GitHub by 6 months, and it has no Swift binding. It is a credible alternative only if the team picks a Rust
   application core; it is not the best choice for a Swift app. **[M]**
4. **"VLM engine" read as vLLM: do not ship it.** `vllm-metal` (v0.34.0, 2026-11-25) is real and improving, but it
   is an Alpha-status Python server that pulls in PyTorch, vLLM, exact-pinned MLX, and transformers. Its model
   layers come from `mlx_lm`, so it cannot beat MLX on single-user latency; its wins are multi-request
   batching, which a single-user dictation app does not need. **[H]**
5. **"VLM engine" read as vision-language model: yes, but not on the dictation hot path.** For screen-aware
   formatting, the Accessibility API plus Apple Vision OCR is far cheaper (measured 10 to 12 ms fast / 130 ms
   accurate per 1440x900 window, exact text, no GPU, no model download). A small VLM (measured: Qwen3.5-2B 4-bit
   read the same window correctly in 350 ms end to end at 720x450, 1.04 s at 1440x900, about 2.8 GB resident) is
   worth running in the same MLX runtime only for agent questions that need layout or images. Avoid Apple FastVLM in the
   product: its weights use the research-only `apple-amlr` license. **[H]**
6. **Measured on this M4 Max (MLX, Qwen3-4B-Instruct-2507 4-bit):** a dictation-cleanup pass takes **131 ms
   TTFT and 372 ms end to end** (55 ms / 297 ms with the system prompt KV cached), decode 154 to 166 tok/s,
   2.7 GB resident, and the output was correct; a 1B model was faster (214 ms) but got the self-correction wrong.
   **macOS Low Power Mode made the same pass 3.5 to 5x slower** (1.5 s end to end). **[H] measured, caveats in section 2**
7. **Snappiness comes from architecture more than engine choice:** keep the engine in-process (no Python
   sidecar: measured 0.8 to 3.7 s import cost and a 377 to 779 MB environment), start loading the cleanup model
   when the hotkey goes down (speech duration hides the load), cache the system-prompt KV prefix, run ASR on the
   ANE and the LLM on the GPU, and switch to a smaller model or no LLM pass in Low Power Mode.

---

## 0. What did the user mean by "VLM engine"?

The phrase is ambiguous and both readings are covered:

| Reading | What it is | Verdict for Halo |
|---|---|---|
| **vLLM** (the inference server, often misspelled "VLM") | High-throughput Python serving engine; on Mac via the `vllm-project/vllm-metal` plugin | Not recommended to embed or bundle. Details in section 3.1. |
| **VLM** = vision-language model engine | A runtime that runs image+text models (for screenshots of the active window) | Recommended as an optional capability inside the primary engine (MLX Swift `MLXVLM`), with OCR/Accessibility as the default path. Details in section 7. |

The user's intent ("run a huggingface model if you have to") reads as: "if the best way to run arbitrary Hugging
Face models is some engine like vLLM, use it." The evidence below says the best way on a Mac is MLX plus GGUF, not
vLLM.

---

## 1. What "snappy" means for the LLM layer

Halo has two very different LLM workloads, and they want different trade-offs:

| Workload | Latency budget (target) | Typical shape | Implication |
|---|---|---|---|
| Dictation cleanup (optional pass after ASR) | under about 300 ms TTFT and under about 1 s total for a sentence, or skip the pass | 150 to 400 prompt tokens, 20 to 120 output tokens, single user | Small model (2B to 4B, 4-bit) resident or pre-warmed, in-process, cached system prompt, short output |
| Meeting summary / next steps / agent with tools | seconds are fine, streaming tokens visible | 2k to 30k+ prompt tokens, long outputs, tool calls | Larger model (8B to 30B MoE), loaded on demand, prefill speed matters (TTFT on long prompts) |

Two facts dominate snappiness more than engine brand:

- **Process model.** A model that is already resident in the app's own process answers in tens to hundreds of
  ms (measured 131 ms TTFT for a 4B model). A cold Python sidecar pays interpreter import plus model load before
  any prompt is processed (measured 1.3 s at full power and 3.8 to 6.7 s in Low Power Mode, section 2).
- **Prefill vs decode.** For dictation cleanup, output is short, so TTFT (prefill of the prompt) is a large
  share of total time. Literature consistently finds MLX leads decode while llama.cpp often matches or beats it
  on TTFT for short prompts on M1 to M4 (sources 22, 23). On M5, MLX's use of the GPU Neural Accelerators gives up
  to 4x faster TTFT than M4 (source 20), and llama.cpp's own M5 table also shows large prefill gains (source 9).

---

## 2. Local measurements on the dev machine

**Machine:** Apple M4 Max, 40-core GPU (546 GB/s), 48 GB, macOS 26.1 (Darwin 25.1.0). **Date:** 2026-11-30.

**Important caveats (read before quoting numbers):**

- The laptop was **on battery the whole time**. During the first runs `pmset -g` reported `powermode 1`; later in
  the session it reported `powermode 2`. I did not change power settings myself. On macOS, `powermode` 1 is Low
  Power and 2 is High Power (my reading of the pmset convention, consistent with the 3.5 to 5x speed difference
  below). This accidentally produced a **Low Power vs High Power A/B on the same machine, model and scripts**.
- A parallel research agent was running ASR benchmarks on the same GPU; `ioreg` showed intermittent 96 to 100%
  GPU utilization from other processes. Low Power runs had high trial variance (decode 33 to 54 tok/s); High
  Power runs were tight (decode 151 to 157 tok/s). I report medians and best runs.
- **Only MLX (Python `mlx-lm` 0.32.2, `mlx` 0.32.5) could be measured.** I downloaded the official prebuilt
  llama.cpp b12887 and mistral.rs v0.9.5 macOS binaries, but the session's permission policy blocked executing
  downloaded third-party binaries, so no head-to-head engine numbers were produced locally. A follow-up
  benchmark (same model, same prompts, AC power, idle GPU) is listed in Open Questions. Python `mlx-lm` uses the
  same MLX kernels as `mlx-swift-lm`, so these numbers are a fair proxy for the Swift engine's GPU time; the
  Python import cost is the part that does not carry over.

### 2.1 Throughput: Qwen3-4B-Instruct-2507, MLX 4-bit, `mlx_lm benchmark -p 512 -g 128 -n 5`

| Metric | High Power (powermode 2) | Low Power (powermode 1) | Ratio |
|---|---|---|---|
| Prompt processing (pp512), average (range) | **1,645 tok/s** (1,605 to 1,664) | 465 tok/s (401 to 583) | 3.5x |
| Decode (tg128), average (range) | **154 tok/s** (151 to 157) | 44.4 tok/s (33.0 to 53.8) | 3.5x |
| Peak memory | 2.99 GB | 2.99 GB | |

### 2.2 Dictation-cleanup hot path (165-token prompt: 117-token system prompt + raw transcript; up to 80 output tokens)

Raw input: "um hey so I wanted to say that the meeting is moved to uh thursday no wait friday at 3 and we need to bring
like the budget numbers the roadmap and uh the hiring plan okay thanks"

| Model (MLX 4-bit), power mode | First request TTFT | Warm TTFT median (min) | Warm end-to-end median (min) | Decode median | Peak mem |
|---|---|---|---|---|---|
| Qwen3-4B-Instruct-2507, High Power | 177 ms | **131 ms** (128) | **372 ms** (368) | 166 tok/s | 2.73 GB |
| same, system-prompt KV cached (48 new tokens), High Power | | **55 ms** (54) | **297 ms** | | |
| Qwen3-4B-Instruct-2507, Low Power | 782 ms | 491 ms (325) | 1,523 ms (1,215) | 41.8 tok/s | 2.73 GB |
| same, system-prompt KV cached, Low Power | | 297 ms (148) | (noisy) | | |
| Gemma 3 1B IT QAT, High Power | 78 ms | 41 ms (40) | 214 ms (212) | 309 tok/s | 1.01 GB |
| Gemma 3 1B IT QAT, Low Power | 1,894 ms | 135 ms (131) | 951 ms (926) | 65.1 tok/s | 0.99 GB |

Output quality (identical across power modes, greedy decoding):

- **Qwen3-4B: correct.** "Hey, so I wanted to say the meeting is moved to Friday at 3, and we need to bring the
  budget numbers, the roadmap, and the hiring plan. Okay, thanks." (39 tokens)
- **Gemma 3 1B: wrong.** Added a preamble ("Okay, here's the cleaned text:") and kept "Thursday, no wait, Friday".

Process-level costs (in-script timers and `/usr/bin/time -l`):

| Cost | Qwen3-4B, High Power | Qwen3-4B, Low Power | Gemma 1B, High Power | Gemma 1B, Low Power |
|---|---|---|---|---|
| Python + MLX + mlx_lm import | 844 ms | 1,840 ms | 795 ms | 3,673 ms |
| Model load from local disk (OS page cache likely warm) | 489 ms | 1,963 ms | 1,161 ms | 3,011 ms |
| Peak memory footprint (whole process) | 3.17 GB | 3.17 GB | n/a | n/a |

Takeaways **[H, with the caveats above]**:

- **A 4B-class model meets the dictation budget at full power:** about 130 ms TTFT and about 370 ms end to end
  for a sentence, about 300 ms with the system prompt cached. That is fast enough to run on every dictation.
- **Low Power Mode makes the same pass 3.5 to 5x slower** (1.5 s end to end). Halo should detect Low Power
  Mode (`ProcessInfo.isLowPowerModeEnabled` and its change notification) and switch to a smaller model, a
  deterministic formatter, or no LLM pass.
- A 1B model is fast but not good enough for self-corrections and instruction following; a 4B-class instruct
  model handled the same input correctly. Halo's default cleanup model should be about 3B to 4B, 4-bit (about 2.3
  GB on disk, about 2.7 GB resident), with a smaller fallback on 8 GB Macs.
- Prefix-caching the fixed system prompt cut TTFT by 58% (131 to 55 ms) at full power and is supported by every
  serious engine (section 4). Per-app instructions (Slack vs email) should go after the cached prefix.
- Python import alone (0.8 s at full power, 1.8 to 3.7 s in Low Power) is two to ten times the whole warm
  cleanup pass. This is the strongest argument against a Python sidecar for anything that cold-starts.

### 2.3 Python bundling footprint (measured)

| Environment | On-disk size | Biggest items |
|---|---|---|
| `uv venv` + `mlx-lm` 0.32.2 | 377 MB | `mlx` 245 MB (of which `mlx.metallib` 225 MB, `libmlx.dylib` 22 MB), `transformers` 59 MB, `numpy` 24 MB |
| + `mlx-vlm` 0.8.1 | 779 MB | adds `pyarrow` 125 MB, `scipy` 71 MB, `opencv` 67 MB, `pandas` 44 MB |
| Standalone CPython 3.12.13 (python-build-standalone via uv) | 56 MB | |
| `vllm-metal` 0.34.0 | not measured; well above 1 GB is my estimate **[M]** | its installer additionally installs PyTorch, vLLM wheels, exact-pinned `mlx==0.32.4`, `mlx-lm`/`mlx-vlm` git SHAs, `transformers`, `fastapi`, `librosa`, `numba` (source 3) |

Note the 225 MB `mlx.metallib`: an MLX Swift app pays a similar cost unless it builds MLX with `MLX_METAL_JIT=ON`,
which "substantially reduces the size of the Metal library" at the price of a one-time "few hundred millisecond to
a few seconds" kernel compile per kernel on first use, cached by the system across reboots (source 14). For Halo,
pre-warm those kernels on first launch or during onboarding.

### 2.4 Screen-context cost: Apple Vision OCR on a synthetic 1440x900 Slack-like window

(A generated image, not a capture of the real screen.) Swift, `VNRecognizeTextRequest`, 6 runs each:

| Level | First run | Warm median | Result |
|---|---|---|---|
| `.fast` | 45 to 121 ms | **10 to 12 ms** | 17 lines |
| `.accurate` (language correction on) | 309 to 311 ms | **127 to 130 ms** | 17 lines, all text exact, including names and times |

(Ranges cover two runs, the first possibly in Low Power; OCR barely changed, consistent with it not running on
the GPU.)

VLM numbers on the same image are in section 7.3 (208 ms to 887 ms TTFT depending on downscaling).

---

## 3. Engine-by-engine evaluation

### 3.1 vLLM on macOS (`vllm-project/vllm-metal`)

- **Status:** Apache-2.0, about 2,031 stars, pushed 2026-11-30, latest stable **v0.34.0 (2026-11-25)**, nightly dev
  builds daily. The vLLM blog called v0.28.0 "our first official release" (2026-09-22). The repo still describes
  itself as a "Community maintained hardware plugin" and `pyproject.toml` declares "Development Status :: 3 -
  Alpha". Upstream vLLM is at v0.34.0 (2026-11-16). **[H]** (sources 1 to 4)
- **Architecture:** "Upstream vLLM supplies the API server, scheduler, and paged block manager; mlx_lm supplies the
  token-wise model layers; vllm-metal owns the request-aware attention path." So model coverage is a subset of
  `mlx_lm`'s, gated by what the paged attention path supports. An opt-in PyTorch MPS backend exists. **[H]**
- **Coverage:** support matrix lists Qwen3/3.5/3.6/3.8, Gemma 3/4, Llama, Mistral, LFM2/3, Nemotron-H, Granite,
  etc.; multimodal, embeddings, rerankers and speech-to-text are marked experimental. GGUF loads for a handful of
  dense and MoE families. AWQ via repack. **[H]** (source 2)
- **Performance:** vendor post shows vllm-metal beating mlx_lm, oMLX and llama.cpp on wall time for an 8-request
  batch of Qwen3.6-35B-A3B (3.87 s vs 4.52 s mlx_lm vs 5.29 s llama.cpp), hardware not named. SiliconBench
  (arXiv 2609.19169, 2026-09-12, accepted to NeurIPS 2026 E&D track; authors Zhang, Fan, Munhá Correia, Cheema,
  Zhang; promoted in the vllm-metal README, so treat it as possibly affiliated) found vllm-metal "more than
  doubles throughput from concurrency 1 to 16" on Qwen3-0.6B and keeps TTFT lower than oMLX under concurrent
  load. All of these are concurrency wins. **[M]** (sources 4, 5)
- **Features:** OpenAI-compatible server, tool-call parsing and structured outputs from the vLLM frontend, prefix
  caching, chunked prefill, speculative decoding (Gemma 4 MTP only, greedy only; n-gram; draft models), sleep
  mode, multi-Mac pipeline parallel. **[H]**
- **Fit for Halo:** poor. Python 3.12/3.13 only, PyTorch plus exact-pinned MLX (the native `_paged_ops.so` is
  "only ABI-safe against that exact MLX"), server-only (no in-process library for a Swift app), designed for
  many concurrent requests. A single-user, latency-first desktop app gets the overhead without the benefit.
  Use only if Halo later grows a "serve my team from my Mac Studio" mode.

### 3.2 mistral.rs (Rust)

- **Status:** MIT, about 7,884 stars, latest release **v0.9.5 (2026-10-19)**, master at 0.10.0, last push
  2026-11-20. Prebuilt `mistralrs-metal-aarch64-apple-darwin` CLI: 50.5 MB tarball, **155 MB** binary (links only
  system frameworks). The crates.io `mistralrs` crate is at **0.8.1 (2026-04-02)**, so embedding the latest
  engine means a git dependency. Built on candle 0.11.1. **[H]** (sources 6, 7)
- **Coverage:** 60 unique architectures (28 text, 27 vision/multimodal, 2 embedding, 1 speech, 2 image
  generation, 1 decision), generated from the loader registry. Loads raw Hugging Face safetensors directly
  ("Architecture, weight format, and chat template are detected"), plus GGUF, GPTQ, AWQ, HQQ, FP8, BNB and its own
  UQFF. **[H]** (source 8)
- **ISQ (in-situ quantization):** quantizes a bf16 Hugging Face checkpoint at load time, so "paste any repo id"
  works without a Python conversion step. This is mistral.rs's most distinctive feature for Halo's "swap to any HF
  model" requirement. Cost: the full-precision weights are read on every load unless a UQFF artifact is saved.
  **[H]**
- **Agentic features:** tool calling "with grammar enforcement and strict schema mode", llguidance constrained
  decoding, a built-in **MCP client** (process, HTTP, WebSocket), server-side agent loop, web search, code
  execution, OpenAI and Anthropic compatible HTTP APIs, Rust and Python SDKs. **[H]** (sources 6, 7)
- **Metal performance:** the only first-party Apple numbers are from v0.5.0 (2025-03-24, M3 Max): Llama 3.1 8B
  Q8 decode 37.9 tok/s vs llama.cpp 39.2 vs MLX 44.2; prompt 606 vs 737 vs 671 tok/s; Llama 3.2 3B decode 71.4 vs
  76.9 vs 94.6 (source 10). So: 3 to 7% behind llama.cpp and 14 to 25% behind MLX on decode, and 18 to 27% behind
  llama.cpp on prefill. Current release notes emphasize CUDA. v0.9.5 made Metal paged attention the default. I
  found no independent 2026 Apple Silicon benchmark. **[M]**
- **Metal maturity signals (GitHub issues):** open "Qwen3.5 MoE on Metal: multiple shader bugs + missing
  indexed_moe_forward kernel" (#2032, 2026-03-26); closed "Gemma 4 E4B on Metal: deterministic NaN logits"
  (#2214); open "macOS CPU available memory may be reported as 0 MB" (#2419). Healthy velocity, but Metal gets
  less soak time than CUDA. **[H]**
- **Fit for Halo:** the best pure-Rust engine and the right pick *if* the app core is Rust. For a SwiftUI app it
  adds a C-ABI/UniFFI bridge over an async tokio API, a large binary, and slower Metal kernels than MLX, for
  features (MCP, agent loop) that Halo will own in Swift anyway.

### 3.3 candle (Hugging Face, Rust)

- **Status:** MIT OR Apache-2.0, about 21,459 stars, crate 0.11.1 (2026-10-31). **[H]**
- **What it is:** a tensor framework, not an engine. Each model is hand-implemented in `candle-transformers`
  (about 125 entries); there is no generic "load any config.json" path, no server, no scheduler. Metal backend
  exists; I found no credible 2025 to 2026 benchmark showing candle competitive with MLX or llama.cpp on LLM
  decode. **[M]**
- **Fit:** use indirectly through mistral.rs if Rust is chosen. Not a primary engine.

### 3.4 llama.cpp (C/C++, GGUF) and its Rust/Swift bindings

- **Status:** MIT, about 136,800 stars, build **b12887 (2026-12-01 UTC)**, several builds per day. macOS arm64
  release: 42 MB with all tools; core `libllama` + `libggml*` + `libmtmd` dylibs about 14 MB. Official
  `llama-b12887-xcframework.zip` (75 MB, all Apple platforms). **[H]** (sources 11, 12)
- **Coverage:** about 183 `LLM_ARCH_*` entries in `src/llama-arch.h` (including Qwen3.5/3.8, Gemma 4, LFM3,
  DeepSeek 4, Kimi K3, MiniMax M3, Mamba/RWKV hybrids, BERT-family embedders, even TTS models), plus about 70
  multimodal encoders in `tools/mtmd/models` (Qwen2/3-VL, Gemma 4 vision and audio, LFM3-VL, Pixtral, InternVL,
  MiniCPM-V, PaddleOCR, and more). **The broadest architecture coverage of any engine that runs well on a Mac.**
  **[H]**
- **Formats/quant:** GGUF only (1.5 to 8-bit K-quants, I-quants, Q4_0/Q8_0, MXFP4, etc.). Hugging Face hosts
  **227,966 GGUF repos** (2026-11-30 count) and links GGUF repos to llama.cpp, Ollama and LM Studio.
  Converting a raw safetensors repo to GGUF needs llama.cpp's Python `convert_hf_to_gguf.py`, so on-device
  conversion is not practical; rely on published GGUFs. **[H]** (source 13)
- **Performance (M4 Max 40-core, community table, Llama 2 7B):** Q4_0 pp512 885.7 tok/s, tg128 83.1 tok/s; Q8_0
  891.9 / 54.1; F16 922.8 / 31.6. M5 Max 40-core: Q4_0 3,220 / 119.9 (a 3.6x prefill gain; my inference is that
  ggml's Metal backend now uses the M5 tensor hardware). **[H]** (source 9). Literature: llama.cpp is "highly
  efficient for lightweight single-stream workloads" (arXiv 2511.05502, M2 Ultra) and often wins TTFT on short
  prompts while MLX wins decode **[M]** (sources 22, 23).
- **Features:** OpenAI-style function calling for all models (native handlers for Llama 3.x, Hermes, Qwen,
  Mistral, GPT-OSS, others, plus a generic handler) when using Jinja templates; GBNF grammars and JSON schema;
  speculative decoding (draft models, EAGLE-3 and DFlash architectures are in the arch list); prompt cache and
  slot save/restore; embeddings with pooling and a rerank endpoint; multimodal through `libmtmd`. **[H]** (source 12)
- **Rust binding:** `llama-cpp-2` (utilityai/llama-cpp-rs) 0.1.161 (2026-11-03), MIT OR Apache-2.0, about 2.17M
  downloads, thin and current. `edgenai/llama_cpp-rs` is abandoned (last push 2024-06). **[H]**
- **Swift binding:** official xcframework (the repo ships an `examples/llama.swiftui` app), and
  `mattt/llama.swift` 3.0.0 (2026-11-18, MIT), which "provides semantically versioned access to llama.cpp" for
  SwiftPM. The sibling report covers Swift integration in depth. **[H]**
- **Fit for Halo:** the coverage fallback. In-process, small binary, MIT, enormous model supply.

### 3.5 MLX family (Apple, MIT)

| Component | Version (date) | Role |
|---|---|---|
| `mlx` core | v0.32.5 (2026-11-25) | Array framework, Metal kernels, M5 Neural Accelerator support (needs macOS 26.2+) |
| `mlx-swift` | 0.33.0 (2026-10-27) | Swift API |
| **`mlx-swift-lm`** | **3.33.0 (2026-11-17)** | Swift LLM/VLM/embedding library: the recommended in-app engine |
| `mlx-lm` (Python) | v0.32.2 (2026-10-16) | Reference model zoo, converter, server |
| `mlx-vlm` (Python) | v0.8.1 (2026-11-23), repo moved to `Neywa-Labs/mlx-vlm` | Multimodal zoo (about 260 model dirs incl. OCR, audio, detection), server |
| `lmstudio-ai/mlx-engine` | no tagged releases; pushed 2026-11-30 | LM Studio's Python engine = mlx-lm + Outlines + mlx-vlm, bundled with Python 3.11 |

Sources 14 to 19. **[H]**

**`mlx-swift-lm` specifics (verified in the repo tree):**

- **Models:** about 67 files in `MLXLLM/Models` (roughly 60 architectures after removing support files):
  Llama, Qwen2/3/3.5 (+MoE, +MTP), Qwen3-Next, Gemma 1 to 4, Phi/Phi3/PhiMoE, Mistral3, Mixtral, GPT-OSS,
  DeepSeek V2/V3, GLM4 (+MoE), LFM2/LFM3, Granite hybrid, Nemotron-H, Mamba2, Jamba, OLMo 2/3/E, SmolLM3,
  Ernie 4.5, Exaone4, Hunyuan, MiniMax, MiMo, and others. About 27 files in `MLXVLM/Models`: FastVLM, Gemma 3/4,
  GLM-OCR, Idefics3, LFM2-VL, Mistral3, PaliGemma, Pixtral, Qwen2-VL, Qwen2.5-VL, Qwen3-VL (+MoE), Qwen3.5 (+MoE),
  SmolVLM2, and others. `MLXEmbedders`: BERT, NomicBERT, Qwen3 (Qwen3-Embedding), Gemma3 (EmbeddingGemma),
  EmbeddingGemma 2, LFM2 bidirectional, plus a reranker. For comparison Python `mlx-lm` has about 125
  architectures; the Swift port trails it. **[H]**
- **Structured output:** `MLXGuidedGeneration`, "grammar-constrained generation (JSON Schema or EBNF) for any MLX
  model", built on a vendored XGrammar. **[H]**
- **Tool calling:** parsers in `MLXLMCommon/Tool/Parsers` (Qwen XML, GLM4, ATEM, bare-key JSON, and others). **[H]**
- **Speed features:** `SpeculativeDecoding.swift`, MTP drafters (`MTPSpeculativeTokenIterator`, Qwen3.5 MTP),
  `PromptCacheReusePolicy`, KV-cache quantization, rotating KV cache, wired-memory documentation. **[H]**
- **Model conversion in Swift:** `ModelConversion.swift` quantizes checkpoints in-process, so Halo can turn a bf16
  Hugging Face safetensors repo of a supported architecture into a 4-bit MLX model on the user's Mac without
  Python (one-time cost, then fast loads). The normal loader quantizes only layers that already ship scales, so
  this is an explicit "convert once" step, not mistral.rs-style ISQ at every load. **[H]** (code read; not exercised)
- **Apple alignment:** `MLXFoundationModels` bridges MLX models into Apple's `FoundationModels.LanguageModel`
  (requires the macOS 27 SDK). At WWDC26, Apple's session "Bring an LLM provider to the Foundation Models
  framework" showed `MLXLanguageModel(modelID: "mlx-community/my-model")` next to `SystemLanguageModel()`, and said
  "MLX unlocks the thousands of models available via the MLX-Community on Hugging Face" and that the framework is
  going open source. **[H]** (source 21)
- **Model supply:** 30,524 MLX repos on the Hub, 5,907 under `mlx-community` (2026-11-30 counts). Plus any raw
  safetensors repo of a supported architecture. **[H]**

**Performance evidence:** MLX "had the highest sustained generation throughput" across MLX, MLC-LLM, llama.cpp,
Ollama and PyTorch MPS on M2 Ultra (arXiv 2511.05502, 2025-10-09) **[M]**. mistral.rs's own 2025 table shows MLX
fastest on decode (above). Blog aggregations put MLX's dense-model decode lead over raw llama.cpp at about 1.4 to
1.6x, and say much of the reported 3x is Ollama-wrapper overhead **[L]** (source 23). On M5, Apple reports up to 4x
faster TTFT than M4 with MLX using the GPU Neural Accelerators and 19 to 27% faster decode (source 20) **[H]**. A
known weakness: MLX decode at very long context (30k+) was about 50% slower than llama.cpp with flash attention in
one 2025 issue **[L]** (source 23).

### 3.6 Ollama

- **Status:** MIT, about 188,700 stars, **v0.40.19 (2026-11-26)** (v0.40.16 is installed on the dev machine).
  Go daemon embedding llama.cpp and, since 2026, MLX via MLX-C. **[H]** (source 24)
- **MLX backend timeline:** preview in v0.19 (2026-03-30: Qwen3.5-35B-A3B decode 112 vs 58 tok/s, prefill 1,810 vs
  1,154 tok/s, but NVFP4 vs Q4_K_M, so not like-for-like, chip not named) **[M]**; "Models run on MLX on Apple
  Silicon by default" for supported architectures in **v0.40.0 (2026-09-25)**; structured output in the MLX runner
  in v0.33.1; Apple-silicon concurrent requests in v0.40.17 (2026-11-10); DFlash2 speculative decoding on MLX in
  v0.40.12. **[H]** (release notes, source 24)
- **Coverage:** library models plus `hf.co/<user>/<repo>` GGUF pulls; MLX runner covers a curated, narrower set;
  safetensors import via `ollama create` (MLX path no longer experimental since v0.34.1). **[H]**
- **Fit for Halo:** do not bundle (separate daemon, its own model store, HTTP hop, the user may already run a
  different version on port 11434). **Do** support "use my existing local server" (Ollama, LM Studio, oMLX,
  mistral.rs, llama-server) through an OpenAI-compatible client as a power-user option.

### 3.7 Other notable 2025 to 2026 engines

| Engine | Facts | Relevance |
|---|---|---|
| **oMLX** (`jundot/omlx`) | Apache-2.0, about 24,100 stars, v0.8.5.dev1 (2026-11-28), Python, MLX-based menu-bar server with continuous batching and **SSD-tiered KV cache** for agents. | Validates that persistent KV caching matters for agent TTFT. Python server, so not for embedding; an idea to copy (persist the agent's system-prompt KV to disk). |
| **BaseRT** (`basecompute/baseRT`) | Apache-2.0, about 265 stars, launched 2026-07-01. C++ direct-Metal runtime with C API and Swift/Rust bindings. Vendor M4 Pro tg128 claims: Qwen3-0.6B 464.5 tok/s vs MLX 343.6 vs llama.cpp 297.4; Gemma-4-26B-A4B 62.2 vs MLX 69.3 (slower). | Interesting, but young and narrow (Llama, Qwen3, Gemma, Whisper, BERT). Watch. **[L]** |
| **MetalRT** (RunAnywhere) | Binary-only distribution ("Other" license), vendor claims 1.10 to 1.19x faster decode than MLX on M4 Max. | Not open source; avoid as a core dependency. **[L]** |
| **mlx-rs** (`oxiglade/mlx-rs`) | Unofficial Rust bindings to MLX, MIT OR Apache-2.0, v0.34.0 (2026-11-04), now with `mlx-lm` crates; "active development". | The path to MLX kernels from a Rust core. Model zoo is small. |
| **Apple Foundation Models** | On-device system model, plus (macOS 27) the open `LanguageModel` protocol with `MLXLanguageModel` and `CoreAILanguageModel` ("take advantage of the ANE"). | Use as a zero-download default model where available and as the API shape for Halo's model abstraction. Requires macOS 26 (system model) / 27 (custom providers). |
| **MLC-LLM** | Apache-2.0, about 23,456 stars, only one tagged pre-release (v0.1.dev0, 2023-04), compile-per-model. | Good TTFT in one study, but per-model compilation conflicts with "any HF model". |
| **exo** | Apache-2.0, about 48,700 stars, distributed inference across devices, last release 2026-04-23. | Not needed for a single-Mac app. |
| **LiteRT-LM, ExecuTorch, Cactus, Nexa/GeniEX, Lemonade** | Edge/mobile or Windows/AMD/Qualcomm focused. | No advantage over MLX/llama.cpp on a Mac for arbitrary HF models. |

---

## 4. Comparison matrix

| | mlx-swift-lm (MLX) | llama.cpp | mistral.rs | vllm-metal | Ollama | candle |
|---|---|---|---|---|---|---|
| Language / embed | Swift, in-process | C/C++, in-process (xcframework, Swift/Rust bindings) | Rust lib or sidecar server | Python server only | Go daemon (HTTP) | Rust framework |
| Python needed | No | No (except GGUF conversion) | No | Yes (+ PyTorch) | No | No |
| Architectures | about 60 LLM + about 20 VLM + 6 embedders (Python mlx-lm: about 125) | about 183 + about 70 multimodal encoders | 60 | subset of mlx_lm | curated | per-model code |
| Formats | MLX safetensors, raw HF safetensors, in-Swift conversion | GGUF | HF safetensors (ISQ), GGUF, GPTQ, AWQ, HQQ, FP8, UQFF | MLX, GGUF (some), AWQ | GGUF, MLX safetensors | safetensors, GGUF (some) |
| Decode speed on M-series | Best in most tests **[M]** | Close second; strong TTFT on short prompts **[M]** | Behind both (2025 data) **[M]** | mlx_lm speed per request; best under concurrency **[M]** | MLX or llama.cpp speed plus HTTP/wrapper overhead **[M]** | Unproven |
| M5 Neural Accelerators | Yes (macOS 26.2+) | Large M5 prefill gains in community table | Unknown | Yes (M5 NAX prefill) | Via MLX | Unknown |
| Tool calling | Parsers + Apple FM tool bridge | Native + generic handlers | Yes, strict schema | vLLM parsers | Yes | No |
| JSON / grammar | XGrammar (JSON Schema, EBNF) | GBNF, JSON schema | llguidance | llguidance/xgrammar | Yes | No |
| Vision | Yes (MLXVLM) | Yes (libmtmd) | Yes (27 archs) | Experimental | Yes (some) | Some examples |
| Embeddings | Yes (MLXEmbedders, reranker) | Yes (+ rerank) | Yes (2 archs) | Experimental | Yes | Examples |
| Speculative / prompt cache | Spec decoding, MTP, prompt-cache reuse | Draft/EAGLE-3/DFlash, prompt cache, slot save | Prefix cache, paged attention | MTP (Gemma 4), n-gram, prefix cache | DFlash2, snapshots | No |
| MCP client built in | No (use MCP Swift SDK) | No | Yes | No | No | No |
| License | MIT | MIT | MIT | Apache-2.0 | MIT | MIT/Apache-2.0 |
| Latest (date) | 3.33.0 (2026-11-17) | b12887 (2026-12-01 UTC) | v0.9.5 (2026-10-19) | v0.34.0 (2026-11-25) | v0.40.19 (2026-11-26) | 0.11.1 (2026-10-31) |

---

## 5. How close to "any Hugging Face model" can Halo get?

No engine runs literally any Hugging Face repo. Only PyTorch `transformers` does, and on a Mac that means the MPS
backend (slow, memory-hungry, Python). What matters is architecture coverage, because the 445,501
text-generation and 50,283 image-text-to-text repos on the Hub (2026-11-30) are overwhelmingly fine-tunes and
quantizations of a few dozen base architectures. **[H] counts; [M] concentration claim**

Recommended resolution order when the user enters a repo id (implementable from the Hub API, which exposes
`config.json` `architectures`, file lists, and library tags):

1. Repo is already MLX (`library=mlx`, has quantization config) and the architecture is in `mlx-swift-lm` -> load
   with MLX.
2. Repo is raw safetensors and the architecture is in `mlx-swift-lm` -> one-time in-app conversion to 4-bit MLX
   (Swift `ModelConversion`), then load with MLX.
3. Otherwise, find a GGUF for the same model (the repo itself, or the Hub's quantization/"model tree" links such as
   `unsloth`, `bartowski`, `lmstudio-community`, `ggml-org`) -> load with llama.cpp.
4. Otherwise, tell the user the architecture is not supported and link an issue, or let them point Halo at an
   external OpenAI-compatible server they run (Ollama, LM Studio, mistral.rs, vllm-metal).

Model counts behind this order: 227,966 GGUF repos and 30,524 MLX repos on the Hub. **[H]**

---

## 6. In-process vs sidecar: the snappiness cost

| Option | Cold start to first token | Per-request overhead | Memory / disk | Risk |
|---|---|---|---|---|
| In-process MLX Swift | Model load only (seconds for GBs; hideable behind recording) plus first-use kernel compile if JIT | none | metallib about 225 MB unless JIT; weights mmap'd | A GPU crash or OOM takes the app down; mitigate with an XPC helper (below) |
| In-process llama.cpp | Model load only (mmap) | none | about 14 MB of dylibs | Same |
| Native helper over XPC (Swift or Rust) | Model load + XPC connect (ms) | sub-ms IPC per call, streamed tokens | separate process | Crash isolation, memory can be released by killing the helper; recommended for the agent's large model |
| Python sidecar (mlx-lm/mlx-vlm/vllm-metal) | **+0.8 s (High Power) to 3.7 s (Low Power) interpreter/import** (measured) plus load | HTTP JSON per request (small) | **377 MB to 779 MB+** env + 56 MB Python (measured); vllm-metal adds PyTorch | Notarization/signing of a Python tree, version pinning (vllm-metal pins exact MLX) |
| External daemon (Ollama, LM Studio) | Depends on user's daemon state | HTTP + wrapper; blog reports about 50% decode overhead in some Ollama versions **[L]** | Not Halo's | Version skew, port conflicts, user may not have it |

Language note: the Swift-Rust FFI boundary (UniFFI or a C ABI) costs microseconds per call, which is noise
against the 6 ms per generated token measured here (166 tok/s) and the 10 to 25 ms per token of larger models.
Choosing Rust or Swift for the host does not change inference speed; choosing a Python process or an HTTP daemon
does change cold-start and TTFT.

Design rules that follow:

- **Pre-warm on hotkey down.** Recording takes at least the duration of speech (typically 2 to 10 s), so start
  loading (or `prewarm`, in Foundation Models terms) the cleanup model when the hotkey is pressed. The measured
  0.5 to 3 s load (power mode and page cache dependent) disappears behind speech.
- **Keep the cleanup model resident only while useful.** About 2.7 GB resident for a 4B 4-bit model conflicts with
  "low idle memory". Unload after N minutes idle (configurable), and reload on hotkey down.
- **Cache the system prompt KV** per mode (Slack, email, code) and append only the transcript (measured 131 ms to
  55 ms median TTFT on the 4B model at full power; 491 ms to 297 ms in Low Power Mode).
- **Skip or shrink the LLM pass when it cannot help**, for example very short utterances, or in Low Power Mode
  (measured 3.5 to 5x slower) where a deterministic formatter or a 2B-class model should take over (1B failed
  the self-correction test here).
- **Split compute units:** run ASR on the ANE (Core ML / FluidAudio class, per the ASR report) and the LLM on the
  GPU so they do not contend; my GPU benchmarks were visibly perturbed by a concurrent GPU workload.

---

## 7. Screen-context awareness with a small VLM

### 7.1 Options, cheapest first

| Option | Latency (measured or cited) | Quality for dictation formatting | Privacy | Notes |
|---|---|---|---|---|
| Accessibility API (focused element, window title, app bundle id, selected text, nearby text) | ms, no model | Usually enough: which app, which field, existing text and names | Requires Accessibility permission (Halo needs it anyway to insert text) | Fails in some Electron/canvas apps |
| Apple Vision OCR of the active window | **10 to 12 ms fast / 127 to 130 ms accurate, warm**; first call 45 to 121 / 309 to 311 ms (measured, 1440x900) | Exact text, names, times; no layout semantics | Requires Screen Recording permission | Runs on CPU/ANE, no model download |
| Small VLM on a window screenshot | **208 ms TTFT / 350 ms total at 720x450; 887 ms / 1,038 ms at 1440x900** (measured, Qwen3.5-2B 4-bit, section 7.3) | Layout, UI semantics, images, a short summary | Screen Recording permission; image never leaves the Mac | About 2.7 to 3 GB resident; GPU contention with the cleanup LLM |

### 7.2 Candidate small VLMs (licenses checked on the Hub, 2026-11-30)

| Model | License | Created | In `mlx-swift-lm` | In llama.cpp |
|---|---|---|---|---|
| Qwen3.5-0.8B / 2B / 4B (natively multimodal) | Apache-2.0 | 2026-02-27/28 | Yes (Qwen35) | Text arch yes (qwen35); vision path not verified |
| Qwen3-VL-2B / 4B Instruct | Apache-2.0 | 2025-10 | Yes | Yes (qwen3vl encoder) |
| Gemma 4 E2B / E4B (image, audio, video in) | Apache-2.0 | 2026-03-02 | Yes (Gemma4) | Yes (gemma4v / gemma4a encoders) |
| SmolVLM2-500M | Apache-2.0 | 2025-02-11 | Yes | not verified |
| LFM2.5-VL-1.6B / LFM3-VL-2B | "other" (Liquid AI license; review terms) | 2026-01 / 2026-10 | LFM2-VL yes | LFM3-VL yes |
| Apple FastVLM 0.5B / 1.5B | **apple-amlr (research only)** | 2025-08-25 | Yes | no |

FastVLM is technically the best fit (Apple reports 85x faster TTFT than LLaVA-OneVision-0.5B and a 3.4x smaller
vision encoder, measured on an M1 MacBook Pro; source 26) but its license makes it unsuitable for a shipped
product. Qwen3.5 is attractive because one 2B to 4B checkpoint can serve as both the text cleanup model and the
VLM, so only one model needs to be resident.

### 7.3 Measured VLM latency

Setup: `mlx-vlm` 0.8.1 (Python, same MLX kernels as `MLXVLM` in Swift), `mlx-community/Qwen3.5-2B-MLX-4bit`
(1.7 GB), the synthetic Slack-like window from section 2.4, High Power mode on battery, greedy decoding, thinking
disabled, prompt: "In at most 40 words, state the app, the conversation topic, and any names, dates, or terms the
user is likely to dictate next." **[H]**

| Screenshot size | Prompt tokens (mostly image) | Warm TTFT median | Warm total median | Decode | Peak mem | Output |
|---|---|---|---|---|---|---|
| 1440x900 (native) | 1,317 | 887 ms | 1,038 ms | 271 tok/s | 2.96 GB | "App: Slack. Topic: Launch review. Names: Priya Shah, Dana Ruiz, Marcus Lee. Dates: Thursday 2pm. Terms: budget numbers, hiring plan, roadmap slides." |
| 960x600 | 627 | 373 ms | 531 ms | 261 tok/s | 2.75 GB | Same facts |
| 720x450 | 365 | **208 ms** | **350 ms** | 281 tok/s | 2.74 GB | Same names, "Thursday 2pm, shared drive, budget numbers, hiring plan" |

- The **first** request at native size took 3.5 s TTFT (Metal kernel and vision-path warm-up), so pre-warm the VLM
  once after load. Python import 1.4 s and model load 1.8 s are extra for a sidecar.
- Cost scales with image tokens, so downscaling the window to about 720 to 960 px wide is the main latency lever;
  text in a typical chat UI stayed readable at 720 px.
- **Comparison with OCR:** Vision OCR returned the exact text in 10 ms (fast) to 130 ms (accurate) with no GPU,
  no model memory, and no download. The VLM adds summarization ("topic: launch review") and UI semantics, at
  200 to 900 ms of GPU time and about 2.7 to 3 GB of memory. For dictation formatting and vocabulary biasing
  (names, terms), OCR plus Accessibility text fed into the already-resident cleanup LLM gets most of the value.
  Keep the VLM for the agent ("what is on my screen", "summarize this window") and for apps where OCR and
  Accessibility return nothing useful (canvas apps, images, charts).
- If the cleanup model is itself a natively multimodal Qwen3.5 checkpoint, one resident model serves both roles
  and the memory cost is paid once (not measured here; the cleanup quality of Qwen3.5-2B needs the eval in
  section 9).

### 7.4 Privacy and permission design

- Screen Recording (TCC) permission is required for any pixel capture; macOS 15 introduced recurring re-approval
  prompts for screen capture apps (reduced to monthly, then further in 15.1) (source 27). I did not find
  confirmation of how macOS 26 behaves; the macOS-APIs sibling report should verify. This is a real UX cost, so
  make screen context **opt-in** and default to Accessibility-only.
- Capture only the frontmost window (ScreenCaptureKit window filter), only at dictation time, keep pixels in
  memory, never write screenshots to disk, and never include them in synced data.
- Skip capture when the focused element is a secure text field or Secure Event Input is active (password
  managers, login prompts), and allow per-app exclusions (banking, health, messaging).
- Show an indicator when screen context was used for a given dictation.

---

## 8. Recommendation

**Primary: MLX via `mlx-swift-lm`, in-process (or in a native XPC helper for large models).**

- Best Apple Silicon throughput in most evidence, M5 Neural Accelerator support, no Python, MIT.
- Measured here with the same MLX kernels: a 4B cleanup pass in 372 ms end to end (297 ms with cached prefix),
  and a 2B VLM reading a downscaled window in 350 ms.
- One runtime for the cleanup LLM, the agent LLM, screen-context VLMs, and embedding models for the context graph.
- Grammar-constrained JSON (XGrammar), tool-call parsers, speculative decoding/MTP, prompt-cache reuse, KV
  quantization, in-Swift model conversion.
- Converges with Apple's own direction (`MLXLanguageModel` in Foundation Models, macOS 27), so Halo's model
  abstraction can mirror the `LanguageModel` / `LanguageModelExecutor` protocol shape today and adopt it later.

**Fallback (coverage): llama.cpp via the official xcframework or `llama.swift`, in-process.**

- About 183 architectures and about 228,000 GGUF repos close most of MLX Swift's coverage gaps; mature tool
  calling, grammars, embeddings, rerankers, multimodal; about 14 MB of dylibs.

**Optional: OpenAI-compatible "external server" connector** for users who already run Ollama, LM Studio, oMLX,
mistral.rs or vllm-metal. Zero bundling cost, maximum model freedom.

**Not recommended for Halo:** vllm-metal (Python + PyTorch, Alpha, concurrency-oriented), bundled Ollama (daemon),
candle directly (framework, not engine), MetalRT (closed), FastVLM weights (research license).

**If the team instead chooses a Rust application core** (for example Tauri), the ranking changes: mistral.rs
(features, raw safetensors + ISQ, MCP client) as primary and `llama-cpp-2` as the coverage fallback, with `mlx-rs`
as a future path to MLX kernels. Expect slower Metal decode than MLX Swift (14 to 25% in the 2025 data) and pin a
git revision because crates.io lags.

**Suggested default models (to be validated by a quality eval, not just speed):**

| Role | Default | Smaller fallback (8 GB Macs, Low Power Mode) |
|---|---|---|
| Dictation cleanup | 4B-class instruct, 4-bit (Qwen3-4B-Instruct-2507 tested correct here; Qwen3.5-4B or Gemma 4 E4B are newer candidates) | 2B-class (Qwen3.5-2B, Gemma 4 E2B; untested here), or Apple's on-device system model where available; a 1B model failed the self-correction test |
| Summary / next steps / agent | 8B to 30B-A3B MoE, 4-bit, loaded on demand in a helper process | 4B-class |
| Screen-context VLM | Qwen3.5-2B/4B (shared with cleanup) or Gemma 4 E2B | OCR + Accessibility only |
| Embeddings (context graph) | Qwen3-Embedding-0.6B or EmbeddingGemma (both in `MLXEmbedders`) | same |

---

## 9. Open questions and follow-ups

1. **Head-to-head local benchmark** (blocked this session): MLX Swift vs llama.cpp vs mistral.rs, same model
   (Qwen3-4B-Instruct-2507: MLX 4-bit vs GGUF Q4_K_M vs ISQ Q4K), same prompts, **AC power, High Power
   mode, idle GPU**, measuring cold load (page cache purged), warm TTFT, cached-prefix TTFT, decode, and peak
   memory, plus the same suite in Low Power Mode. Needs approval to run the prebuilt llama.cpp b12887 and
   mistral.rs v0.9.5 binaries (already downloaded in the session scratchpad) or to build them from source.
2. **Quality eval for the cleanup model:** a 100 to 300 utterance set with fillers, self-corrections, lists, names,
   code identifiers; score exactness and "never adds content". A single utterance already ruled out a 1B model
   on quality; choosing among 2B to 4B candidates (Qwen3-4B-2507, Qwen3.5-2B/4B, Gemma 4 E2B/E4B) needs this eval.
3. **MLX_METAL_JIT trade-off:** measure app bundle size and first-use kernel compile time for an MLX Swift build
   with and without JIT on a clean machine.
4. **macOS 26 Screen Recording re-prompt behavior** (for the macOS-APIs report).
5. **Apple Foundation Models on macOS 27:** confirm `MLXLanguageModel` runs fully on device and its availability
   timeline for shipping (the WWDC26 transcript does not state on-device explicitly for MLX).
6. **mlx-swift-lm architecture gap list** vs Python mlx-lm (about 60 vs about 125): which popular families are
   missing in Swift and whether Halo needs any of them.

---

## Sources

1. vllm-project/vllm-metal README and releases (v0.34.0, 2026-11-25): https://github.com/vllm-project/vllm-metal
2. vllm-metal supported models: https://github.com/vllm-project/vllm-metal/blob/main/docs/supported_models.md
3. vllm-metal pyproject.toml and install.sh (dependencies, Alpha classifier, torch install): https://github.com/vllm-project/vllm-metal/blob/main/pyproject.toml
4. vLLM blog, "vllm-metal v0.28.0" (2026-09-22): https://vllm.ai/blog/2026-09-22-vllm-metal-v0-28-0
5. SiliconBench, arXiv 2609.19169 (submitted 2026-09-12): https://arxiv.org/abs/2609.19169
6. mistral.rs README and v0.9.5 release (2026-10-19): https://github.com/EricLBuehler/mistral.rs
7. mistral.rs Rust SDK README and crates.io (`mistralrs` 0.8.1, 2026-04-02): https://github.com/EricLBuehler/mistral.rs/tree/master/mistralrs , https://crates.io/crates/mistralrs
8. mistral.rs supported models reference: https://docs.mistralrs.dev/reference/supported-models/
9. llama.cpp Apple Silicon performance discussion #4167: https://github.com/ggml-org/llama.cpp/discussions/4167
10. mistral.rs v0.5.0 blog with Metal comparison (2025-03-24): https://huggingface.co/blog/EricB/mistralrs-v0-5-0
11. llama.cpp releases (b12887) and `src/llama-arch.h`: https://github.com/ggml-org/llama.cpp/releases , https://github.com/ggml-org/llama.cpp/blob/master/src/llama-arch.h
12. llama.cpp function calling and server docs: https://github.com/ggml-org/llama.cpp/blob/master/docs/function-calling.md , https://github.com/ggml-org/llama.cpp/blob/master/tools/server/README.md
13. Hugging Face model counts by library (2026-11-30): https://huggingface.co/models?library=gguf , https://huggingface.co/models?library=mlx , https://huggingface.co/mlx-community
14. MLX install docs (MLX_METAL_JIT): https://github.com/ml-explore/mlx/blob/main/docs/src/install.rst
15. mlx-swift-lm README, tree, Load.swift, ModelConversion.swift (3.33.0, 2026-11-17): https://github.com/ml-explore/mlx-swift-lm
16. mlx-swift (0.33.0): https://github.com/ml-explore/mlx-swift
17. mlx-lm (v0.32.2): https://github.com/ml-explore/mlx-lm
18. mlx-vlm (v0.8.1, Neywa-Labs): https://github.com/Neywa-Labs/mlx-vlm
19. LM Studio mlx-engine: https://github.com/lmstudio-ai/mlx-engine
20. Apple ML Research, "Exploring LLMs with MLX and the Neural Accelerators in the M5 GPU": https://machinelearning.apple.com/research/exploring-llms-mlx-m5
21. WWDC26 session 339, "Bring an LLM provider to the Foundation Models framework": https://developer.apple.com/videos/play/wwdc2026/339/
22. Rajesh et al., "Production-Grade Local LLM Inference on Apple Silicon" arXiv 2511.05502 (2025-10-09): https://arxiv.org/abs/2511.05502
23. yage.ai, "MLX vs llama.cpp on Apple Silicon" (2026-03-31, aggregates community benchmarks): https://yage.ai/share/mlx-apple-silicon-en-20260331.html
24. Ollama releases and blogs (MLX preview 2026-03-30; MLX performance 2026-06-11): https://github.com/ollama/ollama/releases , https://ollama.com/blog/mlx , https://ollama.com/blog/mlx-performance
25. oMLX: https://github.com/jundot/omlx ; BaseRT blog (2026-07-01): https://huggingface.co/blog/basecompute/basert-release ; MetalRT article: https://stridenote.net/mlx-llamacpp-metalrt-apple-silicon/ ; mlx-rs: https://github.com/oxiglade/mlx-rs
26. Apple FastVLM (CVPR 2025) and model license: https://machinelearning.apple.com/research/fast-vision-language-models , https://github.com/apple/ml-fastvlm , https://huggingface.co/apple/FastVLM-0.5B
27. macOS Sequoia screen recording re-approval prompts: https://9to5mac.com/2024/08/14/macos-sequoia-screen-recording-prompt-monthly/ , https://macrumors.com/2024/10/07/apple-screen-recording-popup-update
28. llama-cpp-2 crate: https://crates.io/crates/llama-cpp-2 ; llama.swift: https://github.com/mattt/llama.swift ; candle: https://github.com/huggingface/candle
29. mistral.rs issues cited: https://github.com/EricLBuehler/mistral.rs/issues/2032 , /2214 , /2419 , /2544
30. Model license metadata (Hub API): https://huggingface.co/Qwen/Qwen3.5-2B , https://huggingface.co/google/gemma-4-E2B-it , https://huggingface.co/Qwen/Qwen3-VL-2B-Instruct

Local benchmark scripts and raw outputs (session scratchpad, may be cleared):
`/private/tmp/claude-501/-Users-cameronkeith--paradev-projects-notwsprflow/a7855bd6-8353-4468-90d0-3370ca59e796/scratchpad/llmbench/`


---

## Independent verification

Adversarial re-check done 2026-11-30 (US Pacific). For each claim I went back to primary sources myself: the GitHub API via `gh`, the Hugging Face Hub API and model pages, Apple developer pages, and arXiv. I also re-ran the local measurements on the same machine (MacBook Pro Mac16,5, M4 Max with 16-core CPU and 40-core GPU, 48 GB, macOS 26.1), using scripts I wrote for this check rather than the original ones. During my re-runs the Mac was on battery, and `pmset -g custom` showed `powermode 2` for both the battery and AC profiles. Another agent's `whisperkit-cli transcribe` process was running at the same time, so treat differences of a few percent as noise. My scripts and outputs are in the session scratchpad under `verify11/` (`recheck_hotpath.py`, `recheck_vlm.py`, `ocrcheck.swift`).

### Verdicts

| # | Claim (short form) | Verdict |
|---|---|---|
| 1 | 4B MLX cleanup: 131 ms TTFT, 372 ms end to end, 55/297 ms with cached prefix, 154 to 166 tok/s, 2.7 GB | **Confirmed** (memory figure understates the whole process) |
| 2 | Low Power Mode makes MLX 3.5 to 5x slower | **Unverifiable** (confounded; size of effect not consistent with external data) |
| 3 | No engine runs any HF model; MLX (about 60 archs, 30,524 repos) plus llama.cpp (about 183 archs, 227,966 GGUF repos) gives the widest Mac coverage | **Confirmed** |
| 4 | mistral.rs trails MLX by 14 to 25% and llama.cpp by 3 to 7% on decode, and llama.cpp by 18 to 27% on prefill | **Confirmed** (the numbers match the source, but the data is from 2025 and "best Rust engine" is disputed) |
| 5 | vllm-metal: Alpha, Python 3.12/3.13, PyTorch, exact MLX pin, mlx_lm layers, concurrency gains | **Confirmed** |
| 6 | FastVLM weights are research-only (apple-amlr) | **Confirmed** |
| 7 | Vision OCR exact in 10 to 12 ms (fast) or about 130 ms (accurate); VLM 208 to 887 ms TTFT, about 2.8 GB | **Refuted in part**: `.fast` is not exact. The accurate-OCR and VLM figures are confirmed |
| 8 | macOS 27 Foundation Models takes third-party models through `LanguageModel`; `MLXLanguageModel` exists; the framework is going open source | **Confirmed with nuance** (the MLX bridge ships in mlx-swift-lm, not inside the framework) |

### Claim-by-claim evidence

**1. Confirmed.** My re-run went through a different code path: `generate_step` called directly, with the system prefix prefilled by a forward pass instead of the generate-then-trim approach. Results: warm TTFT median 129 ms (min 128, max 131), end-to-end median 367 ms, cached-prefix TTFT 57 ms with 297 ms end to end, decode 159 tok/s. The output text was identical (38 tokens plus EOS). The original raw files also match the report (`hotpath_4b_pm2.txt`: 131/372 ms, 55/297 ms, 165.7 tok/s; `mlx_bench_powermode2.txt`: 153.9 tok/s average). Caveats:
- "2.7 GB resident" is MLX's peak allocation (`peak_memory` 2.73 GB). The whole process peaked at 3.17 GB physical footprint in the original run and 3.34 GB in mine, while maximum RSS was only 1.5 to 2.6 GB. Budget about 3.2 to 3.4 GB per process (this includes Python overhead that a Swift app may not have).
- The first request after loading is slower: 177 ms TTFT in the original run, 341 ms in mine. Pre-warming should therefore run a short dummy generation, not just load the weights.
- These numbers come from Python `mlx-lm`, not `mlx-swift-lm`. The Swift tokenizer and chat-template cost was not measured, and only one utterance was tested.

**2. Unverifiable.** The raw files do contain the quoted numbers (`mlx_bench.txt` averages 44.4 tok/s against 153.9; `hotpath_4b.txt` shows 1,523 ms end to end against 372 ms). What is not established is that Low Power Mode caused the difference:
- **No record of the mode change survives.** Neither `pmset -g log` nor the powerd unified log has an energy-mode transition for this session. Both power profiles now read `powermode 2`. The `pmset` man page on this machine does not document the `powermode` key at all. The mapping 0 = Automatic, 1 = Low, 2 = High comes only from user posts (Apple Developer Forums threads 848262 and 835131 support 2 = High), not from Apple documentation.
- **Other work was running during the "Low Power" window.** File timestamps put the Low Power runs between 20:14:25 and 20:18:27. A SwiftPM package resolution ran from 20:15:33 to 20:17:31. A Tauri `cargo build` by the architecture agent ran from 20:17:19 to 20:20:06 (360 s of user CPU) and overlaps the 1B run. The large spread between trials (decode 33 to 54 tok/s) fits contention. On the other hand, the "High Power" runs (20:39 to 20:42) overlapped a FluidAudio ASR benchmark (`fa_ultra_cold`, 20:36:50 to 20:43:18) and still stayed tight.
- **The size of the effect does not match the only primary measurement I found.** Eclectic Light (2025-01-06; Mac mini M4 Pro, macOS 15.2, Blender on Metal) found that Low Power capped GPU frequency at 1,056 MHz against 1,578 MHz (67%) and kept render performance at 65 to 71% of normal. That is roughly 1.4 to 1.5x slower, not 3.5 to 5x. I found no measurement anywhere of M4 Max LLM decode in Low Power Mode.
- **Correction:** keep the design rule (detect Low Power Mode and shrink or skip the pass), but stop quoting "3.5 to 5x". Before setting any thresholds, rerun a clean A/B on AC power with an idle machine, switching modes in System Settings.

**3. Confirmed.**
- **llama.cpp:** `src/llama-arch.h` on master today has 184 `LLM_ARCH_*` enum entries. Two of them are `LLM_ARCH_CLIP` and `LLM_ARCH_UNKNOWN`, which leaves 182 real architectures.
- **mlx-swift-lm:** `main` has 67 `.swift` files in `Libraries/MLXLLM/Models`. About 6 are support or variant files (`LFM2Support`, `SSM`, `Llama4AttentionScaling`, `Qwen35MTP`, `PrismHadamardQwen35`, `JinaReranker`), so about 60 architectures. There are 27 files in `MLXVLM/Models`.
- **Hub counts, fetched on the evening of 2026-11-30:** `library=gguf` 227,973; `library=mlx` 30,524; text-generation 445,502; image-text-to-text 50,285.
- **GGUF conversion:** it still requires the Python `convert_hf_to_gguf.py`. `include/llama.h` has no native safetensors loader.
- **Caveat:** repo counts are not coverage. GGUF repos include many duplicate quantizations of the same model, and `library=mlx` undercounts what MLX can run, because MLX Swift can convert raw safetensors for the architectures it supports.

**4. Confirmed (numbers match), but the data is stale.**
- **The source table:** the blog post (2025-03-24, M3 Max, MLX v0.24.0, all 8-bit; mistral.rs used ISQ `q8_0` according to issue #903) reports:
  - Llama 3.1 8B: decode 37.94 / 39.20 / 44.22 tok/s and prompt 606.36 / 736.68 / 670.71 tok/s (mistral.rs / llama.cpp / MLX).
  - Llama 3.2 3B: decode 71.44 / 76.87 / 94.61 tok/s and prompt 1,116.60 / 1,532.91 / 1,422.47 tok/s.
- **What that works out to:** mistral.rs is 3.2 to 7.1% behind llama.cpp and 14.2 to 24.5% behind MLX on decode. On prefill it is 17.7 to 27.2% behind llama.cpp (and 9.6 to 21.5% behind MLX).
- **No newer data:** tracking issue #903, "Metal performance vs. MLX, llama.cpp", is still open. The maintainer's last numbers there date from 2025-03-23, and a user's request for an update in 2026-04 got no reply. v0.9.5 (2026-10-19) made Metal paged attention the default but published no numbers.
- **"Best Rust engine" is disputed:** see omission 1. A 2026 benchmark puts a different Rust engine at or above MLX decode speed on small models.

**5. Confirmed.**
- **pyproject.toml (v0.34.0):** declares `Development Status :: 3 - Alpha` and `requires-python = ">=3.12,<3.14"`. It pins `mlx==0.32.4` with a comment that the prebuilt `_paged_ops.so` is "only ABI-safe against that exact MLX". It pins `mlx-lm` and `mlx-vlm` to git SHAs and also depends on `transformers`, `fastapi`, `librosa` and `numba`.
- **install.sh:** installs the prebuilt vLLM CPU wheel, then `vllm_metal/requirements-torch.txt` (PyTorch).
- **README:** says "mlx_lm supplies the token-wise model layers".
- **vLLM blog (2026-09-22):** every comparison against other engines is batched or concurrent. The only concurrency-1 statement in the text is a win for a competitor ("oMLX with SSD offload leads at concurrency 1"). MTP adds 20% output tok/s at concurrency 1, but that is measured against vllm-metal without MTP.
- **SiliconBench (arXiv 2609.19169, 2026-09-12):** the authors include Alex Cheema, and its results are about concurrency.
- **Releases:** stable v0.34.0 is dated 2026-11-25, with dev builds daily.

**6. Confirmed.**
- **Hub metadata:** the Hub API lists `apple/FastVLM-0.5B`, `-1.5B`, `-7B` and their fp16/int8/int4 variants all as `license:apple-amlr` (created 2025-08-25).
- **License text:** the license is granted "exclusively for Research Purposes". It defines Research Purposes as "non-commercial scientific research and academic development activities", and states that they do "not include any commercial exploitation, product development or use in any commercial product or service". Model derivatives are bound by the same terms.
- **No permissive successor:** Apple's 2026 releases (LensVLM-9B on 2026-09-21, FastFrames on 2026-11-16) also use apple-amlr.
- **Scope:** "product development" is excluded too, so it does not matter whether Halo is sold.

**7. Refuted in part.** I compiled my own Vision check, which compares every recognized line with the exact strings that `make_screen.py` drew:
- **`.fast`, 1440x900:** 13 to 14 ms warm, but only 14 of 17 lines were exact ("Dana Ruiz 10"44", "Marcus Lee 10"51", "...under Q111aunch."). The original script printed text only for `.accurate`, and the 17-line count from `.fast` was read as exact.
- **`.fast`, 720x450:** 2 of 17 lines exact; the rest were garbled.
- **`.accurate` with language correction, 1440x900:** all 17 lines exact. Warm median was 158 ms (min 139) in my run, against 127 to 130 ms originally; another agent's job was running during mine.
- **`.accurate` without language correction:** 95 ms, but only 14 of 17 exact (it dropped spaces after "#" and returned a Cyrillic "А").
- **`.accurate` with language correction, 720x450:** 16 of 17 exact in 91 ms.
- **VLM re-run (my script):**
  - At 720x450: 202 ms TTFT and 339 ms total.
  - At 1440x900: 824 ms TTFT and 966 ms total. Outputs matched the original.
  - Memory: MLX peak was 2.74 to 2.96 GB, but the whole process peaked at 4.76 GB in both the original run and mine.
- **VLM quality:** none of the VLM outputs captured that the meeting moved to Friday. All of them report "Thursday 2pm", which is the stale date. The OCR text contains both dates.
- **What the timings cover:** recognition only, on an in-memory CGImage. Window capture (ScreenCaptureKit) is not included. A synthetic image with flat colors and Helvetica text is a best case.
- **Correction:** if the text must be exact, budget about 130 to 160 ms for `.accurate` with language correction at native resolution, and do not downscale for OCR. The recommendation to use OCR plus Accessibility instead of a VLM for dictation still holds: OCR is still about 5 to 6x cheaper than the VLM at native resolution and uses no model memory.

**8. Confirmed with nuance.** The WWDC26 session 339 transcript says:
- "every LanguageModel honors the same protocol, the System Language Model, PCC, Core AI, MLX, and those built by the community"
- It shows `import MLXFoundationModels` and `MLXLanguageModel(modelID: "mlx-community/my-model")`.
- "MLX unlocks the thousands of models available via the MLX-Community on Hugging Face"
- "the Foundation Models framework is being released as open source"

Nuances:
- **Where the bridge lives:** `MLXLanguageModel` is not inside the FoundationModels framework. It is in the separate `MLXFoundationModels` module of `mlx-swift-lm` (ml-explore), marked `@available(iOS 27.0, macOS 27.0, visionOS 27.0, *)`. Its README says it compiles to an empty module on SDKs older than 27.0.
- **Not usable on the dev machine yet:** macOS 27 was scheduled for public release on 2026-09-14 (MacRumors 2026-09-10, 9to5Mac 2026-09-09). This dev machine runs macOS 26.1 with Xcode 26.0.1, so it can neither build nor run the bridge today.
- **Open source is a stated plan, not yet shipped:** I found `apple/foundation-models-utilities` (created 2026-06-08) and `apple/python-apple-fm-sdk`, but no published source repo for the framework itself as of 2026-11-30.

### Omissions that matter

1. **uzu (`trymirai/uzu`)** was left out of the "Rust" comparison.
   - **What it is:** a Metal-only engine for Apple Silicon written in Rust. MIT license, 3,398 stars, v0.7.6 released 2026-12-01 UTC. It has an official Swift package (SPM) plus Python, TypeScript and Kotlin bindings.
   - **Speed:** the BaseRT paper (arXiv 2607.00501, stamped 2026-07-01, by Base Compute, a competing vendor) measured on an M4 Pro:

     | Model | uzu (Table 5) Q4 / Q8 | MLX v0.31.2 (Table 1) Q4 / Q8 |
     |---|---|---|
     | Qwen3-0.6B | 398 / 271 | 343.6 / 255.3 |
     | Llama-3.2-1B | 290 / 173 | 257.8 / 159.2 |
     | Llama-3.2-3B | 119 / 68 | 112.1 / 65.5 |

     That makes uzu 4 to 16% faster than MLX on decode for small dense models (decode tok/s, tg128).
   - **Limits:** uzu uses its own model format. Models are converted with `lalamo` (Python/JAX), which needs a hand-written `ModelSpec` per model, and loading goes through a curated registry. So it fails the "any HF model" requirement.
   - **Impact:** it does not change the primary recommendation. It does show that "Rust engines trail MLX on Metal" generalizes from mistral.rs alone. uzu belongs in the head-to-head benchmark as a candidate for the fixed default cleanup model, and it is the strongest option if the team picks a Rust core.
2. **llama.cpp now has semver stable releases.** v1.0.0 (2026-11-13) and v1.1.0 (2026-11-26) ship alongside the b-builds. The report cites only build b12887. An embedding app should pin a v1.x release. v1.1.0 deprecates `llama_batch` in favor of `llama_batch_ext`, so the bindings (`llama.swift` 3.0.0, `llama-cpp-2` 0.1.161) need checking against v1.x.
3. **llama-server has an experimental built-in MCP client** (stdio, `--mcp-servers-config`, PR #26062). The matrix row "MCP client built in: llama.cpp No" is therefore wrong for the server, though still true for `libllama`. This does not change an in-process design.
4. **No measurement of mlx-swift-lm, llama.cpp, mistral.rs or uzu.** Every speed number comes from Python mlx-lm. The question that matters most for dictation (time to first token on short prompts, where the literature says llama.cpp often beats MLX) is untested. Building llama.cpp from source with CMake would avoid the policy block on running downloaded binaries.
5. **Apple-native defaults were not evaluated.**
   - **The macOS 27 system model** "accepts images directly in your prompts" (session 339). It would need no download and no app memory, for both cleanup and screen context on macOS 27 Macs.
   - **Core AI** (the WWDC26 successor to Core ML: CPU/GPU/ANE, `CoreAILanguageModel`) could run a fixed cleanup model on the ANE, which helps with GPU contention and battery life.
   - Both fail "any HF model", but either could serve as the default model.
6. **Memory figures understate whole-process cost** (see claims 1 and 7): about 3.2 to 3.4 GB for the 4B cleanup process and 4.76 GB for the VLM process, against the 2.7 to 3.0 GB quoted.
7. **MLX Swift build caveat.** The `mlx-swift` README says "SwiftPM (command line) cannot build the Metal shaders", so builds must go through Xcode or `xcodebuild`. This matters for CI.

### Net effect on the recommendation

The core recommendation holds up: MLX in-process as the main engine, with llama.cpp as the fallback for models the user swaps in. Four changes:
- Drop the "3.5 to 5x" Low Power figure until it is re-measured cleanly.
- Budget about 130 to 160 ms for exact OCR (`.accurate`), not 10 ms.
- Add uzu and an Apple-native default (the Foundation Models system model, or Core AI) to the head-to-head benchmark for the fixed cleanup model.
- Pin llama.cpp to a v1.x stable release.

Sources for this section:
- Hugging Face model pages and LICENSE: https://huggingface.co/apple/FastVLM-0.5B
- vllm-metal pyproject.toml, install.sh and README: https://github.com/vllm-project/vllm-metal
- vLLM blog: https://vllm.ai/blog/2026-09-22-vllm-metal-v0-28-0
- SiliconBench: https://arxiv.org/abs/2609.19169
- mistral.rs v0.5.0 blog: https://huggingface.co/blog/EricB/mistralrs-v0-5-0
- mistral.rs Metal performance tracking issue: https://github.com/EricLBuehler/mistral.rs/issues/903
- llama.cpp `src/llama-arch.h`, v1.0.0 and v1.1.0 releases, and `tools/server/README.md`: https://github.com/ggml-org/llama.cpp
- `mlx-swift-lm` tree and `Libraries/MLXFoundationModels/README.md`: https://github.com/ml-explore/mlx-swift-lm
- `mlx-swift` README: https://github.com/ml-explore/mlx-swift
- WWDC26 session 339: https://developer.apple.com/videos/play/wwdc2026/339/
- Eclectic Light, "Power Modes and Apple Silicon GPUs" (2025-01-06): https://eclecticlight.co/2025/01/06/power-modes-and-apple-silicon-gpus/
- BaseRT paper: https://arxiv.org/html/2607.00501
- uzu: https://github.com/trymirai/uzu
- lalamo: https://github.com/trymirai/lalamo
- macOS 27 release date: https://www.macrumors.com/2026/09/10/macos-27-golden-gate-release-date/
- Hub counts: https://huggingface.co/models?library=gguf , https://huggingface.co/models?library=mlx
