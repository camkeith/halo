# 00. Halo research synthesis: final architecture, parity, budgets and the v1 build plan

- **Author:** lead architect (synthesis of reports 01 to 13 and the 17 gap reports).
- **Date:** 2026-12-01. Every version and release date below comes from a report that checked it against a primary source between 2026-11-30 and 2026-12-01, unless marked otherwise. A spot check today could reach only `huggingface/swift-huggingface` (1.0.1, published 2026-11-18, matches report 05); the GitHub API timed out for the other repositories, so each OpenSpec change must re-check its own pins before it starts.
- **Precedence rule used here:** a measured gap report beats an earlier survey report; a verification section beats the body it verifies; a local measurement on the M4 Max beats a vendor claim. Where reports disagree, section 3 records the resolution.
- **Confidence legend:** **H** = primary source or local measurement, reproduced or verified; **M** = one measurement, one primary source, or a design judgment backed by data; **L** = estimate, extrapolation or vendor claim only.
- **Measurement caveat that applies to every number:** the research ran on one Apple M4 Max (48 GB, macOS 26.1, Xcode 26.0.1) that was often loaded by other agents (load average 9 to 30 in several runs). Absolute numbers are lower bounds on quality of measurement; base chips (M1 to M4 base, MacBook Neo) were never measured and are estimates.

---

## 0. Executive summary

1. **Halo is buildable as one native Swift product, and the core loop is faster than Wispr Flow's own target.** Measured on the M4 Max: Parakeet Ultra on the Neural Engine returns final text 40 to 65 ms after end of speech (about 80 ms after a pause, up to 160 ms p95), and the s1-mini cleanup model on the CPU adds 85 to 132 ms p50. That is about 125 to 240 ms before insertion, against Wispr's vendor target of under 700 ms that also covers network ([01 §0], [09], [gap-runtime-process-topology §0], [gap-cleanup-model-hot-path §8.3]). **H**
2. **Hardware split is the architecture.** ASR runs on the ANE (Core ML through FluidAudio), the main LLM runs on the GPU (MLX through mlx-swift-lm), and the dictation cleanup model runs on the CPU (s1-mini through a custom llama.cpp build). The reason is isolation, not raw speed: GPU ASR cut LLM decode by 57 to 69 % and the LLM made GPU ASR 1.6x to 10x slower, while ANE ASR stayed flat ([09 verification], [gap-local-llm-agent-summary-eval §0 item 10]). **H**
3. **Process topology:** one `.regular` `Halo.app` (UI, hotkeys, insertion, audio capture, resource coordinator) plus two embedded XPC services: `HaloSpeech.xpc` (FluidAudio, VAD, diarization and the CPU cleanup model) and `HaloLLM.xpc` (MLX: agent, summaries, rewrites, embeddings). No login-item helper, so there is one TCC identity. This topology already exists as stubs in the scaffold ([gap-runtime-process-topology §1], [gap-whole-stack-budget-min-hardware §0 item 9]). **H**
4. **"Swap in any Hugging Face model" is real for LLMs and narrower for ASR.** mlx-swift-lm implements 75.8 % of the top 1,000 MLX text-generation repos (89.3 % download-weighted), and every model must pass a per-role qualification gate after download: 20 of 40 popular instruct models failed a static check on the MLX path ([05 §0], [gap-hf-model-swap-qualification §0]). For ASR, "any model" means any FluidAudio Core ML conversion ([09 §Recommendation]). **H**
5. **Default local models per RAM tier:** 8 GB "Essentials" (no LLM while a meeting app runs; notes after the call), 16 GB Qwen3.5-4B, 32 GB Qwen3.5-9B, 48 GB and up Qwen3.6-35B-A3B (Qwen3.8-27B as an opt-in careful agent). Cleanup is s1-mini on every tier; embeddings are EmbeddingGemma 2 ([gap-whole-stack-budget-min-hardware §1], [gap-local-llm-agent-summary-eval §4]). **M-H**
6. **The context graph does not earn its cost yet.** With today's extractors, a bi-temporal fact graph answered 73.8 % of questions against 71.3 % for plain hybrid retrieval (not significant); gold facts would reach 86.3 %. v1 ships hybrid retrieval (FTS5 plus vectors plus recency) with an entity and alias index and a review inbox, and keeps fact extraction behind an experimental flag ([gap-context-graph-value-eval §1, §10]). **H**
7. **The hard engineering is input and output, not ASR.** Clipboard paste is the only insertion path that worked in every tested app; AX writes silently do nothing in every web context; macOS 27.3 splits Accessibility into "System & App Protection Override" with a "Choose Apps" scope that silently drops HID-posted events. Halo needs a scope-aware insertion engine, listen-only hotkeys and three onboarding flows ([gap-text-insertion-app-conformance §0], [gap-macos-27-3-permission-model §0]). **H**
8. **Local data must be encrypted, not just local.** Any same-user process can read `~/Library/Application Support`. Halo stores everything in one SQLCipher database inside an app group container with a raw key in the data protection keychain, and crypto-shreds audio. That design needs an Apple Developer Team ID ([gap-local-data-protection §0]). **H**
9. **Two owner actions gate a large part of v1:** (a) an Apple Developer Program membership (Developer ID, notarization, app group protection, data protection keychain, stable TCC grants for shipped builds, loading embedded frameworks under the Hardened Runtime) and (b) a macOS 26.6+ (or 27.x) and Xcode 27.2 upgrade on the dev Mac (current MLX, FluidAudio traits for diarization, swift-log 1.17+). The build plan in section 10 orders work so that each gate blocks as little as possible ([gap-swift-stack-parity-integration §0], [08 §0]). **H**
10. **v1 scope:** Wispr Flow dictation parity (P0 items), a meetings and notes app with bot-free two-track capture, local summaries and action items, a local agent with built-in and MCP tools under an approval and taint gate, hybrid retrieval memory, an encrypted local library, a qualified model browser, English plus six European languages, and the Touchstone design language. The ordered plan is 24 OpenSpec changes after the scaffold (section 10).

---

## 1. Where the repository stands (2026-12-01)

