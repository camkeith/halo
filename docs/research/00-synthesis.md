# 00. Halo research synthesis: final architecture, parity, budgets and the v1 build plan

- **Author:** lead architect (synthesis of reports 01 to 14 and the 17 gap reports).
- **Date:** 2026-12-01. Every version and release date below comes from a report that checked it against a primary source between 2026-11-30 and 2026-12-01, unless marked otherwise. A spot check today could reach only `huggingface/swift-huggingface` (1.0.1, published 2026-11-18, matches report 05); the GitHub API timed out for the other repositories, so each OpenSpec change must re-check its own pins before it starts.
- **Amended 2026-12-02** by the second-brain research ([14-second-brain.md](14-second-brain.md)): notes, history, the temporal graph and its view, the writing agent, the review that revised them (2026-12-02) and the independent audit of 2026-12-03. Section numbers and decision ids are unchanged; new decisions are D26 to D31, new risks R23 to R51, new changes carry letter suffixes.
- **Amended 2026-12-04** by the always-on and timeline research ([15-always-on-timeline.md](15-always-on-timeline.md)): new decisions D32 and D33. Standing capture and time views are proposed changes 7a and 16a to 16c. Connected devices and local learning in that report remain future research.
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
6. **The brain graph ships in v1, built from edges that are correct by construction; LLM-extracted relations only propose.** With today's extractors a bi-temporal fact graph answered 73.8 % of questions against 71.3 % for plain hybrid retrieval (not significant), while gold facts reached 86.3 %. v1 therefore builds its graph from authored links and properties, attendance and a 12-month Calendar backfill (one node per recurring series), alias-index mentions, the summarizer's decisions and action items, and owner and agent edits, all bi-temporal with provenance. It shows them in a Metal graph view with a timeline filter and uses them in retrieval through time windows, state cards and graph tools on top of hybrid retrieval. Name-based, quote-first extraction of typed relations runs as display-only suggestions the owner can accept, by default only on Macs whose calibration predicts at most 5 minutes of background LLM per meeting hour and whose chip class has passed the cost gate (Max-class at release; measured 110 to 180 s on the M4 Max for 4B-class models at a provisional window and edge cap); it reaches retrieval only after the brain gates, in a later change ([gap-context-graph-value-eval §1, §10], [14 §5, §6]). **H** for the numbers, **M** for the design
7. **The hard engineering is input and output, not ASR.** Clipboard paste is the only insertion path that worked in every tested app; AX writes silently do nothing in every web context; macOS 27.3 splits Accessibility into "System & App Protection Override" with a "Choose Apps" scope that silently drops HID-posted events. Halo needs a scope-aware insertion engine, listen-only hotkeys and three onboarding flows ([gap-text-insertion-app-conformance §0], [gap-macos-27-3-permission-model §0]). **H**
8. **Local data must be encrypted, not just local.** Any same-user process can read `~/Library/Application Support`. Halo stores everything in SQLCipher databases under one key hierarchy (`halo.db`, plus the always-on settling file and the heard files) inside an app group container with a raw key in the data protection keychain, and crypto-shreds audio. That design needs an Apple Developer Team ID ([gap-local-data-protection §0]). **H**
9. **Two owner actions gate a large part of v1:** (a) an Apple Developer Program membership (Developer ID, notarization, app group protection, data protection keychain, stable TCC grants for shipped builds, loading embedded frameworks under the Hardened Runtime) and (b) a macOS 26.6+ (or 27.x) and Xcode 27.2 upgrade on the dev Mac (current MLX, FluidAudio traits for diarization, swift-log 1.17+). The build plan in section 10 orders work so that each gate blocks as little as possible ([gap-swift-stack-parity-integration §0], [08 §0]). **H**
10. **v1 scope:** Wispr Flow dictation parity (P0 items), a meetings and notes app with bot-free two-track capture, local summaries and action items, an Obsidian-class Markdown notes editor with links, backlinks, properties, daily notes, templates and full version history, a temporal knowledge graph with a timeline-filtered graph view, a local agent (Ask) that writes anything Halo owns autonomously with a journal and Undo, a taint gate that follows other people's words into everything derived from them, per-tool autonomy for effects that leave the Mac, dictation into the brain (Today note, Command Mode questions with citations), hybrid retrieval memory, an encrypted local library, a qualified model browser, English plus six European languages, and the Touchstone design language. The ordered plan is in section 10.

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
| D1 | Language and UI stack | Native Swift 6. AppKit lifecycle and window chrome; SwiftUI views hosted in AppKit; `NSPanel` for the bar; TextKit 2 `NSTextView` and `NSTableView` for long transcripts and big lists, and a TextKit 2 Markdown editor for notes (styled source mode and a Reading view; live preview once its own spike passes), with one shared text view whose Writing Tools, Look Up and rich-HTML paste are off by default; the graph canvas is one `CAMetalLayer`-backed `NSView`. No Rust, no web view in v1. | H | [10 §0, §8] measured 210 to 240 ms to window, 16 to 26 MB, 120 fps on 5 MB transcripts; [14 §7] Metal 4.9 ms of offscreen GPU time per frame at 50k nodes and 125k edges (no labels, no MSAA, no compositing) vs Core Graphics 41.5 ms at 1k nodes |
| D2 | Process topology | `Halo.app` + `HaloSpeech.xpc` + `HaloLLM.xpc`. App owns UI, hotkeys, insertion, audio capture, `ResourceCoordinator`. No login-item helper; launch at login via `SMAppService.mainApp`. A launchd agent (`HaloLink`) appears only for external read surfaces. | H | [gap-runtime-process-topology §1] TCC follows the responsible app; 0.095 ms XPC hop for 6 s of audio |
| D3 | Dictation ASR | FluidAudio (Apache-2.0, 0.18.5, 2026-11-29) running **Parakeet Ultra** int8 (moondream, CC-BY-4.0, HF 2026-09-22, 25 European languages) on the ANE. Batch on release for utterances up to about 15 s; `SlidingWindowAsrManager` (11 s chunks, 2 s context) for anything longer. Fallbacks: Parakeet TDT **v2** (English, CC-BY-4.0), then Apple `SpeechTranscriber`. **Never v3** as a fallback, **never ASR on the GPU**. | H | [09], [gap-real-audio-meeting-quality §F] Ultra 14.1 % WER and 0 truncations on real speech vs v3 19.7 % and 12 truncations; [gap-long-hands-free-dictation-pipeline §0] |
| D4 | Meeting ASR | Two tracks (mic = Me, process tap = Them). Live captions: sliding-window Ultra, 11 s chunks. Stored transcript: post-meeting batch Ultra per track with library defaults (15 s windows, 2 s overlap). Not Parakeet Unified or Nemotron streaming (worse on meetings, NVIDIA license). | H | [gap-real-audio-meeting-quality §0 item 5, §F 5 to 6] |
| D5 | VAD | FluidAudio Silero VAD used **only as a gate** (always-on onset, bleed detection, auto-stop silence); never to cut ASR segments (cost +0.42 to +1.3 WER points). Evaluate FSMN-VAD before always-on ships. | M | [gap-long-hands-free-dictation-pipeline §7], [gap-real-audio-meeting-quality §0] |
| D6 | Diarization | "Me vs Them" from separate tracks; FluidAudio offline pyannote community-1 on the Them track after the meeting (DER 20.8 % lenient on Them tracks, best tested). Live speaker labels optional and replaced afterwards. Requires the FluidAudio `Diarizer` trait, which Xcode 26.0.1 compiles out. | M | [gap-real-audio-meeting-quality §0 item 6], [gap-swift-stack-parity-integration §0 item 2] |
| D7 | Echo | Detect output route. Headphones: no AEC. Speakers: raw mic plus tap reference through WebRTC AEC3 (BSD-3) or LocalVQE (Apache-2.0, beta), chosen by a real-MacBook spike. Do not rely on Apple VPIO (ducks the call at least 8 dB, untested on other processes' audio). | M | [gap-real-audio-meeting-quality §0 item 7, §F 8] |
| D8 | Dictation cleanup | Deterministic rule pre-pass, then **s1-mini** (superwhisper, Qwen3-0.6B fine-tune, Apache-2.0 plus naming clause) Q4_K_M on a **custom llama.cpp CPU build** (`GGML_METAL=OFF`, CPU variants) in `HaloSpeech.xpc`, then an output guard with rule fallback. Pin HF commit `88f6b15896c73bbb13a3b596e0afe8ea0d5150b4` (GGUF repo `34add00a48a2e5d24e5a4ee5405a99620a3a240c`, SHA-256 `3b41ebe2502cbd03e811d5d16b022f5ab551eda58d62597d152f89535003c634`); there is no `v1` tag. Rules only for terminals, code editors, Low Power Mode and non-English. Opt-in "Rewrite" tier on the resident Qwen model only when the GPU is free. Apple Foundation Models is not a default. | H | [gap-cleanup-model-hot-path §0, §8], [gap-swift-stack-parity-integration §0 item 5] (release XCFramework 6x to 10x slower), [gap-dictation-personalization-context §0 item 10] |
| D9 | LLM runtime | MLX through `mlx-swift-lm` inside `HaloLLM.xpc`, one `ModelManager` actor, `Memory.cacheLimit` 256 MB to 1 GB, prefill step 512 on 16 GB, admission control against free plus inactive pages, interactive requests preempt background work at command-buffer boundaries. Background prefill steps and embedding sub-batches are sized closed-loop from their own measured time (tokens = clamp(80 ms / EWMA of ms per token, 16, 512) per job, halved after a step over 120 ms or a thermal rise, one `latency` signpost per step), seeded by a per-chip calibration that discards a warm-up pass, so in-flight work drains before the earliest push-to-talk release (300 ms hold); while dictation is active (`DictationGuard` in `ResourceCoordinator`, key-down until 1 s after verified insertion) `HaloLLM.xpc` submits no new GPU work except the dictation's own Command Mode request, and decode stops at the next token. Pins today: mlx-swift 0.31.4 + mlx-swift-lm 3.31.4 (last Swift 6.2 line; supports qwen3, qwen3_5, qwen3_5_moe, gemma4 dense). After the toolchain upgrade: mlx-swift 0.33.x + mlx-swift-lm 3.33.0 (Gemma 4 MoE, guided generation, strict validator). llama.cpp is shipped only for the cleanup profile in v1. | H | [05], [11 §0], [gap-local-llm-agent-summary-eval §0 items 11 to 12], [gap-command-mode-and-transforms §0 item 7]; [gap-cleanup-model-hot-path §0 item 3] CPU cleanup 1.0x to 1.3x under a concurrent GPU prefill, 2.4x outlier; [14 §9]: one-shot calibration drifted 1.6x (4B prefill 961 then 1,568 tok/s) in the bench |
| D10 | Default LLMs | 8 GB: none during calls; Qwen3.5-4B for notes after the call, never a 2B fallback. 16 GB: `mlx-community/Qwen3.5-4B-MLX-4bit` (3.03 GB). 32 GB: `mlx-community/Qwen3.5-9B-4bit` (5.95 GB). 48 GB+: `mlx-community/Qwen3.6-35B-A3B-4bit` (20.4 GB), with `mlx-community/Qwen3.8-27B-4bit` as an opt-in careful agent loaded only as an explicit swap for Thorough mode (the 35B-A3B is unloaded and reloaded after, under admission control; unavailable during meeting capture); layer D extraction uses the tier's resident model. One shared resident model per tier serves notes, agent and rewrites. All Apache-2.0. | M-H | [gap-local-llm-agent-summary-eval §4], [gap-whole-stack-budget-min-hardware §1], [14 §8] |
| D11 | HF model swapping | Hugging Face search through `swift-huggingface` with `filter=mlx` (the API ignores `library=`); pinned revision SHA; resumable download; SHA-256 check; then a background per-role qualification gate (stage A metadata, B static, C protocol smoke test, D role probes) writing a capability record keyed by repo, revision, engine version and prompt version. Cleanup swaps are "profiles" (model plus prompt contract). Local OpenAI-compatible servers are an opt-in "external engine" for agent, notes and graph only, loopback only, with a truncation canary; Halo cannot verify where the server runs the model (Ollama `-cloud` models are served on localhost:11434 and run on ollama.com), so the external engine counts as leaving this Mac: it is blocked by the Offline switch, never auto-selected for any role, refuses `-cloud` model ids, and its answers and tool rows carry the "leaves this Mac: unverified" cartouche. | M | [gap-hf-model-swap-qualification §4 to §6], [05 verification item 1], [14 §8, §10] |
| D12 | Embeddings | EmbeddingGemma 2 text path (Google, Apache-2.0, 2026-09-14; 768-d, MRL to 256-d, 8k context, task prefixes required) through `MLXEmbedders`; fallback `Qwen3-Embedding-0.6B` 4-bit. The tool router uses Qwen3-Embedding-0.6B. Store model id, revision, library version, dimension and prefix scheme with every vector. Vector search: 256-d float32 in RAM with Accelerate `cblas_sgemv`, rescore top 200 at 768-d; no ANN library, no sqlite-vec. | M | [05 §11.3], [06 verification M6, M7], [gap-context-graph-value-eval §8, §10 item 6] |
| D13 | Agent and MCP | Native chat-template tool calls parsed by mlx-swift-lm `ToolCallProcessor` with `.strict` validation plus a full JSON Schema 2020-12 validator; provenance guard on side-effecting calls; host fills config-bound arguments; dates resolved in Swift from verbatim phrases; step cap 8; router with Halo core tools plus the top 8 to 12 MCP tools. MCP client on `modelcontextprotocol/swift-sdk` `rel/1.0.0` pinned by revision (0.12.1 fallback); stdio servers spawned with `posix_spawn`, own process group, clean env, responsibility disclaim, Seatbelt profile, child ledger. MCP results are third-party (taint by server, never by annotations); MCP read tools default to Ask once per destination in this conversation; MCP side effects and every call to a networked MCP tool follow the per-tool autonomy below, and Halo decides "networked" from facts it can verify (remote transport, network allowed in the server's Seatbelt profile, a curated catalog entry), never from `readOnlyHint` or `openWorldHint`; only non-networked tools that a curated entry or the owner marks read-only may be Always allow. Built-in writes inside Halo run autonomously when owner-originated: the host verifies an `intent_ref` (a span of owner-typed or owner-dictated text in the thread or a span the owner marked "Mine", or an affirmation bound to a proposal shown in the previous reply, whose arguments execute exactly as displayed), journals each write with an inline diff, Undo and Undo turn, and sends deletes to Trash; every journaled write the owner UI can make has an agent tool except a listed security floor. Taint propagates to derived objects (D31). The host classes each write by its effect on the change set: additive writes always run; overwrite and destructive writes become a card when the turn's context holds tainted content and the owner did not name the target; a control or destination argument found only in tainted content makes the call a card, even under Always allow. Effects that leave the Mac or that Halo cannot fully undo (MCP side effects and networked MCP calls, sending, files outside Halo, Calendar and Contacts writes, writes into a Mirror folder, system settings) use per-tool autonomy: Ask, Ask once per destination in this conversation (default; an in-memory grant bound to one destination that expires after 60 idle minutes or a relaunch and is never inherited by branches or background turns), Always allow; when tainted content is in the model context they ask once even under Always allow, and a tainted turn never reaches a networked tool without a card. Remote servers behind the Offline switch. | M-H | [06 §0], [gap-mcp-host-real-world §10], [gap-local-llm-agent-summary-eval §6], [14 §8], owner addendum 2026-12-02 |
| D14 | Context graph and retrieval | v1: hybrid retrieval (FTS5 BM25 + EmbeddingGemma 2 vectors, RRF k = 60, recency prior) as the agent's default context, plus Swift query time parsing, time-window and As of filtering, state cards from accepted single-valued edges, and agent graph tools (`get_entity`, `graph_neighbors`, `timeline`, PPR over accepted authored, structured and owner edges only). One bi-temporal `edge` table with evidence spans holds layer A (authored links, link-valued properties, attendance, a 12-month Calendar backfill), B (alias-index mentions and co-occurrence; never a ranking boost), C (summarizer decisions and action items) and E (owner and agent edits), all on by default; deterministic entity resolution (the LLM never chooses ids) with a salience-gated review inbox. Layer D (name-based, quote-first LLM extraction of typed relations; about 0.7k transcript tokens per window with a cap of 10 edges as a provisional default, because window and cap were confounded in the bench; change 19b re-measures both) is display-only: dashed "suggested" edges with a quote and Accept (which makes them layer E), never in auto-context, ranking or the inbox. Layer D: never on 8 GB. On 16 GB and up, display-only suggestions run by default when (a) this Mac's calibration predicts at most 5 minutes of LLM per meeting hour and (b) its chip class has a passing G9 run. At release that is Max-class only, from the M4 Max G9 run in change 19b (repeated nightly by change 25); Pro-class Macs need their own run first. Everywhere else, the experimental switch shows this Mac's predicted cost. Layer D reaches retrieval only in a later change, when the brain harness shows +8 points with McNemar p < 0.05 (G8), strict claim precision of 0.80 or more (G7), duplicate rate under 5 %, over-merge under 1 % and inbox load of 3 or fewer per meeting hour; claims as keys, entity-scoped expansion and PPR in auto-context are re-evaluated by that future change, with no v1 flag. Every default-on retrieval addition, including search over text that exists only in retained earlier versions (FTS only), must be non-inferior to plain hybrid (at most 1 point down). | H (numbers), M (design) | [gap-context-graph-value-eval §1, §10]; [14 §5, §6]: one meeting per window gave lenient recall 0.87 to 0.91 and 110 to 180 s per meeting hour (4B-class, M4 Max); two meetings per window fell to 0.59 to 0.61, but every 4B-class window, single or paired, hit the 10-edge cap, so the window size is provisional |
| D15 | Persistence | SQLCipher 4.20.0 databases under one key hierarchy (BSD-3, 2026-10-27): `halo.db`, the always-on settling file `Staging/alwayson.db`, the current month's heard file `Heard/<yyyy-mm>.db` and the year-to-date `Heard/<yyyy>.db`, through a GRDB 7.12.1 fork and Zetetic's `SQLCipher.swift`, in `~/Library/Group Containers/<group>/HaloData.noindex/`. Raw 256-bit key in the data protection keychain (`AfterFirstUnlockThisDeviceOnly`) plus a user-held recovery key. HMAC_SHA256, 256 MB page cache, `secure_delete`, FTS5 `secure-delete`. Audio in AES-256-GCM 1 s frames with one key per recording, and for always-on one key per 1-minute epoch wrapped by `K_audio`, kept in the settling file until settle and then in per-month key files beside `Audio/` (`Audio/keys-<yyyy-mm>.db`, excluded from Time Machine), never in a heard text file (crypto-shredding to the minute for Forget and rolling retention), Class A file protection, excluded from Time Machine backup. Always-on rows younger than 75 minutes, with everything derived from them, live in `Staging/alwayson.db` (excluded from Time Machine) and settle idempotently by id after that. Heard files run `secure_delete = ON`. Settled heard text is backed up unless the owner turns off backing up always-on transcripts with Time Machine; deleted and expired heard text can remain in older backups until Time Machine deletes them. Voice centroids live in `Voices/voices.db`, excluded from backup. Attachments as per-file AES-256-GCM in `Attachments/` (Class A), backed up with the database because they are note content. Note bodies are Halo Markdown. Every user-editable object is written through one change journal (change sets with author, turn and a message template; content-addressed section versions with per-section first-written times and taint run lists; three-way-merge Undo; Trash for 30 days; a derived-data registry that every purge walks, and a purge overrides Undo pins), which implements note history, Undo, Undo turn, Redact and As of reads; git appears only as an explicit export, a bare repository with one packfile written by Halo's own object writer. CI checks symbol binding (`nm -m` shows SQLCipher) and the file header. Needs a Team ID. | H | [gap-local-data-protection §9], [gap-swift-stack-parity-integration §0 item 3], [14 §4, §10] |
| D16 | Hotkeys | Listen-only `CGEventTap` on a dedicated thread with Input Monitoring for Fn/Globe and modifier-only chords; `KeyboardShortcuts` 3.1.0 (MIT) for recorded combos; temporary Carbon hotkey for Esc while capturing (spike). Never a persistent active (`.defaultTap`) tap. Reconcile modifiers against `CGEventSource.flagsState`. | M-H | [gap-macos-27-3-permission-model §12.1], [07 §4], [01 verification item 9] |
| D17 | Text insertion | Scope-aware fallback order (section 2.8): refuse `AXSecureTextField`; AX write only for native AppKit with read-back; otherwise clipboard paste via a lazy pasteboard promise and layout-aware Cmd+V posted with `CGEventPostToPid`; verify by AX read-back within 150 ms; restore clipboard only after read-back or 1 s; typing fallback only when paste is impossible; never type or press Return in terminals. | H | [gap-text-insertion-app-conformance §8], [gap-macos-27-3-permission-model §12.2] |
| D18 | Permissions | Three onboarding flows chosen at run time: macOS 26.x ("Accessibility"), 27.0 to 27.2 ("Device Control and Data Access"), 27.3+ (Input Monitoring required; "System & App Protection Override" added by hand; scope detection with `kAXTrustedCheckOptionTargetBundleIdentifier` via `dlsym`). Every step skippable; clipboard-only mode always works. No Screen Recording. | H for 26 to 27.2, M for 27.3 (beta) | [gap-macos-27-3-permission-model §12.3] |
| D19 | Design language | Touchstone (`DESIGN.md`): cool mineral stone neutrals, gold only for "listening" and "provenance", hallmarks instead of sparkles, Archivo display, SF Pro UI, New York for machine-written text, Martian Mono for numbers. System Liquid Glass only where the system draws it. No glow, shimmer or pulse. Graph: the canvas has no gold; shapes carry type (adds a capsule for meetings, an outline capsule for calendar series, a page for notes, a checkbox square for action items and a pin for places); edges show type and validity on hover; suggested edges are dashed; only the owner node is hidden by default and "Hide hubs" is opt-in; Strata is the default layout with Web as an alternative; the timeline strip is a `sunken` docked control, not glass. | H (decided) | `DESIGN.md` |
| D20 | Project structure | XcodeGen `project.yml` plus local packages, `make` as the only entry point, Swift 6 strict concurrency, warnings as errors. Packages planned: `HaloPlatform`, `HaloData`, `HaloAgent`, `HaloNotes` (D26); FluidAudio traits declared in a local manifest Xcode reads. | H | scaffold `design.md` D2, D3; [gap-swift-stack-parity-integration §12 item 2] |
| D21 | Testing | Swift Testing for unit and integration; XCTest only for UI automation and performance metrics. Regression harnesses gate model and setting changes on paired differences: ASR (Earnings-22 names, AMI meetings, LibriSpeech), cleanup (83-case set), rewrites (81 cases), agent (S2 replay of 1,511 recorded outputs), insertion conformance (`insbench`), brain QA harness in the repo (`Evals/brain/`: synthetic corpus committed and run nightly; the owner's real corpus local only and never in CI; at least 150 paired questions; gates G0 to G6 and G9 in v1, G7 and G8 when layer D enters retrieval), agent-write harness A1 (exact end states, one end-state and one Undo case per write tool, multi-turn confirmations, Undo after owner edits, grants), a unit test that every journaled write the owner UI can make has an agent tool, injection suite A2 (laundering chains, overwrite and destructive writes, control and destination arguments, pastes, lookalike recipients, networked read-only tools, remote images and HTML paste), per-tier write-quality gate A4, citation audit, editor round trip, and dictation non-interference G0 (`make g0` from change 11: interleaved paired A/B, at least 200 pairs per condition, p50 within 1.05x of idle, p95 inside the headline budget, p99 background step at most 150 ms; per change on the M4 Max before merge for every change that adds background work, nightly from change 25; on a base chip before `release/0.1.0`). The ASR benchmark `make bench` in `Evals/asr-bench/` scores Halo's pipeline on the Open ASR Leaderboard's public English sets with its normalizer; `make bench-check` runs in CI. | H | [08 §5], [gap-real-audio-meeting-quality §F 9], [gap-swift-stack-parity-integration §12], [14 §11] |
| D22 | CI | GitHub-hosted `macos-26` runners for build, lint, unit tests (no models, no GPU); Xcode 27.2 canary; a later nightly self-hosted M4 Max job for GPU and model tests, never triggered by `pull_request`. Actions pinned by SHA. | H | [08 §6], scaffold `design.md` D13 |
| D23 | Signing and distribution | Developer ID, Hardened Runtime, notarization, signed and notarized DMG, Sparkle 2.10.1 (EdDSA) appcast on GitHub. Not sandboxed, not the Mac App Store. Developer ID provisioning profile for the app group and keychain entitlements. Debug builds signed with a stable development identity and a separate bundle id. Models downloaded on first run, never bundled. | H | [08 §0], [gap-local-data-protection §9.2], [gap-swift-stack-parity-integration §0 item 10] |
| D24 | Minimum OS and hardware | Deploy on macOS 26.0; recommend 26.2+ for LLM features (M5 neural accelerators); macOS 27 first-class, 27.3 the primary permission test target. Any Apple silicon Mac (M1+), 8 GB included; 16 GB recommended. | M-H | [gap-whole-stack-budget-min-hardware §1], [07 §0] |
| D25 | Languages | English: full. German, French, Spanish, Portuguese, Italian, Dutch: full ASR, language-aware rule cleanup (no LLM), casing pass. Other 19 Ultra languages: beta. Japanese and Mandarin: beta through Apple SpeechTranscriber (v1 should). Arabic and Hindi: v1.1 (Qwen3-ASR). Explicit language setting; no auto-detection (Ultra emits confident gibberish outside its languages). | M-H | [gap-multilingual-v1-scope] |
| D26 | Notes and vault | Notes are Halo Markdown (CommonMark, GFM, Obsidian links, embeds, block ids, tags, YAML properties) stored in SQLCipher and edited in a TextKit 2 editor (styled source mode and a Reading view in `add-notes-editor`; live preview in `add-notes-live-preview` once its spike passes, with nothing depending on it); parser `swift-markdown` plus a Halo inline pass in a new `HaloNotes` package. Import of Markdown notes (an Obsidian vault or any Markdown folder, including Apple Notes' Markdown export), Export as an Obsidian vault (with an option to include history as a git repository) and "Export everything" (JSON Lines) are v1 must, under one vault path policy (sanitized filenames, writes under a root descriptor with no symlink following, a manifest of what Halo wrote); Mirror to folder (one-way, `.noindex` default, outside edits become review cards) and a read-only Connected vault are v1 should in `add-linked-vault` after the folder-access spike; two-way vault is v1.1 behind a spike. Imported vaults are third-party unless the owner marks them as their own writing (covering the files present at that moment). Remote resources never load without a click | M | [14 §3] |
| D27 | History | One change journal implements versions (every debounced save, named "Save version..." and agent write, stored as content-addressed sections), Undo (three-way merge for text), Undo turn, Trash (30 days), Remove from history, Redact, As of, and As of and history search over thinned versions (FTS only, through closed chunks); thinning 24 h all, 30 days hourly, then daily; agent change sets pinned 12 months or until the object is purged (a purge overrides every pin); 2 GB cap counting every referenced blob; git history export as a bare repository with one packfile via Halo's pure-Swift object writer (loose objects measured at 1,000 commits in 370 ms, `git fsck --strict` clean, but about 40x on disk, so v1 writes a packfile); no git history in the Mirror folder in v1; no libgit2, no reliance on `/usr/bin/git`, no remotes configured by Halo | H (writer), M (design) | [14 §4] |
| D28 | Graph view | Metal canvas, Halo's own d3-force-compatible layout with persisted positions and a progressive first-open layout, Strata (y follows the committed window; a drag only filters and positions settle on commit) and Web layouts, global and local (depth 1 to 3, PPR cap 150), timeline strip with histogram, brush, presets, During and As of, and Play (should; Strata y fixed at the Play window's end); a shared `Lens` filters Graph, the Timeline and Calendar view modes and Ask (shared range, mode, people, tags and query; kinds and sources per surface); one node per calendar series; only the owner node hidden by default; Graph as list for accessibility | H (offscreen perf), M (design) | [14 §7] |
| D29 | Ask | CoffeeGPT patterns in Touchstone: evidence row before the first token (FTS first), static thinking timeline, quantified tool rows, citations only to ids returned in the turn, branches, background turns in an `AgentRunner` actor with a persisted segment log, deep search with content-free notifications; a first-open sheet that discloses the full-autonomy switch; the "on this Mac" hallmark only for answers from `HaloLLM.xpc`; Thorough without a reranker in v1; built on mlx-swift-lm 3.33.0 (`reasoning`, `interrupt`, `steer`, `fork`) with documented fallbacks on 3.31.4 | H (APIs), M (UX) | [14 §8] |
| D30 | Brain scope and scheduling | The brain covers sources the owner enables (notes, meetings, Halo dictations, Calendar with a 12-month backfill, Obsidian vault, Contacts as alias seed); third-party systems are federated through MCP, not ingested; no FDA, Screen Recording or SAPO for ingestion. A first-run "Build your brain" sheet fills the graph on day one; dictation with no text field also goes to the Today note. Brain GPU work never runs during dictation (D9), CPU work runs at `.utility` or `.background` with bounded width, brain jobs shed first under memory pressure, gate G0 before merge for every change that adds background work. Base-chip budgets use 4x to 8x the M4 Max figures for GPU-bound work until measured on base chips | M | [14 §2, §9] |
| D31 | Agent safety for writes | Taint labels (`first-party` < `mixed` < `third-party`) propagate to every derived object as the maximum of its inputs, are stored as a run list per note version, and clear only for characters the owner types or dictates, or by an explicit owner "Mark as my own writing" the agent cannot call; `mixed` (Them track, the Me track on speakers or in person, calendar text, their summaries and action items) counts as tainted; attachments, imported or connected vaults, clipped notes, text pasted or dropped from outside Halo (by provenance, not length, unless the owner marks it "Mine"), MCP and web results, and Contacts are third-party by default ([14 §2.2]). The host classes each write by its effect on the change set: additive (always runs with Undo), overwrite and destructive (run without a card only with a grounded target when the model context holds tainted content), control-plane (snippets, dictionary, aliases, template bodies: cards or unconfirmed rows from tainted turns) and external; tainted edges never auto-close owner edges; destinations, recipients and the Calendar or account are control arguments, and one found only in tainted content makes the call a card, even under Always allow; an address is owner-grounded only when it came from Contacts or the owner; on tiers that fail the write-quality gate A4, rewrites carry a Review edits marker with per-hunk revert | M | [14 §8], [gap-mcp-host-real-world §10] |
| D32 | Always-on recording | A standing capture layer orthogonal to the dictation modes (Recording, Paused with a reason, Off), started only from Halo's UI or hotkey after its consent sheet. While on and while the Mac is awake, it records and transcribes everything the pinned microphone hears (owner addendum 2026-12-04): one `CaptureHub` (change 7a; sink node or AUHAL, never `installTap`) shared with dictation and meetings, on the dictation picker's device when it is not Bluetooth; an app-side energy pre-gate, then Silero on CPU-only compute units in `HaloSpeech.xpc`; recall-tuned gate plus a must-ship second-chance pass (P6b, [14 §9.1]); sliding-window Ultra as the stored transcript through `AneScheduler.alwaysOnLive` with a 9 s hop while a stretch is open so Ultra stays resident, plus one Ultra call after the last speech of a stretch; diarization and SoundAnalysis after close at `alwaysOnPost`; no non-dictation job longer than one encoder window or one ANE call, CPU post-pass work at `.background` on at most the E-core count with a stop point every 10 ms or less (report 14 §9.2, unchanged), and no background-class job containing an ANE reload on chips with slow re-wake; P3 and P6b run while the owner works (`.background`, paced on battery) with a 36-hour deadline and a bounded processing assertion on AC; no new always-on ANE work under the `DictationGuard`; no audio or text for a dictation span (a link only); the meeting pipeline replaces the standing session while a meeting records; no cleanup model; label, never drop; HE-AAC 24 kbps (AAC-LC 32 kbps fallback, HE-AAC default only after E-CODEC) under 1-minute epoch keys wrapped by `K_audio`; a 75-minute settling file outside Time Machine with idempotent settle and durable Forget tombstones, which also holds return-card spans until the owner answers and Owner-only episodes until P3 runs; `secure_delete = ON` on heard files; the current month's heard file plus a year-to-date file; a two-step Forget (the chord pauses and arms with the exact range; a second press within 5 s forgets 5 minutes and stays paused; "Forget and keep recording", 15 and 60 are clicks on the armed bar; no global Return); Mark; a Keep / Forget return card after a lock, display-sleep or away pause; pauses as a set of reasons, so an automatic event never lifts an owner pause, restored at launch, and a chord resume over an owner pause takes a second press (and a click after "Someone asked"); "I'm here: keep recording for 1 hour" for a conversation at the desk; the bar always on screen in at least its compact labelled form while the screen is on and unlocked (Hide becomes Shrink); Halo lets the Mac idle-sleep (`kAudioHardwarePropertySleepingIsAllowed` = 1 while always-on is the only IO; an AC-only, capped keep-awake opt-in); the power-state ladder; a heartbeat file so a crash leaves a classed Off span; a free-space floor; every span of every covered day classed with a reason, including Not kept; automatic pauses only for real conflicts; taint `mixed` for owner-labelled spans and `third-party` for the rest, never an `intent_ref`, no wake word; no automated path (the agent, Command Mode, Transforms, external surfaces) starts or loosens always-on, which they may only pause or ask to Forget through a card; every always-on settings change needs device-owner authentication under Lock library; heard chunks in `search_memory` and Ask auto-context only after G1-heard ([14 §11]). | M | [15-always-on-timeline.md], owner addendum 2026-12-04 |
| D33 | Time surfaces | No new sidebar section. Home's Timeline and Calendar view modes show everything recorded or done over time (meetings, events, always-on moments, dictations, written notes, Ask threads, Halo's change sets and external tool runs, marks; one label per kind everywhere); Timeline shows cue rows and folds the rest per day; Calendar has Year, Month, Week and Day grains, shaded by speech heard on a ramp scaled to the owner's own days, and every item opens a Moment (a live Moment for the one recording now); the Day grain is the day ledger on the time ribbon with LifeLines lanes at full width and, on days always-on was on, a Coverage lane that names a reason for every gap; the inspector has Day (the daily note, read-only, with a Day summary from 16c), Item (a per-kind preview of the selected row), Ask and Info tabs (together, the Day page); every item's date links to its day; a day can be read straight through. The Lens shares range, mode, people, tags and query across Calendar, Timeline, the shared timeline strip (speech heard from `activity_hour` under the time views, `activity_day` with a kind column under Graph), Strata's month bands and Ask; kinds have per-surface defaults (Graph hides Heard behind a visible chip). `capture_span` is written at state changes; `time_index` and `activity_hour` are recomputed from their surviving source rows after every write, settle, purge and expiry and written with `REPLACE`, so a purge reverses them exactly. | M | [15-always-on-timeline.md] |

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
4. **Notes during the meeting (16 GB+):** incremental prefill of the confirmed transcript into the tier model's KV cache (steps sized from their own measured time, about 80 ms each and seeded by a per-chip calibration, `.utility`, paused while dictation is active), so notes are ready about 8 s after stop on the M4 Max (21 to 51 s estimated on base chips) and "Catch me up" answers in under a second. 8 GB: notes after the call only ([gap-whole-stack-budget-min-hardware §0 item 8]). **M**
5. **After stop:** batch Ultra per track, offline community-1 diarization on Them, word-to-speaker alignment, then the summary (JSON-schema constrained): TL;DR, decisions (at most about 5, each with a quote), action items with owner (nullable) and verbatim `due_phrase` resolved in Swift against the meeting date, citations to transcript spans ([gap-local-llm-agent-summary-eval §6 item 5]). **H**
6. **Index:** FTS5, authored edges and alias-index mentions immediately; decisions and action items become graph edges with the summary, carrying the taint of their source spans; embeddings after the summary, on AC or idle; salient unresolved names proposed to the review inbox; layer D extraction only on AC and idle where enabled, never during capture ([14 §6]).

### 2.4 Hardware placement and memory

| Work | Unit | Process | Memory (measured) |
|---|---|---|---|
| ASR (Ultra), v2 fallback, CTC spotter, VAD, diarizer, AEC | ANE + CPU | `HaloSpeech.xpc` | process 135 to 202 MB; ANE ledger 578 MB (Ultra), released about 11 s after last use |
| Cleanup s1-mini Q4_K_M | CPU, `min(4, P-cores)` threads (8 on chips with 8+ P-cores) | `HaloSpeech.xpc` | 0.55 to 0.7 GB (0.23 GB with `--no-repack`) |
| Agent, summaries, rewrites, embeddings | GPU (MLX) | `HaloLLM.xpc` (first to be shed) | 4B: 4.4 to 6.7 GB peak; 9B: 9.4 GB; 35B-A3B: 23.6 GB at 30k |
| UI, DB caches | CPU | `Halo.app` | about 0.3 GB |

Whole speech and dictation stack: 1.05 to 1.2 GB idle, 1.65 to 2.1 GB during a two-track meeting with dictation ([gap-whole-stack-budget-min-hardware §2 to §3]). Shedding order under memory pressure: brain background jobs (layer D extraction, re-layout, lazy summaries, bulk embedding), MLX cache, embedder, caption previews, `HaloLLM.xpc`, then s1-mini to rules. Ultra and audio capture are never shed. **H**

### 2.5 LLM tiers in detail

| Tier (`hw.memsize`) | Cleanup | Notes | Agent | Rewrite (Command Mode) | Embeddings | Halo needs |
|---|---|---|---|---|---|---|
| 8 GB "Essentials" | s1-mini, ctx 1024, 250 ms deadline then rules | Qwen3.5-4B after the call when about 4 GB is free; draft notes | off by default; on demand outside meetings | off (or Apple FM as a labelled experiment) | FTS5 only during meetings; EmbeddingGemma 2 on charger and idle | 1.05 to 2.1 GB |
| 16 GB | s1-mini | Qwen3.5-4B, incremental prefill | Qwen3.5-4B (83 % S2, needs provenance guard; agent rewrites carry a Review edits marker until A4 passes) | Qwen3.5-4B, preview mandatory (6.2 % major) | EmbeddingGemma 2 on demand | 6.8 to 7.7 GB in a meeting |
| 32 GB | s1-mini | Qwen3.5-9B (precision 1.00, recall 0.85) | Qwen3.5-9B; Gemma 4 26B-A4B after toolchain upgrade as an option | Qwen3.5-9B (1/81 major, 0/16 injections) | same | 10 to 12.5 GB |
| 48 GB+ | s1-mini, 8 threads | Qwen3.6-35B-A3B (recall 0.90, precision 0.95 to 1.00) | Qwen3.6-35B-A3B (93 %, 1.2 s turns); Qwen3.8-27B opt-in as an explicit swap (100 %, slow prefill) | Qwen3.6-35B-A3B provisional, must pass the rewrite harness first | resident | about 26.5 GB |

Sources: [gap-whole-stack-budget-min-hardware §1], [gap-local-llm-agent-summary-eval §4], [gap-command-mode-and-transforms §8]. Size every meeting prompt for at least 40k tokens (about 17k to 19k tokens per meeting hour). Send an explicit thinking preference on every call (Qwen3.5+ thinks by default) ([gap-hf-model-swap-qualification §8 item 3]).

### 2.6 Agent and safety rules (v1)

- Built-in tools first: read tools (`search_memory`, notes, meetings, transcript spans, action items, entities, `graph_neighbors`, `timeline`, history, inbox, `resolve_recipient`) and a write tool for every journaled write the owner UI can make (notes, templates, properties, tags, links, folders, bookmarks, saved views, meetings, summaries, transcript corrections, speaker names, action items, decisions, entities, aliases, edges, inbox, dictionary, snippets, allowlisted settings, undo), except a listed security floor, plus `halo__find_tools`, `halo__search_result`, `halo__read_result`. Tool results capped at about 1.5k prompt tokens.
- Owner-originated writes inside Halo run without a prompt, each journaled with an inline diff, Undo and Undo turn; deletes go to Trash. Origin is a host-verified `intent_ref` (a span of owner-typed or owner-dictated text in the thread or a span the owner marked "Mine", or an affirmation bound to a proposal shown in the previous reply); pasted or dropped text never counts as the owner's words. Taint propagates to derived objects (D31). The host classes each write by its effect on the change set it commits: additive writes always run; overwrite and destructive writes become a card when the model context holds tainted content and the owner did not name the target; a control or destination argument (recipient, URL, outside path, calendar or account, deletion, merge or rename target, destination folder or note, bulk selector) found only in tainted content makes the call a card, even under Always allow. External or irreversible effects (MCP side effects and every call to a networked MCP tool, whatever its `readOnlyHint`; sending; files outside Halo; Calendar and Contacts writes; writes into a Mirror folder; system settings) use the per-tool autonomy setting (default Ask once per destination in this conversation: an in-memory grant bound to one destination, expiring after 60 idle minutes or a relaunch, never inherited by branches, Retry siblings or background turns); when tainted content is in the model context (meeting audio of other speakers, web fetch, remote server, open-world tool, third-party or pasted text), every external-effect call asks even under "always allow", a tainted turn never reaches a networked tool without a card, and reads of unnamed local paths ask. Parallel calls are gated one by one ([gap-mcp-host-real-world §10 items 14 to 18, §8.3 items 4, 5 and 7], [14 §8], owner addendum 2026-12-02). The agent cannot change its own autonomy, taint, Offline, network, MCP, encryption or retention settings, cannot purge Trash, Redact, remove history or mark content as the owner's own writing, and never starts a model download.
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
    Audio/keys-<yyyy-mm>.db    always-on minute keys after settle, excluded from backup; wrapped by K_audio
    Heard/<yyyy-mm>.db         current month's heard text; secure_delete; backed up unless the owner turns that off
    Heard/<yyyy>.db            year-to-date heard text; same backup rule
    Voices/voices.db           voice centroids, excluded from backup
    Attachments/               Class A, backed up with halo.db; AES-256-GCM per file, key in halo.db
    Staging/alwayson.db        Class A, excluded from backup; always-on rows younger than 75 minutes, and their minute keys until settle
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
| Pause / resume | Control-Shift-Space (`DESIGN.md`) | spike S1: Option-Space is not reliably Halo's to take |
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
9. Recovery: text in History and on the clipboard, paste-last available, except a dictation refused at a password field (item 2), which is not kept in History, on the clipboard or for Paste Last, including a hands-free session that ends in a password field (fix-secure-field-history); a password field Halo cannot read (typing not allowed for that app) is copied and kept like any other dictation it could not type.

Sources: [gap-text-insertion-app-conformance §8], [gap-macos-27-3-permission-model §12.2, §12.7]. **H** on 26.1; 27.3 unmeasured.

**Context:** one AX read per dictation at key-down, only when trusted for that target and enabled: focused element role, selected text, text before the caret, window title, browser URL from the web area. No background observers, no keystroke tap on other apps, no Screen Recording, no OCR in v1 ([gap-dictation-personalization-context §0 item 8]). **M**

### 2.9 UI and information architecture

- Main window: `NavigationSplitView` (sidebar and a detail column holding a navigation stack, with the inspector on the pushed item view; 5.2), first launch 1050 x 680 pt, minimum 720 x 480 (tokens exist).
- Menu bar item: template mark, capture dot while capturing (never gold), and the text title "Recording" while always-on records (an extra surface; the floating bar always carries the label); menu: start or stop dictation, record meeting, always-on (Recording, Paused until ..., Off), Pause for 15 min, 1 h, until tomorrow, Forget the last 5, 15, 60 minutes (each naming its range), Mark this moment, Just now... (a popover, also from a secondary click on the bar), Someone asked not to be recorded, show bar, open Halo, active models "On this Mac", settings.
- Settings scene panes: General, Dictation, Always-on, Meetings, Models, Privacy, Advanced (`DESIGN.md` Settings).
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
Packages/HaloNotes/       Halo Markdown, links and tags, templates, vault import/export   [planned]
```

Rules: only `HaloLLM.xpc` links MLX; only `HaloSpeech.xpc` links FluidAudio and the cleanup llama.cpp build; the app links neither; only `Halo.app` opens the D15 databases, including `halo.db`, and holds the key ([gap-runtime-process-topology §7], [gap-local-data-protection §10]).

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
| Graph as default context (06) | hybrid retrieval plus time windows, state cards and graph tools over near-gold edges (layers A, B, C, E); LLM-extracted relations are display-only suggestions | [gap-context-graph-value-eval §10], [14 §6] |
| System SQLite with FTS5 (06) vs SQLCipher | SQLCipher (system SQLite `PRAGMA key` silently writes plaintext) | [gap-local-data-protection §0 item 4] |
| Model storage: HF cache (05) vs `Models/<repo>@<rev>` (08) | 08's layout inside the group container; shared HF cache opt-in and hash-checked | [gap-local-data-protection §10] |
| Project format: JSON `.xcproj` (08) vs XcodeGen | XcodeGen 2.49.0 (implemented and working on Xcode 26.0.1) | scaffold D2 |
| llama.cpp: release XCFramework (05) vs source build | source build; release XCFramework lacks dot-product kernels (6x to 10x slower) | [gap-swift-stack-parity-integration §0 item 5] |
| Minimum OS: 26.0 vs 26.2 vs 27 | deploy 26.0; LLM features recommend 26.2+; build with Xcode 27.2 when available | [gap-whole-stack-budget-min-hardware §8] |
| Cleanup threads "every chip has 4 P-cores" | `min(4, hw.perflevel0.physicalcpu)`; MacBook Neo has 2 | [gap-whole-stack-budget-min-hardware §8] |
| Styles: P0 or P1 | P1 (v1 should); dictionary with auto-learn and context casing are P0 | [gap-dictation-personalization-context §9] |
| Graph in v1: experimental only (D14) vs the owner's request for a dynamic temporal graph | layers A, B, C, E on by default and visible in a v1 must graph view; layer D display-only where affordable | [14 §0], gold-fact result |
| Graph renderer: Grape plus SwiftUI `Canvas` (06) vs Metal | Metal with Halo's own layout engine (Core Graphics 41.5 ms per frame at 1k nodes; Grape last released 2025-01-17) | [14 §7] |
| Agent edits: approval or diff card (06, CoffeeGPT) vs owner autonomy | autonomous with journal and Undo; cards only for tainted destructive writes, tainted control arguments and external effects | owner addendum 2026-12-02, [14 §8] |
| Taint trigger: any write after reading untrusted text (CoffeeGPT) vs origin only | origin plus write class plus taint propagation (D31) | [14 §8], review 2026-12-02 |
| Notes: rich-text memo (5.1) vs Markdown | Halo Markdown in SQLCipher; styled source mode and Reading view, live preview once its spike passes | [14 §3] |
| Git history: live repository vs internal store | internal change journal; git as a bare-repository export with one packfile; no git history in the Mirror folder | [14 §4] |
| Layer D window: 16 windows of 1.1k transcript tokens vs one meeting-sized window | about 0.7k transcript tokens per window with a cap of 10 edges as a provisional default (recall 0.87 to 0.91 vs 0.59 to 0.61 at double size, but every 4B-class window hit the cap, so window and cap are confounded); `add-graph-suggestions` re-measures windows of 0.7k and 1.4k with caps of 10, 20 and none | [14 §6] |
| ⌘B: bookmark a moment (5.5) vs Bold in the editor | Bold; bookmark a moment ⌥⌘B | [14 §3] |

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
| Concealed and transient pasteboard markers | must | same; insertion writes use `prepareForNewContents(with: .currentHostOnly)`, so Universal Clipboard never offers dictated text to other devices (the explicit "Copy" button keeps normal behavior, since the owner chose to copy) |
| Chunked plain-text paste into Claude Code and Codex CLIs | must | terminals: paste only, never type, never Return |
| Failed paste: copy button, Paste last fallback; no field: Scratchpad | must | "Couldn't type here. Copied instead." and "No text field. Saved to Dictations and Today." (the Today note append can be turned off, [14 §8.5]) |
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
| Questions open Perplexity | should | EDIT/ASK router; ASK answered by Ask's read tools with a cited popover from the floating bar (change 21a; the notch popover arrives with 22), never the web without approval ([14 §8]) |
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
| Onboarding: permissions, mic test, shortcut test, language, practice | must | three OS-regime flows; live Try it with the instructed dictation key; shortcut test and practice in the Shortcuts step; system-wide trial in Any app |
| Scratchpad (floating notepad, tabs, versions) | should | the notes editor and the Today note; dictation with no field goes to Dictations and the Today note; the bar can target Today or a chosen note |
| HIPAA BAA, SOC 2, admin controls | out | local-first reduces the surface |

### 4.11 Notetaker (meetings)

| Wispr behavior | Halo v1 | Halo stance |
|---|---|---|
| Records system audio plus mic, no bot | must | two separate tracks |
| Live transcript | must | sliding-window captions per track |
| Summary: TL;DR, Next Steps by owner, Decisions | must | with citations to transcript and hallmarks |
| Ask across meetings, Memory | must | local agent (Ask) with hybrid retrieval, the temporal graph and span citations |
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
4. Meeting note with **Notes / Summary / Transcript** tabs; Markdown memo in the notes editor (links, tags, properties, version history); transcript editing; rename speakers with "Apply to all"; click a word to play audio.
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
15. Ask scoped to a meeting, a note, a folder, a tag, a person, a time range, the graph Lens or everything, with citations to exact spans, and autonomous journaled writes; its retrieval uses the graph (time windows, state cards, graph tools) (`add-context-retrieval`, `add-knowledge-graph`, `add-agent`).
16. Notes editor (styled source mode and Reading view; live preview once its spike passes): wikilinks, backlinks, unlinked mentions, embeds, tags, typed properties, daily notes, templates, slash commands, quick switcher, command palette, outline, version history with named versions, attachments; remote resources load only on a click; Writing Tools and rich-HTML paste off by default (`add-notes-editor`).
17. Import Markdown notes (an Obsidian vault or any Markdown folder) and Export an Obsidian vault with an option to include history as a git repository; Export everything (`add-notes-vault`).
18. Temporal knowledge graph with entity pages, a review Inbox and a 12-month Calendar backfill, and a Graph view filtered by a timeline (`add-knowledge-graph`, `add-graph-view`); the agent's graph hand-off in `add-graph-ask-link`.
19. The Timeline and Calendar view modes take the Lens (shared range, mode, people, tags and query; kinds and sources per surface), with an "All kinds" option on Home (`add-library-views`; Calendar grains, the shared strip and the Lens split in `add-time-views`; graph mode in `add-graph-view`).
20. Dictation with no text field also goes to the Today note (`add-notes-editor`).
21. Folders and nested tags (`add-library-views`).
22. Fully local: cross-cutting, see section 8 and D30.
23. Always-on recording (D32; `add-always-on`, `add-voice-labels`).
24. Time views: Year, Month, Week, Day and Moment, coverage line, Day page (D33; `add-time-views`).

**v1 should ([03 §5] P1):** in-meeting AI ("Catch me up", suggested questions, action items so far; 16 GB+), saved prompts ("Recipes") via `/`, Smart collections, bookmarks, related notes, tabs and note-beside-note split, live preview, Mirror to folder and Connected vault (`add-linked-vault`), deep search, the floating bar's "to Today" target, Command Mode ASK with citations, layer D suggestions where affordable (`add-graph-suggestions`), shared custom vocabulary with dictation, import audio, video, SRT, VTT, local MCP server, dictation during a meeting.

**Later ([03 §5] P2 and P3):** pre-meeting briefs from local history, editable personal "agent brief", voiceprints beyond the owner profile and the per-person opt-in of 16c (BIPA caution), shared-screen snapshots, local automations and webhooks, consent tooling with AX post to meeting chat, a wake word or spoken commands from always-on, recording system audio as an always-on track, cross-episode recognition of other people beyond the per-person opt-in, meeting insights (talk-time), meeting chat capture via AX, iPhone companion.

**Out:** a bot that joins calls, uploading audio, accounts, team sharing links. (Continuous capture moved in by the owner addendum of 2026-12-04, D32.)

### 5.2 Window structure

```
+------------------+-------------------------------------------------------------------------------------+
| SIDEBAR          | DETAIL: a navigation stack                                                          |
| search  ⌘⇧F      |                                                                                     |
| palette ⌘K       |  root: the section's collection at full width                                       |
| + New note ⌘N    |    [Timeline|List|Calendar|Board|Graph] (the section's own modes), Lens bar         |
| ● Record ⌥⌘R     |    Upcoming / now / Today ...                                                       |
| Home       ⌘1    |                                                                                     |
| Ask        ⌘2    |  pushed (⏎ or double click; Back ⌘[):                                               |
| Notes      ⌘3    |  +---------------------------------------------------------+-------------------+    |
| Meetings   ⌘4    |  | ITEM VIEW                                               | INSPECTOR         |    |
| Dictations ⌘5    |  | [Notes | Summary | Transcript]  [Split]                 | [Ask | Info]      |    |
| People     ⌘6    |  | header: title, date, duration, people, folder, tags,    | Ask scoped to     |    |
| Graph      ⌘7    |  | record controls, export                                 | this item; Info:  |    |
| Action items ⌘8  |  |                                                         | people, folder,   |    |
| Inbox      ⌘9    |  |                                                         | tags, related,    |    |
| Library:         |  |                                                         | entities, audio   |    |
|  Folders, Tags   |  |                                                         | and retention     |    |
|  and Trash       |  +---------------------------------------------------------+-------------------+    |
| Sources          |                                                                                     |
| Templates & Recipes / Models (On this Mac) / Settings                                                  |
+------------------+-------------------------------------------------------------------------------------+
```

The shortcuts shown are the map when all nine primary sections ship. **A section appears only when its feature has shipped** (no placeholder screens, no section nobody can fill), and ⌘1 to ⌘9 go to the visible primary sections by position, so the digits shift as sections ship (add-library-views design.md D2, K3). The detail is one column holding a navigation stack: its root is the collection at full width (Calendar's week and month grids need it), an item pushes, and the inspector is a trailing `.inspector` on the pushed item view that arrives with the item views that need it. There is no permanent third column, because it would mostly say "Nothing selected" (add-library-views D3). A note-beside-list split is a 15a "should".

Sidebar sections ([03 §6.2], `DESIGN.md` Sidebar, [14 §2]): **Home** (Today note, Coming up, now divider, recent items, open action items, Inbox card), **Ask** (agent threads, recipes, MCP tools in use), **Notes** (Halo and connected-vault notes), **Meetings** (smart filters Upcoming, Recorded, Needs review, With action items), **Dictations** (system-wide history, retry, promote to note), **People** (Companies toggle; entity pages with state timelines), **Graph** (Strata and Web, timeline strip; v1 must), **Action items**, **Inbox** (review queue, count in ink-2), then **Library** (Folders, Tags and Trash in add-library-views; Smart collections and Bookmarks join with 15a) and **Sources** (one row per enabled source with state). Footer: Templates and Recipes, Models, Settings. There is no separate Timeline section: the Timeline and Calendar view modes take the Lens (shared range, mode, people, tags and query; kinds and sources per surface), with an "All kinds" option on Home.

### 5.3 Content view modes (toolbar picker; View menu; ⌥⌘1 to ⌥⌘5; last mode remembered per section)

| Mode | Best for | Applies to |
|---|---|---|
| **Timeline** (default) | what's next, what just happened; chronological rail, older above, opening on the now line (ink-2 at rest; gold-ink only while listening or recording, including always-on); search results stay newest-first day buckets (`improve-timeline`) | Home, Meetings, Notes, Dictations, Sources > Always-on |
| **List / Table** | sorting, bulk actions; multi-select into Ask, export, move, tag | all collections |
| **Calendar** | Year, Month, Week and Day grains of everything recorded or done (events, meetings, always-on moments, dictations, note edits, Halo's changes) with a coverage line per day; Meetings filters to events and meetings | Home, Meetings, Sources > Always-on |
| **Board** | triage by status (Open, Waiting, Done), owner or due date | Action items |
| **Graph** | people, projects, decisions, meetings and notes with a timeline strip (Strata or Web; no gold on canvas; suggested edges dashed) | People, Graph, a single item (local graph) (v1 must) |

### 5.4 Detail column

The header, tabs, Split mode and inspector below belong to the pushed item view (5.2), not to a permanent column; the inspector is the item view's trailing `.inspector`. 17's meeting view is a pushed route whose own body holds the tabs and the Split mode, and 16a's Day page is a pushed route at full width.

- Header: editable title (Archivo 28), date, duration, attendee chips, folder and tags, Record / Pause / Stop / Resume, Export, template picker.
- Tabs: **Notes** (the user's), **Summary** (machine-written in New York, citation anchors in gold-ink Martian Mono, one hallmark per AI block: "on this Mac · model · latency · time"), **Transcript** (stenographic record: timestamp and speaker gutters, Me in ink, Them in ink-2, virtualized, "Jump to live").
- **Split mode** (default while recording): notes left, live transcript right, in-meeting chips at the bottom.
- Chat bar (⌘J) scoped to the item; agent edits appear applied, with an inline diff and Undo in the thread and an "edited by Halo" line on the item (a "Review edits" marker on tiers that have not passed A4).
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
| Sidebar sections | ⌘1 to ⌘9 to the visible sections by position (Home ⌘1 to Inbox ⌘9 when all ship: Home, Ask, Notes, Meetings, Dictations, People, Graph, Action items, Inbox) |
| Back (pop the pushed item) | ⌘[ |
| Move to Trash (notes) | ⌘⌫ (disabled while a text field is editing, as in Finder) |
| View modes | ⌥⌘1 to ⌥⌘5 |
| Detail tabs | ⌃1 / ⌃2 / ⌃3 |
| Regenerate summary / template picker | ⌘⇧⏎ / `/` in the notes editor |
| Bookmark a moment while recording | ⌥⌘B (⌘B is Bold) |
| List navigation, open, Quick Look | ↑↓ (J/K optional), ⏎, Space |
| Quick switcher (open or create by title) | ⌘O |
| Today note | ⌘T |
| Insert link / mention | `[[` / `@` in the editor; ⌘K with a selection inserts or edits a link (the palette otherwise) |
| Save version (named) | ⌥⌘S |
| Timeline strip show or hide | ⌃⌘T |
| Lens step back / forward | `[` / `]` with the strip focused |
| Reserved for dictation (global defaults, recordable) | ⌃⇧Space Pause, ⌃⌘V Paste Last Transcript, ⌃⌘C Copy Last Transcript; Fn is the hold key |
| Reserved for add-time-views (16a) | ⌃⌘G Go to date, ⌘← / ⌘→ and ⌘+ / ⌘− (time navigation, with pinch; row 16a) |

Undo turn is a button on the turn footer, with no global shortcut (⌘Z keeps its normal meaning in the focused view; in an editor it also undoes a "Halo edit" group through the journal). New Tab has no default shortcut; ⌘0 is unused. All verified in the hotkey collision check ([14 §3, §12]), which add-library-views builds as `LibraryShortcuts` plus `ShortcutCollisionTests` and which includes Halo's global hotkeys; the Settings recorder refuses a global chord that a menu binds or reserves.

### 5.6 Data model (maps onto `HaloData`)

`Meeting` (calendar link, platform, times, status) → `Recording` (per-track encrypted files, key id, retention) → `TranscriptSegment` (channel, speaker id, start, end, words, confidence). `Note`, `Summary` (versioned through the change journal; template id; model id and revision; citations to segment spans). `ActionItem` (text, owner → Person nullable, due phrase, resolved due date, status, source span). `Decision` (text, quote span). `Person`, `Organization` (from attendees and the entity index; aliases; optional `NamedVoice` centroid, opt-in in 16c; other voiceprints later). `Folder` (nested), `Tag`, `Template`, `Recipe`, `ChatThread` (scope), `Proposal` (bound tool arguments as shown, status), `Dictation` (app, bundle id, raw text, cleaned text, replacement log, audio key, insertion result), `DictionaryEntry` (canonical, kind, aliases, starred, source), `Snippet`, `Chunk` (FTS5 row plus 256-d and 768-d vectors with embedding model id), `Entity`, `EntityAlias`, `ReviewItem`, `Edge` (bi-temporal, layer A to E, status, author, change set) with `EdgeEvidence` (replacing experimental `Fact`), `ModelCapabilityRecord`, `McpServer` policy rows, `AuditEvent` (MCP and external-effect calls, approvals and denials, grants, external read-surface calls; not internal writes, which are `ChangeSet`) ([03 §6.7], [06 §B5], [gap-dictation-personalization-context §8.4]). Brain additions ([14 §4, §5, §8]): `ChangeSet` (message template, undo state, expiry), `Change`, `ContentBlob`, `BodyManifest`, `NoteVersion` (with a taint run list), `SectionSeen`, `Trash`, `Derived` (change journal and purge registry); `Property` (typed), `Attachment` (encrypted file, key id, extracted text), `SmartCollection`, `Bookmark`, `MirrorTarget`, `Source`, `SourceItem`; `GraphNode`, `Mention`, `CooccurEvent`, `EntityEmail` (address, source, taint, confirmed), `DistinctPair`, `Suppression`, `Claim` (raw layer D extractor output; suggestions are `Edge` rows), `GraphLayout` (per layout), `ActivityDay`; one `Event` node per calendar series; `ChatMessage` (tree), `AgentTurn`, `AgentSegment`, `Citation` (span hash), `ResearchRun`; a taint label on every chunk and derived object.

---

## 6. Floating bar specification

The visual and state specification lives in `DESIGN.md` ("Floating dictation bar"); this section fixes behavior and mode logic around it. On notched Macs the notch island (`add-notch-island`) renders the same state machine and becomes the primary surface; the bar is the fallback ("Show Halo in: Automatic / Notch / Floating bar").

### 6.1 Panel

`NSPanel`, borderless, non-activating, never key, level `.statusBar`, `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]`, clicks outside its controls pass through, pre-created at launch so showing it is an order-in (no window creation on the hotkey path), Core Animation for the meter (CALayer mask driven by a `CADisplayLink` that stops whenever the bar is hidden or the input is silent; capped at 60 Hz in Low Power Mode) ([`DESIGN.md`], [10 §2.5], [13 §5]). Every bar action has a global shortcut because the bar never takes focus. Open item: the week-one visual spike confirms the panel appears over another app's full-screen Space at `.statusBar` ([gap-runtime-process-topology §2.4]).

### 6.2 Modes

| Mode | Start | Stop | Insert | VAD | Notes |
|---|---|---|---|---|---|
| **Push-to-talk** | hold Fn ≥ 300 ms | release | at release, into the focus at release | none | shorter taps discarded; another key within 300 ms cancels |
| **Toggle** | tap the toggle binding (or tap Fn when mode = toggle) | tap again or ■ | at stop | none | focus-change rule below |
| **Hands-free lock** | double-tap Fn within 500 ms (or upgrade a hold) | any press of the dictation key or ■ | at stop | none | same as toggle; Wispr's "hands-free lock" sound |

Focus-change rule for toggle and hands-free: if the frontmost app or focused element changed since start, do not paste; show "Insert into <original app>" (default), "Insert here", "Copy". Everything lands in History before any insertion ([gap-long-hands-free-dictation-pipeline §0 item 7]).

The proposed standing recording source has independent controls. It retains detected speech with confidence labels and coverage gaps in the local library. See [capture and time views](15-always-on-timeline.md).

### 6.3 State machine

```
idle ──hotkey──▶ warming? ──▶ listening(ptt | toggle | handsFree)
listening ──pause──▶ paused ──resume──▶ listening (same ASR session, joined)
listening/paused ──Esc──▶ idle (audio kept for retry)
listening ──release/stop──▶ processing (bar shows "Writing" only if > 150 ms)
processing ──▶ inserted | couldn'tTypeHere | noFocusedField | transcriptionFailed
any ──▶ micUnavailable | accessibilityMissing (notices, one at a time)
meeting start ──▶ meetingRecording ──pause──▶ meetingPaused ──stop──▶ idle
any ──hide──▶ hidden (1 h | until next launch | while presenting); hotkeys still work
```

The fourteen visual states and their sizes are the `DESIGN.md` table (Idle, Warming up, Listening push-to-talk, Listening toggle/hands-free, Paused, Processing, Inserted, Couldn't type here, No focused field, Error transcription failed, Microphone unavailable, Accessibility permission missing, Meeting recording, Hidden). Width never changes while the user speaks.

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
| Dictation with the brain busy (G0, `make g0`) | end of speech to insert p50 at most 1.05x paired idle; p95 inside the headline budget; p99 background GPU step at most 150 ms; four loaded conditions, the in-meeting one at 30k tokens or more of KV | not measured | [14 §9] |
| Note save to links, backlinks and FTS updated | at most 50 ms for a 5k-word note | not measured | [14 §4] |
| Editor typing latency, 50k-word note | p95 under 16 ms in source mode (`add-notes-editor`) and in live preview (`add-notes-live-preview` spike) | spike pending | [14 §3] |
| Graph first frame, 20k nodes, persisted layout | at most 150 ms (M4), 400 ms (M1), including the SQL load and snapshot build on a cold open | not measured (renderer only) | [14 §7] |
| Brush commit to settled Strata, 20k nodes | at most 300 ms (M4), 1 s (M1) | not measured | [14 §7] |
| Graph pan and zoom | at most 8.3 ms up to 20k visible nodes | Metal 1.85 ms at 20k/50k, 4.9 ms at 50k/125k (offscreen GPU, no labels) | [14 §7] |
| Timeline filter recompute | next frame | 0.90 ms p50 at 125k edges, 500k events | [14 §7] |
| Ask evidence row | at most 150 ms (FTS hits first, vectors merged) | retrieval under 20 ms p95 at 50k chunks | [14 §8] |
| Ask first token, one-step | p50 1.5 s (35B-A3B), 2.0 s (4B), 3.5 s (9B) on M4 Max; base chips 4x to 8x, at risk against the 6 s turn median | prefill 1,400 to 1,650 tok/s (4B, 35B) | [gap-local-llm-agent-summary-eval §3.6] (prefill), [14 §8.6] (targets) |
| Layer D extraction where on by default (D14 rule) | at most 5 minutes of LLM per meeting hour on that hardware class, measured on the shipping Swift path; cap-hit rate under 20 % | 110 to 180 s (4B-class), 145 to 195 s (9B) on M4 Max; base chips about 7 to 24 minutes (estimate) | [14 §6] |

---

## 8. Privacy model

1. **Local by construction.** ASR, cleanup, LLM, embeddings, retrieval and storage run on the Mac. No account, no telemetry, no crash upload; diagnostics are an explicit "Export diagnostics" bundle ([08 §0 item 11]).
2. **Network is explicit.** The only network traffic: model downloads from Hugging Face (pinned revisions, checksums), Sparkle update checks (owner decision whether default on), and MCP servers or remote OAuth tools the user adds. An owner-enabled external engine (D11) also counts as network traffic, because Halo cannot verify where it runs the model, and so does a remote image or link the owner loads with a click in a note, Ask or a preview (item 10). An **Offline** switch blocks all of them, including those clicks. Any tool with network access shows the "leaves this Mac: <host>" cartouche and asks per the external-effect autonomy setting, and always after tainted content is in the model context (`DESIGN.md` Agent chat, D13).
3. **Encrypted at rest, readable only by Halo.** SQLCipher databases under one key hierarchy (D15) and AES-256-GCM audio, one key per recording and one key per minute for always-on, in an app group container (SIP-protected on macOS 15+; other teams' apps denied by default on macOS 27), key in the data protection keychain, recovery key for migration. No plaintext copies inside the container. Export (with an optional git history as a bare repository), the opt-in Mirror (no git history) and Export everything write only to a folder the owner picks, under one vault path policy; Mirror defaults to a `.noindex` name, never includes dictations, includes transcripts only after a third-party-speech notice, propagates deletions, and Settings › Privacy lists every active Mirror; this replaces the earlier "No plaintext Markdown mirrors": plaintext leaves only through doors the owner opens ([gap-local-data-protection §9], [14 §3, §10]). No competitor in the local-first set encrypts its database ([gap-local-data-protection §0 item 11]).
4. **Real deletion.** Delete moves a user-authored item to Trash for 30 days (stated on the privacy page); purge, "Delete now", retention expiry (which skips Trash), "Forget this source", Redact and "Remove from history" override every Undo pin, walk a derived-data registry and remove rows, FTS entries, vectors, edges, versions, caches, citations and journal payloads (quotes in Ask threads become "[deleted]"), unreferenced blobs and keys; deleting a meeting crypto-shreds its audio at once; the privacy page states that hourly APFS local snapshots may hold encrypted copies for up to 24 hours. Time Machine backups of `halo.db` and `Attachments/` keep deleted items, readable with the recovery key, until those backups expire. Never promise "secure erase".
5. **Minimal context reads.** One AX read per dictation, only with per-target trust, never persisted (only accepted alias pairs and the replacement log are kept); no background AX observers; no keystroke tap on other apps; no Screen Recording; no screenshots.
6. **Spotlight and side channels closed.** `.noindex` data directory; Core Spotlight donation opt-in and titles only; no secrets in process environments; MCP children get a clean environment, only fds 0 to 2, responsibility disclaim and a Seatbelt profile that denies Halo's data, keychains and `~/.ssh` ([gap-mcp-host-real-world §10 item 5]).
7. **Meetings and consent.** Never auto-record; the bar always says "Recording"; consent copy and per-jurisdiction caution (BIPA and all-party-consent states) ([03 verification 11]). The owner's voice profile and per-person named voices are opt-in in v1 (16c); other voiceprints are later.
8. **External read surfaces off by default.** If enabled: read-only MCP server through a signed shim and a launchd broker, consent keyed to the stdio I/O peer, client tiers, dictations excluded, transcripts behind their own scope, every call audited; the consent sheet states that content shared with a cloud assistant leaves the Mac ([gap-halo-exposed-surfaces-auth §11]).
9. **Ingestion policy.** Halo-native notes and meetings are indexed; sources the owner enables (Calendar with a 12-month backfill, a connected or imported vault, Contacts as names only) are indexed with a taint class and a Forget control; taint labels propagate to every derived object; third-party systems are reached through MCP on demand, not copied; dictations into other apps are stored (encrypted, 30 days) but not ingested into memory unless the app is allowlisted or the user promotes them ([gap-local-data-protection §9.5]).
10. **No remote loads.** Nothing Halo renders (editor, Ask, hover previews, Quick Look, graph inspector) fetches a remote resource without a click; agent-written and tainted blocks need a per-host opt-in; the load button is disabled under the Offline switch; `file://`, `.app` and custom schemes ask first ([14 §3]).
11. **Backups and export.** Time Machine backs up `halo.db`, settled heard text unless the owner turns that off, and attachments as ciphertext (`Audio/`, `Staging/alwayson.db`, `Audio/keys-<yyyy-mm>.db`, `Voices/voices.db` and models excluded); a restore on a new Mac needs the recovery key, which must be confirmed once before the first note or import. "Export everything" writes every owner-authored table as JSON Lines plus Ask threads as Markdown. An optional scheduled export, for owners without Time Machine, is sealed to a public key derived from the recovery key, so Halo can write it but cannot read it ([14 §10]).
12. **Notifications, text services and evaluation data.** Notifications carry fixed, content-free text. Apple Writing Tools, Look Up, Translate and Services are off in Halo's text views unless the owner switches them on (the Offline switch forces them off), rich paste never fetches remote subresources, and Halo restores its own windows so note titles never reach Saved Application State. The owner's real eval corpus stays in the encrypted store, runs only from a local make target, never in CI, and only aggregates are printed ([14 §10, §11]).

---

## 9. Risks

| # | Risk | Impact | Mitigation | Confidence |
|---|---|---|---|---|
| R1 | No Apple Developer Program membership yet | blocks Developer ID, notarization, app group protection, data protection keychain, stable TCC for shipped builds, loading embedded frameworks under the Hardened Runtime, OAuth associated domains | owner decision first; sequence changes that need it late; interim dev-only data root; Debug builds use a self-signed identity (add-dev-signing) | H |
| R2 | Dev Mac cannot run Xcode 27.2 (needs macOS 26.6+) | FluidAudio Diarizer and ITN compiled out; no Gemma 4 MoE, guided generation or strict validator; swift-log pin | upgrade before `add-meeting-capture`; keep 26.0.1-compatible pins until then | H |
| R3 | macOS 27.3 permission model is beta and unmeasured on hardware (Choose Apps, indicator, pasteboard privacy, entitlement not published) | onboarding or insertion breaks for new installs | scope-aware design, run the 27.3 test matrix on a beta or RC VM, apply for the assistive-technology entitlement when it opens | M |
| R4 | Core ML recompile (11 to 25 s) after storage-pressure purges or OS updates; ANE releases idle models after about 11 s | first dictation after an event is slow | keep `HaloSpeech.xpc` resident, re-warm in a child process, key-down prewarm, fall back to SpeechTranscriber during recompiles | H |
| R5 | Base chips (M1 to M3, MacBook Neo 2 P-cores) unmeasured | latency budgets may miss | per-chip cleanup deadline then rules; the owner obtains an M1 8 GB and a base 16 GB Mac for the base-chip G0 arm (must pass before `release/0.1.0`) and the nightly G9, graph and Ask runs (section 11); GPU-bound brain budgets use 4x to 8x the M4 Max figures until measured | L |
| R6 | FluidAudio weekly API churn, outdated README | upgrades break | exact pins, wrapper protocol, startup self-checks for traits | H |
| R7 | llama.cpp release XCFramework is 6x to 10x slower on CPU | cleanup misses budget | custom build from a pinned b-tag with CPU variants, CI latency guard | H |
| R8 | SQLCipher link-order trap writes plaintext silently | privacy failure | CI `nm -m` binding check, runtime header check, no target links `sqlite3` | H |
| R9 | Local LLM semantic errors: invented emails and ids, wrong dates, claimed actions, low graph fact precision | wrong side effects, bad memory | provenance guard, `intent_ref` origin check with bound proposals, host-filled arguments, Swift date resolution, journal with three-way-merge Undo for local writes, cards for tainted overwrite and destructive writes and external effects, Review edits on tiers failing A4, extracted relations display-only | H |
| R10 | Prompt injection through tool results and transcripts | exfiltration via MCP tools | taint gate, ask after taint, control-token neutralization, Seatbelt, disclaim | H |
| R11 | Private API `responsibility_spawnattrs_setdisclaim` | may break; App Store hostile (Halo is not on the App Store) | runtime check, fall back to Seatbelt plus "Run with Halo's permissions" off | M |
| R12 | Echo on speakers; VPIO unknown | Me track polluted | AEC3 or LocalVQE spike on real MacBook recordings; keep raw mic for reprocessing | M |
| R13 | Licenses: CC-BY attribution (Parakeet Ultra, v2, community-1), s1-mini naming clause, NVIDIA Open Model License (avoid Unified/Nemotron), LFM revenue cap (avoid LFM), LS-EEND weights unconfirmed, Apple `apple-amlr` research license (avoid FastVLM) | legal exposure | third-party notices in About and the DMG, license field in capability records, block non-commercial models by default | H |
| R14 | Consent law (BIPA, all-party-consent states) | legal exposure for users | never auto-record, explicit "Recording" state, consent copy, voiceprints beyond the 16c opt-in are later | M |
| R15 | Memory pressure: no library sheds memory on its own; 8 GB Macs | swap, kernel panics (llama.cpp PR #32801 report) | admission check against free plus inactive pages, shedding ladder, `Memory.cacheLimit` | H |
| R16 | Screen-share exclusion not guaranteed (`sharingType = .none` not honored by ScreenCaptureKit on 15.4+) | bar visible in shares | Hide while presenting, never promise | H |
| R17 | Multilingual silent failure: Ultra emits confident gibberish outside its 25 languages | wrong text inserted | explicit language setting, route ja/zh to SpeechTranscriber, hide unsupported languages | H |
| R18 | Extracted-relation value unproven | wasted LLM time, wrong memory | graph built from authored, structured and owner edges by default; layer D quote-first, display-only, on by default only under the D14 rule; gates G7 and G8 before it reaches retrieval | H |
| R19 | Docs guard: once a root `CLAUDE.md` exists, `make docs-check` fails until every package has its own `CLAUDE.md` | CI red on the docs PR | the docs change adds `Packages/HaloCore/CLAUDE.md`, `Packages/HaloUI/CLAUDE.md`, `Packages/HaloML/CLAUDE.md` | H |
| R20 | No LICENSE in a public repository | code is all rights reserved by default; contributors unclear | owner decision; resolved 2026-12-07 by `add-license` (PolyForm Small Business 1.0.0, commercial license for organizations that do not qualify, contributions only under a contributor license agreement) | H |
| R21 | Research measured on one loaded machine | absolute numbers drift | regression harnesses in-repo, quiet-machine re-runs before external claims | H |
| R22 | Disk pressure on the dev Mac (857 of 926 GB used) | benchmarks become cold compiles; OS upgrade blocked | one shared HF cache, clear research scratch data, free about 40 GB before the upgrade | M |
| R23 | The owner expects an LLM-built knowledge graph; v1 shows a deterministic one plus suggestions where affordable | disappointment with "complete brain" | layers A, B, C, E everywhere, Calendar backfill, accepted suggestions become owner edges; honest Graph empty state | M |
| R24 | Layer D gain does not hold on real, filler-heavy transcripts | wasted LLM time | suggestions only; G7 on 200 audited real edges before retrieval use | M |
| R25 | Inbox fatigue | owner stops curating; duplicates grow | salience gate, daily batch, weekly digest; suggestions never create cards; G5 | L |
| R26 | TextKit 2 live preview is large and easy to get wrong | editor bugs, lost text | styled source mode and Reading view in `add-notes-editor`; live preview in its own change behind a spike that nothing depends on (if it fails, v1 ships the two non-live modes); per-keystroke rule, round-trip test, typing p95 gate | M |
| R27 | Autonomous writes damage the owner's notes | silent data damage | inline diffs, three-way-merge Undo, Undo turn, Trash, agent change sets pinned 12 months, A1 and A4, Review edits on failing tiers | M |
| R28 | Injection through the Them track, imports, attachments or MCP results creates writes or exfiltrates | wrong writes, data leaves the Mac | D31 taint propagation and write classes, A2 with laundering chains | H (risk), M (mitigation) |
| R29 | Brain work slows dictation | headline latency missed | DictationGuard and closed-loop steps (D9); `make g0` (built in change 11) before merge on the M4 Max for every change that adds background work, nightly from change 25, on a base chip before `release/0.1.0` | M |
| R30 | Folder access for files created after the pick; iCloud vaults; Mirror writes after relaunch | Connected vault or Mirror silently stops | `add-linked-vault` ships after the folder-access spike; bookmark plus Reconnect row | L |
| R31 | mlx-swift-lm 3.33.0 needs the toolchain upgrade | Ask without interrupt, steer or fork | engine protocol with fallbacks on 3.31.4 | H |
| R32 | History grows large on heavy editors | disk use | section-manifest storage, property-only changes, thinning, 2 GB cap counting referenced blobs, visible overage | M |
| R33 | Plaintext leaks through Mirror or exports | Spotlight, iCloud or other apps read notes | off by default, `.noindex`, Privacy lists mirrors, agent writes into Mirror scopes are external effects, the enable dialog names Spotlight, iCloud, Time Machine and other apps | M |
| R34 | Base-chip brain budgets are extrapolated | graph, Ask, extraction and G0 miss on M1 to M4 base | owner obtains base-chip Macs; calibration-driven defaults; at-risk labels until measured | L |
| R35 | Metal text and accessibility quality | unreadable labels, VoiceOver gaps | glyph atlas at backing scale, Graph as list, 200-child VoiceOver spike | M |
| R36 | The graph QA harness lives in a temp folder | the evidence behind D14 is lost | rescue into `Evals/brain/` as change 18's first task | H |
| R37 | Vector RAM on 8 GB at large libraries | memory pressure | last 12 months in RAM, FTS first | L |
| R38 | Shortcut collisions (⌘T, ⌘O, ⌘K in the editor, ⌃⌘T, ⌥⌘B, ⌥⌘S, New Tab) | broken shortcuts | hotkey collision check before `add-library-views` merges | M |
| R39 | `DESIGN.md` changes for the brain (sidebar, shapes including the Event outline capsule, Action and Place, edge type and validity labels, Web layout, strip, highlight token, Review edits underline, suggested edges, "Paused while you dictate", and the Agent chat amendment: Ask, Ask once per destination in this conversation and Always allow replace "Run once, Always for this server, Cancel", write rows with the applied diff and Undo, Undo turn, proposal and taint cards, the conditional trust copy) | design drift | `/plan-design-review` per change; contrast CI pairs for new tokens | H |
| R40 | Taint laundering through summaries, action items, agent-written notes and pastes | injected instructions pass as the owner's | taint run lists cleared only by typed characters or an explicit owner action; paste provenance instead of a length rule (D31); A2 laundering chains and paste cases | M |
| R41 | Copies survive deletion (Ask threads, caches, journal payloads, Undo pins, exports, backups) | deleted text remains readable | derived-data registry walked by every purge; purge overrides Undo pins; change-set messages stored as templates; no git history in the Mirror; Redact, Remove from history, dialogs and privacy page name the copies Halo cannot purge | M |
| R42 | Layer D cost exceeds its budget or backlogs | battery and GPU time, stale suggestions | the D14 rule decides the default; 14-day queue; skip windows without candidates; G9 per chip class on the shipping Swift path | M |
| R43 | Remote resources in notes exfiltrate data or bypass Offline | zero-click data leak | never auto-load; per-host opt-in; confirm local schemes; A2 case | H (risk), M (mitigation) |
| R44 | The owner's real corpus leaks through eval output in a public repository | private transcripts published | Corpus R local only, encrypted results, aggregates only, workflow lint guard | H |
| R45 | Calendar and Contacts writes sync off the Mac and notify attendees | irreversible external effects | external-effect autonomy, encrypted snapshots, attendee-affecting changes always a card | M |
| R46 | Small background steps cost throughput, and one-shot calibration drifts 1.6x to 1.7x | slower summaries and imports, or dictation stalls | closed-loop step sizing (16 to 512 tokens, about 80 ms target) seeded by a per-chip calibration; throughput at the 16-token floor measured on a base chip | L |
| R47 | Owner-authored structure locked in `halo.db` if the recovery key is lost | loss of the whole brain | recovery-key check before the first note, Export everything, restore test; the scheduled export (sealed to the recovery key's public key) protects against losing the Mac, not the key | M |
| R48 | Note titles, attendee names or planted files steer Export, Mirror or git writes outside the chosen folder, or a vault symlink pulls private files into the brain | files written into agent configs or dotfiles; secrets indexed | one vault path policy: sanitized filenames, writes under a root descriptor with `O_NOFOLLOW_ANY`, a manifest of what Halo wrote, git tree-entry validation, hostile-name tests | H (risk), M (mitigation) |
| R49 | A loopback external engine forwards prompts to a cloud model, or another process takes its port | note and transcript text leaves the Mac while Halo says it does not | the external engine counts as leaving this Mac (D11): Offline blocks it, never auto-selected, `-cloud` ids refused, unverified cartouche; listener identity recorded (should) | M |
| R50 | macOS text services, rich paste or state restoration move note text off the Mac or out of the container | Writing Tools or Translate send text to a server; HTML paste fetches tracking images; titles in Saved Application State | one text view with Writing Tools, Look Up, Translate and Services off by default, plain-text paste with Halo's own HTML converter, `isRestorable = false` with Halo's own restoration | M |
| R51 | The git history export is broken or huge | owner's export unusable, about 40x disk for loose objects | bare repository with one packfile and idx v2; acceptance test at 10k notes and 50k versions (`du` at most 2x, `git fsck --strict`, `git clone`) | H (risk), M (mitigation) |

---

## 10. Ordered OpenSpec changes for v1

[Model selection](16-model-selection.md) refines the planned Settings, LLM service, model browser and Ask changes. Settings owns installed models and role defaults, the LLM service owns reversible switching, the browser qualifies imports, and Ask selects the conversation model. [Always-on capture and time views](15-always-on-timeline.md) are proposed changes 7a and 16a to 16c (D32, D33). Connected devices and local learning in that report remain future research.

Each change is one `feature/<name>` branch off `develop`, with proposal, specs, design and tasks under `openspec/changes/<name>/`, README.md and CLAUDE.md updates in its tasks, independent review before merge, and archive after merge. "Gate" marks an owner action the change needs. Changes without a dependency edge between them still run one at a time because the repo has one working tree.

| # | Change | Scope | Depends on | Gate |
|---|---|---|---|---|
| 0 | `add-app-scaffold` | (in progress) project, packages, XPC stubs, tooling, CI | none | human checks in its tasks section 13 |
| 1 | `add-project-docs` | commit `docs/research/`, root README.md and CLAUDE.md from this synthesis, `Packages/*/CLAUDE.md`, make the docs guard fail on missing files | 0 | none |
| 2 | `add-dev-signing` | stable development signing identity, Debug bundle id `io.github.camkeith.halo.dev`, Debug-only library-validation exception if still needed, TCC grants survive rebuilds | 0 | none: self-signed local identity (lead decision 2026-12-02, add-dev-signing design.md D1) |
| 2a | `fix-main-window-chrome` | owner-reported fix (2026-12-02), amends the add-app-scaffold main window: the detail ground runs under the floating sidebar and the toolbar with no band or divider (the detail view owns its scroll view); Debug-only whole-window snapshot command (`-HaloSnapshotWindows`, `make snapshots`) reused by every later UI change | 0, 2 | none |
| 2b | `add-website` | owner-requested (2026-12-04) features page as an Astro static site with React islands and Motion, Privacy Policy and Terms rendered from docs/legal, generated tokens.css, AWS hosting by Terraform (private S3, CloudFront with OAC, no access logs), make site, site-build, site-check, site-deploy, website CI | 0 | owner: AWS account; lead: terraform apply and first deploy; remote state; custom domain |
| 3 | `upgrade-toolchain-xcode-27` | Xcode 27.2, mlx-swift 0.33.x, mlx-swift-lm 3.33.0, FluidAudio traits in a local manifest with startup assertions, swift-log unpinned, canary promotion | 0 | macOS 26.6+ or 27.x on the dev Mac |
| 4 | `add-model-store` | model registry, `Models/<repo>@<revision>/`, resumable downloads (`swift-huggingface`), SHA-256 at download and load, readiness state in `ResourceCoordinator`, onboarding download of Ultra and s1-mini | 0 | none |
| 5 | `add-speech-service` | FluidAudio engine in `HaloSpeech.xpc`: Ultra resident, v2 fallback, key-down prewarm, ANE scheduler with dictation priority, batch and sliding-window ASR, PCM over XPC, SpeechTranscriber fallback, explicit language setting, latency signposts | 4 | none |
| 6 | `add-permissions-onboarding` | three OS-regime flows, mic, Input Monitoring, Accessibility or SAPO with live scope detection, health checks and Diagnostics panel, first-run model download and "hold Fn and say hello"; local Try it test with measured latency (in-window Fn or Control and Option, no Input Monitoring needed); microphone proof with a Bluetooth notice; meeting audio moved to row 16 | 2, 5 | none |
| 6a | `add-model-self-test` | owner request (2026-12-07): after each verified install, and once after an OS or app update invalidates the Core ML cache, Halo checks the model runs on this Mac in the background (speech: a fixed sentence spoken by a macOS voice into memory, no microphone; cleanup: a fixed text through S1-mini on the cleanup path), never while dictating or in Try it; the onboarding ledger and Settings › Models show queued, checking (motion and an elapsed timer) and `ready · 0.07 s` states; a failure says so in plain words with Check Again; Automatic routes speech around a failed engine, with a Parakeet v2 or Apple Speech fallback; Try it and dictation use what passed | 6, 11 | `make g0` with this change built (D21), deferred to the lead's idle-Mac run |
| 7 | `add-dictation` | `HaloPlatform`: listen-only hotkeys, mode state machine (push-to-talk, toggle, hands-free lock), prepared audio capture, pause semantics, scope-aware insertion engine, paste-last and copy-last, insertion conformance harness, persisted dictation language setting (default en; the per-session language contract exists from add-speech-service); system-wide try-it step (hold Fn in another app, text inserted) after onboarding's Try it; the mic picker added to onboarding's Microphone step; also implements launch at login under Settings › General. Shipped as add-dictation; real-app acceptance remains open | 5, 6 | none |
| 7a | `add-capture-hub` | shared microphone input and independent readers: one `CaptureHub` (`AVAudioSinkNode`, never `installTap`), 30 s in-memory history, readers from their own start instant, finish through the key release instead of the 100 ms tail; dictation, onboarding and the Settings meter moved onto it | 7 | paired dictation regression check: the synthetic in-process paired run passed on the hub that ships, after both review rounds (2026-12-06, end of speech to inserted about 92 ms lower at p50, no metric slower; add-capture-hub design.md Records, task 9.4 run 4); the real-microphone paired run and the real-app paired, indicator and lifecycle runs are pending the lead's idle-Mac run |
| 7b | `add-app-settings` | Settings panes that have data today: General, Dictation, Models (installed speech and cleanup models, the dictation engine choice, fit in words, storage), Privacy, Advanced and About; the website's Privacy Policy and Terms bundled and opened inside Halo; off-Mac links open in the browser and say so; the thick hourglass at 24 pt or larger. No Meetings, Notes, Ask, search or leaderboard pane. A later change adds its own Settings rows with the feature | 7 | none |
| 8 | `add-floating-bar` | the NSPanel that renders `DictationState` with the thick-ribbon hourglass (owner 2026-12-04): listening fills from the bottom with smoothed loudness, writing is an ink-3 hourglass with one gold figure-eight streak after 150 ms, ready fills the lower lobe and turns 180 degrees in 240 ms, paused freezes and fades to ink-3 with a pause badge; VoiceOver labels, Reduce Motion stills, Pause. Hide's three durations, drag, sounds, screen-share detection, the full-screen Space spike, the onboarding plate draw-on and the notch stay out of this change (the notch is `add-notch-island`); the plate's live states shipped in 8a (`onboarding-live-mark`), while the plate's warming-up draw-on stays deferred. Still on this row, and not in this change: the Insert into original app choice after a focus change, up to four bindings, mouse buttons, rebindable Esc and ducking (open question 2), and Undo after Esc pastes the retained transcript. DictationController owns VoiceOver announcements | 7 | none |
| 8a | `onboarding-live-mark` | owner request (2026-12-07), follow-up to add-permissions-onboarding and add-floating-bar: the onboarding plate uses the floating bar's live hourglass through one shared `LiveMarkView` (any ribbon height) while the Microphone step or Try it listens (listening fill with loudness, the 150 ms hold and writing streak, the ready lower lobe and 240 ms turn held with the result, ink-3 on a failed attempt, Reduce Motion renditions at the plate's size); the Microphone step's tick ruler becomes the live mark plus one status row (Too quiet, Sounds good, Too loud, from `MicrophoneLevelTracker` beside `MicrophoneCheck`; Too loud holds the advance); Settings keeps its ruler; the notch island keeps its own renderer until owner decision 20 | 6, 8 | none |
| 7c | `add-onboarding-shortcuts` | Shortcuts step between Try it and Any app, with key testing, practice and conflict fixes; Control and Option as a fourth dictation key and the first-run starting key when the Globe key acts or the attached keyboards are known to lack Fn (Fn otherwise); Help › Keyboard Shortcuts (⌘/) and key labels in the menu bar menu. `add-command-mode` defines its chords relative to the chosen key and resolves Ctrl+Opt+digit against a held Control and Option dictation key | 6, 7, 7b, 8 | none |
| 9 | `add-local-store` | `HaloData`: GRDB fork plus SQLCipher, keys, recovery key, group container (or interim dev root), schema v1, FTS5 secure-delete, encrypted audio frames, retention and crypto-shredding, CI binding checks | 0 | Team ID for the shipping layout |
| 9a | `add-change-journal` | `HaloData` journal core: change sets with message templates, undo states and expiry, field-level changes referencing note versions, content-addressed section manifests with ref counts and pins, per-section first-written times (`section_seen`), note versions with thinning and change-set expiry, taint run lists carried through three-way merge, three-way-merge Undo and journal-level Undo by `turn_id` (tested on synthetic change sets), Trash with 30-day purge, Delete now and the retention-expiry exception, purge precedence over every Undo pin, Remove from history, the derived-data registry interface and walker (each later change registers its own kinds), As of reads of note text, storage report and cap; journal tests (Undo restores byte-identical state; owner edits after an agent edit survive Undo; a standing purge test that lists every table in `sqlite_master` and greps the decrypted database; thinning frees the expected storage and leaves no unreferenced blob) and a restore test of notes and versions with the recovery key | 9 | none (interim dev root) |
| 10 | `add-dictation-history` | Dictations section, raw vs cleaned, Undo AI edit, audio replay and retry, crash journal and recovery, fineness line, retention settings. Note (add-library-views D2, D18): merges into `develop` before row 15, because it is the non-Debug writer of dictations that Home and Dictations need; it supplies the Dictations section root through row 15's `.section(.dictations)` owner seam and its dictation view through `.item(.dictation, id)`, and reuses row 15's Copy on dictation rows; in the combined window its list filters with the toolbar query and Return pushes the detail | 8, 9 | none |
| 11 | `add-dictation-cleanup` | rule pre-pass, custom llama.cpp CPU build, s1-mini profile pinned by commit and SHA-256, guard and fallback, per-app bypass, casing and spacing pass, six European language rule sets, cleanup 83-case harness; the dictation non-interference harness `make g0` in `Evals/dictation-load/` (a Debug fixture feed through the real capture-to-insert path, the paired A/B runner and report, the idle and a pluggable load condition), which every later change that adds background work runs before merge on the M4 Max | 5, 7, 10 | none |
| 11a | `add-asr-benchmarks` | owner-requested (2026-12-07) reproducible ASR benchmark suite in `Evals/asr-bench/`: the Open ASR Leaderboard's four public, commercially usable English default sets (AMI-Cleaned, Earnings22-Cleaned-AA-chunked, Voice Arena Monsoon en-IN, Voxpopuli-AA-Cleaned) pinned by revision and SHA-256 with their licenses; an opt-in runner that drives the real speech engine (Parakeet Ultra) and the cleanup pipeline; a standard-library scorer with the leaderboard's vendored normalizer and a port of its compound-aware edit distance, proven equal to upstream by goldens; per-set WER and RTFx; the end-to-end latency protocol (idle-Mac run deferred to the lead); the website Benchmarks section and the How Halo is measured page; the dictionary-recall follow-up with 1,000 saved terms after 12 | 2b, 5, 7, 11 | none in this change |
| 12 | `add-personalization` | dictionary, aliases, snippets (variables should), CTC boosting `cbw 1`, snap pass, screen names from the single AX read, auto-learn A/B/D, visible undoable replacements; dictionary, alias and snippet edits are written through the change journal | 11, 9a | none |
| 13 | `add-llm-service` | `HaloLLM.xpc` `ModelManager`, mlx-swift-lm and HF bridges, tier detection, admission control, shedding ladder, cache limits, priority scheduler (interactive preempts background at command-buffer boundaries), closed-loop background step sizing (about 80 ms per step, 16 to 512 tokens) seeded by a per-chip calibration of prefill and decode rates with a discarded warm-up pass, one `latency` signpost per step, the `DictationGuard` GPU submission gate subscribing to `DictationSignal` keyDown and settled events, the GPU load conditions in `make g0`, default tier models; from report 16: the Language models rows in Settings › Models (the budget line and the installed rows ship; the Download row, the Best for this Mac block and Use as Main Model... stay gated off until the first consumer turns the offer on), the switch transaction with rollback, beside or borrow for a second model, Halo's own bounded loader, the headless Swift gate runner and `make catalog`, the bundled catalog and its ranking, the Best block, catalog downloads (one at a time, pause and resume), the quick check (stages B, B0 and C) and speed check after each download, verified stamps, and stage D Ask and notes probes for the bundled catalog models | 4, 7, 11 | 3 preferred (3.31.4 works for dense Qwen) |
| 14 | `add-model-browser` | HF search (`filter=mlx`), owner-added models and their qualification gate stages A to D (stage D for the bundled catalog models is row 13's), the model details popover, capability records, cleanup profiles, per-role badges, external OpenAI-compatible engine (should), which counts as leaving this Mac (D11): refuses `-cloud` model ids, an enable dialog that states a local server can forward prompts to a cloud service, the listener's process and signing identity recorded and re-confirmed when they change (should) | 11, 13 | none |
| 15 | `add-library-views` | main window IA with the brain-first sidebar (Home, Ask, Notes, Meetings, Dictations, People, Graph, Action items, Inbox as ⌘1 to ⌘9, then Library and Sources) and its `DESIGN.md` and 5.2/5.5 amendments; view modes Timeline (with the shared `Lens` and an "All kinds" option on Home), List, Calendar, Board; no separate Timeline section; FTS search with operators (⌘⇧F); ⌘K palette; ⌘O quick switcher; folders and nested tags (must); Trash view; the notes editor moves to 15a. Calendar mode ships week and month as today; 16a extends it to Year, Month, Week and Day grains, the coverage line and the Lens split (shared range, mode, people, tags and query; kinds and sources per surface); reserve ⌃⌘G, ⌘← / ⌘→ and ⌘+ / ⌘− in the collision check. Note (add-library-views D2, D4): Board ships with row 17's Action items, not here (⌥⌘4 is reserved for it); Notes, Folders, Tags, Trash and ⌘O are built here but stay hidden until 15a can create a note, and a section is drawn only when its feature has shipped. Note (`improve-timeline`, owner request 2026-12-07, a follow-up to this row): the library's Timeline becomes a chronological rail (older above, opening on the now line, paging older days in as you scroll up, marks by kind on a connected line, gap markers, a 370 ms live arrival), Home's header moves above the Lens bar, and the Calendar header puts previous, Today and next beside the title with the small Week and Month control on the trailing edge | 9, 9a, 2a | none |
| 15a | `add-notes-editor` | new `HaloNotes` package (Halo Markdown profile on pinned `swift-markdown`, link and tag extraction, templates); TextKit 2 editor in `HaloUI` with styled source mode and a Reading view, gated at typing p95 under 16 ms on 50k words, with a per-keystroke rule (only the edited block is re-scanned on the main thread); one shared `HaloTextView` (Writing Tools, Look Up, Translate and Services off by default, plain-text and attachment paste with Halo's own HTML converter, `isRestorable = false`); paste provenance (pasted or dropped text from outside Halo is third-party unless marked "Mine"); wikilinks with autocomplete, heading and block links, rename-safe; `@` mentions; image embeds (must) and note, block and transcript-span embeds (should); backlinks; unlinked mentions by title and note aliases; nested tags; typed properties; daily note; dictation with no text field also appends to the Today note (must); templates (journaled); slash commands; outline; find and replace; checkboxes to action items; `Attachments/` with per-file AES-256-GCM (backed up); the editor `NSUndoManager` bridge to the journal; per-note history with diff, restore, As of and named versions ("Save version...", ⌥⌘S); taint runs as an editor attribute; remote resources only on a click; `graph_node`, `edge` and `edge_evidence` with bi-temporal fields, layer A note edges (links, link-valued properties, ghost nodes) serving backlinks and As of links; hover preview, callouts, footnotes, neutral highlight token, Smart collections, bookmarks, window tabs, Open in new window and note-beside-note split (should); round-trip test first; `make g0` before merge; `Packages/HaloNotes/CLAUDE.md`. Note (add-library-views D11, the tag contract): an owner-assigned tag becomes the note's front-matter `tags` property; 15a migrates row 15's `note_tag` rows into front matter once, then `note_tag` is only an index rebuilt from body `#tags` and front-matter `tags` on every note write; row 15's tag write API (`tagNotes`, `untagNotes`, `renameTag`, `deleteTag`) and the journal's `tags` field are provisional and 15a owns their final shape as journaled body edits; folders stay canonical in the `folder` table and 15b maps them to directories; 15a adds `notes`, `folders`, `tags` and `trash` to `LibrarySectionRegistry.shipping` and re-renders the library snapshots | 9a, 10, 11, 15 | none |
| 15b | `add-notes-vault` | Import Markdown notes (an Obsidian vault or any Markdown folder, including Apple Notes' per-note Markdown export with same-named attachment folders; third-party unless marked "my own writing", covering the files present then; clipped notes stay third-party) and Export as Obsidian vault (must; meetings and transcripts export once 17 lands, layer E relations as link-valued properties once 18a lands; re-export removes files of purged notes) with an "Include history as a git repository" checkbox (must: a bare repository with one version 2 packfile and idx v2 from the pure-Swift object writer; acceptance test at 10k notes and 50k versions); Export everything (JSON Lines plus Ask threads as Markdown, tables added by later changes); the vault path policy (filename mapping, `O_NOFOLLOW_ANY` writes under a root descriptor, a manifest of written paths and hashes, git tree-entry validation) with hostile-name tests; Sources section; the first-run "Build your brain" sheet with Markdown import, a "Bring in Apple Notes" link and the recovery-key check; a scheduled export for owners without Time Machine, sealed to a public key derived from the recovery key (should); synthesis 8.3 and 8.9 amendments; `make g0` before merge | 11, 15a | none |
| 15c | `add-notes-live-preview` | live preview (syntax hidden off the caret line) behind its TextKit 2 spike, at the same typing p95 gate; nothing depends on it; if the spike fails, v1 ships source mode and Reading view | 15a | none |
| 15d | `add-linked-vault` | after the folder-access spike: Mirror to folder (one-way, `.noindex` default, outside-edit review cards, deletion propagation, no git history) and a read-only Connected vault source (new or changed files third-party until reviewed; FTS and layer A edges only until 18 and 18a), both under the vault path policy with their own hostile-name tests (should) | 15b | none |
| 16 | `add-meeting-capture` | process tap plus mic, two tracks, device changes, power assertion, detection and notification, consent, EventKit calendar, bar meeting mode, live captions, echo handling, post-meeting batch pass, offline diarization; Calendar entitlement (`com.apple.security.personal-information.calendars`) and `NSCalendarsFullAccessUsageDescription`; an "in person" meeting flag (Me-track taint); the calendar series key (`calendarItemExternalIdentifier`) and occurrence date on meetings; the meeting-audio crypto-shred exception to Delete now; meeting titles and speaker names written through the change journal; `make g0` with capture as a load; Meeting audio permission step at first meeting use; write `time_index` and `activity_hour` for meetings and backfill them once 16a exists; reuse 16b's call detection (any non-Halo app process with running input and output on an output not known to be headphones) or, if 16 lands first, build it and let 16b reuse it; meeting start and stop as events the always-on machine consumes; the meeting mic track as a 7a hub reader; the meeting session replaces the always-on standing session while it records; P3 for meetings and always-on episodes share the class and never start during P0 or P1; `meetingLive` and `meetingRepass` in the scheduler | 5, 7a, 8, 9, 9a, 11 | 3 (Diarizer trait) |
| 16a | `add-time-views` (proposed) | the three metrics (Recording time, Speech heard, You spoke); `time_index`, `activity_hour`, `segment_day_rowids` recomputed per key with `REPLACE` after every write, settle, purge and expiry, registered in the derived registry (backfill for existing dictations, notes and change sets; meetings once change 16 exists); Calendar grains Year (owner-quartile shading), Month, Week (seven columns), Day; Timeline cue rows with one fold row per day; Moment (compact and full width) with Read the day (⌘↓ / ⌘↑); date links and "Show day" on every item header, "Read the day" on the Day page header, "Export moment..." behind device-owner authentication; Home's now divider (shipped by `improve-timeline` as the rail's now line) and live row (Recording or Paused with Resume, once 16b exists); the Day page at full width with the inspector's Day (read-only note with Edit and the "Write about this day..." placeholder that opens the full-width editor), Item (per-kind previews), Ask (hidden, with "Ask about this day" and ⌘J, until change 19 exists; 19 adds them) and Info tabs, the axis with edge stubs, distinct Asleep and Off marks, and the virtual daily note for past dates (created on first keystroke), "Show day" on daily notes; one label per kind (Meetings, Events, Heard, Dictated, Written, Ask, Halo did, Marked), all eight as chips at every grain with "Include media"; the Week and Month marks (/ paused, x not kept, z asleep, blank off); Ask points and external tool runs on the "Ask and Halo did" lane and as ledger rows, read from the agent log (backfill from 19); grain control, ⌃⌘G Go to date, ⌘← / ⌘→, pinch and ⌘+ / ⌘−; the shared timeline strip component (`TimeStrip` in `HaloUI`, Swift Charts, brush, presets; its During and As of control shown only under Graph) docked under Timeline and Calendar, with the Swift Charts brush spike run first (moved from 19a's spike list); the Lens split (shared range, mode, people, tags, query; per-surface kinds); the weekly recap (totals only), On this day (opt-in) and search heat; auto-sections for Meetings, Dictated, Written, Ask, Halo did (rendered views with taint runs, never note body); Shade by defaults to Items until always-on has ever been enabled, and "you spoke" is hidden until the speaker-label acceptance in report 15 passes; density tokens and contrast pairs; a DESIGN.md amendment under Sidebar and view modes and Meeting list: the day ledger on the time ribbon; time chips in search with rowid-range execution; VoiceOver rotors and `AXChartDescriptor`; snapshots of every grain in light and dark; no Coverage lane or line until always-on has ever been on; **merge gates:** backfill existing items without duplicates, and rollups match their source rows after edits, deletion and daylight-saving transitions ([15-always-on-timeline.md], Time views) | 15, 15a | none |
| 16b | `add-always-on` (proposed) | standing capture source, visible state, pause and forget | 7a, 16a | dictation latency, power and crash-safe deletion |
| 16c | `add-voice-labels` (proposed) | **must:** per-episode community-1 diarization at P3 through `alwaysOnPost` one ANE call per job (one segmentation call or one embedding inference; per-call time per chip class, with a D21 amendment if p99 exceeds 100 ms), clustering with stop points every 10 ms, owner voice profile from hotkey dictations (opt-in, per device), length-aware thresholds and cohort normalization, You / You? / Voice A, merge and Rename voice (bound to People, with autocomplete, a confirmed Person and a journal row, once 18a has landed; until then named inside the moment only), "Remember voices I name" per-person opt-in (`NamedVoice`, which the synthesis §5.1, §5.6 and §8 item 7 amendments move into v1), the live owner check on CPU-only compute units (one 3 s embedding every 30 s, discarded at once) for the display-sleep hold (capped at 30 minutes) and the away rule, centroids in `Voices/voices.db` outside backup, with its enable-sheet and Settings line, diarization, clustering and gist checks, and the voice-profile checks for the away rule (speaker-label acceptance in [15-always-on-timeline.md]: attribution on mixed voices and media, uncertain labels preserved, attributed speech cannot start a tool action), "This was me" in the speaker gutter, "Delete everything bound to <Person>" (with 18a), the Overheard retention row turned on, LLM titles and gists at P5 (on the meeting summary contract once 17 has landed) (titles tainted like gists, the 8 GB rule), the Overheard gist with its banner, the switch of the cue rule to the Conversation and Notes-to-self kinds, speaker, media and boundary checks (boundary F1 at least 0.8; that same speaker-label acceptance). **should:** the Day summary; "Find my follow-ups" (when 19 has landed). **should (also):** Owner-only mode (per-episode ephemeral key, staging-only live text, P3 at close, the settle hold, gated on that speaker-label acceptance, with a residue test that staging-only text and the ephemeral key are gone after close) and the optional tap reference for exact media labels behind the System Audio Recording grant. That reference may land after 16b; labels stay "Unlabelled" until that speaker-label acceptance passes on the owner's Mac | 16b, 13 | 3 (Diarizer trait) |
| 17 | `add-meeting-notes` | incremental prefill, templates, summary with decisions and action items, Swift date resolution, citations, summaries versioned through the change journal, Notes/Summary/Transcript tabs, split mode, export Markdown and PDF, Action items Board; the Notes tab is the notes editor; decisions, action items and transcript segments get stable block ids; summaries, decisions and action items carry the taint of their source spans and are written as layer C edges into the `edge` table from 15a (tainted edges never auto-close owner edges); Redact on transcript segments; G0 conditions 2 and 4 before merge | 13, 15a, 16 | none |
| 18 | `add-context-retrieval` | rescue the graph QA harness into `Evals/brain/` first; embeddings (EmbeddingGemma 2, Qwen3-Embedding fallback), chunking of notes by section and transcripts by turn windows, hybrid retrieval with RRF and recency, Accelerate vector search, query time parsing and window filtering on section times, closed chunks for text that exists only in retained earlier versions (FTS only, queried on history cues, As of or "Include earlier versions"), a resumable first-launch embedding of everything written before this change, `search_memory` with citation ids, related-notes panel; brain QA harness with gates G1 to G3, Corpus S nightly and Corpus R from a local make target only, with a lint guard over `.github/workflows/`; `make g0` before merge | 13, 15a, 17 | 3 if EmbeddingGemma 2 needs mlx-swift-lm 3.33 |
| 18a | `add-knowledge-graph` | entity, alias, email (`entity_email` with source and confirmed flag), mention, co-occurrence, `activity_day`, distinct-pair and suppression tables; layers B (gazetteer and `NLTagger` mentions, co-occurrence, `activity_day`) and E (owner and agent edits) on the `edge` table from 15a; ATTENDED and MEMBER_OF and a 12-month Calendar backfill as layer A, with one Event node per calendar series and Meeting to Event identity (`OCCURRENCE_OF` for recurring meetings); deterministic resolver with unconfirmed attendee and import addresses and unconfirmed aliases; review Inbox with daily batching, address-conflict and alias-collision cards, and rules; People and Organization pages with state timelines; single-valued supersession; state cards and graph tools; unlinked mentions upgraded to the alias index; first-launch seeding of entities and layers B and C from existing notes; Calendar history and Contacts in the "Build your brain" sheet; Contacts entitlement and usage string; gates G4, G5; `make g0` before merge | 15b, 18 | none |
| 19a | `add-graph-view` | Metal renderer (edges, SDF shapes including the Event outline capsule, Action item and Place, label atlas, display link only while moving), layout engine with persisted Web positions and Strata y from the committed window (settles on commit), pins and a progressive first-open layout from a resident snapshot, Strata and Web, global and local modes, one slot per calendar series, only the owner node hidden by default with frequent attendees' weak edges culled until hover and "Hide hubs" opt-in, edge type and validity on hover, inspector mini graph, timeline strip (histogram, brush, presets, During, As of; Play as a should), filters, highlight, saved views (should), search to focus, Connections with provenance anchors, canvas edits through the journal, Graph as list, VoiceOver, Reduce Motion paths, graph mode of the Timeline view mode, Show in graph from notes, meetings and people; `DESIGN.md` amendment; spikes first (Metal in the real window, labels, parallel tree build, Charts brush, 200 VoiceOver children); `make g0` before merge | 18a | none |
| 19b | `add-graph-suggestions` | layer D: name-based, quote-first extraction with an `edgeCap` parameter, a re-run of window size (0.7k and 1.4k tokens) and cap (10, 20, none) first, constrained decoding (or a measured parse-failure rate of 2 % or less on 3.31.4), `claim` staging (raw extractor output, never displayed), suggested edges with Accept and the Hide suggestions filter, the calibration hookup under the D14 rule, gate G9 on the shipping path (should); `make g0` before merge | 13, 18a, 19a | 3, or the measured 3.31.4 failure rate |
| 19 | `add-agent` | `HaloAgent`: `AgentRunner` actor with a persisted segment log and background turns; Ask landing, composer (scope, mode, `+` menu, paste provenance), evidence-first row (FTS first), static thinking timeline, quantified tool rows, span citations with the same-turn rule, hallmark only for answers from `HaloLLM.xpc`, branches, history and thread retention, Stop; the full read toolset and a write tool for every journaled write the owner UI can make, except a listed floor (a unit test enforces it), with autonomy by reversibility (journal, inline diffs, Undo, Undo turn in the turn footer, Trash); `intent_ref` from typed or dictated spans with bound proposals; effect classes computed from the change set (additive, overwrite, destructive, control-plane, external) with target grounding, control and destination arguments, taint propagation in agent writes, control-plane rules for snippets, dictionary, aliases and template bodies; Calendar and Contacts writes as external effects with key-scoped encrypted snapshots and their entitlements (Reminders writes arrive with the v1.1 Reminders source); `resolve_recipient` over owner-grounded addresses only; per-tool autonomy with destination-bound in-memory grants (Ask once per destination in this conversation, 60-minute idle expiry, never inherited by branches or background turns), the Ask first-open sheet that discloses the full-autonomy switch, conditional trust copy, and the agent security floor; the `DESIGN.md` Agent chat amendment; Review edits mode; Thorough without a reranker and the 27B swap on 48 GB+; strict and 2020-12 validation; deep search with content-free notifications and modules (should); harnesses A1, A2, A3, A4 and G6; `make g0` before merge | 12, 18a | 3 preferred (mlx-swift-lm 3.33.0 reasoning, interrupt, steer, fork); fallbacks documented |
| 19c | `add-graph-ask-link` | Ask about selection (⌘J), Show in graph on answers, Graph as list multi-select into Ask, A3 and G6 cases for the hand-off | 19, 19a | none |
| 20 | `add-mcp-host` | swift-sdk `rel/1.0.0` host, PATH resolution, managed installs, disclaimed and Seatbelt-wrapped spawning, child ledger, router, `mcp.json` import, OAuth (CIMD, DCR, tokens), Offline switch; every MCP tool defaults to the per-tool autonomy setting (Ask once per destination in this conversation); "networked" is decided from facts Halo can verify (remote transport, network allowed in the server's Seatbelt profile, a curated entry), never from `readOnlyHint` or `openWorldHint`, and every call to a networked tool is an external effect; only non-networked tools marked read-only by a curated entry or the owner may be Always allow; results are third-party; the after-taint ask is kept and a tainted turn never reaches a networked tool without a card | 19 | Team ID for associated-domain OAuth callback (loopback fallback works without) |
| 21 | `add-command-mode` | Fn+Ctrl command chord, EDIT/ASK router, Transforms with Ctrl+Opt+digit, streaming diff preview, guard, revert record, rewrite harness | 7, 13 | none |
| 21a | `add-brain-voice` | floating bar target "to Today" or "to note..." and a recordable shortcut; Command Mode ASK answered by Ask's read tools with a cited popover from the floating bar and "Open in Ask" (the notch popover arrives with 22); the "Build your brain" sheet offers the dictation ingestion allowlist (off by default); `make g0` before merge | 8, 15a, 15b, 19, 21 | none |
| 22 | `add-notch-island` | (proposed) notch surface for the same state machine. Band levels, gate edges, processing estimate, meeting and Hide state still need providers | 8 | none |
| 22a | `improve-notch-island` | Owner request (2026-12-07): wrap the hardware notch, use icon tools, and add hover reactions and spring motion. Halo notices and tools only. Supersedes row 22's geometry, dial and notices | 8, 22 | none (device runs and owner checks listed in its tasks) |
| 22b | `fix-secure-field-history` | lead security fix (2026-12-07), amends add-dictation, add-dictation-history, add-dictation-cleanup, add-notch-island and improve-notch-island: a dictation whose target is a password field (at key-down or at release, including a hands-free session that ends in one) is refused before cleanup and discarded everywhere (no history row, audio, staging journal or last transcript), with the notice "Not typed into a password field, and not kept." | 7, 10, 11, 22 | D2 confirmed 2026-12-08 |
| 23 | `add-external-surfaces` | `HaloLink` broker, `halo` CLI and MCP shim, I/O-peer consent, client tiers, read-only tools, App Intents actions, opt-in Spotlight titles | 17, 18 | Team ID (code-signing requirements) |
| 24 | `add-release-pipeline` | Developer ID, provisioning profile with app group and keychain groups, notarization, DMG, Sparkle appcast, third-party notices, peer code-signing requirements on XPC; revisit the `blob/develop` links to LICENSE and LICENSING.md (About, website footer, Terms) once `main` carries releases | 9, 2 | Apple Developer Program |
| 25 | `add-gpu-test-workflow` | nightly self-hosted M4 Max job that schedules the existing `make g0` from change 11 and runs model, GPU and latency regression harnesses, the brain QA harness on the synthetic corpus only (G1 to G6; G9 is added to this schedule by 19b itself when it ships), A4 per tier, Ask latency and citation audits, graph renderer frame times, and dictation non-interference (G0, all four loaded conditions); a base-chip runner joins when the owner provides one; never on `pull_request`, never the owner's real corpus | 13, 18, 18a, 19, 19a, 19b if shipped | self-hosted runner registration |

Also planned but small, slot anywhere after 0: `add-design-contrast-check` (token contrast test, `DESIGN.md` vs `tokens.json` comparison), and `add-license` (done 2026-12-07: LICENSE, LICENSING.md, CONTRIBUTING.md, the Terms, About and the website footer).

Release: after 25 and QA, cut `release/0.1.0` from `develop` to `main`.

---

## 11. Owner decisions (defaults adopted so work can continue; override any of them)

| Decision | Default adopted | Why |
|---|---|---|
| Apple Developer Program enrollment | assumed yes before change 9 ships its final layout | required by data protection, signing and distribution |
| macOS and Xcode upgrade on the dev Mac | upgrade to macOS 27.2.1 (or 26.6+) and Xcode 27.2 before change 16 | also gives a macOS 27 test target |
| LICENSE | PolyForm Small Business License 1.0.0 for Halo's own code, commercial license for organizations that do not qualify; decided by the owner 2026-12-07 (`add-license`). Still open: the commercial license terms and contact, the contributor license agreement | owner's IP; free for individuals and small businesses, paid for larger organizations |
| Recovery key | ThisDeviceOnly key plus a user-held recovery key; losing both loses the library | strongest local protection |
| Meeting audio retention | 30 days, text kept | balance of retry ability and exposure |
| Dictation history retention | 30 days | [gap-local-data-protection §9.5] |
| Private disclaim API for MCP children | use it, with runtime check and fallback | only measured way to stop TCC inheritance |
| v1 language promise | English, plus de, fr, es, pt, it, nl; others beta | measured |
| Sparkle update checks | on, with a setting to turn off | security updates matter; disclosed in Privacy |
| Pre-roll ring buffer | off by default (keeps the mic indicator on) | privacy |
| Claude Design "Design System" artifact publish | pending owner approval | earlier publish attempt was blocked |
| Base-chip test hardware | get or borrow an M1 8 GB and a base 16 GB Mac for the base-chip G0 arm (must pass before `release/0.1.0`) and the nightly G9, graph frame-time and Ask latency runs; until then base-chip budgets are marked at risk | every tier budget below 32 GB depends on it ([14 §9]) |
| Layer D (LLM-extracted relations) per tier | Layer D: never on 8 GB. On 16 GB and up, display-only suggestions run by default when (a) this Mac's calibration predicts at most 5 minutes of LLM per meeting hour and (b) its chip class has a passing G9 run. At release that is Max-class only, from the M4 Max G9 run in change 19b (repeated nightly by change 25); Pro-class Macs need their own run first. Everywhere else, the experimental switch shows this Mac's predicted cost. Never in retrieval until G7 and G8 pass | measured 110 to 180 s per meeting hour on the M4 Max, 7 to 24 min on base chips: a visible scope cut against "complete brain" on small Macs ([14 §6]) |
| Autonomy for external or irreversible agent effects (networked MCP calls included) | Ask once per destination in this conversation (in-memory grants bound to one destination, expiring after 60 idle minutes or a relaunch); one switch for full autonomy, disclosed on the Ask first-open sheet | owner wants autonomy; effects Halo cannot fully undo keep one confirmation per destination |
| Rewrite autonomy on 16 GB | Review edits marker until the 4B passes A4; structural writes autonomous | 4B: 83 % S2, 6.2 % major rewrite errors |
| Imported vault taint | third-party unless marked "my own writing" (per vault or folder); clipped notes always third-party | blocks laundering through imported text |
| Attachments in backups | backed up; crypto-shredding of deleted attachments bounded by backup retention | attachments are note content |
| Calendar history backfill | 12 months | timed people graph on day one, no LLM |
| History retention | 24 h all, 30 days hourly, then daily; agent change sets pinned 12 months or until the object is purged; 2 GB cap counting referenced blobs | stated Undo horizon, bounded storage |
| Ask thread retention | Keep (1 year, 90 days, 30 days available) | complete brain; purge scrubs quotes |
| Thorough with Qwen3.8-27B | opt-in on 48 GB+, explicit swap, unavailable during meeting capture or a dictation | one resident model (D10) |
| Mobile capture and multi-device | out of v1; later an owner-controlled sync of an encrypted export or the Mirror folder | fully local, no Halo service |
| Two-way vault | off in v1 (read-only Connected vault), v1.1 behind a spike | sync engines corrupt vaults when wrong |
| Contacts seeding | offered from People and the "Build your brain" sheet, not onboarding | third-party PII, all-or-nothing on macOS |
| Ask greeting name; sidebar order and shortcuts | macOS full name's first word; brain-first order with ⌘1 to ⌘9 (Inbox ⌘9), ⌘O, ⌘T | no extra prompt; the request centers the brain |
| External engine | counts as leaving this Mac: blocked by Offline, never auto-selected, `-cloud` ids refused, "leaves this Mac: unverified" | Halo cannot verify where a loopback server runs its model (D11) |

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
| [17-notch-island-v2.md](17-notch-island-v2.md) | notch island v2: exact notch wrap, icon dial with hover captions, hover and spring motion, Halo's own notifications and tools | basis of `improve-notch-island`; replaces the v1 geometry, dial and notices of report 13 |
| [14-second-brain.md](14-second-brain.md) | notes like Obsidian, git-like history, temporal graph RAG with a timeline-filtered graph view, the CoffeeGPT-style writing agent, privacy, gates, the 3-lens review, the extraction density re-run and the independent audit | D1, D9 to D11, D13 to D15, D19, D21, D26 to D31; sections 2.3 to 2.7, 5, 7 to 11 |
| [15-always-on-timeline.md](15-always-on-timeline.md) | Standing recording source and time views, forgetting, and future local learning | D32, D33; changes 7a and 16a to 16c; connected devices and local learning remain future research |
| [16-model-selection.md](16-model-selection.md) | Proposed model selection, qualification, switching and discovery | proposal for Settings, the LLM service, the model browser and Ask |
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
