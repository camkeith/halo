# 12. Rust ASR + audio stack vs Swift/CoreML stack

Research date: 2026-11-30. Target: Halo on Apple Silicon (dev box: M4 Max 48 GB, macOS 26.1).
Scope: which speech pipeline (capture, VAD, ASR, streaming, diarization) gives the lowest dictation latency and the best meeting transcription, given the new hard requirement that the app be "snappy". Rust is considered on the merits, not assumed.

Confidence tags: **[H]** verified from primary source (repo code, release, maintainer benchmark table), **[M]** single credible source or vendor-published number, **[L]** anecdote, marketing, or my own estimate.

---

## TL;DR

1. **The host language barely affects ASR latency. The compute backend decides it.** For Parakeet TDT 0.6B, almost all of the time is spent in CoreML, Metal, or ONNX Runtime kernels. Rust and Swift call those kernels the same way (C or Objective-C ABI). So "use Rust for snappiness" only helps if a Rust crate reaches a faster backend, and on macOS none does. **[H]**
2. **Rust ASR on macOS comes down to three backends, and none of them is Rust-native compute:**
   - **ONNX Runtime CPU** (transcribe-rs, parakeet-rs, sherpa-onnx). This works, but it is the slowest of the three.
   - **ONNX Runtime with the CoreML execution provider.** Measured *slower than plain CPU* for Parakeet in two independent reports. I found no measured evidence that it runs Parakeet efficiently on the ANE. **[M]**
   - **ggml/Metal through C++** (transcribe.cpp, whisper.cpp). This is fast, but it runs on the GPU, the same GPU the LLM needs.
   The Rust crates that do reach the ANE (`scriptrs`, `speakrs`) call CoreML directly via `objc2-core-ml` and load the same kind of CoreML bundles that FluidAudio uses.