What exists on `feature/app-scaffold` (draft PR #1 to `develop`, gate passed at commit `45e2eff`; human checks in `openspec/changes/add-app-scaffold/tasks.md` section 13 still open):

- `project.yml` (XcodeGen 2.49.0) generating `Halo.xcodeproj` (not committed, except `Package.resolved`); AppKit-lifecycle `Halo` app target; embedded `HaloSpeech.xpc` and `HaloLLM.xpc` stubs that answer a typed ping; hosted test target `HaloAppTests`.
- Local packages: `HaloCore` (OSLog, XPC contract, client, host), `HaloUI` (generated Touchstone tokens, colors, type styles, bundled Archivo and Martian Mono, empty main window), `HaloML` (`HaloLLMEngine` links mlx-swift 0.31.4; `HaloSpeechEngine` links FluidAudio 0.18.5 with `traits: []`).
- `Makefile` targets: `bootstrap`, `generate`, `resolve`, `build`, `run`, `smoke`, `clean`, `test`, `test-core`, `lint`, `format`, `design`, `docs-check`.
- CI: `.github/workflows/ci.yml` (build, lint, tests on `macos-26`, Xcode 26.0.1) and `xcode-27-canary.yml`.
- Settings: Swift 6 language mode, warnings as errors, deployment target macOS 26.0, arm64 only, Hardened Runtime, no App Sandbox, ad hoc signing, bundle id `io.github.camkeith.halo`.
- Design: `DESIGN.md` (Touchstone), `Design/System/tokens.json`, `Design/Brand/` (mark, icon, banner).
- OpenSpec: `add-app-scaffold` (in progress) and `add-notch-island` (proposed, uncommitted, depends on the dictation and floating bar changes).

Nothing else in this document exists yet. Everything below is a decision or a plan.

---

## 2. Final technology decisions

### 2.1 Decision table

| # | Area | Decision | Confidence | Evidence |
|---|---|---|---|---|
| D1 | Language and UI stack | Native Swift 6. AppKit lifecycle and window chrome; SwiftUI views hosted in AppKit; `NSPanel` for the bar; TextKit 2 `NSTextView` and `NSTableView` for long transcripts and big lists. No Rust, no web view in v1. | H | [10 §0, §8] measured 210 to 240 ms to window, 16 to 26 MB, 120 fps on 5 MB transcripts |
| D2 | Process topology | `Halo.app` + `HaloSpeech.xpc` + `HaloLLM.xpc`. App owns UI, hotkeys, insertion, audio capture, `ResourceCoordinator`. No login-item helper; launch at login via `SMAppService.mainApp`. A launchd agent (`HaloLink`) appears only for external read surfaces. | H | [gap-runtime-process-topology §1] TCC follows the responsible app; 0.095 ms XPC hop for 6 s of audio |
| D3 | Dictation ASR | FluidAudio (Apache-2.0, 0.18.5, 2026-11-29) running **Parakeet Ultra** int8 (moondream, CC-BY-4.0, HF 2026-09-22, 25 European languages) on the ANE. Batch on release for utterances up to about 15 s; `SlidingWindowAsrManager` (11 s chunks, 2 s context) for anything longer. Fallbacks: Parakeet TDT **v2** (English, CC-BY-4.0), then Apple `SpeechTranscriber`. **Never v3** as a fallback, **never ASR on the GPU**. | H | [09], [gap-real-audio-meeting-quality §F] Ultra 14.1 % WER and 0 truncations on real speech vs v3 19.7 % and 12 truncations; [gap-long-hands-free-dictation-pipeline §0] |
| D4 | Meeting ASR | Two tracks (mic = Me, process tap = Them). Live captions: sliding-window Ultra, 11 s chunks. Stored transcript: post-meeting batch Ultra per track with library defaults (15 s windows, 2 s overlap). Not Parakeet Unified or Nemotron streaming (worse on meetings, NVIDIA license). | H | [gap-real-audio-meeting-quality §0 item 5, §F 5 to 6] |
| D5 | VAD | FluidAudio Silero VAD used **only as a gate** (always-on onset, bleed detection, auto-stop silence); never to cut ASR segments (cost +0.42 to +1.3 WER points). Evaluate FSMN-VAD before always-on ships. | M | [gap-long-hands-free-dictation-pipeline §7], [gap-real-audio-meeting-quality §0] |
| D6 | Diarization | "Me vs Them" from separate tracks; FluidAudio offline pyannote community-1 on the Them track after the meeting (DER 20.8 % lenient on Them tracks, best tested). Live speaker labels optional and replaced afterwards. Requires the FluidAudio `Diarizer` trait, which Xcode 26.0.1 compiles out. | M | [gap-real-audio-meeting-quality §0 item 6], [gap-swift-stack-parity-integration §0 item 2] |
| D7 | Echo | Detect output route. Headphones: no AEC. Speakers: raw mic plus tap reference through WebRTC AEC3 (BSD-3) or LocalVQE (Apache-2.0, beta), chosen by a real-MacBook spike. Do not rely on Apple VPIO (ducks the call at least 8 dB, untested on other processes' audio). | M | [gap-real-audio-meeting-quality §0 item 7, §F 8] |
| D8 | Dictation cleanup | Deterministic rule pre-pass, then **s1-mini** (superwhisper, Qwen3-0.6B fine-tune, Apache-2.0 plus naming clause) Q4_K_M on a **custom llama.cpp CPU build** (`GGML_METAL=OFF`, CPU variants) in `HaloSpeech.xpc`, then an output guard with rule fallback. Pin HF commit `88f6b15896c73bbb13a3b596e0afe8ea0d5150b4` (GGUF repo `34add00a48a2e5d24e5a4ee5405a99620a3a240c`, SHA-256 `3b41ebe2502cbd03e811d5d16b022f5ab551eda58d62597d152f89535003c634`); there is no `v1` tag. Rules only for terminals, code editors, Low Power Mode and non-English. Opt-in "Rewrite" tier on the resident Qwen model only when the GPU is free. Apple Foundation Models is not a default. | H | [gap-cleanup-model-hot-path §0, §8], [gap-swift-stack-parity-integration §0 item 5] (release XCFramework 6x to 10x slower), [gap-dictation-personalization-context §0 item 10] |
| D9 | LLM runtime | MLX through `mlx-swift-lm` inside `HaloLLM.xpc`, one `ModelManager` actor, `Memory.cacheLimit` 256 MB to 1 GB, prefill step 512 on 16 GB, admission control against free plus inactive pages, interactive requests preempt background prefill at 512-token boundaries. Pins today: mlx-swift 0.31.4 + mlx-swift-lm 3.31.4 (last Swift 6.2 line; supports qwen3, qwen3_5, qwen3_5_moe, gemma4 dense). After the toolchain upgrade: mlx-swift 0.33.x + mlx-swift-lm 3.33.0 (Gemma 4 MoE, guided generation, strict validator). llama.cpp is shipped only for the cleanup profile in v1. | H | [05], [11 §0], [gap-local-llm-agent-summary-eval §0 items 11 to 12], [gap-command-mode-and-transforms §0 item 7] |
| D10 | Default LLMs | 8 GB: none during calls; Qwen3.5-4B for notes after the call, never a 2B fallback. 16 GB: `mlx-community/Qwen3.5-4B-MLX-4bit` (3.03 GB). 32 GB: `mlx-community/Qwen3.5-9B-4bit` (5.95 GB). 48 GB+: `mlx-community/Qwen3.6-35B-A3B-4bit` (20.4 GB), with `mlx-community/Qwen3.8-27B-4bit` as an opt-in careful agent and background graph extractor. One shared resident model per tier serves notes, agent and rewrites. All Apache-2.0. | M-H | [gap-local-llm-agent-summary-eval §4], [gap-whole-stack-budget-min-hardware §1] |
| D11 | HF model swapping | Hugging Face search through `swift-huggingface` with `filter=mlx` (the API ignores `library=`); pinned revision SHA; resumable download; SHA-256 check; then a background per-role qualification gate (stage A metadata, B static, C protocol smoke test, D role probes) writing a capability record keyed by repo, revision, engine version and prompt version. Cleanup swaps are "profiles" (model plus prompt contract). Local OpenAI-compatible servers are an opt-in "external engine" for agent, notes and graph only, loopback only, with a truncation canary. | M | [gap-hf-model-swap-qualification §4 to §6], [05 verification item 1] |
| D12 | Embeddings | EmbeddingGemma 2 text path (Google, Apache-2.0, 2026-09-14; 768-d, MRL to 256-d, 8k context, task prefixes required) through `MLXEmbedders`; fallback `Qwen3-Embedding-0.6B` 4-bit. The tool router uses Qwen3-Embedding-0.6B. Store model id, revision, library version, dimension and prefix scheme with every vector. Vector search: 256-d float32 in RAM with Accelerate `cblas_sgemv`, rescore top 200 at 768-d; no ANN library, no sqlite-vec. | M | [05 §11.3], [06 verification M6, M7], [gap-context-graph-value-eval §8, §10 item 6] |
| D13 | Agent and MCP | Native chat-template tool calls parsed by mlx-swift-lm `ToolCallProcessor` with `.strict` validation plus a full JSON Schema 2020-12 validator; provenance guard on side-effecting calls; host fills config-bound arguments; dates resolved in Swift from verbatim phrases; step cap 8; router with Halo core tools plus the top 8 to 12 MCP tools. MCP client on `modelcontextprotocol/swift-sdk` `rel/1.0.0` pinned by revision (0.12.1 fallback); stdio servers spawned with `posix_spawn`, own process group, clean env, responsibility disclaim, Seatbelt profile, child ledger. Every MCP tool defaults to Ask; taint by source; remote servers behind the Offline switch. | M-H | [06 §0], [gap-mcp-host-real-world §10], [gap-local-llm-agent-summary-eval §6] |
| D14 | Context graph and retrieval | v1: hybrid retrieval (FTS5 BM25 + EmbeddingGemma 2 vectors, RRF k = 60, recency prior) as the agent's default context; entity and alias index for people, orgs and projects with user-confirmed merges in a review inbox. Bi-temporal fact extraction, contradiction invalidation and Personalized PageRank behind "Context graph (experimental)". Re-enable by default only when the eval harness shows +8 points with p < 0.05, duplicate rate under 5 % and inbox load of 3 or fewer per meeting hour. | H | [gap-context-graph-value-eval §1, §10] |
| D15 | Persistence | One SQLCipher 4.20.0 database (BSD-3, 2026-10-27) through a GRDB 7.12.1 fork and Zetetic's `SQLCipher.swift`, in `~/Library/Group Containers/<group>/HaloData.noindex/`. Raw 256-bit key in the data protection keychain (`AfterFirstUnlockThisDeviceOnly`) plus a user-held recovery key. HMAC_SHA256, 256 MB page cache, `secure_delete`, FTS5 `secure-delete`. Audio in per-recording AES-256-GCM 1 s frames (crypto-shredding), Class A file protection, excluded from backup. CI checks symbol binding (`nm -m` shows SQLCipher) and the file header. Needs a Team ID. | H | [gap-local-data-protection §9], [gap-swift-stack-parity-integration §0 item 3] |
| D16 | Hotkeys | Listen-only `CGEventTap` on a dedicated thread with Input Monitoring for Fn/Globe and modifier-only chords; `KeyboardShortcuts` 3.1.0 (MIT) for recorded combos; temporary Carbon hotkey for Esc while capturing (spike). Never a persistent active (`.defaultTap`) tap. Reconcile modifiers against `CGEventSource.flagsState`. | M-H | [gap-macos-27-3-permission-model §12.1], [07 §4], [01 verification item 9] |
| D17 | Text insertion | Scope-aware fallback order (section 2.8): refuse `AXSecureTextField`; AX write only for native AppKit with read-back; otherwise clipboard paste via a lazy pasteboard promise and layout-aware Cmd+V posted with `CGEventPostToPid`; verify by AX read-back within 150 ms; restore clipboard only after read-back or 1 s; typing fallback only when paste is impossible; never type or press Return in terminals. | H | [gap-text-insertion-app-conformance §8], [gap-macos-27-3-permission-model §12.2] |
| D18 | Permissions | Three onboarding flows chosen at run time: macOS 26.x ("Accessibility"), 27.0 to 27.2 ("Device Control and Data Access"), 27.3+ (Input Monitoring required; "System & App Protection Override" added by hand; scope detection with `kAXTrustedCheckOptionTargetBundleIdentifier` via `dlsym`). Every step skippable; clipboard-only mode always works. No Screen Recording. | H for 26 to 27.2, M for 27.3 (beta) | [gap-macos-27-3-permission-model §12.3] |
| D19 | Design language | Touchstone (`DESIGN.md`): cool mineral stone neutrals, gold only for "listening" and "provenance", hallmarks instead of sparkles, Archivo display, SF Pro UI, New York for machine-written text, Martian Mono for numbers. System Liquid Glass only where the system draws it. No glow, shimmer or pulse. | H (decided) | `DESIGN.md` |
| D20 | Project structure | XcodeGen `project.yml` plus local packages, `make` as the only entry point, Swift 6 strict concurrency, warnings as errors. Packages planned: `HaloPlatform`, `HaloData`, `HaloAgent`; FluidAudio traits declared in a local manifest Xcode reads. | H | scaffold `design.md` D2, D3; [gap-swift-stack-parity-integration §12 item 2] |
| D21 | Testing | Swift Testing for unit and integration; XCTest only for UI automation and performance metrics. Regression harnesses gate model and setting changes on paired differences: ASR (Earnings-22 names, AMI meetings, LibriSpeech), cleanup (83-case set), rewrites (81 cases), agent (S2 replay of 1,511 recorded outputs), insertion conformance (`insbench`), graph (QA harness). | H | [08 §5], [gap-real-audio-meeting-quality §F 9], [gap-swift-stack-parity-integration §12] |
| D22 | CI | GitHub-hosted `macos-26` runners for build, lint, unit tests (no models, no GPU); Xcode 27.2 canary; a later nightly self-hosted M4 Max job for GPU and model tests, never triggered by `pull_request`. Actions pinned by SHA. | H | [08 §6], scaffold `design.md` D13 |
| D23 | Signing and distribution | Developer ID, Hardened Runtime, notarization, signed and notarized DMG, Sparkle 2.10.1 (EdDSA) appcast on GitHub. Not sandboxed, not the Mac App Store. Developer ID provisioning profile for the app group and keychain entitlements. Debug builds signed with a stable development identity and a separate bundle id. Models downloaded on first run, never bundled. | H | [08 §0], [gap-local-data-protection §9.2], [gap-swift-stack-parity-integration §0 item 10] |
| D24 | Minimum OS and hardware | Deploy on macOS 26.0; recommend 26.2+ for LLM features (M5 neural accelerators); macOS 27 first-class, 27.3 the primary permission test target. Any Apple silicon Mac (M1+), 8 GB included; 16 GB recommended. | M-H | [gap-whole-stack-budget-min-hardware §1], [07 §0] |
| D25 | Languages | English: full. German, French, Spanish, Portuguese, Italian, Dutch: full ASR, language-aware rule cleanup (no LLM), casing pass. Other 19 Ultra languages: beta. Japanese and Mandarin: beta through Apple SpeechTranscriber (v1 should). Arabic and Hindi: v1.1 (Qwen3-ASR). Explicit language setting; no auto-detection (Ultra emits confident gibberish outside its languages). | M-H | [gap-multilingual-v1-scope] |

### 2.2 Dictation pipeline (one short dictation, push-to-talk)

1. **Key down** (listen-only tap): start the prepared input unit (AUHAL prepared but not started at idle, so the orange indicator is off), send an encoder-only dummy call to `HaloSpeech.xpc` to re-warm the ANE (median 94 to 64 ms after 30 s idle), compute control scope and per-target trust, and run the single AX context read if trusted and enabled ([gap-runtime-process-topology §0 item 9], [02 verification], [gap-dictation-personalization-context §8.1]).
2. **While held:** 16 kHz mono PCM streams to `HaloSpeech.xpc`; the bar shows the live meter. If the utterance passes about 11 s the sliding-window session starts confirming chunks.
3. **Key up:** batch Ultra (or `finish()` on the sliding window) at `.userInitiated` QoS; CTC keyword boosting (`cbw 1`, `minSimilarity 0.6`) only when the user has a dictionary; deterministic "snap" replacement; rule pre-pass; s1-mini with its exact system prompt and control line (no glossary); snap again; guard with glossary lock; casing and spacing pass from the text before the caret.
4. **Insert** by scope (section 2.8), record the insertion in History, verify by read-back.
5. **Long sessions** (toggle, hands-free): clean 1 to 3 sentence units while the user speaks, link "scratch that" cues to their neighbors, insert once at stop. If the focus changed during the session, do not paste into the new focus; the bar offers "Insert into <original app>" (default), "Insert here" and "Copy" ([gap-long-hands-free-dictation-pipeline §0 items 5 to 7]).

### 2.3 Meetings pipeline

1. **Detect:** Core Audio process objects (`isRunningInput` plus bundle id for Zoom, Teams, browsers) and `NSWorkspace`; notify "Zoom is using your mic. Start notes?"; never auto-record by default; no AX polling ([03 §0 item 6], [gap-macos-27-3-permission-model §12.6]). **H**
2. **Capture:** mic plus a Core Audio process tap (global minus Halo) in a private aggregate device, two tracks on one host clock, rebuilt on device change, power assertion to stay awake, 1 s encrypted frames fsynced each second ([03 §4.1], [gap-long-hands-free-dictation-pipeline §6]). macOS 26 adds `CATapDescription.bundleIDs` and `processRestoreEnabled` (spike before relying on them) ([03 verification missed 1]). **H**
3. **Live:** sliding-window Ultra captions per track; echo cancellation on speakers; dictation during a meeting silences only the meeting's mic track ([03 verification 12]).
4. **Notes during the meeting (16 GB+):** incremental prefill of the confirmed transcript into the tier model's KV cache (512-token steps, `.utility`), so notes are ready about 8 s after stop on the M4 Max (21 to 51 s estimated on base chips) and "Catch me up" answers in under a second. 8 GB: notes after the call only ([gap-whole-stack-budget-min-hardware §0 item 8]). **M**
5. **After stop:** batch Ultra per track, offline community-1 diarization on Them, word-to-speaker alignment, then the summary (JSON-schema constrained): TL;DR, decisions (at most about 5, each with a quote), action items with owner (nullable) and verbatim `due_phrase` resolved in Swift against the meeting date, citations to transcript spans ([gap-local-llm-agent-summary-eval §6 item 5]). **H**
6. **Index:** FTS5 immediately; embeddings after the summary, on AC or idle; entity aliases proposed to the review inbox.

### 2.4 Hardware placement and memory

| Work | Unit | Process | Memory (measured) |
|---|---|---|---|
| ASR (Ultra), v2 fallback, CTC spotter, VAD, diarizer, AEC | ANE + CPU | `HaloSpeech.xpc` | process 135 to 202 MB; ANE ledger 578 MB (Ultra), released about 11 s after last use |
| Cleanup s1-mini Q4_K_M | CPU, `min(4, P-cores)` threads (8 on chips with 8+ P-cores) | `HaloSpeech.xpc` | 0.55 to 0.7 GB (0.23 GB with `--no-repack`) |
| Agent, summaries, rewrites, embeddings | GPU (MLX) | `HaloLLM.xpc` (first to be shed) | 4B: 4.4 to 6.7 GB peak; 9B: 9.4 GB; 35B-A3B: 23.6 GB at 30k |
| UI, DB caches | CPU | `Halo.app` | about 0.3 GB |

Whole speech and dictation stack: 1.05 to 1.2 GB idle, 1.65 to 2.1 GB during a two-track meeting with dictation ([gap-whole-stack-budget-min-hardware §2 to §3]). Shedding order under memory pressure: MLX cache, embedder, caption previews, `HaloLLM.xpc`, then s1-mini to rules. Ultra and audio capture are never shed. **H**

### 2.5 LLM tiers in detail

| Tier (`hw.memsize`) | Cleanup | Notes | Agent | Rewrite (Command Mode) | Embeddings | Halo needs |
|---|---|---|---|---|---|---|
| 8 GB "Essentials" | s1-mini, ctx 1024, 250 ms deadline then rules | Qwen3.5-4B after the call when about 4 GB is free; draft notes | off by default; on demand outside meetings | off (or Apple FM as a labelled experiment) | FTS5 only during meetings; EmbeddingGemma 2 on charger and idle | 1.05 to 2.1 GB |
| 16 GB | s1-mini | Qwen3.5-4B, incremental prefill | Qwen3.5-4B (83 % S2, needs provenance guard) | Qwen3.5-4B, preview mandatory (6.2 % major) | EmbeddingGemma 2 on demand | 6.8 to 7.7 GB in a meeting |
| 32 GB | s1-mini | Qwen3.5-9B (precision 1.00, recall 0.85) | Qwen3.5-9B; Gemma 4 26B-A4B after toolchain upgrade as an option | Qwen3.5-9B (1/81 major, 0/16 injections) | same | 10 to 12.5 GB |
| 48 GB+ | s1-mini, 8 threads | Qwen3.6-35B-A3B (recall 0.90, precision 0.95 to 1.00) | Qwen3.6-35B-A3B (93 %, 1.2 s turns); Qwen3.8-27B opt-in (100 %, slow prefill) | Qwen3.6-35B-A3B provisional, must pass the rewrite harness first | resident | about 26.5 GB |

Sources: [gap-whole-stack-budget-min-hardware §1], [gap-local-llm-agent-summary-eval §4], [gap-command-mode-and-transforms §8]. Size every meeting prompt for at least 40k tokens (about 17k to 19k tokens per meeting hour). Send an explicit thinking preference on every call (Qwen3.5+ thinks by default) ([gap-hf-model-swap-qualification §8 item 3]).

### 2.6 Agent and safety rules (v1)

- Built-in tools first: `search_memory`, notes, meetings, action items, people, `halo__find_tools`, `halo__search_result`, `halo__read_result`. Tool results capped at about 1.5k prompt tokens.
- Write and send tools (T2+) require approval; the approval card shows full arguments and provenance. After any tainting result (web fetch, remote server, open-world tool, third-party text), every external-effect call asks even under "always allow", and reads of unnamed local paths ask. Parallel calls are gated one by one ([gap-mcp-host-real-world §10 items 14 to 18]).
- Neutralize the tokenizer's added-token strings in all untrusted text before templating; detect "claimed actions" with no tool call; never let the LLM compute dates.
- Prompt-level guards are not a control (4B followed 3 of 6 delivered injections with or without them); the gate is the control ([gap-mcp-host-real-world §0 item 7]). **H**
- OAuth for remote servers: pre-registered, then CIMD (Halo-hosted metadata URL), then DCR; personal tokens for GitHub, Slack, Asana, Box, HubSpot; tokens in the data protection keychain ([gap-mcp-host-real-world §10 items 19 to 21]).
- Configuration file: `mcp.json` with `mcpServers` (Claude Desktop format), import from Claude Desktop and VS Code; secrets as `${keychain:NAME}` ([06 §A4]).

### 2.7 Persistence layout (planned)

```
~/Library/Group Containers/<group id>/
  HaloData.noindex/            0700, Spotlight-excluded by name
    halo.db (+ -wal, -shm)     SQLCipher 4.20, raw key, HMAC_SHA256, FTS5 secure-delete
    recovery.bin               data and audio keys wrapped by the user's recovery key
    mcp.json                   secrets only as ${keychain:NAME}
    Audio/                     Class A, excluded from backup; AES-256-GCM 1 s frames, one key per recording
    Staging/                   Class A, excluded from backup; in-flight capture
    Exports.tmp/               excluded from backup; cleared at launch
  Models/                      excluded from backup; <repo>@<revision>/, SHA-256 verified at download and load
```

Startup: `umask(077)`, resolve the container (fail closed, never fall back to Application Support), load the key, open the pool, verify `PRAGMA cipher_version` and that the header is not `SQLite format 3`, re-assert exclusions and protection classes, run retention, warn once if FileVault is off ([gap-local-data-protection §9.3]). Dictation history default retention 30 days; meeting audio retention is an owner decision (30 days proposed). **H** for mechanism.

Interim before a Team ID exists (owner decision, see section 11): development builds may use an explicitly dev-only data root with SQLCipher and a login-keychain key, never shipped, migrated on first launch of a signed build. This is the lead's recommendation, not a measured result. **M**

### 2.8 Hotkeys, insertion and context (macOS integration)

**Default bindings** (all rebindable; collisions checked at bind time):

| Action | Default | Notes |
|---|---|---|
| Push-to-talk | hold Fn (or Ctrl+Opt on keyboards without Fn) | minimum hold 300 ms; another key within 300 ms cancels (Fn+arrow) |
| Hands-free lock | double-tap Fn within 500 ms | any press ends; ■ and × in the bar |
| Toggle | Fn+Space (optional binding) | tap to start, tap to stop |
| Cancel | Esc while capturing or processing | consumed only in those phases |
| Pause / resume | Option-Space (`DESIGN.md`) | verify against system and input-source chords in the hotkey spike |
| Paste last / copy last | Ctrl+Cmd+V / Ctrl+Cmd+C | Wispr parity |
| Command Mode | hold Fn+Ctrl; Ctrl added during an Fn hold upgrades the session | v1 should |
| Transforms | Ctrl+Opt+1 (Polish), Ctrl+Opt+2 (Prompt Engineer) | not Opt+digit (types ¡ and ™) |
| Record meeting | Option-Cmd-R | global, configurable |
| Hide while presenting | user-chosen chord | picked in the hotkey spike |

**Insertion fallback order** (per dictation, decided and logged at insertion time):

1. Target = frontmost pid and bundle id; focused element from the app element (never system-wide `AXFocusedApplication`, which fails under Choose Apps). For Chromium and Electron, a plain `AXRole` read enables accessibility in 12 to 28 ms; never set `AXManualAccessibility` on the hot path (2 s debounce).
2. Refuse if the focused element's subrole is `AXSecureTextField` (Secure Event Input only changes the HUD copy).
3. Scope: `full` (26.x, 27.0 to 27.2, 27.3 full grant), `chosenAppsOnly` (27.3, per-target trust check), `notGranted` (clipboard plus HUD "press ⌘V").
4. Native AppKit with AX write allowed: write, read back the character-count delta within 50 ms, never retry a write.
5. Everything else: lazy promise pasteboard item with the nspasteboard.org markers; keycode for "v" resolved with `UCKeyTranslate` including Cmd on the current layout (47 on Dvorak, 8 on Turkish F); post Cmd+V with `CGEventPostToPid` from a background queue after physical modifiers are released.
6. Verify by AX read-back up to 150 ms (tail match for terminals). Strike states: verified, unverified (Monaco in Chromium, Word, Google Docs), failed.
7. Restore the clipboard only if `changeCount` is unchanged and read-back succeeded or 1 s has passed; skip snapshot and restore when pasteboard privacy enforcement is detected.
8. Typing fallback only if paste is impossible; never in terminals; never with an IME composition active.
9. Recovery: text in History and on the clipboard, paste-last available.

Sources: [gap-text-insertion-app-conformance §8], [gap-macos-27-3-permission-model §12.2, §12.7]. **H** on 26.1; 27.3 unmeasured.

**Context:** one AX read per dictation at key-down, only when trusted for that target and enabled: focused element role, selected text, text before the caret, window title, browser URL from the web area. No background observers, no keystroke tap on other apps, no Screen Recording, no OCR in v1 ([gap-dictation-personalization-context §0 item 8]). **M**

### 2.9 UI and information architecture

- Main window: `NavigationSplitView` (sidebar, content, detail, inspector), first launch 1050 x 680 pt, minimum 720 x 480 (tokens exist).
- Menu bar item: template mark, capture dot while capturing (never gold); menu: start or stop dictation, record meeting, show bar, open Halo, active models "On this Mac", settings.
- Settings scene panes: General, Dictation, Meetings, Models, Privacy, Advanced (`DESIGN.md` Settings).
- Detailed IA and view modes are in section 5.

### 2.10 Project and module layout (current and planned)

```
App/                      Halo app target: lifecycle, menus, windows, status item       [exists]
Services/HaloSpeech/      XPC service: FluidAudio engine, ANE scheduler, cleanup engine  [stub exists]
Services/HaloLLM/         XPC service: MLX ModelManager, generation, embeddings          [stub exists]
Services/HaloLink/        launchd agent broker for the CLI and MCP shim                  [planned, v1 should]
Tools/halo/               CLI + MCP shim (embedded under Contents/Helpers)               [planned, v1 should]
Packages/HaloCore/        pure Swift: logging, XPC contracts, shared models               [exists]
Packages/HaloUI/          tokens, type, fonts, views, bar and notch renderers             [exists]
Packages/HaloML/          only package with ML dependencies (MLX, FluidAudio, llama.cpp)  [exists, stubs]
Packages/HaloPlatform/    hotkeys, audio capture, insertion, permissions, AX context      [planned]
Packages/HaloData/        GRDB + SQLCipher store, migrations, FTS, vectors, retention     [planned]
Packages/HaloAgent/       agent loop, tool registry, MCP host, router, policy             [planned]
```

Rules: only `HaloLLM.xpc` links MLX; only `HaloSpeech.xpc` links FluidAudio and the cleanup llama.cpp build; the app links neither; only `Halo.app` opens `halo.db` and holds the key ([gap-runtime-process-topology §7], [gap-local-data-protection §10]).

### 2.11 Toolchain path

| Item | Now (Xcode 26.0.1, Swift 6.2, macOS 26.1) | After upgrade (macOS 26.6+ or 27.x, Xcode 27.2 27B52, Swift 6.4) |
|---|---|---|
| mlx-swift / mlx-swift-lm | 0.31.4 / 3.31.4 (dense Qwen3.5, 3.6, 3.8, Gemma 4 dense) | 0.33.x / 3.33.0: Gemma 4 MoE, `MLXGuidedGeneration`, strict validator, prefill cancellation |
| FluidAudio traits | Xcode ignores package traits: Diarizer and NeMo ITN compiled out | traits honored (declare in a local manifest and assert at startup) |
| swift-log (via MCP SDK) | pin below 1.17.0 | 1.17+ allowed |
| `swift test` with MLX | not used | works on Swift 6.4 |

Sources: [gap-swift-stack-parity-integration §0, §12], [08 §0]. The upgrade needs an admin password, a restart and about 40 GB free disk; it is an owner action.

---

## 3. Conflicts between reports, and how they were resolved

| Conflict | Resolution | Basis |
|---|---|---|
| ASR runtime: Core ML/ANE (04, 09) vs MLX/GPU parity (04 verification) | ANE, because of GPU isolation, not speed | [gap-local-llm-agent-summary-eval §5] |
| ASR fallback: v3 (09) vs v2 (real-audio gap) | Ultra default; v2 English fallback loaded (about 30 MB until used); then Apple SpeechTranscriber; never v3 | [gap-real-audio-meeting-quality §F 1] |
| Live captions: Nemotron (04) vs Unified streaming (09) vs sliding-window Ultra | sliding-window Ultra, 11 s chunks; replaced by the post-meeting batch transcript | [gap-real-audio-meeting-quality §0 item 5] |
| Long dictation: batch on release (04) vs FluidAudio loses accuracy above 15 s (09 verification) | batch only up to about 15 s; sliding window above; release flat at 55 to 135 ms up to 20 min | [gap-long-hands-free-dictation-pipeline §9] |
| Cleanup model: tiny fine-tune (02) vs Qwen3.5-0.8B on base chips (05) vs generic 3B to 4B (11) vs Apple FM (11) | s1-mini on CPU; Qwen3.5-0.8B and 2B refuted (0/14 and 5/14 corrections); Apple FM 12 % major changes | [gap-cleanup-model-hot-path §9] |
| Cleanup process: in-app (cleanup gap) vs `HaloLLM.xpc` (topology) | `HaloSpeech.xpc`, CPU-only build; `HaloLLM.xpc` is shed first | [gap-whole-stack-budget-min-hardware §8], [gap-swift-stack-parity-integration §0 item 11] |
| Process isolation: in-process (10, 11) vs XPC (02) vs helper (07) | app + two XPC services, no helper | [gap-runtime-process-topology §8] |
| Activation policy: `.accessory`/LSUIElement (07) vs `.regular` | `.regular`; the non-activating panel joined full-screen Spaces in 8 of 8 window-server tests (visual spike pending) | [gap-runtime-process-topology §2] |
| Bar window level: `.screenSaver` (07, topology) vs `.statusBar` (`DESIGN.md`) | `DESIGN.md` `.statusBar` with `[.canJoinAllSpaces, .fullScreenAuxiliary]`; the visual spike must confirm full-screen behavior at that level, else raise | `DESIGN.md`; [gap-runtime-process-topology §2] |
| Hotkey tap: active (02) vs listen-only (07) | listen-only plus Input Monitoring (works under 27.3 Choose Apps) | [gap-macos-27-3-permission-model §0 item 5] |
| Insertion order: AX first (07) vs paste first | paste first except allowlisted native AppKit; AX write is a silent no-op in all web contexts | [gap-text-insertion-app-conformance §10] |
| Secure Input guard (07, 27.3 gap) | refuse by `AXSecureTextField` subrole instead | [gap-text-insertion-app-conformance §7.3] |
| Lazy promise as delivery receipt (02) | diagnostic only; only the first read is reported | [gap-text-insertion-app-conformance §0 item 5] |
| Auto-learn by AX observer after paste (01, 02) vs 27.3 rules | learn from Halo's own UI, one same-field read at the next dictation, and a "Teach Halo" shortcut | [gap-dictation-personalization-context §9] |
| Dictionary to cleanup LLM (real-audio gap) | not for s1-mini (raised major changes in every format); deterministic snap pass instead | [gap-dictation-personalization-context §9] |
| Meeting length in tokens: 24k for 2 h (05) | 33k to 37k for 2 h; size for 40k | [gap-local-llm-agent-summary-eval §5] |
| "At most 8 tools" for accuracy (06) | router kept for cost and cache stability; accuracy held at 201 tools for 9B | [gap-mcp-host-real-world §11] |
| XGrammar structural tags on tool spans (06) | off by default; JSON-schema constraint on for whole-object outputs only | [gap-local-llm-agent-summary-eval §6 items 3 to 4] |
| MCP SDK: 0.12.1 (06) vs `rel/1.0.0` | `rel/1.0.0` pinned by revision; 0.12.1 fallback | [gap-mcp-host-real-world §11] |
| Seatbelt optional (06) vs default (data protection) | Seatbelt plus responsibility disclaim by default (children otherwise inherit Accessibility, Input Monitoring, Microphone, Full Disk Access) | [gap-mcp-host-real-world §0 item 3] |
| MCP server: later (06) vs day one (02) | v1 should: read-only, off by default, no dictations | [gap-halo-exposed-surfaces-auth §12] |
| Graph store: graph database vs SQLite | SQLite (Kuzu archived, mem0 v2 dropped graph stores) | [06 §0 item 7] |
| Graph as default context (06) | hybrid retrieval default; fact graph experimental | [gap-context-graph-value-eval §10] |
| System SQLite with FTS5 (06) vs SQLCipher | SQLCipher (system SQLite `PRAGMA key` silently writes plaintext) | [gap-local-data-protection §0 item 4] |
| Model storage: HF cache (05) vs `Models/<repo>@<rev>` (08) | 08's layout inside the group container; shared HF cache opt-in and hash-checked | [gap-local-data-protection §10] |
| Project format: JSON `.xcproj` (08) vs XcodeGen | XcodeGen 2.49.0 (implemented and working on Xcode 26.0.1) | scaffold D2 |
| llama.cpp: release XCFramework (05) vs source build | source build; release XCFramework lacks dot-product kernels (6x to 10x slower) | [gap-swift-stack-parity-integration §0 item 5] |
| Minimum OS: 26.0 vs 26.2 vs 27 | deploy 26.0; LLM features recommend 26.2+; build with Xcode 27.2 when available | [gap-whole-stack-budget-min-hardware §8] |
| Cleanup threads "every chip has 4 P-cores" | `min(4, hw.perflevel0.physicalcpu)`; MacBook Neo has 2 | [gap-whole-stack-budget-min-hardware §8] |
| Styles: P0 or P1 | P1 (v1 should); dictionary with auto-learn and context casing are P0 | [gap-dictation-personalization-context §9] |

---

## 4. Wispr Flow parity checklist (complete)

Source inventory: [01] (verified 2026-11-30) and [02 §4.3]. "Halo v1" column: **must**, **should**, **later**, **out**. "Halo stance" names where Halo intentionally differs.

### 4.1 Activation and hotkeys

| Wispr behavior | Halo v1 | Halo stance |
|---|---|---|
| Hold Fn push-to-talk; Ctrl+Opt on Macs without Fn | must | same; 300 ms minimum hold |
| Hands-free Fn+Space; double-tap within 0.5 s | must | same, plus a toggle mode setting |
| Esc cancels; rebindable; cancel notice with Undo (retry and paste) | must | Esc via temporary Carbon hotkey (spike); cancelled audio kept for retry |
| Paste last transcript Ctrl+Cmd+V; copy last Ctrl+Cmd+C | must | same |
| Up to 4 bindings per action, modifier required, reserved OS combos rejected, conflict warnings | must | same validation |
| Mouse buttons (middle, 4 to 10) for push-to-talk or toggle | should | via the listen-only tap |
| Rebindable "Enter" action | later | |
| Secure Keyboard Entry blocks shortcuts; Fn-only still works | must | name the app holding Secure Input when detectable |
| Stuck-key recovery; tap re-enable on timeout | must | reconcile against `flagsState`; re-enable on `kCGEventTapDisabledByTimeout` |
| Back-to-back dictations queue | must | new press during processing queues; new press during a rewrite cancels it |
| 20-minute session cap (warn at 19) | must | 60-minute cap, paused time excluded, pause over 30 min ends and saves |
| Triple-tap to start Notetaker | should | |

### 4.2 Floating bar

| Wispr behavior | Halo v1 | Halo stance |
|---|---|---|
| Resting, recording, processing states; errors one at a time | must | 14 states (section 6) |
| Live level meter | must | gold ribbon meter (no waveform bars) |
| Stop and cancel in hands-free; none in push-to-talk | must | same, plus **Pause/Resume** (no mainstream competitor has it) |
| Draggable to bottom, left, right edges; remembers; follows the cursor's display | must | same |
| Hide for 1 hour; "show at all times" off | must | Hide 1 h, until next launch, while presenting |
| Hover: language picker, mic switcher, Transforms wand, Scratchpad button | should | mic and language in v1; wand with Command Mode |
| Meeting pill with live panel; click opens the note | must | meeting state: dot, timer, Pause, Stop, Open note |
| Excluded from screen capture while recording a meeting | must | `sharingType = .none` plus Hide while presenting; never promised |
| Shown at the macOS login window | out | |
| Notch variant | should | `add-notch-island` (primary on notched Macs) |

### 4.3 Insertion

| Wispr behavior | Halo v1 | Halo stance |
|---|---|---|
| Clipboard plus synthetic paste, restore old clipboard after the app reads it | must | lazy promise, restore after read-back or 1 s; skip restore under pasteboard privacy |
| Concealed and transient pasteboard markers | must | same |
| Chunked plain-text paste into Claude Code and Codex CLIs | must | terminals: paste only, never type, never Return |
| Failed paste: copy button, Paste last fallback; no field: Scratchpad | must | "Couldn't type here. Copied instead." and "No text field. Saved to Dictations." |
| Crash recovery of audio; Insert on mic disconnect | must | encrypted 1 s journal; recovered dictations go to History, never auto-inserted |
| Offline: save audio for retry | n/a | Halo never needs a network |

### 4.4 Cleanup and formatting

| Wispr behavior | Halo v1 | Halo stance |
|---|---|---|
| Auto Cleanup None / Light (default) / Medium | must | Off / Clean (s1-mini, default) / Rewrite (opt-in Qwen tier) |
| Undo AI edit (raw vs cleaned) in History; Cmd+Z after paste | must | raw transcript always kept; "Undo AI edit" |
| Backtracking ("actually", "scratch that") removes the abandoned attempt | must | s1-mini 14/14; cross-sentence cue linking for long sessions |
| Filler removal | must | rule pre-pass plus s1-mini; language-aware filler lists |
| Spoken punctuation, new line, new paragraph | must | rule pre-pass |
| Automatic lists | must | s1-mini `[Structure: lists]` |
| URLs, emails, file names kept exactly | must | rule assembly plus guard |
| No automatic em dashes | must | same |
| Context-aware casing and spacing from the AX caret context | must | deterministic casing pass (43/43 on the prototype set) |
| Trailing period by style | should | with Styles |
| French spacing | must | language-aware rules |
| Raw text for coding agents and terminals | must | rules only for terminals, code editors, AI coding tools |
| Insights "words corrected" | later | fineness line in History ("96 % your words") is must per `DESIGN.md` |

### 4.5 Personalization

| Wispr behavior | Halo v1 | Halo stance |
|---|---|---|
| Dictionary: manual words, starred, import up to 1,000 | must | same; feeds CTC boosting and snap |
| Corrections (wrong to right) | must | aliases with source and count |
| Auto-learn from edits after paste | must | from Halo's own UI, one same-field read at the next dictation, "Teach Halo"; no background observer |
| ASR uses dictionary terms | must | CTC boosting `cbw 1, minSimilarity 0.6`, every replacement visible and undoable |
| Snippets (static) | must | trigger phrases |
| Snippet variables (date, clipboard, selection) | should | Wispr lacks them |
| Rich-text snippets | later | |
| Styles per app category (Formal, Casual, Very casual, Excited) | should | mapped to s1-mini control lines; Excited later |
| Team dictionary and snippets | out | no accounts |

### 4.6 Command Mode and Transforms

| Wispr behavior | Halo v1 | Halo stance |
|---|---|---|
| Command Mode (Fn+Ctrl): edit selection or draft at cursor | should | 16 GB+; diff preview with Apply/Discard by default (Wispr applies first) |
| Questions open Perplexity | should | EDIT/ASK router; ASK answered by the local agent, never the web without approval |
| Transforms: Polish, Prompt Engineer, 8 custom prompts, diff view | should | unlimited custom transforms; Ctrl+Opt+digit defaults |
| 3,000-word transform limit | n/a | limited by context and memory |

### 4.7 Context awareness and developer features

| Wispr behavior | Halo v1 | Halo stance |
|---|---|---|
| Reads app, domain, window title, on-screen text, conversation participants | must (narrowed) | one AX read per dictation; nothing leaves the Mac; "what Halo saw" visible |
| Optional screenshots for names | out | no Screen Recording |
| Exclusions: password fields, banking apps, Halo's own windows | must | secure subrole refusal plus a default exclusion list |
| Variable recognition in IDEs (needs screen-reader mode) | later | names from the AX read where available |
| File tagging in Cursor and Windsurf chat | later | |

### 4.8 Languages

| Wispr behavior | Halo v1 | Halo stance |
|---|---|---|
| 100+ languages, auto-detect for 23, full formatting in 33 | must (narrowed) | English full; de, fr, es, pt, it, nl full; 19 more beta; explicit language setting |
| Language picker on the bar | must | |
| Japanese, Chinese | should | beta via Apple SpeechTranscriber |
| Translation via Command Mode | should | through the rewrite model; Canary translation later |
| Hinglish, Arabic, Hindi | later | v1.1 with Qwen3-ASR |

### 4.9 History, sounds, microphone, media

| Wispr behavior | Halo v1 | Halo stance |
|---|---|---|
| History grouped by date, search, copy, retry, play audio (14 days), extract WAV, delete | must | encrypted; retention 30 days default; audio retention setting |
| Keyboard navigation of history | must | |
| Local data: store, auto-delete 24 h, never store | must | same three options |
| Start, stop, paste, lock, error sounds | must | Touchstone sound set (quiet); off switch |
| Mic picker: auto, built-in, specific; ranking; level meter as mic test | must | prefer built-in when output is Bluetooth; virtual devices hidden by default |
| Mic warnings (muted, no sound, disconnected) | must | bar states |
| Mute or pause media while dictating | should | ducking setting |
| Insights (WPM, streaks, heatmap), Your Voice profile, leaderboard | later / out | leaderboards out |

### 4.10 Privacy, onboarding, notes

| Wispr behavior | Halo v1 | Halo stance |
|---|---|---|
| Cloud transcription, model training opt-out, cloud storage | out | everything local; no account; no telemetry |
| Onboarding: permissions, mic test, shortcut test, language, practice | must | three OS-regime flows, "hold Fn and say hello" live test, practice field |
| Scratchpad (floating notepad, tabs, versions) | should | Halo notes window; dictation with no field goes to Dictations |
| HIPAA BAA, SOC 2, admin controls | out | local-first reduces the surface |

### 4.11 Notetaker (meetings)

| Wispr behavior | Halo v1 | Halo stance |
|---|---|---|
| Records system audio plus mic, no bot | must | two separate tracks |
| Live transcript | must | sliding-window captions per track |
| Summary: TL;DR, Next Steps by owner, Decisions | must | with citations to transcript and hallmarks |
| Ask across meetings, Memory | must | local agent with hybrid retrieval |
| Markdown "skills" | should | templates and recipes |
| Gmail draft and send | later | via user MCP tools with approval |
| MCP server exposing meetings | should | read-only, off by default, no dictations |
| Live transcript translation | later | |
| Sleep ends recording | must (better) | power assertion keeps recording |
| 3 h meeting cap | n/a | no cap; limited by disk |

### 4.12 Teams and enterprise

All out of scope for v1 (accounts, SSO, admin portal, shared dictionaries, leaderboards).

---

## 5. Meetings and notes: feature set, information architecture, view modes

### 5.1 Feature set by tier

**v1 must (from [03 §5] P0, adjusted by gap reports):**
1. Bot-free dual-track capture (mic plus Core Audio process tap), host-clock aligned, device-change resilient, crash-recoverable, encrypted.
2. Permissions with status checks and silent-tap detection (idle tap delivers no buffers; denied tap delivers zeros; check `kAudioProcessPropertyIsRunningOutput`).
3. Live transcript with Me/Them channels and a final post-meeting batch pass.
4. Meeting note with **Notes / Summary / Transcript** tabs; rich-text memo; transcript editing; rename speakers with "Apply to all"; click a word to play audio.
5. AI enhancement through templates (Auto plus built-ins plus custom), explicit regenerate, summary version history.
6. Structured action items (owner, due phrase resolved to a date in Swift, status, source span), checkable; decisions with quotes.
7. Local full-text search with timestamped excerpts (FTS5).
8. EventKit calendar: Coming up, pre-created notes, attendees, Join and record.
9. Meeting detection and notification; auto-stop on mic release, calendar end, 15 min silence, sleep; Resume; never auto-record by default.
10. Floating bar meeting mode; global record hotkey.
11. Export Markdown (front matter), PDF, copy; "delete audio, keep text"; retention policy.
12. Independent ASR and LLM selection, always visible ("On this Mac").
13. Echo cancellation on speakers.
14. Offline community-1 diarization of the Them track; naming from the calendar roster.
15. Ask scoped to a meeting, a folder, a person or everything, with clickable citations.

**v1 should ([03 §5] P1):** in-meeting AI ("Catch me up", suggested questions, action items so far; 16 GB+), folders and tags and smart folders, People and Companies pages, saved prompts ("Recipes") via `/`, agent edits as reviewable diffs with Undo, shared custom vocabulary with dictation, import audio, video, SRT, VTT, local MCP server, dictation during a meeting.

**Later ([03 §5] P2 and P3):** pre-meeting briefs from local history, editable personal "agent brief", opt-in voiceprints (BIPA caution), shared-screen snapshots, local automations and webhooks, consent tooling with AX post to meeting chat, meeting insights (talk-time), meeting chat capture via AX, iPhone companion.

**Out:** a bot that joins calls, uploading audio, accounts, continuous capture, team sharing links.

### 5.2 Window structure

```
+------------------+---------------------------+------------------------------------------+-----------------+
| SIDEBAR          | CONTENT (collection)      | DETAIL (item)                            | INSPECTOR (opt) |
| search  ⌘K       | [Timeline|List|Cal|Board| | [Notes | Summary | Transcript]  [Split]  | [Ask | Info]    |
| + New note ⌘N    |  Graph]                   |                                          |                 |
| ● Record ⌥⌘R     |  Upcoming / now / Today   |  header: title, date, duration, people,  |  Ask scoped to  |
| Home       ⌘1    |  ...                      |  folder, tags, record controls, export   |  this item      |
| Meetings   ⌘2    |                           |                                          |  Info: people,  |
| Notes      ⌘3    |                           |                                          |  folder, tags,  |
| Dictations ⌘4    |                           |                                          |  related,       |
| Action items ⌘5  |                           |                                          |  entities,      |
| People     ⌘6    |                           |                                          |  audio and      |
| Ask        ⌘7    |                           |                                          |  retention      |
| Graph      ⌘8    |                           |                                          |                 |
| Folders / Tags   |                           |                                          |                 |
| Templates & Recipes / Models (On this Mac) / Settings                                                    |
+------------------+---------------------------+------------------------------------------+-----------------+
```

Sidebar sections ([03 §6.2], `DESIGN.md` Sidebar): **Home** (Coming up, now divider, recent items, open action items, daily card), **Meetings** (smart filters Upcoming, Recorded, Needs review, With action items), **Notes**, **Dictations** (system-wide history, retry, promote to note), **Action items**, **People** (Companies toggle), **Ask** (agent threads, recipes, MCP tools in use), **Graph** (Strata explorer; v1 should), then **Folders** and **Tags**. Footer: Templates and Recipes, Models, Settings.

### 5.3 Content view modes (toolbar picker; View menu; ⌥⌘1 to ⌥⌘5; last mode remembered per section)

| Mode | Best for | Applies to |
|---|---|---|
| **Timeline** (default) | what's next, what just happened; day buckets, "now" line (gold-ink only while recording) | Home, Meetings, Notes, Dictations |
| **List / Table** | sorting, bulk actions; multi-select into Ask, export, move, tag | all collections |
| **Calendar** | week or month grid of EventKit events and captured meetings | Home, Meetings |
| **Board** | triage by status (Open, Waiting, Done), owner or due date | Action items |
| **Graph** | neighborhood of people, projects, decisions (Strata; no gold on canvas) | People, Graph, a single entity (v1 should) |

### 5.4 Detail column

- Header: editable title (Archivo 28), date, duration, attendee chips, folder and tags, Record / Pause / Stop / Resume, Export, template picker.
- Tabs: **Notes** (the user's), **Summary** (machine-written in New York, citation anchors in gold-ink Martian Mono, one hallmark per AI block: "on this Mac · model · latency · time"), **Transcript** (stenographic record: timestamp and speaker gutters, Me in ink, Them in ink-2, virtualized, "Jump to live").
- **Split mode** (default while recording): notes left, live transcript right, in-meeting chips at the bottom.
- Chat bar (⌘J) scoped to the item; pending agent edits as a diff banner.
- Focus mode hides sidebar and inspector.

### 5.5 Keyboard map

| Action | Shortcut |
|---|---|
| Command palette | ⌘K |
| Ask for current scope | ⌘J |
| Global search / find in note | ⌘⇧F / ⌘F |
| New note / new meeting note | ⌘N / ⌘⇧N |
| Start or stop meeting recording (global) | ⌥⌘R |
| Pause or resume recording (in app) | ⌥⌘P |
| Toggle sidebar / inspector | ⌃⌘S / ⌥⌘I |
| Sidebar sections | ⌘1 to ⌘8 |
| View modes | ⌥⌘1 to ⌥⌘5 |
| Detail tabs | ⌃1 / ⌃2 / ⌃3 |
| Regenerate summary / template picker | ⌘⇧⏎ / `/` in the notes editor |
| Bookmark a moment while recording | ⌘B |
| List navigation, open, Quick Look | ↑↓ (J/K optional), ⏎, Space |

### 5.6 Data model (maps onto `HaloData`)

`Meeting` (calendar link, platform, times, status) → `Recording` (per-track encrypted files, key id, retention) → `TranscriptSegment` (channel, speaker id, start, end, words, confidence). `Note`, `Summary` (versioned; template id; model id and revision; citations to segment spans). `ActionItem` (text, owner → Person nullable, due phrase, resolved due date, status, source span). `Decision` (text, quote span). `Person`, `Organization` (from attendees and the entity index; aliases; optional voiceprint later). `Folder` (nested), `Tag`, `Template`, `Recipe`, `ChatThread` (scope), `Proposal` (diff, status), `Dictation` (app, bundle id, raw text, cleaned text, replacement log, audio key, insertion result), `DictionaryEntry` (canonical, kind, aliases, starred, source), `Snippet`, `Chunk` (FTS5 row plus 256-d and 768-d vectors with embedding model id), `Entity`, `EntityAlias`, `ReviewItem`, experimental `Fact` (bi-temporal), `ModelCapabilityRecord`, `McpServer` policy rows, `AuditEvent` ([03 §6.7], [06 §B5], [gap-dictation-personalization-context §8.4]).

---

## 6. Floating bar specification

The visual and state specification lives in `DESIGN.md` ("Floating dictation bar"); this section fixes behavior and mode logic around it. On notched Macs the notch island (`add-notch-island`) renders the same state machine and becomes the primary surface; the bar is the fallback ("Show Halo in: Automatic / Notch / Floating bar").

### 6.1 Panel

`NSPanel`, borderless, non-activating, never key, level `.statusBar`, `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]`, clicks outside its controls pass through, pre-created at launch so showing it is an order-in (no window creation on the hotkey path), Core Animation for the meter (CALayer mask driven by a `CADisplayLink` that stops whenever the bar is hidden or the input is silent; capped at 60 Hz in Low Power Mode) ([`DESIGN.md`], [10 §2.5], [13 §5]). Every bar action has a global shortcut because the bar never takes focus. Open item: the week-one visual spike confirms the panel appears over another app's full-screen Space at `.statusBar` ([gap-runtime-process-topology §2.4]).

### 6.2 Modes

| Mode | Start | Stop | Insert | VAD | Notes |
|---|---|---|---|---|---|
| **Push-to-talk** | hold Fn ≥ 300 ms | release | at release, into the focus at release (re-activate the recorded element if needed) | none | shorter taps discarded; another key within 300 ms cancels |
| **Toggle** | tap the toggle binding (or tap Fn when mode = toggle) | tap again or ■ | at stop | none | focus-change rule below |
| **Hands-free lock** | double-tap Fn within 500 ms (or upgrade a hold) | any press of the dictation key or ■ | at stop | none | same as toggle; Wispr's "hands-free lock" sound |
| **Always-on** | VAD onset (0.5 s pre-roll from the ring buffer) | 3 s of silence closes the segment | **never into other apps**; segments go to a Halo note | Silero as gate (FSMN-VAD evaluated) | drop segments under 1 s, filler-only or wrong-language; the orange mic indicator stays on (honest) |

Focus-change rule for toggle and hands-free: if the frontmost app or focused element changed since start, do not paste; show "Insert into <original app>" (default), "Insert here", "Copy". Everything lands in History before any insertion ([gap-long-hands-free-dictation-pipeline §0 item 7]).

### 6.3 State machine

```
idle ──hotkey──▶ warming? ──▶ listening(ptt | toggle | handsFree | alwaysOn)
listening ──pause──▶ paused ──resume──▶ listening (same ASR session, joined)
listening/paused ──Esc──▶ idle (audio kept for retry)
listening ──release/stop──▶ processing (bar shows "Writing" only if > 150 ms)
processing ──▶ inserted | couldn'tTypeHere | noFocusedField | transcriptionFailed
any ──▶ micUnavailable | accessibilityMissing (notices, one at a time)
meeting start ──▶ meetingRecording ──pause──▶ meetingPaused ──stop──▶ idle
any ──hide──▶ hidden (1 h | until next launch | while presenting); hotkeys still work
```

The fourteen visual states and their sizes are the `DESIGN.md` table (Idle, Warming up, Listening push-to-talk, Listening toggle/hands-free/always-on, Paused, Processing, Inserted, Couldn't type here, No focused field, Error transcription failed, Microphone unavailable, Accessibility permission missing, Meeting recording, Hidden). Width never changes while the user speaks.

### 6.4 Pause

- Pause **stops the audio unit** (orange indicator off, AirPods leave HFP) and keeps the ASR session, cleanup queue and journal open; resume joins the same `SlidingWindowAsrManager` session with no inserted silence (identical text to never pausing; separate sessions added 2 to 14 spurious sentence breaks per talk) ([gap-long-hands-free-dictation-pipeline §5]). **H**
- While paused, show the unconfirmed tail as preview text; a "scratch that" after resume still reaches the sentence before the pause.
- Journal a pause marker; paused time does not count toward the 60-minute cap; a pause longer than 30 min ends the session and saves it to History without inserting.
- In push-to-talk, Pause appears on hover only; releasing the key while paused ends the session.

### 6.5 Hide

"Hide for 1 hour", "Hide until next launch", "Hide while presenting" (on by default). Hidden means no panel; hotkeys still work; the menu bar item shows the capture dot. A live meeting brings the bar back after a 1 h or launch hide but not while presenting. Screen-capture exclusion is requested with `sharingType = .none` and never promised ([`DESIGN.md`] citing Apple DTS forum 792152).

### 6.6 Accessibility and energy

VoiceOver announcements on every state change; verb labels ("Pause dictation"); distinct glyph and label per state; Reduce Motion variants; nothing animates at rest; meter CPU at or below the CALayer baseline (about 1 to 2 % at 120 Hz; a SwiftUI `TimelineView` + `Canvas` meter measured about 10 %) ([`DESIGN.md`], [10 §2.5]).

---

## 7. Performance budgets

Targets are for an M4-class Mac on AC unless stated; "measured" cites the evidence. Every committed performance number must state chip, RAM, macOS build, power state and load ([gap-whole-stack-budget-min-hardware §10]).

| Budget | Target | Measured evidence | Source |
|---|---|---|---|
| Hotkey to bar visible | ≤ 1 frame (8.3 ms at 120 Hz) | pre-created panel ordering in | [10 §1] |
| Hotkey to audio captured | ≤ 100 ms (no first syllable lost) | prepared engine about 80 ms (Handy); pre-roll opt-in only | [02 verification 5] |
| End of speech to final ASR text, ≤ 15 s utterance | p50 ≤ 70 ms up to 3 s and ≤ 85 ms up to 6.5 s; p95 ≤ 160 ms up to 15 s (M4 Max; after idle the per-token decode adds about 4 ms per audio second; p50 above 6.5 s not yet measured); p95 ≤ 300 ms on base chips until measured | 40 to 44 ms hot; about 64 ms (3 s) after 30 s idle with key-down prewarm; 79 ms p50, 82 ms p95 (6.3 s, n = 20, 12 s idle, key-down prewarm plus 2 s re-warm, add-speech-service D13); 68 ms p50, 139 ms p95 (2.8 s, n = 20, same conditions) | [09], [gap-runtime-process-topology §0 items 9, 11], add-speech-service design.md D13 |
| Cleanup (s1-mini CPU), ≤ 25 words | p50 ≤ 150 ms, p95 ≤ 250 ms; per-chip deadline then rules | 85 ms (8 threads) to 132 ms (4 threads) p50; 143 to 213 ms p95 | [gap-cleanup-model-hot-path §0 item 4] |
| Paste to text visible | ≤ 50 ms p50 | read-back median 45 ms incl. keystroke pacing | [gap-text-insertion-app-conformance §0 item 3] |
| **End of speech to text inserted (headline)** | **p50 ≤ 300 ms, p95 ≤ 500 ms** on M4 Max and Pro; **p50 ≤ 700 ms** on M1 | about 125 to 240 ms before insertion | [gap-cleanup-model-hot-path §8.3], [gap-long-hands-free-dictation-pipeline §8.1] |
| Long dictation release (stop to text), up to 20 min | ≤ 0.5 s M4 Max, ≤ 1 s M1 | 0.3 to 0.45 s M4 Max (sliding window + incremental cleanup) | [gap-long-hands-free-dictation-pipeline §8] |
| Strike read-back verification | ≤ 150 ms | p95 56 ms, worst 120 ms | [gap-text-insertion-app-conformance §10] |
| Cold launch to window | < 400 ms cold, < 250 ms warm | 210 to 240 ms (framework floor) | [10 §2.2] |
| Idle CPU, bar hidden | about 0 % (no timers or display links) | | [10 §1] |
| UI process memory excluding models | < 60 MB | 16 to 26 MB framework floor | [10 §1] |
| Whole stack memory, dictation ready / in meeting (no LLM) | ≤ 1.2 GB / ≤ 2.1 GB | 1.05 to 1.2 / 1.65 to 2.1 GB | [gap-whole-stack-budget-min-hardware §0] |
| Meeting notes after stop | ≤ 10 s M4 Max (16 GB+ incremental prefill); ≤ 60 s M1 | about 8 s M4 Max | [gap-whole-stack-budget-min-hardware §0 item 8] |
| Meeting post-pass ASR | ≤ 3 s per 10 min of audio | 1.4 to 1.5 s per 10 min | [09] |
| Command Mode first preview text | ≤ 300 ms after the instruction's ASR | TTFT 57 to 211 ms idle | [gap-command-mode-and-transforms §8] |
| 25-word rewrite / 100-word rewrite | ≤ 600 ms p50 / ≤ 1.5 s p50 idle, ≤ 2 s p95 with summarizer yielding | 288 to 482 ms / 0.83 to 1.43 s | [gap-command-mode-and-transforms §0 item 6] |
| Agent turn median | < 6 s | 1.2 s (35B-A3B), 1.3 s (4B) | [gap-local-llm-agent-summary-eval §0] |
| Retrieval p95 (50k chunks) | ≤ 20 ms cold-cache overhead | SQLCipher +7 to 13 % with a 256 MB cache | [gap-local-data-protection §0 item 6] |
| Model qualification gate per role | ≤ 1 min on Pro/Max; background with progress elsewhere | about 40 s all roles for 4B with prefix caching (estimate) | [gap-hf-model-swap-qualification §4.4] |
| Bar meter CPU | ≤ 2 % at 120 Hz | CALayer baseline 1 to 2 % | [10 §2.5] |
| Transcript scrolling | 120 fps, no hitch over 1 frame at 5 MB | measured for TextKit 2 | [10 §2.3] |
| Meeting energy | ≤ 5 % of a MacBook Air battery per 2 h meeting plus summary | 0.8 to 1.3 Wh M4 Max (modelled ANE and GPU) | [gap-whole-stack-budget-min-hardware §0 item 6] |

---

## 8. Privacy model

1. **Local by construction.** ASR, cleanup, LLM, embeddings, retrieval and storage run on the Mac. No account, no telemetry, no crash upload; diagnostics are an explicit "Export diagnostics" bundle ([08 §0 item 11]).
2. **Network is explicit.** The only network traffic: model downloads from Hugging Face (pinned revisions, checksums), Sparkle update checks (owner decision whether default on), and MCP servers or remote OAuth tools the user adds. An **Offline** switch blocks all of them. Any tool with network access shows the "leaves this Mac: <host>" cartouche and asks before running (`DESIGN.md` Agent chat).
3. **Encrypted at rest, readable only by Halo.** SQLCipher database and per-recording AES-GCM audio in an app group container (SIP-protected on macOS 15+; other teams' apps denied by default on macOS 27), key in the data protection keychain, recovery key for migration. No plaintext Markdown mirrors; Markdown export is an explicit action ([gap-local-data-protection §9]). No competitor in the local-first set encrypts its database ([gap-local-data-protection §0 item 11]).
4. **Real deletion.** Delete removes rows, FTS entries and keys; audio is crypto-shredded; the privacy page states that hourly APFS local snapshots may hold encrypted copies for up to 24 hours. Never promise "secure erase".
5. **Minimal context reads.** One AX read per dictation, only with per-target trust, never persisted (only accepted alias pairs and the replacement log are kept); no background AX observers; no keystroke tap on other apps; no Screen Recording; no screenshots.
6. **Spotlight and side channels closed.** `.noindex` data directory; Core Spotlight donation opt-in and titles only; no secrets in process environments; MCP children get a clean environment, only fds 0 to 2, responsibility disclaim and a Seatbelt profile that denies Halo's data, keychains and `~/.ssh` ([gap-mcp-host-real-world §10 item 5]).
7. **Meetings and consent.** Never auto-record; the bar always says "Recording"; consent copy and per-jurisdiction caution (BIPA and all-party-consent states) ([03 verification 11]). Voiceprints are opt-in and later.
8. **External read surfaces off by default.** If enabled: read-only MCP server through a signed shim and a launchd broker, consent keyed to the stdio I/O peer, client tiers, dictations excluded, transcripts behind their own scope, every call audited; the consent sheet states that content shared with a cloud assistant leaves the Mac ([gap-halo-exposed-surfaces-auth §11]).
9. **Ingestion policy.** Halo-native notes and meetings are indexed; dictations into other apps are stored (encrypted, 30 days) but not ingested into memory unless the app is allowlisted or the user promotes them ([gap-local-data-protection §9.5]).

---

## 9. Risks

| # | Risk | Impact | Mitigation | Confidence |
|---|---|---|---|---|
| R1 | No Apple Developer Program membership yet | blocks Developer ID, notarization, app group protection, data protection keychain, stable TCC for shipped builds, loading embedded frameworks under the Hardened Runtime, OAuth associated domains | owner decision first; sequence changes that need it late; interim dev-only data root; Debug builds use a self-signed identity (add-dev-signing) | H |
| R2 | Dev Mac cannot run Xcode 27.2 (needs macOS 26.6+) | FluidAudio Diarizer and ITN compiled out; no Gemma 4 MoE, guided generation or strict validator; swift-log pin | upgrade before `add-meeting-capture`; keep 26.0.1-compatible pins until then | H |
| R3 | macOS 27.3 permission model is beta and unmeasured on hardware (Choose Apps, indicator, pasteboard privacy, entitlement not published) | onboarding or insertion breaks for new installs | scope-aware design, run the 27.3 test matrix on a beta or RC VM, apply for the assistive-technology entitlement when it opens | M |
| R4 | Core ML recompile (11 to 25 s) after storage-pressure purges or OS updates; ANE releases idle models after about 11 s | first dictation after an event is slow | keep `HaloSpeech.xpc` resident, re-warm in a child process, key-down prewarm, fall back to SpeechTranscriber during recompiles | H |
| R5 | Base chips (M1 to M3, MacBook Neo 2 P-cores) unmeasured | latency budgets may miss | per-chip cleanup deadline then rules; measure on an M1 8 GB before release | L |
| R6 | FluidAudio weekly API churn, outdated README | upgrades break | exact pins, wrapper protocol, startup self-checks for traits | H |
| R7 | llama.cpp release XCFramework is 6x to 10x slower on CPU | cleanup misses budget | custom build from a pinned b-tag with CPU variants, CI latency guard | H |
| R8 | SQLCipher link-order trap writes plaintext silently | privacy failure | CI `nm -m` binding check, runtime header check, no target links `sqlite3` | H |
| R9 | Local LLM semantic errors: invented emails and ids, wrong dates, claimed actions, low graph fact precision | wrong side effects, bad memory | provenance guard, host-filled arguments, Swift date resolution, approval cards, graph facts experimental | H |
| R10 | Prompt injection through tool results and transcripts | exfiltration via MCP tools | taint gate, ask after taint, control-token neutralization, Seatbelt, disclaim | H |
| R11 | Private API `responsibility_spawnattrs_setdisclaim` | may break; App Store hostile (Halo is not on the App Store) | runtime check, fall back to Seatbelt plus "Run with Halo's permissions" off | M |
| R12 | Echo on speakers; VPIO unknown | Me track polluted | AEC3 or LocalVQE spike on real MacBook recordings; keep raw mic for reprocessing | M |
| R13 | Licenses: CC-BY attribution (Parakeet Ultra, v2, community-1), s1-mini naming clause, NVIDIA Open Model License (avoid Unified/Nemotron), LFM revenue cap (avoid LFM), LS-EEND weights unconfirmed, Apple `apple-amlr` research license (avoid FastVLM) | legal exposure | third-party notices in About and the DMG, license field in capability records, block non-commercial models by default | H |
| R14 | Consent law (BIPA, all-party-consent states) | legal exposure for users | never auto-record, explicit "Recording" state, consent copy, voiceprints later | M |
| R15 | Memory pressure: no library sheds memory on its own; 8 GB Macs | swap, kernel panics (llama.cpp PR #32801 report) | admission check against free plus inactive pages, shedding ladder, `Memory.cacheLimit` | H |
| R16 | Screen-share exclusion not guaranteed (`sharingType = .none` not honored by ScreenCaptureKit on 15.4+) | bar visible in shares | Hide while presenting, never promise | H |
| R17 | Multilingual silent failure: Ultra emits confident gibberish outside its 25 languages | wrong text inserted | explicit language setting, route ja/zh to SpeechTranscriber, hide unsupported languages | H |
| R18 | Context graph value unproven | wasted LLM time | hybrid retrieval default, graph behind a flag, re-run eval before enabling | H |
| R19 | Docs guard: once a root `CLAUDE.md` exists, `make docs-check` fails until every package has its own `CLAUDE.md` | CI red on the docs PR | the docs change adds `Packages/HaloCore/CLAUDE.md`, `Packages/HaloUI/CLAUDE.md`, `Packages/HaloML/CLAUDE.md` | H |
| R20 | No LICENSE in a public repository | code is all rights reserved by default; contributors unclear | owner decision | H |
| R21 | Research measured on one loaded machine | absolute numbers drift | regression harnesses in-repo, quiet-machine re-runs before external claims | H |
| R22 | Disk pressure on the dev Mac (857 of 926 GB used) | benchmarks become cold compiles; OS upgrade blocked | one shared HF cache, clear research scratch data, free about 40 GB before the upgrade | M |

---

## 10. Ordered OpenSpec changes for v1

Each change is one `feature/<name>` branch off `develop`, with proposal, specs, design and tasks under `openspec/changes/<name>/`, README.md and CLAUDE.md updates in its tasks, independent review before merge, and archive after merge. "Gate" marks an owner action the change needs. Changes without a dependency edge between them still run one at a time because the repo has one working tree.

| # | Change | Scope | Depends on | Gate |
|---|---|---|---|---|
| 0 | `add-app-scaffold` | (in progress) project, packages, XPC stubs, tooling, CI | none | human checks in its tasks section 13 |
| 1 | `add-project-docs` | commit `docs/research/`, root README.md and CLAUDE.md from this synthesis, `Packages/*/CLAUDE.md`, make the docs guard fail on missing files | 0 | none |
| 2 | `add-dev-signing` | stable development signing identity, Debug bundle id `io.github.camkeith.halo.dev`, Debug-only library-validation exception if still needed, TCC grants survive rebuilds | 0 | none: self-signed local identity (lead decision 2026-12-02, add-dev-signing design.md D1) |
| 2a | `fix-main-window-chrome` | owner-reported fix (2026-12-02), amends the add-app-scaffold main window: the detail ground runs under the floating sidebar and the toolbar with no band or divider (the detail view owns its scroll view); Debug-only whole-window snapshot command (`-HaloSnapshotWindows`, `make snapshots`) reused by every later UI change | 0, 2 | none |
| 3 | `upgrade-toolchain-xcode-27` | Xcode 27.2, mlx-swift 0.33.x, mlx-swift-lm 3.33.0, FluidAudio traits in a local manifest with startup assertions, swift-log unpinned, canary promotion | 0 | macOS 26.6+ or 27.x on the dev Mac |
| 4 | `add-model-store` | model registry, `Models/<repo>@<revision>/`, resumable downloads (`swift-huggingface`), SHA-256 at download and load, readiness state in `ResourceCoordinator`, onboarding download of Ultra and s1-mini | 0 | none |
| 5 | `add-speech-service` | FluidAudio engine in `HaloSpeech.xpc`: Ultra resident, v2 fallback, key-down prewarm, ANE scheduler with dictation priority, batch and sliding-window ASR, PCM over XPC, SpeechTranscriber fallback, explicit language setting, latency signposts | 4 | none |
| 6 | `add-permissions-onboarding` | three OS-regime flows, mic, Input Monitoring, Accessibility or SAPO with live scope detection, health checks and Diagnostics panel, first-run model download and "hold Fn and say hello"; local Try it test with measured latency (in-window Fn or Control and Option, no Input Monitoring needed); microphone proof with a Bluetooth notice; meeting audio moved to row 16 | 2, 5 | none |
| 7 | `add-dictation` | `HaloPlatform`: listen-only hotkeys, mode state machine (push-to-talk, toggle, hands-free lock), prepared audio capture, pause semantics, scope-aware insertion engine, paste-last and copy-last, insertion conformance harness, persisted dictation language setting (default en; the per-session language contract exists from add-speech-service); system-wide try-it step (hold Fn in another app, text inserted) after onboarding's Try it; the mic picker added to onboarding's Microphone step; the persisted language setting stays here | 5, 6 | none |
| 8 | `add-floating-bar` | the `DESIGN.md` bar: 14 states, ribbon meter, Pause, Hide (three kinds), drag to edges, display follow, VoiceOver, Reduce Motion, sounds, full-screen Space spike; the onboarding plate's ribbon draw-on (DESIGN.md Motion), then re-run the onboarding snapshots | 7 | none |
| 9 | `add-local-store` | `HaloData`: GRDB fork plus SQLCipher, keys, recovery key, group container (or interim dev root), schema v1, FTS5 secure-delete, encrypted audio frames, retention and crypto-shredding, CI binding checks | 0 | Team ID for the shipping layout |
| 10 | `add-dictation-history` | Dictations section, raw vs cleaned, Undo AI edit, audio replay and retry, crash journal and recovery, fineness line, retention settings | 8, 9 | none |
| 11 | `add-dictation-cleanup` | rule pre-pass, custom llama.cpp CPU build, s1-mini profile pinned by commit and SHA-256, guard and fallback, per-app bypass, casing and spacing pass, six European language rule sets, cleanup 83-case harness | 5, 7, 10 | none |
| 12 | `add-personalization` | dictionary, aliases, snippets (variables should), CTC boosting `cbw 1`, snap pass, screen names from the single AX read, auto-learn A/B/D, visible undoable replacements | 11 | none |
| 13 | `add-llm-service` | `HaloLLM.xpc` `ModelManager`, mlx-swift-lm and HF bridges, tier detection, admission control, shedding ladder, cache limits, priority scheduler (interactive preempts background at 512-token boundaries), default tier models | 4 | 3 preferred (3.31.4 works for dense Qwen) |
| 14 | `add-model-browser` | HF search (`filter=mlx`), the qualification gate stages A to D, capability records, cleanup profiles, per-role badges, external OpenAI-compatible engine (should) | 11, 13 | none |
| 15 | `add-library-views` | main window IA: sidebar sections, Timeline, List, Calendar, Board, notes editor, Notes section, FTS search, ⌘K palette, folders and tags (should) | 9 | none |
| 16 | `add-meeting-capture` | process tap plus mic, two tracks, device changes, power assertion, detection and notification, consent, EventKit calendar, bar meeting mode, live captions, echo handling, post-meeting batch pass, offline diarization; Meeting audio permission step at first meeting use | 5, 8, 9 | 3 (Diarizer trait) |
| 17 | `add-meeting-notes` | incremental prefill, templates, summary with decisions and action items, Swift date resolution, citations, versions, Notes/Summary/Transcript tabs, split mode, export Markdown and PDF, Action items Board | 13, 15, 16 | none |
| 18 | `add-context-retrieval` | embeddings (EmbeddingGemma 2, Qwen3-Embedding fallback), chunking, hybrid retrieval with RRF and recency, Accelerate vector search, entity and alias index, review inbox, People pages, graph QA harness; fact graph behind a flag | 13, 17 | 3 if EmbeddingGemma 2 needs mlx-swift-lm 3.33 |
| 19 | `add-agent` | `HaloAgent`: agent loop, built-in tools, strict and 2020-12 validation, provenance guard, approvals, taint gate, Ask view with scopes and citations, S2 replay tests | 18 | none |
| 20 | `add-mcp-host` | swift-sdk `rel/1.0.0` host, PATH resolution, managed installs, disclaimed and Seatbelt-wrapped spawning, child ledger, router, `mcp.json` import, OAuth (CIMD, DCR, tokens), Offline switch | 19 | Team ID for associated-domain OAuth callback (loopback fallback works without) |
| 21 | `add-command-mode` | Fn+Ctrl command chord, EDIT/ASK router, Transforms with Ctrl+Opt+digit, streaming diff preview, guard, revert record, rewrite harness | 7, 13 | none |
| 22 | `add-notch-island` | (proposed) notch surface for the same state machine | 8 | none |
| 23 | `add-external-surfaces` | `HaloLink` broker, `halo` CLI and MCP shim, I/O-peer consent, client tiers, read-only tools, App Intents actions, opt-in Spotlight titles | 17, 18 | Team ID (code-signing requirements) |
| 24 | `add-release-pipeline` | Developer ID, provisioning profile with app group and keychain groups, notarization, DMG, Sparkle appcast, third-party notices, peer code-signing requirements on XPC, LICENSE file | 9, 2 | Apple Developer Program, LICENSE choice |
| 25 | `add-gpu-test-workflow` | nightly self-hosted M4 Max job: model, GPU and latency regression harnesses; never on `pull_request` | 13 | self-hosted runner registration |

Also planned but small, slot anywhere after 0: `add-design-contrast-check` (token contrast test, `DESIGN.md` vs `tokens.json` comparison).

Release: after 25 and QA, cut `release/0.1.0` from `develop` to `main`.

---

## 11. Owner decisions (defaults adopted so work can continue; override any of them)

| Decision | Default adopted | Why |
|---|---|---|
| Apple Developer Program enrollment | assumed yes before change 9 ships its final layout | required by data protection, signing and distribution |
| macOS and Xcode upgrade on the dev Mac | upgrade to macOS 27.2.1 (or 26.6+) and Xcode 27.2 before change 16 | also gives a macOS 27 test target |
| LICENSE | none chosen; all rights reserved until the owner decides | owner's IP |
| Recovery key | ThisDeviceOnly key plus a user-held recovery key; losing both loses the library | strongest local protection |
| Meeting audio retention | 30 days, text kept | balance of retry ability and exposure |
| Dictation history retention | 30 days | [gap-local-data-protection §9.5] |
| Private disclaim API for MCP children | use it, with runtime check and fallback | only measured way to stop TCC inheritance |
| v1 language promise | English, plus de, fr, es, pt, it, nl; others beta | measured |
| Sparkle update checks | on, with a setting to turn off | security updates matter; disclosed in Privacy |
| Pre-roll ring buffer | off by default (keeps the mic indicator on) | privacy |
| Claude Design "Design System" artifact publish | pending owner approval | earlier publish attempt was blocked |

---

## 12. Research index

| Report | What it covers | Status in this synthesis |
|---|---|---|
| [01-wispr-flow.md](01-wispr-flow.md) | Wispr Flow feature inventory, pricing, latency claims, complaints, parity tiers | basis of section 4; verified |
| [02-dictation-competitors.md](02-dictation-competitors.md) | Superwhisper, VoiceInk, Handy, Hex, FluidVoice and others; implementation techniques | insertion and hotkey details superseded by the insertion and 27.3 gap reports |
| [03-meeting-notes.md](03-meeting-notes.md) | Granola, anarlog and local meeting capture; feature tiers; IA | basis of section 5 |
| [04-asr-models.md](04-asr-models.md) | Whisper baseline, fastest open ASR, Apple Silicon runtimes, VAD, diarization, licenses | runtime rationale corrected by its verification and the eval gap |
| [05-local-llm-hf.md](05-local-llm-hf.md) | mlx-swift-lm, HF integration, tool calling, KV cache, default models | cleanup defaults and 24k meeting estimate superseded |
| [06-agent-graph.md](06-agent-graph.md) | MCP client, agent runtime, safety, graph schema, ingestion, retrieval | graph default and tool cap superseded by gap reports |
| [07-macos-integration.md](07-macos-integration.md) | TCC, hotkeys, insertion, context, audio capture, meeting audio, HUD, Liquid Glass | AX-first order and LSUIElement superseded |
| [08-build-ship.md](08-build-ship.md) | toolchain, project format, layout, testing, CI, signing, notarization, Sparkle, docs guard | project format superseded by XcodeGen in the scaffold |
| [09-benchmark.md](09-benchmark.md) | hands-on ASR benchmark on the M4 Max (latency, WER, GPU contention, memory) | v3 fallback superseded by the real-audio gap |
| [10-architecture-language.md](10-architecture-language.md) | native Swift vs Rust vs Tauri; snappiness budgets | basis of D1 and section 7 |
| [11-inference-engines.md](11-inference-engines.md) | MLX, llama.cpp, mistral.rs, vLLM, VLMs, in-process vs sidecar | Apple FM and generic cleanup defaults superseded |
| [12-rust-asr-audio.md](12-rust-asr-audio.md) | Rust ASR and audio stacks vs Swift/Core ML; ANE cold start | supports no Rust in v1 |
| [13-notch-island.md](13-notch-island.md) | notch animation research, brand translation, concept bake-off | basis of `add-notch-island` |
| [gap-macos-27-3-permission-model.md](gap-macos-27-3-permission-model.md) | 26 vs 27.0 to 27.2 vs 27.3 permission regimes, scope detection, indicator | D16 to D18 |
| [gap-cleanup-model-hot-path.md](gap-cleanup-model-hot-path.md) | cleanup model fidelity and latency under contention | D8 |
| [gap-local-llm-agent-summary-eval.md](gap-local-llm-agent-summary-eval.md) | agent, notes and graph extraction quality per model and tier | D10, section 2.5 |
| [gap-runtime-process-topology.md](gap-runtime-process-topology.md) | process layout, TCC attribution, Core ML caches, idle penalty | D2 |
| [gap-real-audio-meeting-quality.md](gap-real-audio-meeting-quality.md) | real spontaneous speech, long-form meetings, diarization, echo | D3 to D7 |
| [gap-local-data-protection.md](gap-local-data-protection.md) | threat model, SQLCipher, keys, audio deletion, side channels | D15, section 8 |
| [gap-hf-model-swap-qualification.md](gap-hf-model-swap-qualification.md) | per-role qualification gate with Swift in the loop | D11 |
| [gap-mcp-host-real-world.md](gap-mcp-host-real-world.md) | real MCP servers, TCC inheritance, schemas, routing, injection, OAuth | D13 |
| [gap-whole-stack-budget-min-hardware.md](gap-whole-stack-budget-min-hardware.md) | memory census, tiers, energy, base chips, incremental summaries | D10, D24, section 7 |
| [gap-swift-stack-parity-integration.md](gap-swift-stack-parity-integration.md) | full dependency graph build, SQLCipher, metallib, llama.cpp, signing | section 2.11, R7, R8 |
| [gap-context-graph-value-eval.md](gap-context-graph-value-eval.md) | does the graph beat hybrid retrieval | D14 |
| [gap-dictation-personalization-context.md](gap-dictation-personalization-context.md) | dictionary, snap, screen names, casing, Styles, auto-learn | section 2.2, 4.5 |
| [gap-text-insertion-app-conformance.md](gap-text-insertion-app-conformance.md) | insertion and AX read across real apps | D17 |
| [gap-long-hands-free-dictation-pipeline.md](gap-long-hands-free-dictation-pipeline.md) | long dictation ASR, incremental cleanup, pause, journaling, always-on | sections 2.2, 6 |
| [gap-command-mode-and-transforms.md](gap-command-mode-and-transforms.md) | spoken edits and saved rewrites on a selection | change 21 |
| [gap-multilingual-v1-scope.md](gap-multilingual-v1-scope.md) | non-English quality and the launch language set | D25 |
| [gap-halo-exposed-surfaces-auth.md](gap-halo-exposed-surfaces-auth.md) | MCP server, CLI, App Intents, Spotlight; caller authentication | change 23, section 8 |
| `09-benchmark-results.json` | raw benchmark data for report 09 | reference |