3. **Handy, the flagship Rust dictation app, dropped ONNX entirely in Oct 2026.** It now runs every model through transcribe.cpp (C++ ggml, Metal on Apple Silicon) from Rust/Tauri (Handy v0.10.0, 2026-11-02; PR #2279 "actually remove onnx", merged 2026-10-14). Its choices optimize for cross-platform reach (Windows/Linux Vulkan), not for Mac ANE offload. **[H]**
4. **Fastest per-call numbers on Halo's exact chip (M4 Max):**
   - transcribe.cpp Parakeet TDT v3 on Metal: **60 ms for an 11.0 s clip (182x RTF)**; 286 ms on CPU (maintainer table, 2026-09-14). **[H]**
   - FluidAudio, Parakeet v3 encoder per 15 s window: **23.5 ms on ANE vs 17.8 ms on GPU** (FluidAudio source comment, M-series). So the ANE costs about 6 ms per window and frees the GPU completely. **[M]**
5. **Recommendation:** use a Swift-native speech stack: **FluidAudio (Apache-2.0) on the ANE** for dictation, streaming partials, VAD and diarization. Use **transcribe.cpp through its official Swift/C bindings** (MIT, GGUF, Metal) as a secondary "any model" engine. No Rust in the speech path. Rust earns a place only if Halo later targets Windows/Linux. In that case, copy Handy's design: Rust + transcribe.cpp + cpal/handy-recorder.
6. **Two snappiness traps to design around:**
   - **ANE cold start.** One measurement puts the first ANE call after 5 s idle at about 260 ms, roughly 123x the steady p50 (M1, arXiv 2606.22283). Pre-warm the ANE on hotkey-down. **[M]**
   - **One shared ANE queue.** Concurrent ANE submissions serialize, so meeting ASR and dictation must be scheduled by one in-app actor that gives dictation priority. **[M]**

---

## 1. Inventory of candidates (versions and dates verified 2026-11-30)

| Component | Language / backend | Latest release (date) | License | Maintenance signal | ANE? |
|---|---|---|---|---|---|
| **FluidAudio** | Swift, CoreML | v0.18.5 (2026-11-29) | Apache-2.0 | 3.3k stars, releases every 1 to 2 weeks, 40+ shipping apps listed (Spokenly, Hedy, Thoth, Muesli, Presspeech...) | **Yes** (encoder default `.cpuAndNeuralEngine`) |
| **transcribe.cpp** (handy-computer) | C/C++ ggml; Rust, Swift, Python, TS bindings | v0.5.2 (2026-11-29); crate `transcribe-cpp` 0.5.2 | MIT | 2.2k stars, created 2026-04-07, very active | No (Metal GPU, CPU) |
| **Handy** (cjpais) | Rust + Tauri (webview UI) | v0.10.2 (2026-11-24) | MIT | 40.9k stars | No (uses transcribe.cpp Metal) |
| **transcribe-rs** (cjpais) | Rust; ORT + whisper-rs | 0.3.12 (2026-10-02) | MIT | Handy no longer uses it | Only via ORT CoreML EP (`ort-coreml` feature) |
| **parakeet-rs** (altunenes) | Rust; ORT default, `burn` pure-Rust backend (Metal/wgpu) optional | 0.4.4 (2026-10-31) | MIT OR Apache-2.0 | 422 stars, single maintainer, very active | Only via ORT CoreML EP |
| **sherpa-onnx** (k2-fsa) | C++ on ORT; official Rust crate `sherpa-onnx` | v2.0.3 (2026-11-22) | Apache-2.0 | 16.4k stars; Parakeet TDT v3 int8 bundle published 2026-11-07 | CoreML EP with `coreml_flags = 0` (legacy defaults) |
| sherpa-rs (thewh1teagle) | Rust bindings to sherpa-onnx | 0.6.8 (2025-10-05) | MIT | **Archived** on GitHub; use the official `sherpa-onnx` crate | n/a |
| **whisper-rs** | Rust bindings to whisper.cpp | 0.16.0 (2026-03-12) | Unlicense | GitHub repo **archived**, moved to Codeberg | whisper.cpp can run the *encoder* on ANE via CoreML |
| whisper.cpp | C/C++ ggml | v1.9.6 (2026-11-23) | MIT | Very active | Encoder only, via `WHISPER_COREML=1` |
| **ort** (pykeio) | Rust wrapper of ONNX Runtime 1.31.0 | 2.0.0-rc.15 (2026-10-19) | MIT OR Apache-2.0 | Still "rc"; rc.15 "fixes over 30 instances of undefined behavior... multiple memory leaks/memory safety issues" | Via CoreML EP only |
| **candle** (HF) | Rust; Metal backend | 0.11.1 (2026-10-31) | MIT OR Apache-2.0 | Has `whisper` and `voxtral` models; **no Parakeet** | No |
| **mistral.rs** | Rust LLM engine | v0.9.5 (2026-10-19) | MIT | Speech input via Voxtral Realtime, LFM3-Audio, Phi-4-MM; no Whisper or Parakeet | No |
| **cpal** | Rust audio I/O | 0.18.2 (2026-08-16) | Apache-2.0 | Healthy; macOS loopback (system audio) via process tap on macOS > 14.6 | n/a |
| handy-recorder | Rust mic capture on cpal | 0.1.1 (2026-11-11) | MIT | New, extracted from Handy | n/a |
| **earshot** (pykeio) | Pure-Rust VAD | 2.0.0 (2026-11-28) | MIT OR Apache-2.0 | Claims 20,000x RT, AUROC 0.93 to 0.94 vs Silero v6 0.94 to 0.95 | n/a (CPU, tiny) |
| **speakrs** (avencera) | Rust diarization; **native CoreML via objc2-core-ml**, CUDA, CPU | 0.8.1 (2026-11-24) | Apache-2.0 | 193 stars | **Yes** (CoreML direct) |
| **scriptrs** (avencera) | Rust Parakeet TDT; native CoreML on macOS, CUDA | 0.5.1 (2026-11-24) | Apache-2.0 | 8 stars, "early: the public API is still moving" | **Yes** (CoreML direct) |
| pyannote-rs | Rust; ORT | 0.3.4 (2025-09-07) | MIT | Stale; simplified pipeline, not full pyannote | No |
| parakeet-mlx | Python, MLX (GPU) | 0.8.0 on PyPI (2026-11-28) | Apache-2.0 | Active; Python only | No (GPU) |
| Apple SpeechAnalyzer | System framework | macOS 26 | Apple | System-managed models | Apple-managed |

Sources: GitHub API (`gh api repos/...`), crates.io API, PyPI JSON, read 2026-11-30. Links at the end.

---

## 2. How Handy actually runs Parakeet and Whisper (Nov 2026)

This changed recently, and most write-ups are out of date.

- **Before Oct 2026:** Handy used `transcribe-rs`. Parakeet and other NeMo models went through ONNX Runtime (CPU by default, with optional `ort-coreml`), and Whisper went through `whisper-rs`/whisper.cpp with Metal. **[H]** (transcribe-rs Cargo.toml features)
- **Now (v0.10.x):** Handy's `Cargo.toml` says: *"Every model runs through transcribe-cpp (GGUF/ggml, native backends)."* On Apple Silicon it links `transcribe-cpp` with `features = ["metal"]`. Intel Macs are CPU-only because ggml-metal shader compilation can hang on some AMD GPUs. **[H]**
- **Migration PRs** (all merged Oct 2026): #2208 "isolate transcribe.cpp backend in own worker" ("allows it to crash on its own and we can at least tolerate the failure and fall back to CPU"); #2277 migration UI from ONNX to GGUF; #2279 "actually remove onnx"; #2267 "transcribe.cpp vad"; #2282 "long form chunking with vad"; #2188 "move to handy-recorder" (cpal-based capture). **[H]**
- **Other building blocks:** `earshot` VAD dependency, `rdev`/`handy-keys` for global hotkeys, `enigo` for synthetic input, and Tauri 2 with a webview UI. **[H]**

**Takeaway for Halo.** The most successful Rust dictation app gave up on ONNX Runtime and moved its compute into a C++ ggml library. It never used the ANE. Its own profile was "cross-platform first". On a Mac-only app that also runs an LLM on the GPU, that tradeoff points the other way.

### transcribe.cpp in brief (the engine Handy now uses)
- 16 model families, 60+ variants, as GGUF on `huggingface.co/handy-computer`. Families include Parakeet TDT/RNNT/CTC (incl. v3, Ultra, Unified streaming), Nemotron streaming, Canary, Whisper, Moonshine, Qwen3-ASR, Voxtral, Granite Speech, Cohere Transcribe, Sortformer diarization, Silero VAD v6.2, and Smart Turn v3.2 end-of-turn detection. **[H]**
- Each published model is "numerically verified and WER-tested against its reference implementation". Parakeet v3 Q8_0 measures 1.94% WER on LibriSpeech test-clean in their pipeline. **[H]**
- Weights are memory-mapped (page cache, reclaimable). Parakeet v3 sizes: Q8_0 740 MB, Q4_K_M 485 MB. **[H]**
- Long audio uses NeMo's `rel_pos_local_attn [256,256]` window, so memory grows linearly instead of quadratically. In their tests this was WER-neutral or better (TED-LIUM full talks: v3 2.87% to 2.71%). **[H]**
- Official **Swift bindings** exist (`bindings/swift` with `Package.swift`), so a Swift app can use it without Rust. **[H]**

---

## 3. Does ort + CoreML EP actually use the ANE for Parakeet?

**Short answer:** not in any measured way I could find. Every measurement I found shows the ORT CoreML EP running **slower than ORT on the CPU** for Parakeet-family graphs.

Measured evidence:

| Source | Chip | ORT CPU | ORT CoreML EP | Native CoreML/ANE | Confidence |
|---|---|---|---|---|---|
| chemcoder-2020/parakeet-tdt-onnx (Parakeet TDT v3, 11 s clip, ORT 1.30.0) | M1 16 GB | ~0.39 s | **0.56 s** ("the CoreML execution provider... partitions the graph") | n/a | [M] |
| Natively issue #765 (opened 2026-11-19) | "M4 and M5 Pro" sessions, not mapped per row | Parakeet 144 ms (warm) | **280 ms** | "ANE helper" (Swift, CoreML direct): ~47 ms for a 9.3 s clip, M5 Pro | [M] (chips per row unclear) |
| Same issue, Nemotron streaming | same | RTF 0.38 | RTF 0.47 | n/a | [M] |
| Same issue, Moonshine Base | same | 174 ms | 289 ms | n/a | [M] |
| microsoft/onnxruntime #28022 (via search; the issue page now 404s) | Apple Silicon | n/a | Pad(mode=reflect) falls back to CPU, producing 14 partition round-trips. Rewriting it as Slice+Concat took latency from 42 ms to 27 ms | n/a | [L] (could not re-verify) |

Why this happens (mechanism, **[H]** from ORT docs and sherpa-onnx source):
- The CoreML EP defaults to the legacy `NeuralNetwork` format, `MLComputeUnits=ALL`, and dynamic input shapes allowed. The ORT docs warn that dynamic shapes may hurt performance and that `CPUAndNeuralEngine` "does not guarantee the whole model runs on the ANE".
- Ops the EP does not support (for example reflect padding) split the graph into many CoreML partitions with CPU fallbacks in between. Every boundary copies tensors between CoreML and ORT formats.
- Parakeet's encoder has a dynamic time axis, and the ANE strongly prefers static shapes.
- sherpa-onnx enables CoreML with `coreml_flags = 0` (legacy defaults: NeuralNetwork format, all compute units).
- ORT can log where each op actually ran (`ProfileComputePlan=1`). The partition count alone does not tell you whether the ANE was used.

What *does* reach the ANE efficiently: a **purpose-converted CoreML model** with static or enumerated shapes and an ANE-friendly layout. Examples:
- FluidAudio's `parakeet-tdt-0.6b-v3-coreml` (encoder split into fixed 15 s windows).
- avencera's `scriptrs-models` bundles.
- `speakrs` diarization models.

You load those through CoreML itself, from Swift natively or from Rust via `objc2-core-ml`. ONNX Runtime adds nothing on that path.

**Conclusion:** do not plan Halo around `ort` + CoreML EP for ASR. If Halo ever needs ORT (say, for a model without a CoreML port), run it on the CPU EP, which measured faster.

---

## 4. Head-to-head numbers (published; no local runs, see section 10)

### 4.1 Short-utterance latency (what dictation feels like)

| Engine / backend | Clip | Compute latency | Chip | Source | Conf. |
|---|---|---|---|---|---|
| transcribe.cpp Parakeet v3 Q8_0, **Metal** | 11.0 s (jfk) | **60 ms** (182x) | **M4 Max** | transcribe.cpp model doc, 2026-09-14, mean of 3 after warmup | [H] |
| transcribe.cpp Parakeet v3 Q4_K_M, Metal | 11.0 s | 62 ms | M4 Max | same | [H] |
| transcribe.cpp Parakeet v3 Q8_0, **CPU** | 11.0 s | 286 ms (38x) | M4 Max | same | [H] |
| FluidAudio v3 encoder, **ANE** | per 15 s window | **23.5 ms** (encoder only) | "M-series" | FluidAudio `AsrModels.swift` comment | [M] |
| FluidAudio v3 encoder, GPU (`.cpuAndGPU`) | per 15 s window | 17.8 ms (encoder only; "~+8% end-to-end RTFx, WER-neutral") | "M-series" | same | [M] |
| Swift "ANE helper" (CoreML Parakeet) | 9.3 s | ~47 ms end to end | M5 Pro | Natively #765 | [M] |
| ORT CPU (Parakeet, Rust/Node app) | short clip | 144 ms | M4/M5 Pro | Natively #765 | [M] |
| ORT CoreML EP | short clip | 280 ms | M4/M5 Pro | Natively #765 | [M] |
| Presspeech (FluidAudio v3, ANE) | push-to-talk | "pastes at the cursor in about 100 ms" | n/a | FluidAudio showcase | [L] |
| Muesli (FluidAudio TDT) | dictation | "~0.13s latency" | n/a | FluidAudio showcase | [L] |

Reading this:
- For a typical 3 to 10 s dictation, every serious path (ANE via FluidAudio, Metal via transcribe.cpp) does the model compute in roughly **20 to 60 ms**.
- The CPU path is about 5x slower: around 290 ms for 11 s on M4 Max with ggml, and 144 ms or more with ORT. That gap is noticeable.
- ANE vs GPU is a few milliseconds per utterance, which nobody will feel.
- End-to-end "release key to text in app" is dominated by other costs: endpointing, text insertion, and above all any LLM cleanup pass.

### 4.2 Throughput (RTFx) and accuracy, Parakeet TDT 0.6B v3

| Engine | Dataset | WER | RTFx | Chip | Conf. |
|---|---|---|---|---|---|
| FluidAudio (CoreML, ANE) | LibriSpeech test-clean (2620 files) | 2.5% avg per-file / 2.27% corpus | 155.6x overall | M4 Pro / M5 Pro | [H] maintainer |
| FluidAudio (CoreML, ANE) | FLEURS 24 languages | 14.7% avg (English 5.4%) | 209.8x | M4 Pro | [H] maintainer |
| FluidAudio Parakeet Ultra (ANE) | test-clean / test-other / Earnings-22 60 min | 2.13% / 3.81% / 13.5% | 151x / 142x / 457x | M5 Pro | [H] maintainer |
| transcribe.cpp (Metal) Q8_0 | LibriSpeech test-clean | 1.94% | 215x on a 35.3 s clip | M4 Max | [H] maintainer |
| NVIDIA reference (NeMo) | test-clean | ~1.9% | n/a | GPU | [M] |
| MacParakeet: FluidAudio vs parakeet-mlx (same app) | internal set | 2.5% vs 6.3% | ~155x on M1 (ANE) vs ~300x (MLX GPU) | M1 | [L] (blames decoding differences) |

Caveat: the WER normalizers differ between FluidAudio and transcribe.cpp, so a 0.3 pp gap is not proof that the CoreML conversion loses accuracy. The model is the same, and both maintainers validate against NeMo.

### 4.3 Streaming / partial results

| Stack | Streaming models | Chunk / latency tiers | Notes |
|---|---|---|---|
| **FluidAudio** | Parakeet EOU 120m (end-of-utterance), Nemotron Speech Streaming 0.6B, Nemotron 3.5, Parakeet Unified (batch + streaming) | EOU 160/320 ms; Nemotron 560/1120/2240 ms (WER 2.28% to 2.46%, flat across tiers); Unified streaming 1.04 s chunk on a 7.68 s window, 29x RTFx, 2.21% WER | All on ANE; mel computed natively in Swift for Nemotron [H] |
| **transcribe.cpp** | Nemotron streaming (en, 3.5 multilingual), parakeet-unified-en (lookahead 160 ms to 2.08 s), Moonshine streaming, Voxtral Realtime, Multitalker Parakeet streaming | per model doc | Metal GPU [H] |
| **parakeet-rs** | EOU (160 ms chunks), Nemotron (560 ms), Unified (560 ms, 5.6 s left context), Multitalker streaming | as listed | ORT CPU by default [H] |
| **sherpa-onnx** | Parakeet Unified streaming 240/560/1120 ms int8 bundles (2026-05-12), zipformer transducers | as listed | ORT [H] |
| Apple SpeechAnalyzer | volatile + final results | system-defined | No model download; Argmax (vendor) measured SpeechTranscriber at 14.0% WER, 70x vs Parakeet v2 11.8%, 359x on an earnings22 subset (M4 Mac mini, macOS 26 beta) [M] |

For dictation, a streaming model's job is to show **live partials in the floating bar** while the user speaks. The final text should come from one offline TDT pass over the whole utterance at key-up. That pass costs 20 to 60 ms, and offline TDT is more accurate than any streaming tier.

### 4.4 Diarization (meetings)

| Stack | Method | Accuracy / speed | Conf. |
|---|---|---|---|
| FluidAudio | Offline pyannote community-1 (powerset segmentation + WeSpeaker + VBx); streaming Sortformer; LS-EEND; Nemotron-3 | AMI: ~9.4% DER under its own scorer (collar 0.25 s, not comparable to pyannote's 17.0%); Sortformer fused offline graph 12.5 ms per 30.7 s window | [H] maintainer, scorer caveat noted by maintainer |
| **speakrs** (Rust, native CoreML) | Full community-1 pipeline in Rust (segmentation, powerset, PLDA, VBx) | VoxConverse dev **7.1% DER at 529x on M4 Pro** (pyannote MPS 7.2% at 24x; SpeakerKit Mar 2026: 7.8% at 312x) | [H] maintainer |
| parakeet-rs | Sortformer v3 (Nemotron-3 diarization, up to 8 speakers), Multitalker TDT (per-speaker transcripts with overlaps) | AMI cpWER 23.2% to 15.6% (Ultra multitalker vs plain + diar) | [M] maintainer |
| transcribe.cpp | Streaming Sortformer 4spk v2.1; Multitalker Parakeet streaming; MOSS-Transcribe-Diarize | DER/JER validated | [H] |
| pyannote-rs | Simplified: VAD-like segmentation + one embedding per segment + cosine threshold | speakrs documents why its accuracy is lower | [M] |

### 4.5 Memory and startup

- **transcribe.cpp:** weights are mmapped, so the 740 MB Q8_0 lives in reclaimable page cache. Metal shader library compiles at backend init (Handy saw hangs on Intel/AMD, not Apple Silicon). **[H]**
- **FluidAudio:** the v3 download is about 480 MB, and int8 encoders halve size with no WER loss (Unified). CoreML compiles on first load, then the OS caches it. On iPhone 16 Pro Max, encoder cold compile took 3.36 s and warm load 162 ms. MacParakeet reports about 66 MB process RAM on the ANE vs about 2 GB for its old MLX path. **[M]**/**[L]**: ANE allocations may not show in RSS, so treat 66 MB as a floor.
- **ORT:** the default session keeps fp32 or int8 weights in process heap. For Parakeet v3 that is about 2.5 GB fp32 or about 670 MB int8 encoder. **[H]** (HF file sizes)

**Launch snappiness:** none of these should load on the launch path. Show the UI first, load and pre-warm ASR in the background (CoreML model compile is cached after first run), and keep it resident.

---

## 5. ANE vs GPU: quantifying the benefit of running ASR on the ANE while the LLM owns the GPU

No public source measures LLM tokens/s with concurrent ASR on ANE vs GPU. Claims like MacParakeet's "zero GPU contention" are qualitative. Below I bound the effect from measured parts. All derived numbers are **[L] estimates** until the section 10 experiment is run.

**Measured inputs:**
- Parakeet v3 encoder: **ANE 23.5 ms vs GPU 17.8 ms per 15 s window** (FluidAudio). On the GPU, Metal Parakeet takes about 60 ms of GPU time for an 11 s clip end to end (transcribe.cpp, M4 Max). **[M]/[H]**
- ANE roofline (arXiv 2606.22283, Oct 2026 revision):
  - About 12 fp16 TFLOP/s with an **~85 GB/s DRAM roof** on M1 Max.
  - On M5, the standalone ANE elementwise stream reaches about 24 GB/s vs about 230 GB/s for the GPU.
  - GPU wins on bandwidth-bound autoregressive decode. ANE wins on conv stacks and short-sequence encoders (a 12-layer encoder runs about 1.5x faster and about 18x more energy-efficient on ANE than on GPU).
  - **[M]** (single author, measured on M1 and M5 silicon)
- Power: the ANE rail stays under about 6 W, vs GPU 13 to 21 W on the same workload classes (M2); idle is about 0 W. **[M]**
- **ANE cold start:** "first call after a 5-second idle gap costs about 260 ms, roughly 123x the steady p50". There is also a per-dispatch floor of about 0.19 to 0.23 ms. **[M]**
- **ANE is one shared queue:** the system daemon time-shares one request queue across all clients, and two concurrent submission threads serialize (1.04x). **[M]**

**Derived effects for Halo:**

| Scenario | ASR on GPU (Metal) | ASR on ANE | Net benefit of ANE |
|---|---|---|---|
| Push-to-talk dictation, LLM idle | ~20 to 60 ms per utterance | ~25 to 50 ms (+~6 ms per 15 s window) | None; GPU slightly faster |
| Dictation **while the LLM is generating** (agent running, summary streaming) | ASR command buffers interleave with LLM decode command buffers on one GPU. Dictation latency could inflate by up to about 2x (est.), and the LLM stalls for about 60 ms (~6 tokens at an assumed 10 ms/token) | ASR uses a separate engine. LLM loses at most the DRAM bandwidth the ANE pulls: ≤ ~85 GB/s of M4 Max's 546 GB/s (≤ ~15%), only during a tens-of-ms burst | **Predictable dictation latency** regardless of LLM load. This is the real win |
| Hour-long meeting, streaming ASR + diarization, user chatting with the agent | Streaming Unified at 29x RTFx is about a **3.4% continuous GPU duty cycle** plus diarization, with a burst every ~1 s | 0% GPU; a few percent ANE duty | LLM keeps the whole GPU; lower thermals |
| Always-on mode on battery | GPU at 13 to 21 W during bursts | ANE under ~6 W, power-gated when idle | Battery and fan noise |
| Memory | GPU ASR weights share unified memory with the LLM's KV cache | Same unified memory, but CoreML/ANE manages it | Roughly neutral |

**Bottom line on ANE:** the benefit is not raw speed; the GPU is about 24% faster on the encoder. The benefit is isolation and efficiency: dictation latency stays flat while a local LLM generates, meeting transcription does not take GPU time from the agent, and always-on listening costs a few watts instead of 15+. Snappiness under load is the user's requirement, so isolation decides it.

**Two ANE pitfalls to engineer around:**
1. **Cold start (~260 ms after idle, single source).** Fire a tiny dummy encoder call on hotkey-down (and on VAD speech onset in toggle/always-on modes). The user is still speaking, so the wake cost is hidden. Verify on M4 Max.
2. **Serialization.** Meeting chunks, dictation, VAD and diarization all queue on one ANE. Put every ASR request behind one Swift actor with priorities: dictation preempts queued meeting chunks, and meeting chunks stay small (1 to 2 s).

---

## 6. Audio capture and VAD: Rust vs Swift

- **cpal 0.18.2** handles macOS CoreAudio well. It reports xruns (0.18.2), supports loopback/system-audio capture via process tap on macOS > 14.6, and supports duplex streams (unreleased). Handy's `handy-recorder` wraps it with resampling, fixed chunks, and device-loss/sleep detection. **[H]**
- **Swift-native capture** (AVAudioEngine input tap, or AUHAL; Core Audio process taps / ScreenCaptureKit for system audio) has no FFI hop and is what FluidAudio's streaming APIs expect. The macOS-APIs report covers this; the point here is only that Rust offers no capture-latency advantage. Both sit on the same CoreAudio IO thread. **[H]** (architecture)
- **VAD:**
  - Silero VAD runs as CoreML in FluidAudio (claims up to ~3.5x faster than the PyTorch model with 256 ms batches).
  - Silero v6.2 also ships in transcribe.cpp (ggml).
  - Via ort, Silero runs fine on the CPU; it is tiny, so the CoreML EP does not matter.
  - `earshot` (pure Rust, 16 ms frames, claims 20,000x real time on a desktop CPU, accuracy close to Silero v6) is a good always-on gate in any stack. It has C bindings, so Swift can use it too.
  - For endpointing in toggle/always-on modes, **Parakeet EOU** (FluidAudio) or **Smart Turn v3.2** (transcribe.cpp) beats a plain silence timer. They cut the 300 to 800 ms silence hangover that otherwise dominates end-of-speech-to-text latency. **[M]**

---

## 7. Swift/Rust interop cost (if Halo's app shell is Swift/AppKit/SwiftUI)

| Option | Work | Runtime cost |
|---|---|---|
| FluidAudio (SPM) | Add the package; zero FFI | none |
| transcribe.cpp via its Swift bindings | Vendor/build ggml with Metal through SPM or CMake; C API | negligible |
| Rust core (ASR + audio) via UniFFI (MPL-2.0, 0.33.0 2026-11-25) or swift-bridge (MIT/Apache, 0.1.59) or cbindgen + module map | Cargo staticlib per arch, an XCFramework, generated bindings, async bridging (Rust threads to Swift concurrency via callbacks), PCM buffer hand-off, two toolchains in CI, codesigning/notarizing any embedded dylib (ORT is dynamic by default) | FFI calls cost nanoseconds. The cost is engineering time (est. 1 to 2 weeks to set up, plus ongoing friction), not latency |

UniFFI is MPL-2.0: weak, file-level copyleft. Using it unmodified as a dependency is fine; modified UniFFI source files would have to be published. No GPL appears anywhere in the recommended path.

---

## 8. Model licenses to track

- NVIDIA Parakeet TDT v2/v3 and Nemotron streaming weights: **CC-BY-4.0**. Commercial use is allowed with attribution. FluidAudio's and handy-computer's conversions keep CC-BY-4.0.
- **Orukeet: CC-BY-SA-4.0** (share-alike on the weights). Avoid it unless that is acceptable.
- Phonon-2: CC-BY-4.0 (per transcribe.cpp doc).
- Parakeet Ultra (Moondream): check the license before bundling; I did not verify it.
- Silero VAD: MIT. Pyannote community-1 conversions: see FluidInference/speakrs model cards (not verified here).
- Code: FluidAudio Apache-2.0, transcribe.cpp MIT, ort/ONNX Runtime MIT, sherpa-onnx Apache-2.0, cpal Apache-2.0, earshot MIT/Apache, speakrs/scriptrs Apache-2.0, whisper.cpp MIT, whisper-rs Unlicense.

---

## 9. Recommendation for Halo

**Speech stack: Swift-native, ANE-first, with a ggml/Metal escape hatch. No Rust in the speech path.**

1. **Primary engine: FluidAudio (Apache-2.0), pinned version, encoder on `.cpuAndNeuralEngine`.**
   - Dictation final pass: **Parakeet TDT v3** (multilingual). Offer **Parakeet Unified-en** or **Ultra** as an English option (punctuation, lower WER). Run one offline pass over the whole utterance at key-up.
   - Live partials in the floating bar: **Parakeet EOU 120m** (160 to 320 ms chunks), or Nemotron streaming at 560 ms.
   - Meetings: Nemotron streaming (2240 ms tier for throughput) or Unified streaming for the live transcript; **offline pyannote community-1** re-pass after the meeting for speaker labels; Sortformer streaming only if live speaker labels are a must (the maintainer warns it is "a lot more fragile").
   - VAD: Silero CoreML, optionally `earshot` as a near-free always-on gate.
2. **Secondary engine: transcribe.cpp via its official Swift/C bindings (MIT).** Use it when the user picks a model with no CoreML port. Any of its 16 families can be fetched as GGUF from Hugging Face, which matches the "swap any HF model" spirit for ASR. It also covers the case where GPU throughput matters more than isolation (bulk file import while the LLM is idle). Run it in a separate XPC helper process so a Metal or ggml crash cannot take down the app (the lesson of Handy PR #2208).
3. **Scheduling:** one `SpeechEngine` actor owns every ASR, VAD and diarization request, with priority dictation > meeting live > meeting re-pass. It pre-warms the ANE on hotkey-down and keeps models resident. It never loads models on the launch path.
4. **Do not use:**
   - ort + CoreML EP for ASR (measured slower than CPU).
   - sherpa-rs (archived), pyannote-rs (simplified, stale), candle (no Parakeet, GPU only).
   - mistral.rs for dictation (an LLM engine; audio-LLMs are not a low-latency dictation path).
   - parakeet-mlx in-process (Python).
5. **When Rust would be right:** if Halo later ships on Windows/Linux, a Rust core with transcribe.cpp + cpal/handy-recorder + earshot (the Handy design) is the proven portable stack. Keep the speech layer behind a narrow protocol (`transcribe(pcm) -> segments`, `stream(chunk) -> partial`) so a Rust or C++ backend can be swapped in per platform without touching the UI.
6. **Fallback for zero-download onboarding:** Apple SpeechAnalyzer can transcribe immediately while Parakeet downloads in the background. Vendor numbers say it is less accurate and slower than Parakeet (Argmax, macOS 26 beta), so it is not the default.

---

## 10. What I could not verify locally, and the experiment to run

I tried to build transcribe.cpp (Metal) and the FluidAudio CLI in the scratchpad to measure the numbers in section 5 on this M4 Max. **The permission system blocked cloning and building third-party code, so no local numbers are in this report.**

`mactop` 2.1.6 is installed and reports `ane_power`, `ane_active`, `gpu_active` and per-process `gpu_ms_per_sec` without sudo, so placement can be verified without powermetrics. Suggested protocol (any agent with permission to build third-party code):

1. **Baseline LLM:** `mlx-community/Qwen3-4B-Instruct-2507-4bit` is already in `~/.cache/huggingface`. Record decode tok/s over 3 runs of 512 tokens.
2. **ASR in a loop:** first FluidAudio Parakeet v3 (`.cpuAndNeuralEngine`), then transcribe.cpp Parakeet v3 Q8_0 (Metal). Use 3 s, 7 s and 11 s clips. Record per-call latency p50/p95 and mactop `ane_active` / `gpu_active` to confirm placement.
3. **Run 1 and 2 at the same time** and record both LLM tok/s and ASR p50/p95 under load. That gives the real contention cost in both directions.
4. **ANE cold start:** idle for 2 s, 5 s, 10 s and 30 s, then time a single encoder call. Compare with and without a pre-warm call.
5. **Optional, to settle section 3 locally:** ONNX Runtime with the CoreML EP set to `MLProgram` + `CPUAndNeuralEngine` + `ProfileComputePlan=1` on `istupakov/parakeet-tdt-0.6b-v3-onnx` (fp32). Check ANE activity in mactop and the partition count in ORT verbose logs.

Note: the machine was busy during this session (VM, Docker, Spotlight indexing; CPU clusters around 90% active), so any benchmark should run on a quiet system.

---

## Sources

Repositories, releases, and code (read 2026-11-30 via GitHub API / crates.io / PyPI / HF API):
- Handy: https://github.com/cjpais/Handy (Cargo.toml at `src-tauri/Cargo.toml`; releases v0.10.0 to v0.10.2; PRs #2188, #2208, #2277, #2279)
- transcribe.cpp: https://github.com/handy-computer/transcribe.cpp (README; `docs/models/parakeet.md`; `docs/models/parakeet-tdt-0.6b-v3.md` M4 Max perf table)
- transcribe-rs: https://github.com/cjpais/transcribe-rs
- parakeet-rs: https://github.com/altunenes/parakeet-rs
- sherpa-onnx: https://github.com/k2-fsa/sherpa-onnx (`sherpa-onnx/csrc/session.cc` CoreML flags; `asr-models` release assets)
- sherpa-rs (archived): https://github.com/thewh1teagle/sherpa-rs
- whisper-rs: https://codeberg.org/tazz4843/whisper-rs ; whisper.cpp Core ML section: https://github.com/ggml-org/whisper.cpp
- ort: https://github.com/pykeio/ort (rc.14 and rc.15 release notes; README badge "onnxruntime v1.31.0")
- ONNX Runtime CoreML EP docs: https://onnxruntime.ai/docs/execution-providers/CoreML-ExecutionProvider.html
- candle: https://github.com/huggingface/candle ; mistral.rs: https://github.com/EricLBuehler/mistral.rs and https://docs.mistralrs.dev/reference/supported-models/
- cpal: https://github.com/RustAudio/cpal (CHANGELOG) ; handy-recorder: https://github.com/handy-computer/handy-recorder
- earshot: https://github.com/pykeio/earshot
- speakrs: https://github.com/avencera/speakrs ; scriptrs: https://github.com/avencera/scriptrs
- pyannote-rs: https://github.com/thewh1teagle/pyannote-rs
- FluidAudio: https://github.com/FluidInference/FluidAudio (README; `Documentation/Benchmarks.md`; `Sources/FluidAudio/ASR/Parakeet/SlidingWindow/TDT/AsrModels.swift`)
- parakeet-mlx: https://github.com/senstella/parakeet-mlx ; https://pypi.org/project/parakeet-mlx/
- HF model repos: https://huggingface.co/handy-computer/parakeet-tdt-0.6b-v3-gguf , https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml , https://huggingface.co/istupakov/parakeet-tdt-0.6b-v3-onnx , https://huggingface.co/altunenes/parakeet-rs

Measurements and analysis:
- ORT CoreML EP slower than CPU (M1): https://github.com/chemcoder-2020/parakeet-tdt-onnx
- ORT CPU vs CoreML vs Swift ANE helper: https://github.com/Natively-AI-assistant/natively-cluely-ai-assistant/issues/765
- ORT reflect-pad partition issue (search result only; page now 404): https://github.com/microsoft/onnxruntime/issues/28022
- Apple Neural Engine architecture/performance (roofline, power, cold start, queue serialization): https://arxiv.org/html/2606.22283v2
- MacParakeet (qualitative ANE vs GPU, RAM claims): https://macparakeet.com/blog/whisper-to-parakeet-neural-engine/
- Argmax SpeechAnalyzer vs Parakeet (vendor): https://www.argmaxinc.com/blog/apple-and-argmax
- WhisperKit paper (ANE design): https://arxiv.org/abs/2507.10860
- Apple SpeechAnalyzer coverage: https://www.macrumors.com/2025/06/18/apple-transcription-api-faster-than-whisper/

---

## Independent verification

Adversarial re-check, 2026-11-30. Every claim below was re-read at the primary source (GitHub API, crates.io API, PyPI JSON, arXiv HTML, ORT docs), not taken from the report. Verdicts: **confirmed**, **refuted**, **outdated**, **unverifiable**. Overall: the seven claims hold at their sources. The corrections are about scope and provenance, and none of them changes the recommendation. Two omissions strengthen it (items O1 and O2).

### Claim-by-claim

**1. Handy removed ONNX Runtime; every model runs through transcribe.cpp; capture moved to handy-recorder (cpal). CONFIRMED.**
- `src-tauri/Cargo.toml` at version 0.10.2 contains the comment "Every model runs through transcribe-cpp (GGUF/ggml, native backends)". It depends on `transcribe-cpp` 0.5.0, with `features = ["metal"]` on Apple Silicon and CPU-only on Intel Macs (hang issue #2340).
- `Cargo.lock` has no `ort`, `ort-sys`, `transcribe-rs` or `whisper-rs` entry. It has `transcribe-cpp 0.5.0`, `handy-recorder 0.1.1`, `earshot 1.2.2`, `cpal 0.18.2` and `handy-cpal 0.18.2`.
- PR merge dates (UTC): #2279 "actually remove onnx" 2026-10-14; #2277 2026-10-14; #2208 2026-10-07; #2188 "move to handy-recorder" 2026-10-12; #2267 2026-10-12; #2282 2026-10-15. Release v0.10.0 was published 2026-11-02 and v0.10.2 on 2026-11-24.
- Nuance: handy-recorder depends on a **fork**, `cpal = { package = "handy-cpal", version = "=0.18.2" }`, kept "until upstream merges" RustAudio/cpal PR #1387. Upstream merged that PR on 2026-11-02, but Handy still ships the fork. Note also that Handy pins earshot 1.2.2, not the 2.0.0 listed in section 1.

**2. transcribe.cpp Parakeet v3 Q8_0 on M4 Max: 60 ms / 11.0 s (182x), 164 ms / 35.3 s on Metal, 286 ms on CPU. CONFIRMED.**
- The table in `docs/models/parakeet-tdt-0.6b-v3.md` matches exactly: 60 ms (181.74x), 164 ms (215.45x), CPU 286 ms (38.48x). It is footnoted "transcribe.cpp `77b0c93` on 2026-09-14".
- Scope: the figures are "Compute latency (mel + encode + decode)", a mean over 3 iterations after 1 warmup. They exclude model load and audio I/O, and they are the maintainer's own numbers. The file was last changed in commit 83a75c1 (2026-09-15), so the numbers predate releases v0.5.0 to v0.5.2 (2026-11-26 to 2026-11-29).
- Cross-check from a third party (vladkens/wavo `docs/benchmarks.md`, MacBook Pro with a base M5, macOS 27): transcribe.cpp 0.4.1 on the GPU took 0.12 s for a 5 s phrase (whole process cycle including model load) and ran an hour of audio at 107x.

**3. FluidAudio encoder: 23.5 ms on the ANE vs 17.8 ms on the GPU per 15 s window; +8% end to end, WER-neutral; ANE stays the default for power. CONFIRMED, with scope corrections.**
- The comment is in `AsrModels.swift` (added by PR #659, merged 2026-06-05). The real benchmark lives in `Documentation/ASR/EncoderComputePlacement.md`. The code comment points to `docs/perf/parakeet-v3-encoder.md`, which does not exist.
- These are **isolated encoder** latencies for one `[1,128,1501]` window, measured on an unnamed "M-series Mac" with the 6-bit palettized encoder (the CPU took 85.4 ms). Each window also needs about 1 ms of preprocessor time (CPU) and about 17 ms for the TDT decode loop (ANE, dispatch-bound). So the full ANE path is about 41 ms per 15 s window, not 23.5 ms.
- End to end (LibriSpeech test-clean, 100 files): median RTFx about 117 on the ANE vs about 127 on the GPU; WER 2.6% on both.
- Correction: FluidAudio justifies the ANE default by power efficiency "on iOS" and by iOS background-execution rules. For Mac workloads that are "throughput-oriented / plugged-in" it says to opt into the GPU. So FluidAudio's default does not settle Halo's choice. The case for the ANE in Halo rests on isolation from the LLM (section 5), not on the library default.

**4. ORT with the CoreML EP is slower than ORT on the CPU for Parakeet (0.56 vs 0.39 s on M1; 280 vs 144 ms); a Swift CoreML helper took about 47 ms for 9.3 s on M5 Pro. CONFIRMED, but narrower than stated.**
- chemcoder-2020/parakeet-tdt-onnx: the README says "0.56 s vs ~0.39 s on bcn_weather" (M1 16 GB, ORT 1.30.0, **int8**). 0.39 s is the hand-tuned 4-thread result; the ORT default gives 0.409 s. The repo is weak evidence: 0 stars, created and last pushed the same day (2026-10-07), Python, and it does not state the EP options.
- Natively issue #765 (opened 2026-11-19) only **quotes** the Parakeet numbers "from code comments"; that issue measured no STT itself. The primary source is `electron/audio/whisper/inferenceConfig.ts`: an **M4**, **int8** export, two fresh processes per config, warm median of 5. The CoreML EP took 280 ms on a 5.7 s clip and 657 ms on 13.2 s; the CPU took 144 ms and 379 ms. Load time was 3.6 s vs 0.76 s, and the EP split the encoder into 344 fragments. That resolves the report's "chips per row unclear": the 144/280 ms rows are M4.
- The 47 ms ANE helper figure comes from `parakeet/aneBackend.ts` (M5 Pro, FluidAudio 0.17.7 bundles). It is a **different chip**, so it is not a like-for-like comparison with the M4 ORT rows.
- Scope gap: every measurement found used an int8 or int4 **quantized** ONNX export with default EP options. The ORT CoreML EP docs list no quantization ops (DynamicQuantizeLinear, MatMulInteger, QuantizeLinear, DequantizeLinear) for either NeuralNetwork or MLProgram, so heavy partitioning is expected for those exports. Defaults are NeuralNetwork, ALL compute units, and dynamic shapes allowed. I found no measurement of fp32 + MLProgram + static shapes. The conclusion ("do not plan around ort + CoreML EP") still holds for the quantized exports that apps actually ship.

**5. ANE: about 260 ms after 5 s idle (about 123x the steady median); one shared queue, so concurrent submissions serialize; M5 ANE about 24 GB/s vs GPU about 230 GB/s. CONFIRMED, with corrections.**
- The paper exists: arXiv 2606.22283v2, "Apple Neural Engine: Architecture, Programming, and Performance", single author Spencer H. Bryngelson, v1 2026-06-21, v2 2026-10-15. It is 303 pages, reverse-engineered, and not peer reviewed. It measures through an undocumented route **below Core ML**.
- Table 10.3 (M1 family; the paper's live anchor machine is an M1 Max): "The first call after a 5-second gap costs about 260 ms, roughly 123x the steady p50". The steady state there was a roughly 2.1 ms workload. There is also a three-call warmup ramp (7.6 ms, then 4.6 ms, then steady). The paper advises "a sub-second dispatch cadence or a low-cost keep-alive call". I did not find a number for the same effect measured through Core ML.
- Queue: "The driver keeps at most one firmware command in flight... Two concurrent submission threads serialize, measured at 1.04 times". A daemon holds "one time-shared request queue that arbitrates every client".
- Correction: the firmware also carries a priority from 0 to 7 and "preempts at task-queue granularity... so a higher-priority program does not wait for a lower-priority one to drain". It is one-in-flight, not strict FIFO. I found no public Core ML API that sets this priority (I did not search exhaustively), so the in-app actor is still the lever Halo controls.
- Bandwidth: Table 9.1 is labelled "M5/H17s measured", and the paper maps H17s to M5 Pro/Max ("the measured M5 Pro at h17s"). Read "M5" as **M5 Pro**. The 24.1 GB/s figure is the ANE's *standalone activation-stream* path; weight streaming is faster (51 to 112 GB/s on M1; an "effective stream rate" of about 57 GB/s on M5). So 24 GB/s should not be used as the ANE's DRAM draw.
- The section 5 estimate "≤ ~85 GB/s of M4 Max's 546 GB/s" applies an M1 Max roof to an M4 Max. M4 Max ANE bandwidth was not measured.

**6. speakrs (Rust, CoreML via objc2-core-ml): 7.1% DER at 529x on M4 Pro (VoxConverse dev) vs pyannote MPS 7.2% at 24x. CONFIRMED.**
- `benchmarks/voxconverse-dev.txt`: Apple M4 Pro, macOS 26.3, 216 files (1217.8 min), collar 0 ms. speakrs CoreML 7.1% in 138.2 s (529x); pyannote MPS 7.2% in 2998.8 s (24x); SpeakerKit (March 2026) 7.8% at 312x.
- AMI IHM: speakrs 17.0% vs pyannote 17.0%. v0.8.1 was tagged 2026-11-23 UTC and published on crates.io 2026-11-24 (Apache-2.0, 193 stars). These are the maintainer's own numbers.
- Correction to the section 1 table ("ANE? Yes"): speakrs uses `MLComputeUnits::All` by default (`CoreMlModel::default_compute_units`, `embedding_compute_units: All`), and `CpuAndNeuralEngine` is opt-in. So the 529x figure does not show ANE-only execution and may include the GPU. For GPU isolation, Halo would have to set `CpuAndNeuralEngine` and re-measure. scriptrs, by contrast, defaults to `CPUAndNeuralEngine`.

**7. ort 2.0.0-rc.15 (2026-10-19) wraps ONNX Runtime 1.31.0, is still an RC, and fixed 30+ UB instances and memory leaks. CONFIRMED (upstream has moved on).**
- The release notes say: "rc.15 fixes over 30 instances of undefined behavior and adds no new features... multiple memory leaks/memory safety issues were fixed." The README badge says onnxruntime v1.31.0; the bump came in rc.14 (2026-10-12). crates.io has `max_stable_version: null`, so there is no stable 2.x.
- Context the report omits: ONNX Runtime itself has shipped 1.31.1 (2026-10-26) and **1.32.0 (2026-11-13)** on PyPI, so `ort` is one minor version behind.
- On 2026-11-30, `github.com/microsoft/onnxruntime` returned HTTP 404 from both the API and the web, although PyPI still links to it. This may be transient, and it is also why issue #28022 failed to load.

### Omissions that matter

- **O1. A pure-Rust engine reaches the ANE: wavo** (vladkens/wavo; MIT; v0.6.0, 2026-11-18; 49 stars; created 2026-10-07). It uses its own wgpu kernels (Metal/Vulkan/DX12) plus `objc2-core-ml` for the ANE, and runs transcribe.cpp's GGUF models.
  - Its author-run benchmark (M5 MacBook Pro, macOS 27, Parakeet v3; 5 s phrase including process start and load / hour-long audio / energy per hour):
    - wavo on the ANE: 0.12 s / 200x / 225 J
    - FluidAudio 0.17.7 on the ANE: 0.13 s / 175x / **164 J**
    - transcribe.cpp 0.4.1 on the GPU: 0.12 s / 107x / **565 J**
    - sherpa-onnx on the CPU: 0.83 s / 39x / 1474 J
  - This contradicts TL;DR item 1's "on macOS none [Rust crate reaches a faster backend]". It supports the report's main thesis (the host language does not matter). It is also independent evidence for the ANE's energy advantage: FluidAudio used about 3.4x less energy than transcribe.cpp on the GPU. [M]: author-published, and the project is 7 weeks old.
- **O2. Whether the ANE or the GPU wins depends on the chip.** On a base M5, the ANE path is *faster* (FluidAudio 175x vs transcribe.cpp 107x). The report's "GPU slightly faster" comes from an M4 Max and an unnamed M-series. GPU throughput scales with GPU core count, while the ANE is similar across tiers. For the MacBook Air and base-chip users, the ANE is both faster and isolated, which strengthens the recommendation. [M]
- **O3. Official Rust bindings to FluidAudio exist: `fluidaudio-rs`** (FluidInference; crate MIT; 0.14.8, 2026-10-27; 23 stars). Its `Package.swift` pins FluidAudio `exact: "0.14.8"`, four minor versions behind 0.18.5. A Rust shell could reach the same ANE models this way, but it would lag upstream. `coremlit` (0.3.2, 2026-11-19) is another safe CoreML runtime crate. Neither changes the Swift recommendation; both remove "no Rust path to the ANE" as an argument.
- **O4. FluidAudio's port of pyannote community-1 may be less accurate than the reference.** wavo's AMI test benchmark (16 meetings, manual labels, no collar) shows FluidAudio 0.17.7 community-1 at **24.2%** DER vs pyannote.audio 4.0.7 at 17.1%. speakrs matches pyannote (17.0%) on AMI IHM. The subsets differ, and this is a single third-party run [M]. Even so, section 9 recommends FluidAudio's community-1 for the meeting re-pass, so benchmark it against speakrs (set to `CpuAndNeuralEngine`) or FluidAudio's Nemotron-3 diarization before committing.
- **O5. Other processes contend for the ANE, and an in-app actor cannot control them.** The paper confirms one queue across all processes, including system clients, and even a cross-process timing side channel. Dictation latency on the ANE can therefore move when macOS features or other apps use the ANE. Add this case to the section 10 experiment.
- **O6. The quantized-only scope of the ORT CoreML evidence** (see claim 4) should be stated in section 3. A fp32 + MLProgram + `RequireStaticInputShapes=1` run is the missing data point. It is low priority, because a native CoreML conversion exists anyway.
- **O7. Benchmarks run on newer systems than the dev machine.** The dev machine runs macOS 26.1, while the FluidAudio and wavo tables were measured on macOS 27. Re-measure locally before quoting any absolute number in product decisions.

### Net effect on the recommendation

Unchanged, and slightly stronger. Use Swift-native FluidAudio on `.cpuAndNeuralEngine` for dictation, with transcribe.cpp (Swift bindings, XPC-isolated) as the "any GGUF model" engine. The verified evidence shows the following:
- The host language is not the lever: wavo, scriptrs and FluidAudio reach the same ANE.
- The ANE costs a few ms on Max-class GPUs but wins on base chips.
- The ANE uses about 3 to 4 times less energy than the GPU.
- The ORT CoreML path is the one to avoid.

Two follow-ups remain:
- Diarization: compare FluidAudio's community-1 against speakrs before choosing.
- Fix the section 1 "ANE? Yes" entry for speakrs: by default it lets Core ML choose the compute units, which may include the GPU.

Verification sources (read 2026-11-30): https://github.com/cjpais/Handy (Cargo.toml, Cargo.lock, PRs, releases); https://github.com/handy-computer/handy-recorder (crates/handy-recorder/Cargo.toml); https://github.com/RustAudio/cpal/pull/1387 ; https://github.com/handy-computer/transcribe.cpp/blob/main/docs/models/parakeet-tdt-0.6b-v3.md ; https://github.com/FluidInference/FluidAudio (AsrModels.swift, Documentation/ASR/EncoderComputePlacement.md, PR #659); https://github.com/chemcoder-2020/parakeet-tdt-onnx ; https://github.com/Natively-AI-assistant/natively-cluely-ai-assistant/issues/765 and its `electron/audio/whisper/inferenceConfig.ts`, `parakeet/aneBackend.ts`; https://arxiv.org/abs/2606.22283v2 (Tables 9.1, 10.3; sections 2.2 to 2.4); https://github.com/avencera/speakrs (README, benchmarks/*.txt, src/inference/coreml.rs, src/pipeline/config.rs); https://github.com/avencera/scriptrs (src/coreml.rs); https://github.com/pykeio/ort/releases/tag/v2.0.0-rc.15 ; https://pypi.org/project/onnxruntime/ ; https://onnxruntime.ai/docs/execution-providers/CoreML-ExecutionProvider.html ; https://github.com/vladkens/wavo (README, docs/benchmarks.md); https://github.com/FluidInference/fluidaudio-rs (Package.swift); https://crates.io/crates/coremlit
