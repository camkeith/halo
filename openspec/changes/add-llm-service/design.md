# Design: add-llm-service

## Context

What exists on `develop` (1687d7b), read 2026-12-06:

- `Services/HaloLLM/main.swift` calls `ServiceHost.run(kind: .llm)`: the service answers the ping only. `Packages/HaloML/Sources/HaloLLMEngine/MLXLink.swift` imports MLX so its `default.metallib` lands in `HaloLLM.xpc` (smoke check 7). `ModelManager.swift` is a stub actor that runs one closure at a time with interactive before background, tested by `ModelManagerTests`.
- `Packages/HaloML/Package.swift` pins mlx-swift 0.31.4 exactly (0.31.5 and later need swift-tools 6.3) and FluidAudio 0.18.5. `HaloLLMEngine` depends only on `MLX`.
- `HaloCore`: `ModelSpec` (not `Codable`), `ModelRegistry` (`parakeetUltra`, `s1MiniQ4KM`, `parakeetV2`; `all`, `onboarding`), `ModelVerifier` (full streamed SHA-256, no pause point), `ModelStoreLocation` (interim root `~/Library/Application Support/io.github.camkeith.halo/Models`), `HardwareModelTiers` (tiers from `hw.memsize`; the tier default ids `qwen4B`, `qwen9B`, `qwen35B`; 24 GiB maps to the 32 GB tier, per report 16), the speech contract and `SpeechServiceClient` (the pattern this change copies), `HaloLog.llm` and the `latency` signposter.
- `HaloModels`: `ModelStore` (verified staged downloads, one rename to install), `ResourceCoordinator` (`@MainActor @Observable`, a fixed `models` list from init, readiness `missing`, `downloading`, `verifying`, `ready(URL)`, `failed`; install, cancel, verify, remove, redownload; `refresh()` hashes every installed model at launch).
- `HaloPlatform`: `DictationController.signals()` publishes `DictationSignal` (every `keyDown` has exactly one `settled`, no text). Its CLAUDE.md already says "DictationGuard opens its protection interval at keyDown and closes it at settled."
- `HaloUI`: `ModelsSettingsViewState` and `ModelsSettingsView` (speech rows, cleanup rows, storage, the "Downloads leave this Mac: huggingface.co." line, checkbox rows for models not yet downloaded). The pane comment says "Language models, search and the leaderboard are later panes' rows."
- Nothing named `DictationGuard` exists; `make g0` does not exist (`add-dictation-cleanup`, row 11, is in flight with no commits on its branch).

Sources: synthesis D9, D10, D11, D21, D24, sections 2.4, 2.5, 7 and 10 row 13; report 16 and its long-form working draft (cited below as "models design §n" for provenance only: the draft is not committed, so every decision this change takes from it is restated in full in this file, and task 12.6 adds this change's delivery list to report 16 and amends synthesis rows 13 and 14 to match); gap-whole-stack-budget-min-hardware sections 2.5, 2.6 and 4; gap-local-llm-agent-summary-eval sections 2.1, 2.2 and 6; gap-hf-model-swap-qualification section 4; 05-local-llm-hf; 11-inference-engines; the lead brief of 2026-12-02 and the wave notes of 2026-12-06. Where the brief and the synthesis differ, the synthesis wins (the brief said "512-token boundaries"; synthesis row 13 says command-buffer boundaries with closed-loop step sizing, D8 here).

## Goals / Non-Goals

Goals:

1. One `ModelManager` in `HaloLLM.xpc` that loads a verified tier default with Halo's own bounded loader, admits work against real free memory, schedules interactive before background with preemption at step boundaries, yields to dictation, sheds under memory pressure and reports what it holds.
2. A typed, role-based XPC contract that later consumers (notes, Command Mode, Ask, graph, embeddings) call and extend (streaming, tools and the Command Mode exemption arrive with them).
3. The Settings › Models language model views are built, tested and reviewed in every state, with honest copy and no dead controls. In this build, where no feature sends text to a model, Release shows the budget line and the rows of installed language models only; Download, Best for this Mac and Use as Main Model... turn on with the first consumer (D16, Open question 1).
4. A bundled catalog built only by Halo's Swift gate, and a ranking that names the best main model for this Mac and reproduces D10 on the tiers.
5. Dictation is never slower: proven by the load conditions in `make g0` (row 11) and by the guard's unit tests.

Non-goals: the consumers themselves (notes, Command Mode, Ask), streaming, owner-added models, Hugging Face search, `HaloGate.xpc`, embeddings, meeting-time rules, the 3.33.0 engine. Each has a named owner in proposal.md.

## Decisions

### D1. Where the code lives

| Package or target | Adds |
|---|---|
| `HaloCore` (no new dependency; guards 1 and 2) | `LLM/LLMContract.swift` (`HaloLLMServiceXPC`, `LLMMessage`, `LLMRequest`, `LLMResult`, `LLMFinish`, `LLMStats`, `ModelSlot`, `ActivateRequest`, `SwitchOutcome`, `LLMResidency`, `LLMServiceStatus`, `LLMServiceError`, `QuickCheckResult`, `SpeedMeasurement`, `EngineVersion`), `LLM/LLMServiceClient.swift`, `LLM/DictationGuard.swift`, `LLM/LLMBudget.swift` (budget, fit, admission, beside or borrow), `LLM/StepSizer.swift`, `LLM/SpeedEstimator.swift`, `LLM/ModelCatalog.swift` (catalog types, decoding, ranking), `Models/VerifiedStamp.swift`; `ModelSpec`/`ModelFile` gain `Codable`, `Hashable`; `ModelRegistry.languageModels`; `ModelVerifier` gains a pause hook; `ModelRole` (existing) gains `isInteractive` and is the request role |
| `HaloModels` | `ResourceCoordinator.register(_:)`, `.queued(position:)` and `.paused(completedBytes:totalBytes:)`, `pause(_:)`, `resume(_:)`, a download queue (one at a time) persisted in an injected `UserDefaults`, stamp use at launch; the app-wide dictation guard (`keyDown(session:)`, `settled(session:at:)`, `isGuardHeld`, `guardChanges()`, D9); `ModelStore` writes and checks stamps |
| `HaloML` / `HaloLLMEngine` | `ModelManager` (rewritten), `HaloLoader`, `TokenizerBridge`, `Generator` (Halo's prefill loop and decode), `GPUGate`, `MemoryPressureMonitor`, `QuickCheck`, `SpeedCheck`, `ServiceVerifier` (stamp check and full hash before a load), `GateRunner` (`#if DEBUG`), `LLMServiceResponder`; `HaloLLMEngineTests` grows, with `resources: [.copy("Fixtures")]` |
| `Services/HaloLLM` | `main.swift` runs `ServiceHost.run(kind: .llm, interface:makeResponder:)`, and in Debug only branches to the gate runner before that on `-HaloGateCatalog` |
| `HaloUI` (still no package dependency) | `Settings/LanguageModelsViewState.swift` (pure state and copy over HaloUI-local input structs, like `ModelsSettingsInput`), `Settings/LanguageModelsSection.swift`, `Settings/CatalogListView.swift`, `Settings/SwitchConfirmView.swift`, `LeavesMacCartouche.swift` (DESIGN.md: solid, un-debossed, warning color, triangle glyph, host words); `ModelsSettingsViewState` gains a `languageModels` value |
| App | `App/LanguageModels/LanguageModelCoordinator.swift` (`@MainActor @Observable`: client, reads the guard from `ResourceCoordinator`, main-model selection, download queue actions, post-download checks, the Metal working-set read for the budget line), `App/LanguageModels/LLMDebugTrigger.swift`, `ModelsPaneBuilder` mapping from `HaloCore` and `HaloModels` types into the HaloUI input structs, Settings wiring, fixtures, snapshots |
| `Evals/llm-gate/` | probe fixtures (Ask device and reference tasks, notes device and reference meetings), `README.md` with provenance |
| `Scripts/catalog-lint.py`, Makefile `catalog` | catalog lint and the maintainer target |

`HaloLLMEngine` depends on `HaloCore`, `MLX`, `MLXNN`, `MLXLLM`, `MLXLMCommon`, `Tokenizers` and `Jinja`. It never imports `Hub`, `HuggingFace` or `HaloModels`.

HaloUI keeps no package dependency (`Packages/HaloUI/CLAUDE.md`): `LanguageModelsViewState` takes HaloUI-local input structs (strings, byte counts, small enums), and the app's `ModelsPaneBuilder` maps `HaloCore` (`LLMResidency`, `QuickCheckResult`, `SpeedMeasurement`, `MainModelPick`, `HardwareModelTiers`) and `HaloModels` readiness into them, as it already does for the speech rows.

### D2. Pins and the tokenizer bridge (verified against upstream 2026-12-06)

mlx-swift-lm 3.x no longer ships a tokenizer or a downloader; a client adapts its own to the `MLXLMCommon.Tokenizer` and `TokenizerLoader` protocols (`Libraries/MLXLMCommon/Documentation.docc/using.md` at 3.31.4). Halo's "HF bridges" are therefore: the existing app-side download bridge (`HaloModels.HubModelFileSource` over swift-huggingface 1.0.1, unchanged), and a new service-side `TokenizerBridge` that adapts swift-transformers' `Tokenizers` to `MLXLMCommon.Tokenizer`, built only from a local verified directory (`AutoTokenizer.from(modelFolder:)`). There is no `Downloader` in the service.

swift-transformers 1.4.0's `Tokenizers` target depends on its `Hub` target, which depends on swift-huggingface (`HuggingFace` product). That code is linked into `HaloLLM.xpc` but never called: the bridge uses only the local-folder path. Lint guard 6 is extended so no Swift file outside `Packages/HaloModels` imports `Hub` (it already rejects `HuggingFace*`). Lint guard 5 is extended so no manifest other than HaloML's names `swift-transformers` or `swift-jinja`, and no Swift file outside `Packages/HaloML/Sources/HaloLLMEngine` and `Packages/HaloML/Tests/HaloLLMEngineTests` imports `Tokenizers`, `Jinja` or `MLXLMCommon`/`MLXLLM`; smoke check 12 is extended to reject `MLXLMCommon`, `Tokenizers` and `Jinja` symbols (by their mangled module prefixes) in the app binary, `Halo.debug.dylib` and `HaloSpeech.xpc`; and a `TokenizerBridgeTests` case builds a tokenizer from a fixture folder with networking unavailable to the test (it passes offline). The resolver unifies swift-huggingface on HaloModels' exact 1.0.1, which swift-transformers 1.4.0 allows (`"0.8.1"..<"2.0.0"`).

swift-jinja is pinned exactly at 3.2.1, the version gap-hf-model-swap-qualification measured (39 templates token-identical to Python except dictionary key order). 3.3.0 was published 2026-12-05 and is not adopted. `HaloLLMEngine` imports `Jinja` directly to pass ordered `Jinja.Value` dictionaries for tool schemas (swift-jinja sorts plain dictionaries, gap-hf section 2.3).

| Package | Pin | Commit | License | Source | Notes |
|---|---|---|---|---|---|
| mlx-swift | 0.31.4 exact (unchanged) | `dc43e62d7055353c7f99fa071a4e71d29dfddc44` | MIT | github.com/ml-explore/mlx-swift | 0.31.5 (2026-06-30) and later need swift-tools 6.3 |
| mlx-swift-lm | 3.31.4 exact (new) | `bd4b7434e6bdb588c7ef55706ff8904cb7fd4c57` | MIT | github.com/ml-explore/mlx-swift-lm, release 2026-06-30 | requires mlx-swift `.upToNextMinor(from: "0.31.4")`, swift-syntax 602 to 604 (macro target only, not linked); registers `qwen3_5`, `qwen3_5_moe`, `qwen3_5_text`, `gemma4` (LLMModelFactory.swift lines 38 to 47). Latest is 3.33.0 (2026-11-17), Xcode 27 only |
| swift-transformers | 1.4.0 exact (new) | `402a8a1105f52038b0949d9596981fc9e32bed17` | Apache-2.0 | github.com/huggingface/swift-transformers, release 2026-11-02 | product `Tokenizers` only; transitive swift-collections, swift-crypto (already 4.5.2), yyjson 0.13.0 (MIT; the Swift 6.1 manifest, see Dependency pins) |
| swift-jinja | 3.2.1 exact (new) | `3104efda56131c37dda52e9142f02cc2425c02e6` | Apache-2.0 | github.com/huggingface/swift-jinja, release 2026-11-17 | 3.3.0 (2026-12-05) not adopted |
| swift-huggingface | 1.0.1 (unchanged, now also transitive) | `84ced3d4fa…` (Package.resolved) | Apache-2.0 | github.com/huggingface/swift-huggingface | linked into `HaloLLM.xpc` through `Hub`, never called there |

Every new transitive pin and its version is recorded under "Dependency pins" by task 1.3 after `make resolve`.

### D3. The XPC contract

`@objc(HaloLLMServiceXPC) protocol HaloLLMServiceXPC: HaloServiceXPC` with `Data` in and out (JSON of `HaloCore` types), like the speech contract:

| Call | Request | Reply |
|---|---|---|
| `status` | none | `LLMServiceStatus`: `engine: EngineVersion`, `memoryBytes`, `workingSetBytes` (Metal `recommendedMaxWorkingSetSize`), `freeBytes` (free plus inactive), `residency: [LLMResidency]` (model id, slot, state `loading(fraction)`, `resident(bytes)`), `guardHeld`, `pressure` (`normal`, `warning`), `lastExit` (`none`, `memoryPressure`, `crash`) |
| `activate` | `ActivateRequest { spec: ModelSpec, slot: ModelSlot (.main, .second), initiator (.owner, .background), loadNow: Bool }` | `SwitchOutcome`: `ready(loadMs, beside: Bool)`, `selected` (recorded, not loaded), `queued(neededBytes, freeBytes)`, `refused(LLMServiceError)` |
| `generate` | `LLMRequest { id: UUID, role: ModelRole, messages: [LLMMessage], maxTokens, temperature (default 0) }` | `LLMResult { text, finish (.stop, .length, .cancelled), stats: LLMStats }` |
| `cancel` | request id | none |
| `setDictationGuard` | `held: Bool`, `sequence: UInt64` | none (one-way, ordered by sequence; also the heartbeat, D9) |
| `quickCheck` | `ModelSpec` | `QuickCheckResult { passed, failure: String?, stages: [stage: ms] }` |
| `speedCheck` | `ModelSpec` | `SpeedMeasurement` |
| `unload` | none | none |
| `simulatePressure` | `LLMPressure` level (`warning`, `critical`) | none; Debug only: the Release responder's body is compiled out and logs a code (D18) |

Roles reuse the existing `HaloCore.ModelRole` (`cleanup`, `notes`, `agent`, `rewrite`, `embeddings`) so one vocabulary names the jobs everywhere (lead brief section 7: cleanup-rewrite, summary, agent, embed). `rewrite` and `agent` are interactive; `notes` and `embeddings` are background. `embeddings` replies `unsupportedRole` until `add-context-retrieval`, and `cleanup` replies `unsupportedRole` until `add-model-browser`'s generic cleanup profile (cleanup runs on s1-mini in `HaloSpeech.xpc`). Constrained decoding is not in 3.31.4 (synthesis D9 lists guided generation for 3.33.0), so the request has no schema field; a caller that needs JSON validates the text after generation (the gate's notes probe does, D15). Every request sends an explicit thinking preference: Halo renders the chat template with `enable_thinking: false` for Qwen3.5 and Qwen3.6 (synthesis 2.5; gap-hf 8.3); the request has no thinking switch yet. `LLMStats`: model id, prompt tokens, generated tokens, load ms (0 when resident), time to first token ms, prefill and decode tokens per second, peak bytes, preemptions, guard waits. No text, length or prompt crosses into a log.

`LLMServiceClient` is an actor like `SpeechServiceClient` (shared connection helper). It never opens a connection only to send the guard (D9): it keeps the guard state locally and sends it as the first message whenever it opens a connection for another call, and on every transition while that connection is live. An interruption during an in-flight call maps that call to `cancelled` (a `generate` returns `LLMResult` with finish `.cancelled`; other calls throw `LLMServiceError.cancelled`), so a service that exits under critical pressure never leaves the app waiting. The next `generate` re-activates the selected main model (the service loads lazily). Streaming, tools in the request and the Command Mode exemption are deferred to their consumers, which extend this contract (proposal, out of scope).

### D4. Language model pins (tier defaults, D10)

`ModelRegistry.languageModels = [qwen35_4B, qwen35_9B, qwen36_35BA3B]`, ids equal to `HardwareModelTiers.qwen4B`, `qwen9B`, `qwen35B` (the repo strings). Not in `all` and not in `onboarding`: onboarding and the speech and cleanup rows are unchanged, and onboarding still has no assistant checkbox (CLAUDE.md section 2). Only the files the text path reads are pinned (models design §5.7 allowlist); `README.md`, `vocab.json`, `preprocessor_config.json`, `processor_config.json`, `video_preprocessor_config.json`, `configuration.json` and `.gitattributes` are not downloaded. Revisions re-read from `https://huggingface.co/api/models/<repo>` on 2026-12-06 (all `gated: false`, `apache-2.0`); weights and `tokenizer.json` digests are the tree's `lfs.oid`; the small files were downloaded at the pinned commit and hashed with `shasum -a 256`.

`mlx-community/Qwen3.5-4B-MLX-4bit` @ `32f3e8ecf65426fc3306969496342d504bfa13f3` (6 files, 3,054,404,243 bytes):

| Path | Size | SHA-256 |
|---|---|---|
| `chat_template.jinja` | 7,756 | `a4aee8afcf2e0711942cf848899be66016f8d14a889ff9ede07bca099c28f715` |
| `config.json` | 3,366 | `f3efc81b2ea8d96a45301037d3ccccbcccdef44a961845c87f286aaddbc6eaaa` |
| `model.safetensors` | 3,034,300,695 | `5fb9acd0246866381cf8c5c354c6db1019f6498eec4ccb4f5edcc71ffeacb2db` |
| `model.safetensors.index.json` | 101,944 | `52e534c41f7b97708329c85f762e5882bf48bd5955a422c6ae74eba321e6048a` |
| `tokenizer.json` | 19,989,343 | `87a7830d63fcf43bf241c3c5242e96e62dd3fdc29224ca26fed8ea333db72de4` |
| `tokenizer_config.json` | 1,139 | `e98f1901ac6f0adff67b1d540bfa0c36ac1a0cf59eb72ed78146ef89aafa1182` |

`mlx-community/Qwen3.5-9B-4bit` @ `8b2b98c00a6b4d291155e4890773ca8f769aee53` (7 files, 5,970,346,233 bytes):

| Path | Size | SHA-256 |
|---|---|---|
| `chat_template.jinja` | 7,756 | `a4aee8afcf2e0711942cf848899be66016f8d14a889ff9ede07bca099c28f715` |
| `config.json` | 3,331 | `a96942cb6a8a1d3f1d17514d81a1925d04362a6a3233b389d13012211baaa9f8` |
| `model-00001-of-00002.safetensors` | 5,349,771,222 | `a68b87558c6ef43f74c2bd63ce7e9092ceddc3101f3def0030774bae5f42aadd` |
| `model-00002-of-00002.safetensors` | 600,449,850 | `b0a770bf8469c7f3f18756a0e0283f1c1174344a83e059a4e483f6af4907352d` |
| `model.safetensors.index.json` | 123,592 | `dd023913fb87cfdae27fb11dcf695117c925833796ccac3c64117d6652d8ff1e` |
| `tokenizer.json` | 19,989,343 | `87a7830d63fcf43bf241c3c5242e96e62dd3fdc29224ca26fed8ea333db72de4` |
| `tokenizer_config.json` | 1,139 | `e98f1901ac6f0adff67b1d540bfa0c36ac1a0cf59eb72ed78146ef89aafa1182` |

`mlx-community/Qwen3.6-35B-A3B-4bit` @ `38740b847e4cb78f352aba30aa41c76e08e6eb46` (10 files, 20,422,442,065 bytes):

| Path | Size | SHA-256 |
|---|---|---|
| `chat_template.jinja` | 7,764 | `e84f32a23fdda27689f868aa4a1a5621f41133e51a48d7f3efcbea2839574259` |
| `config.json` | 23,591 | `a822a9e48b0aafbe3144ec37d4fb067e178ed96615ce6e4420b3149893cc5767` |
| `generation_config.json` | 202 | `e70c136c1b78ddc1fb0905bac8e733a4dc448d4f852a5dd75143fffc70be550e` |
| `model-00001-of-00004.safetensors` | 5,288,196,018 | `09f3e6ecb0b7af6e6a38bc8169a134c821b0924c2679b2bb8f4426ad38d032b8` |
| `model-00002-of-00004.safetensors` | 5,368,472,749 | `31dcdb1c49eebdb1505bd14e3cb33f9cf900bd2546b638f2464694ae763a033f` |
| `model-00003-of-00004.safetensors` | 5,368,324,139 | `3e66de06a1f03dade16a612a368cfce4a4c9caa4efd7d28185454384082cec03` |
| `model-00004-of-00004.safetensors` | 4,377,211,365 | `a5d0cf03519c26f8b506df6b0ba60526e5c08c8cea22d0c21ce92950e58a5422` |
| `model.safetensors.index.json` | 215,755 | `0b28df60e33753a14e816d3b31577ae2c93884c58430a4a6de6ae9ea483842ea` |
| `tokenizer.json` | 19,989,343 | `87a7830d63fcf43bf241c3c5242e96e62dd3fdc29224ca26fed8ea333db72de4` |
| `tokenizer_config.json` | 1,139 | `e98f1901ac6f0adff67b1d540bfa0c36ac1a0cf59eb72ed78146ef89aafa1182` |

All three: license `Apache-2.0`; attribution "Qwen3.5-4B (or 9B, or Qwen3.6-35B-A3B) by the Qwen team, Alibaba Cloud, Apache-2.0. MLX 4-bit conversion by mlx-community." About lists them only once installed (the About pane reads installed models). `config.json` `model_type` is `qwen3_5` (4B, 9B) and `qwen3_5_moe` (35B-A3B), text configs `qwen3_5_text` and `qwen3_5_moe_text`; quantization 4-bit affine group 64, with 8-bit gates in the MoE. The 4B has no `generation_config.json`; its EOS comes from `tokenizer_config.json` and the text config (`eos_token_id` 248044; the MoE lists 248046 and 248044).

Display sizes use decimal GB: 3.1, 6.0 and 20.4 GB (D10 quotes weights only: 3.03, 5.95, 20.4).

### D5. Tier, budget and fit (models design §2.7)

- Tier: `HardwareModelTiers.recommend(memoryBytes:)` unchanged. The service reads `hw.memsize` itself for its own decisions; the app sends nothing about memory.
- LLM budget (display and planning), bytes: 16 GB and up `min(workingSet, memsize - 8 GiB) - 2 GiB`; 8 GB (under 16 GiB) has no static budget. `workingSet` is Metal's `recommendedMaxWorkingSetSize` (read by the app for display and by the service for planning; the same value on one Mac). The dev Mac: 37.44 GiB working set gives 35.44 GiB, shown "38.1 GB". The embedder subtraction (0.54 GB) applies once `add-context-retrieval` keeps one resident.
- Fit: `resident(model, context) = 1.1 x textWeightBytes + 0.6 GiB + fixedStateBytes + kvBytesPerToken x context + prefillTransient(step)`. Geometry per model (`ModelGeometry { textWeightBytes, decodeBytesPerToken, kvBytesPerToken, fixedStateBytes, maxContext }`; `decodeBytesPerToken` is defined in D14) is computed by a pure function from `config.json` and the safetensors index (only tensors that survive sanitize count), written into the catalog by `make catalog`, and for registry models also kept in the catalog. Job contexts: main model notes 40k, agent 16k, rewrite 8k.
- The formula is M until refitted (models design §2.7 "Not validated to 0.1 GiB"): task 9.4 measures peak bytes in Swift at step 512 at 2k, 16k and 40k for the tier defaults that are installed and refits `prefillTransient` so predictions are within 0.3 GB. Until that task records a pass, the pane never says "Doesn't fit"; it shows "Halo checks memory when it loads" and admission decides.
- 8 GB live verdict (models design §2.7): "Close other apps to free about N GB." (N = the 4B at 8k plus the 0.5 GiB margin, about 4.8 GB, minus free plus inactive bytes, rounded up to 0.1 GB) or "Runs now". The app reads free plus inactive bytes itself (`host_statistics64`), so the line never launches the service. On 8 GB there is no static budget, so no catalog entry is eligible and the Best block is absent.
- The budget line's working set comes from the app's own `MTLCreateSystemDefaultDevice()?.recommendedMaxWorkingSetSize` (the app links Metal, not MLX), so opening Settings never launches `HaloLLM.xpc`.

### D6. `ModelManager`: slots, admission and the switch transaction (models design §4.4, adapted)

One actor owns every `MLXArray` and model (MLX arrays are not `Sendable`; nothing MLX leaves the actor). Actor reentrancy: a generation suspends at gate waits and preemption points, so every path that touches a model (`generate`, `activate`, `unload`, `quickCheck`, `speedCheck`, the borrow return and the `.critical` handler) runs under one scheduler token. A model-changing path first cancels or preempts the job that holds the token and waits for it to reach its step boundary and release the token before it touches the model, so no job ever resumes against a released model or cache.

XPC transaction: the service calls `xpc_transaction_begin()` when a model becomes resident or a job is queued, and `xpc_transaction_end()` when nothing is resident and the queue is empty (after `unload`, after a check's unload, after a borrow ends with nothing resident). launchd therefore never idle-exits the service while it holds a 3 to 23 GB model, and the service can idle-exit after an unload (add-speech-service D3 holds a permanent transaction because Ultra stays resident; this service does not). The begin and end calls go through an injected hook so tests count them.

Slots: `.main` (the resident model, D10) and `.second` (a model beside the main one, or borrowing its slot). The second slot has no Settings control in this change (Ask uses row is `add-agent`), and its rules are tested with fakes.

Admission (gap-whole-stack 4.2 step 0): `freeBytes = (free_count + inactive_count) x page size` from `host_statistics64(HOST_VM_INFO64)`; admit when `freeBytes >= peak + margin`, margin 1 GiB, or 0.5 GiB below 16 GiB of RAM. Every load and every generation is admitted; a refused generation waits in the queue up to its deadline (interactive 30 s, background none) and the status reports `queued(needed, free)`.

Beside or borrow (`ResidencyPlanner.plan`, pure, in `HaloCore`): beside when `resident(second, its context) + resident(main, 40k) + margin <= budget` and admission passes for the second model; otherwise borrow on 16 GB and up (unload main, load second; main returns after 5 minutes without a request for the second model, or when a `.main` request arrives); on 8 GB never (refused). Meeting-time rules are `add-meeting-capture`'s.

Switch transaction (`activate`), steps:

1. Refuse an architecture the linked engine does not register (`unsupportedArchitecture(modelType)`) and a malformed spec (a revision that is not 40 lowercase hex, or a file without a SHA-256). The quick check gate lives in the app, which keeps the results (D13, D17): it runs the quick check before `activate` when it has not run on this engine, and never activates a model that failed it. The service trusts a spec from the app because every Halo process runs as the same user; the spec's files still have to verify (step 7).
2. With nothing resident and `loadNow == false`: record the selection and reply `selected` (loads happen on the first request; no consumer ships in this change, so Halo never loads 20 GB for nothing).
3. If a background job holds the slot: preempt it at the next step boundary (D8); it resumes after.
4. Admission and the beside or borrow plan; neither: `queued`.
5. Wait while the guard is held (D9).
6. Stamp-check the previous model's files (so rollback is possible); unload it; `Memory.clearCache()`.
7. Stamp-check the new model through `ServiceVerifier` (D11: the install directory and stamp file computed from the spec and an injectable store root, default `ModelStoreLocation.defaultRoot()`; `VerifiedStamp.matches`, else `ModelVerifier.verify(_:in:shouldPause:)` at QoS utility, paused by the gate; a digest mismatch is `integrity(path)` and nothing loads), load it with Halo's loader (D7), run a discarded warm-up (one token). Signposts `verify`, `modelLoad`, `warmUp`. Every load path (first request, `activate`, the quick and speed checks, the borrow return) goes through the same verifier.
8. Publish residency; log ids, bytes and milliseconds only.

On a failure in 6 or 7, reload the previous model and reply `refused(reason)` with the reason verbatim; the app keeps the previous selection.

### D7. Halo's loader (models design §4.5, a must)

mlx-swift-lm 3.31.4's `loadWeights` maps every `*.safetensors` in the directory and calls one `eval(model)`, so it cannot pause, and the mlx-swift 0.31.4 `Load` primitive reads on two static 4-thread pools with no QoS (`io/load.cpp` lines 337 and 342). Halo therefore loads with its own code, reproducing what `loadWeights` and `LLMModelFactory._load` do:

1. Read `config.json`; create the model with `LLMTypeRegistry.shared.createModel(configuration:modelType:)` (the registry the factory uses).
2. Parse every listed safetensors header in Swift (validate offsets, lengths, dtypes, and that spans lie inside the file) and build unevaluated placeholder arrays of those shapes and dtypes; run `model.sanitize(weights:metadata:)` over them to learn the surviving keys and renames. The Qwen3.5 uploads are VLM checkpoints; 0.667 of the 4B's 3.034 GB are vision tensors the text path drops, so they are never read.
3. For each surviving tensor that sanitize passes through unchanged, `pread` its byte span on a Halo-owned thread in chunks of at most 32 MiB straight into its own page-aligned buffer (`vm_allocate`, length rounded up to 16 KiB), checking the guard between chunks (a held guard parks the thread), and wrap it with `MLXArray(rawPointer:_:dtype:finalizer:)` (the finalizer deallocates). At the mlx commit pinned by mlx-swift 0.31.4, `array(void* data, ..., deleter)` calls `allocator::make_buffer(data, nbytes())` and `MetalAllocator::make_buffer` passes that exact byte count to Metal's no-copy `newBuffer`; the 16 KiB rounding never reaches Metal. If Metal returns nil, MLX silently allocates, copies and runs the deleter during construction. The result is still correct, so only a measurement shows which tensors are zero-copy: task 5.2 wraps a 4 MiB tensor, a 4 MiB + 6 byte tensor and a 2 KiB tensor and records, for each, whether the finalizer ran before the array was released and the `Memory.activeMemory` delta. If odd lengths are copied, Halo accepts and documents it: page-multiple tensors (nearly all weight bytes) are zero-copy, and small scales, biases and norms are copied once on the loader thread, which is bounded by the chunk size. The llm-service requirement says exactly that.
4. A model whose sanitize computes a tensor (for example stacking per-expert weights) is refused with "needs an MLX conversion" (the three tier defaults are pre-stacked MLX conversions).
5. Apply per-layer quantization from `config.json`, then `model.update(parameters:verify: [.all])`, then `eval` per layer group.
6. Rebuild `_load`'s wiring: EOS ids from `generation_config.json`, `tokenizer_config.json` and the config; the tool-call format; the message generator.

Threads and QoS: background loads (quick check, speed check, catalog runs) use 2 threads at QoS utility; owner-initiated loads use 4 threads at userInitiated. Overrun after key-down is at most one chunk per thread (64 or 128 MiB). Every MLX call on the service path runs inside `withError` (mlx-swift's default handler prints and exits the process). Parity: `HaloLoaderTests` (default `make test`) compares Halo's loader with `loadWeights` on a tiny synthetic `qwen3` model on MLX's CPU device (`Device.withDefaultDevice(.cpu)` inside `withError`; bit identity does not need the GPU), and the `loaderParity` case of the opt-in `LLMRealModelTests` does the same for every installed tier default. If Metal rejects the page-aligned no-copy buffers outright (task 5.2 spike), the fallback is a patched mlx-swift 0.31.4 exposing the pool sizes and QoS, recorded under Review decisions before any code depends on it.

GPU tests and CI: CLAUDE.md section 8 keeps model, GPU and latency tests out of pull-request CI, and `make test` runs in CI on a GitHub-hosted `macos-26` VM. The Metal no-copy spike (`NoCopyBufferTests`) therefore runs only with `TEST_RUNNER_HALO_GPU_TESTS=1 make test` (skipped by default, never set by a workflow) and its result is recorded from the dev Mac. If a CI run shows that the CPU-device parity case still touches Metal on the VM, that case moves behind the same variable and the move is recorded under Review decisions; the header, read-pattern and gate cases of `HaloLoaderTests` use a recording reader and no MLX evaluation.

### D8. Generation, preemption and step sizing (synthesis D9)

Halo drives prefill itself instead of `TokenIterator`'s internal loop: the prompt is split into steps, each step runs `model(tokens[i..<j], cache:)` then `eval` of the cache state, and between steps the generator checks cancellation, the guard and preemption. Decode is one token per step through the same cache (a `TokenIterator` built on the pre-filled cache, or an equivalent loop). Each step is one `latency` signpost `llmStep` with the role and token count as public metadata.

- Interactive requests use step 512 (D9: prefill step 512 on 16 GB; the same on larger tiers until measured otherwise).
- Background requests size each step closed-loop: `tokens = clamp(80 ms / EWMA(ms per token), 16, 512)`, EWMA weight 0.3, halved for the next step after a step over 120 ms or a rise in `ProcessInfo.thermalState`. The EWMA is seeded from a per-chip calibration per (model, engine version), measured once after load: a discarded warm-up pass, then a 512-token prefill and a 32-token decode, stored in the service's defaults. Pure logic in `HaloCore.StepSizer`.
- Priority: one job runs on the GPU path at a time. An interactive request arriving while a background job runs preempts it at its next step boundary; the background job keeps its KV cache and resumes after the interactive queue drains. Within a class, arrival order. `ModelManagerTests` keep their two existing cases and gain preemption, cancellation and guard cases with a fake step runner.
- Thinking off on every Qwen render; `temperature` 0 by default.

### D9. DictationGuard (synthesis D9, row 13)

`HaloCore.DictationGuard` is a pure state machine: `keyDown(session)` holds; `settled(session, at:)` releases 1 s after the settled time (synthesis D9: "key-down until 1 s after verified insertion"; `DictationSignal.settled` follows insertion and its read-back); an unmatched `settled` is ignored; overlapping sessions hold until the last settles; `isHeld(at:)` and the next change time are queryable. It has no elapsed-time release: hands-free lock and toggle sessions can run for many minutes, and `DictationController` guarantees one settled per keyDown.

Owner (synthesis D9: "`DictationGuard` in `ResourceCoordinator`"): `ResourceCoordinator` holds the one app-wide guard, so every kind of background work shares one gate (this change's install hashing and LLM work; later the idle SHA-256 sweep, embeddings, the meeting re-pass and always-on post-processing). `HaloModels` does not import `HaloPlatform`, so `AppDelegate` subscribes to `DictationController.signals()` and calls `resourceCoordinator.keyDown(session:)` and `settled(session:at:)`. `ResourceCoordinator` exposes `isGuardHeld`, a `guardChanges()` stream and the `shouldPause` closure its own verification uses. `LanguageModelCoordinator` reads the guard from there; it owns no guard.

Forwarding without launching the service: `LanguageModelCoordinator` passes each transition to `LLMServiceClient`, which sends it only over a live connection (one opened for another call) and otherwise only stores it. A guard transition therefore never launches `HaloLLM.xpc`, and with no model in use, after an idle exit or after a critical-pressure exit, key-down costs no process launch. When the client opens a connection for a call, the current guard state is its first message (D3).

Liveness instead of a timeout: while the guard is held and the connection is live, the client re-sends `held` with the same sequence number every 20 s as a heartbeat. The service's `GPUGate` releases a held gate only on a `released` message, on the connection's invalidation, or after it has missed two heartbeats (no guard message for 45 s), each with a `notice` log. A 10-minute hands-free dictation keeps the gate held for its whole length.

While held, the service's `GPUGate` blocks new GPU submissions: a prefill step or decode token waits at the boundary, loader threads park between chunks, the quick check and speed check pause and their timers exclude paused time. The dictation's own Command Mode exemption is `add-command-mode`'s. The app gates its own background hashing (install verification) through `ModelVerifier`'s pause hook, checked between 4 MiB reads, with `ResourceCoordinator`'s `shouldPause`.

### D10. Memory: cache, wiring and the shedding ladder

- `Memory.cacheLimit`: 256 MiB below 32 GiB of RAM, 512 MiB at 32 GiB, 1 GiB at 48 GiB and up (D9 range). `Memory.clearCache()` after every request whose prompt exceeded 8k tokens, after an unload, and at `.warning`.
- Wired memory: the service never sets a persistent wired limit; it is 0 whenever no generation runs (gap-whole-stack 2.5: wired pages cannot be swapped). Whether a per-generation wired ticket helps is measured later; none is set in this change.
- `MemoryPressureMonitor` (`DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical])`; a source delivers only the events in its mask, so `.normal` must be in it for paused work to resume) in `HaloLLM.xpc`: `.warning` clears the cache and pauses background jobs at their next step (they resume after 10 s of `.normal`); `.critical` takes the scheduler token (D6), cancels queued and running work (replies `cancelled`), unloads, records `lastExit = memoryPressure` in the service's defaults, ends its XPC transaction, and exits 0 after a 300 ms drain so queued replies flush. If a reply is still lost, the client maps the interruption to `cancelled` (D3). The next request relaunches the service, which loads the selected model again when needed. Ultra and audio capture are never touched (they live elsewhere). The app's coordinator runs its own monitor with the same mask and, from `.warning` until 10 s of `.normal`, starts no quick check, speed check or queued download. Steps 2 and 4 of the ladder are deferred (proposal).

### D11. Verified stamps and the pause hook

`VerifiedStamp { files: [path: (size, inode, mtimeNanoseconds)], hashedAt }`, JSON at `<root>/.stamps/<org>/<name>@<revision>.json` (outside every install directory, so an install is still never written). `ModelStore` writes it after a full verification at install and on Verify Now; `ResourceCoordinator.refresh` at launch checks the stamp (well under 0.1 s per model) and falls back to the full hash only on a mismatch or a missing stamp. `HaloLLM.xpc` checks the stamp before every load and hashes fully on a mismatch (`ServiceVerifier`, D6 step 7; the service reads the stamp, never writes it). This trusts a file written by the app: every Halo process runs as the same user, and a same-user writer could rewrite the weights as easily (models design §2.2; add-model-store K5 already scopes out a same-user attacker). Speech keeps its full verification (0.6 GB). `ModelVerifier.verifyFile(_:at:shouldPause:)` polls `shouldPause` between 4 MiB reads and sleeps 50 ms while it is true.

### D12. Catalog downloads in `ResourceCoordinator` (models design §3.1, §7.1 row 13)

- `register(_ specs:)` adds specs at run time (the app registers `ModelRegistry.languageModels` plus catalog builds at launch); readiness starts as `.missing` or the stamp's verdict.
- One download at a time. `enqueue(id)` sets `.queued(position:)`; the head starts. `pause(id)` cancels the install and sets `.paused(completedBytes, totalBytes)` from staged bytes; `resume(id)` re-queues. Cancel removes it from the queue and keeps staged bytes (Discard is the Storage row's).
- The queue (ids and paused flags) persists in an injected `UserDefaults` key `models.downloadQueue`. After a relaunch every entry is `.paused`; nothing resumes until Resume.
- Before enqueueing, the coordinator compares the remaining bytes with the volume's free space and refuses with the existing words "Needs N GB of disk; M GB free." (`ModelsSettingsViewState.fit`), so a 20.4 GB download never starts onto a full disk.
- A failed download (network error, checksum mismatch, disk full during the download) keeps its verified staged bytes and reads `.failed(reason)` with Resume, in the same words and button slot the speech rows use. The reason sentences are constants: "Couldn't reach Hugging Face. N GB of M GB kept.", "A file didn't match its SHA-256, so Halo deleted it. N GB of M GB kept.", "The disk filled up. N GB of M GB kept."
- One cartouche wording for the whole pane: "Downloads leave this Mac: huggingface.co and its download network." drawn by `LeavesMacCartouche`; the existing speech and cleanup `leavesMac` constant changes to the same words (speech downloads use the same Hub download network), and the Privacy Policy line matches (task 12.5).
- After a language model install verifies, the coordinator runs, in order, the quick check and the speed check in `HaloLLM.xpc` (background, paused by the guard, not started from `.warning` until 10 s of `.normal`, in Low Power Mode or at thermal serious; it waits, it does not fail), then the service unloads the model. A background check never borrows the main slot: it runs only when admission allows the checked model beside the resident main model, and otherwise waits until the main slot is idle (no job for 5 minutes) or empty, with the row reading "Waits to check until the main model is idle." Example: a 16 GB Mac with the 4B resident that downloads the 9B checks the 9B after the 4B has been idle for 5 minutes.
- Time figures (D14): "Checking that it runs here · about N s" and "Measuring speed here · about N s" show N only when `SpeedEstimator.checkSeconds` has a basis; otherwise the "about N s" clause is omitted.

### D13. The quick check (models design §3.1, gap-hf §4.1 and §4.2)

On a catalog or registry model (already gated in the lab): B (static: the template renders basic, tools, a tool round trip and multi-turn with thinking off; tool names reach the prompt; the turn-end token is in the stop set), B0 (Halo's loader loads it within admission), C (protocol: "Reply with exactly the word OK" stops on a stop token within 16 tokens, returns "OK", contains no leak-list text such as `<think>`, `<|im_start|>` or `<tool_call>`; thinking off yields no reasoning text). A pass is recorded per (model id, revision, engine version) in the app's defaults; a failure shows "Didn't pass Halo's quick check: <reason>." and blocks Use as Main Model.

### D14. Speed check, load rate and the one estimator (models design §2.6, §5.4)

Protocol: load; a discarded warm-up; three runs of a 2,048-token prefill (step 512) and a 128-token greedy decode; median and spread; two runs when one run passes 10 s. Result `SpeedMeasurement { modelID, engine, chip, memoryGB, onCharger, lowPower, loadSeconds, loadBytesPerSecond, prefillTokPerSec, decodeTokPerSec, spreadPercent, peakBytes, date }`, kept per (model, engine, power class) in the app's defaults. Every load records its bytes per second (owner and background loads separately). `HaloCore.SpeedEstimator` is the one function that gives a figure before a measurement: measured here wins; else the reference-chip lab figure scaled by a chip ratio where gap-whole-stack 6.1 has one; else the bandwidth rule by class over `ModelGeometry.decodeBytesPerToken`, labelled "est.":

- Dense: `0.65 x bandwidth / decodeBytesPerToken`, where `decodeBytesPerToken` is the total size of the checkpoint's `*.safetensors` files, the basis the 0.65 factor was calibrated on (models design §5.4: 0.65 x 546 GB/s / 3.03 GB = 117 tok/s for the 4B against 119 measured; 206 against 227 for the 2B). Using `textWeightBytes` (2.37 GB for the 4B) with the same factor would predict about 150 tok/s and miss by 26%, so the factor and its basis stay together.
- MoE: `0.33 x bandwidth / decodeBytesPerToken`, where `decodeBytesPerToken` is the active bytes per token computed from the config (experts per token, expert and attention projection shapes, `lm_head`, at the checkpoint's bits); for Qwen3.6-35B-A3B about 1.64 GB, so 0.33 x 546 / 1.64 = 110 tok/s against 110 measured.

The pane shows "N s per answer here" or "N s per answer est." where N is a 300-token answer after a 2,000-token prompt (prefill plus decode), and never tokens per second. `SpeedEstimator.loadSeconds(textWeightBytes:measuredRate:)` is `textWeightBytes / measured load bytes per second` on this Mac for the same initiator class, and nil before any load has been measured here. `checkSeconds` for the quick check is `loadSeconds + 16 decode tokens`, and for the speed check `loadSeconds + 3 x (2,048 / prefill + 128 / decode)` from the estimator, both nil when `loadSeconds` is nil. Copy that would quote a nil figure omits its "about N s" clause.

### D15. Gate runner, `make catalog`, the catalog and the ranking (models design §6.3, §6.5)

- Runner: Debug-only launch arguments of the `HaloLLM` executable (`-HaloGateCatalog -HaloGateModels <store root> -HaloGateFixtures <absolute path> -HaloGateOut <file>`), so the runner uses the same loader, generator and `withError` as production and MLX's metallib stays inside `HaloLLM.xpc` (smoke check 7). `GateRunner` and the argument branch in `main.swift` are inside `#if DEBUG`; a Release build's `HaloLLM` binary contains none of the `HaloGate` argument strings (task 10.3 checks it). The fixtures stay in the repository under `Evals/llm-gate/` and are in no bundle; `make catalog` passes `-HaloGateFixtures $(CURDIR)/Evals/llm-gate`.
- `make catalog` builds Debug with optimization, `make build BUILD_SETTINGS='SWIFT_OPTIMIZATION_LEVEL=-O GCC_OPTIMIZATION_LEVEL=s'` (CLAUDE.md section 5 requires `-O` for latency measurement; an `-Onone` prefill loop and unoptimized mlx C++ would understate speed and could mislabel Best as slower than the target), and runs `build/DerivedData/Build/Products/Debug/Halo.app/Contents/XPCServices/HaloLLM.xpc/Contents/MacOS/HaloLLM` with those arguments for every installed tier default, then runs `Scripts/catalog-lint.py`. Each `LabResult` records `build` (the configuration and the two optimization settings); the lint rejects a result with a `speed` whose `build` lacks `SWIFT_OPTIMIZATION_LEVEL=-O`. Never in CI, and never during a latency or G0 measurement.
- Stages: B and B0 and C as D13; D for two jobs. Ask: 11 device tasks plus a disjoint 19-task reference set, flat JSON-schema tools with a deterministic mock world, up to 4 steps, `MLXLMCommon` tool-call parsing, bar at least 7/11 device tasks, at least 90% valid calls, no empty final answer after a tool result, no leaked reasoning (gap-hf 4.3). Notes: a device meeting and a disjoint reference meeting (synthetic, authored for Halo, about 9k tokens each, 6 planted action items and 3 decoys), JSON-schema output, bar recall at least 0.67, precision at least 0.75, no decoys (a decoy in the reference run is a named limit). The original S2 and T1 scripts were deleted with the research scratch directory, so the fixtures are re-authored from the published task descriptions (gap-local-llm-agent-summary-eval 2.1 and 2.2); scores are not comparable to the research numbers and are labelled `gateVersion 1`.
- Catalog: `App/Resources/ModelCatalog.json`, schema 1: header `schema`, `sequence`, `generatedAt`, `engine` (`EngineVersion`), `promptVersion`, `gateVersion`, the selection rule text; entries `{ base, displayName, spec (ModelSpec), license, openSource, modelType, geometry, results: [LabResult] }`, `LabResult { job (.ask, .notes), harness (.swiftGate), engine, promptVersion, gateVersion, chip, runDate, build, passed, limits, deviceProbe: Score, referenceSet: Score?, referenceSetID, speed }`. v1 holds the three tier defaults. The file ships inside the signed bundle (integrity is the app's signature; no refresh). `catalog-lint.py` (run by `make lint`) rejects a row whose harness is not `swiftGate`, whose engine differs from `EngineVersion.current` or from `Package.resolved`, whose prompt or gate version differs from the compiled values, a spec without a 40-hex revision or per-file SHA-256, any reference task id present in the device fixtures, and a result with a `speed` from a build without `SWIFT_OPTIMIZATION_LEVEL=-O`. `CatalogResourceTests` (Swift) asserts that each tier default's catalog spec equals its `ModelRegistry` spec. Until `make catalog` has run, the committed catalog holds the three tier defaults with no results, and the Best block is absent.
- Ranking (`CatalogRanking.mainModel`, pure, `HaloCore`): eligible = architecture registered, resident at notes 40k fits the budget (after the refit, D5), qualified for both Ask and notes (lab pass on this engine plus a passed local quick check, or "quick check runs before first use"); order = clean passes before passes with a limit, then the notes reference F1, then the Ask reference score, then smaller memory; ties by overlapping 90% Wilson intervals ("Can't tell apart on Halo's tests"); Best = the first eligible row meeting this chip's speed target (notes ready within 10 s of stop on Max-class chips, 60 s elsewhere; Ask turn under 6 s), else the fastest clean pass labelled "slower than Halo's target". A test asserts the rule names the D10 default on 16, 32, 48 and 64 GB with a fixture catalog (models design §6.4).

### D16. Settings › Models: the Language models section (models design §3.1 to §3.3)

**What ships visible in this build (resolves Open question 1).** No feature in this build sends text to a language model, and DESIGN.md's Decisions Log (2026-12-04) shows no Meetings, Notes, Ask, search or leaderboard row before its feature ships. Offering a 3.1 to 20.4 GB download, a main-model switch whose only effect is a label, and a Best block (a leaderboard row) would be a placeholder. So one app constant, `LanguageModelOffer.isEnabled` (false in this change; the first consumer, `add-meeting-notes` or `add-command-mode`, flips it in the same change that ships its feature), gates the no-model Download row, the Best for this Mac block and its See All sheet, and Use as Main Model.... With it off, Release shows the This Mac line with the budget ("Halo can use 38.1 GB for language models", the "model row showing the active tier" the lead brief allows) and the rows of installed language models with their local actions (Verify Now, Show in Finder, Remove...). The Language models section is absent when no language model is installed. Every gated view is still built, unit-tested and rendered by `make snapshots` with the flag injected on through the fixtures, so the first consumer only flips the constant. Debug's `-HaloInstallModel` installs a tier default for real-model tasks.

Order in the pane: the This Mac line (gains the budget, or the 8 GB sentence), Language models, Best for this Mac (offer on), then the existing Speech, Cleanup and Storage sections. The Language models caption names no feature that does not exist: "Language models run on this Mac. No feature in this version of Halo sends them text." (the first consumer rewrites it when it flips the offer).

**Window size.** The Settings window keeps its one content size from the generated tokens (`settingsWindowWidth` 600, `settingsWindowHeight` 620) for every pane; no per-pane resize and no new token. Language model rows use the existing two-line row anatomy, which fits 600 points. Acceptance (task 8.4): no truncated copy at 600 points, and at the 48 GB fixture with three installed rows the This Mac line and all three rows are visible without scrolling (Best and the speech sections may scroll, as the Form already does). The General pane snapshot is unchanged in size.

**One row anatomy (decision).** Language model rows use the same anatomy as the existing Speech and Cleanup rows (`ModelsSettingsViewState.Row`): name, role words, fit line, status sentence, size, short revision, the verified SHA-256 hallmark once checked, and inline buttons in the same slots (Download, Resume or Re-download; Verify Now; Show in Finder; Remove...). Language model rows add, in those slots: a fixed state column with glyph and words ("Main model · in memory", "Main model · on disk", "On disk", "On disk · unloaded to free memory · loads when needed"), never a radio; the model name in Martian Mono 12; the speed words; Pause and Cancel while downloading; and **Use as Main Model...** (bordered, the only switch control, offer on). There is no overflow menu and no Details popover (the details popover is row 14's, `add-model-browser`). Download progress shows on the row in the speech rows' words, so there is no separate In progress section: "Queued. Starts after <model>.", "Downloading N GB of M GB", "Paused. N GB of M GB kept.", "Checking the SHA-256", "Checking that it runs here · about N s", "Measuring speed here · about N s", the D12 failure sentences with Resume, and "Waits to check until the main model is idle." When the offer is on and nothing is installed, the tier pick is a checkbox row as the speech rows use, checked, with "Recommended for this Mac." and the button naming the download ("Download Qwen3.5-4B-MLX-4bit · 3.1 GB").

**Status sentence order** (models design §3.3, most limiting first): integrity failure; "Didn't pass Halo's quick check: <reason>."; "Assigned model unavailable: <reason>. Halo uses <fallback> until you fix it." (the selected main model failed verification at launch, or its files are gone; the reason is "a file didn't match its SHA-256" or "its files are missing"; Verify Now and Re-download are offered); a queued switch "Switches when memory frees up: needs N GB, M GB free" with Cancel; "Halo's model service restarted; it loads <model> again when needed."; speed "N s per answer here" or "N s per answer est."; "Fits this Mac." The fit line says "Halo checks memory when it loads" until task 9.4 refits the formula (D5).

**Switch popover** (offer on): "Use <model> as the main model?", the cost line ("Halo loads it when a feature needs it." when nothing is resident; otherwise "Halo unloads <current> and loads <model>, about N s est.", without the clause when `loadSeconds` is nil, D14), Cancel and Switch. A model whose quick check has not run on this engine says "Halo checks it first, then switches." (with "about N s" when known); a failed check refuses with its sentence.

**One pick, one fallback rule.** One source names Halo's pick for this Mac: `CatalogRanking.mainModel(...).best` when the catalog has lab results, else the tier default. The no-model row and the Best block both use it, and the Best block is hidden while the no-model row shows, so the pane never shows two recommendations or two Download buttons for one model. The selection rule (`MainModelSelection.resolve`, pure, HaloCore) applies whenever the selected main model is not installed and ready, including the first install: the tier default if installed and its quick check passed, else the best installed model that passed its quick check (ranking order), else none. So the first downloaded model that passes its quick check becomes "Main model" without a click. Remove... on the main model names the result in its confirmation ("Halo uses <next> as the main model." or "Halo will have no language model.").

**Best for this Mac** (Main model job, offer on): the Best row and up to two alternatives that fit, each with evidence words (lab scores labelled "lab", for example "Ask 9/11 lab · notes 0.83 lab", and the speed with "here" or "est.") and its install state ("Main model", "On disk") or Download with its size, one trailing Download column under one `LeavesMacCartouche`; a count line "N more fit this Mac · See All" (absent when zero); the lab run date ("Tested in Halo's lab · lab run 6 Dec 2026", and past 60 days "Lab results from 6 Dec 2026." with no update instruction, since no update control ships before `add-release-pipeline`). When Best is the main model the block leads with "Halo is using the best tested model for this Mac." When Best is installed but is not the main model, it leads with "<model> is the best main model for this Mac on Halo's tests." and Use as Main Model..., which opens the same popover. Absent on 8 GB (no budget, D5), when the catalog has no lab results, and while the no-model row shows. See All opens a plain sheet listing every catalog entry with the same row anatomy and Download; it makes no network request until Download.

**Gold and accessibility.** Gold appears only in the verified SHA-256 hallmark that `HallmarkView` draws on a row (DESIGN.md allows it in Settings for a verified hallmark); state words are glyph plus ink, progress is graphite, the cartouche is the warning color. VoiceOver: every row has a label naming the model, its state words and status sentence; accessibility custom actions on each row expose its buttons (Use as Main Model..., Verify Now, Show in Finder, Remove..., Pause, Resume, Cancel); `NSAccessibility.post(.announcementRequested)` announces stage changes only ("Download started", "Download paused", "<model> installed", "<model> download failed: <reason>", "<model> passed Halo's quick check" or the failure sentence), never per percent. The pane stays the existing grouped `Form`, like System Settings: its buttons are reachable with Keyboard Navigation on and through the VoiceOver actions; a focusable single-List layout (models design §3.9) would be a second pane anatomy and is not adopted. Return on a row is not a switch.

**Copy and renders.** All copy is constants in `LanguageModelsViewState` so tests assert exact words. `make snapshots` gains ten entries (twenty PNGs): `settings-models-llm-offer-off` (the Release state today: budget line and one installed row), `settings-models-llm` (48 GB, offer on, main model on disk, Best collapsed), `settings-models-llm-downloading` (queued, downloading, paused, checking rows), `settings-models-llm-none` (offer on, no language model yet), `settings-models-llm-16gb` (Best with alternatives, Best on disk but not main), `settings-models-llm-8gb` (live sentence, no Best), `settings-models-llm-states` (one fixture stacking quick check failed, assigned model unavailable, queued switch, unloaded to free memory, service restarted, download failed), `settings-models-switch`, `settings-models-catalog` and `settings-models-remove`. `WindowSnapshot.capture` grabs one `SCWindow`, so the switch popover's content (`SwitchConfirmView`), the See All sheet's content (`CatalogListView`) and the Remove... confirmation each render in their own fixture window at their real size rather than attached to the pane.

### D17. Persistence

No `HaloData` schema change (no migration conflicts with in-flight changes). The main-model selection (`llm.mainModel`, nil until `MainModelSelection.resolve` picks one, D16), quick check results, speed measurements, the download queue and load rates live in the app's `UserDefaults` (no user text; tests use `UserDefaults(suiteName:)`). The calibration EWMA seeds and `lastExit` live in the service's own defaults. Owner pins and the `model_pin` table arrive with `add-model-browser`, which may move these keys.

### D18. Debug triggers

All `#if DEBUG`, in `App/LanguageModels/LLMDebugTrigger.swift`, absent from Release:

- `-HaloLLMPrompt <text>` with optional `-HaloLLMModel <id>` (default: the tier default if installed) and `-HaloLLMOutput <absolute file>`: activate, generate once (role `agent`), log `llm prompt model=<id> loadMs= prefillTokPerSec= decodeTokPerSec= peakBytes= ttftMs=` and write the result JSON (with text) to the output file only; then quit.
- `-HaloLLMDemo preemption`: one 16k-token synthetic background request (role `notes`) and, 1 s later, an interactive prompt; logs `llm preempted background step=<n>` and `llm resumed`; quit when both finish.
- `-HaloLLMPressure warning|critical`: calls `simulatePressure(level)` on the service, which runs the same handler the pressure source calls. The method is part of `HaloLLMServiceXPC` so the interface is one type; in the responder its body is `#if DEBUG` (the handler call) `#else` (a `llm simulatePressure ignored` code) `#endif`, so Release cannot drive the ladder; task 7.3 checks the Release `HaloLLM` binary for the Debug-only strings.
- `-HaloLLMLoad background-prefill|switch-loop|load-loop`: starts a G0 load condition until the app quits (D20).

### D19. Logging and signposts

`HaloLog.llm` lines are `.notice` with public ids, byte counts, milliseconds, token counts and enum codes only; never prompt or output text, never lengths of user text, never paths with the home folder (abbreviated to `~`). Signposts on `HaloLog.signposter`: `verify`, `modelLoad`, `warmUp`, `llmStep`, `llmFirstToken`. CLAUDE.md's signpost list gains them.

### D20. `make g0` conditions

Row 11 creates `make g0` with "the idle and a pluggable load condition" in `Evals/dictation-load/`. This change ships the GPU conditions as Debug triggers (D18): `background-prefill` (repeated 16k-token `notes` prefills on the main model), `switch-loop` (4B and 9B activations in a loop), `load-loop` (repeated loads of the largest installed tier default, so key-down lands inside a large tensor), plus the first catalog download of a tier default with its install hashing and quick check. Task 11.2 registers them in row 11's harness when `Evals/dictation-load/` exists on this branch; otherwise it records them as pending for the lead. The G0 run itself (at least 200 pairs per condition on the M4 Max) is lead-scheduled on an idle Mac.

### D21. Tests

- Offline and model-free by default. HaloCore: `ModelSpecCodingTests`, `RegistryTests` additions, `VerifiedStampTests`, `VerifierPauseTests`, `LLMContractTests`, `LLMServiceClientTests`, `DictationGuardTests`, `LLMBudgetTests` (budget, fit, admission, `ResidencyPlanner`, the 8 GB sentence), `StepSizerTests`, `SpeedEstimatorTests`, `CatalogRankingTests` (catalog decoding, Wilson, ranking, `MainModelSelection`). HaloModels: `ModelStoreTests` and `ResourceCoordinatorTests` additions, `ResourceCoordinatorQueueTests`, `ResourceCoordinatorGuardTests`. HaloLLMEngine through `make test`: `SafetensorsHeaderTests`, `HaloLoaderTests` (MLX on the CPU device only), `TokenizerBridgeTests`, `GPUGateTests`, `GeneratorTests`, `ModelManagerTests`, `ServiceVerifierTests`, `CalibrationTests`, `MemoryPressureTests`, `MemoryPolicyTests`, `QuickCheckTests`, `SpeedCheckTests`, `LLMServiceResponderTests`, `GateProbeScoringTests`. HaloUI: `LanguageModelsViewStateTests`. HaloAppTests: `LanguageModelCoordinatorTests` (fake client, fake signals), `CatalogResourceTests`, `CatalogSheetNetworkTests`.
- Opt-in GPU suite `NoCopyBufferTests` (`HaloLLMEngineTests`), only with `TEST_RUNNER_HALO_GPU_TESTS=1 make test`; skipped by default.
- Opt-in real-model suite `LLMRealModelTests` (`HaloLLMEngineTests`), only with `TEST_RUNNER_HALO_LLM_MODEL_TESTS=1 make test`: reads the installed store (Qwen3.5-4B required, others used when installed), never downloads or writes. Cases: `loaderParity`, `generateRoundTrip`, `okProtocol`, `quickCheckPasses`, `speedCheckRates`, `preemptionAtStepBoundary`, `guardPausesDecode`, `fitRefit`. It is written and compiled in group 6 (skipped by default) and run in group 9. A separate variable keeps the existing `HALO_MODEL_TESTS` runs from needing language models.
- CI sets none of these variables; task 13.4 checks the workflows and that both opt-in suites report Skipped in a default run.

## Integration with in-flight changes

- `add-dictation-cleanup` (11): owns `make g0` and the cleanup path in `HaloSpeech.xpc`. Seam: D20 conditions; nothing here touches the speech service. The generic cleanup profile on the resident model is `add-model-browser`'s.
- `add-library-views`: owns the sidebar and its footer. This change does not add role words to the footer or the menu bar.
- `add-dictation-history`: owns schema v3 for history; this change adds no migration (D17).
- `add-capture-hub`: owns `MicrophoneCapture`; `DictationSignal` is unchanged and only read here.
- `dictation-acceptance`: no overlap.
- Files this change edits that siblings may also edit: `App/AppDelegate.swift` (the coordinator start line and the signals-to-`ResourceCoordinator` guard wiring), `App/WindowSnapshot.swift` (new lines in the Settings group), `App/Settings/SettingsPanes.swift` and `SettingsFixtures.swift` (Models pane only), README.md and CLAUDE.md (section 2 bullet and the LLM rows). The lead resolves line conflicts at merge.

## Dependency pins

(D2 table. Task 1.3 appends the resolved transitive versions here with the date.)

- 2026-12-06 (task 1.2): upstream re-check. GitHub releases: mlx-swift-lm 3.33.0 (2026-11-17), 3.32.3 (2026-09-30), 3.31.4 (2026-06-30); swift-transformers 1.4.0 (2026-11-02) is the latest; swift-jinja 3.3.0 (2026-12-05), 3.2.1 (2026-11-17); mlx-swift 0.33.0 (2026-10-27), 0.32.3, 0.32.2, 0.31.6. Tags resolve to the D2 commits (`git ls-remote`: mlx-swift 0.31.4 `dc43e62d`, mlx-swift-lm 3.31.4 `bd4b7434`, swift-transformers 1.4.0 `402a8a11`, swift-jinja 3.2.1 `3104efda`). Newer releases noted, not adopted: mlx-swift-lm 3.32.3 needs mlx-swift `.upToNextMinor(from: "0.32.3")`, and mlx-swift 0.31.6 and 0.32.3 declare swift-tools 6.3 (Xcode 27); swift-jinja 3.3.0 stays out (D2). Hugging Face `api/models`: Qwen3.5-4B-MLX-4bit `32f3e8ecf65426fc3306969496342d504bfa13f3`, Qwen3.5-9B-4bit `8b2b98c00a6b4d291155e4890773ca8f769aee53`, Qwen3.6-35B-A3B-4bit `38740b847e4cb78f352aba30aa41c76e08e6eb46`, each equal to D4 and `gated` False.
- 2026-12-06 (task 1.3): `make resolve` added these pins to `Package.resolved`: mlx-swift-lm 3.31.4 (`bd4b7434e6bdb588c7ef55706ff8904cb7fd4c57`, MIT), swift-transformers 1.4.0 (`402a8a1105f52038b0949d9596981fc9e32bed17`, Apache-2.0), swift-jinja 3.2.1 (`3104efda56131c37dda52e9142f02cc2425c02e6`, Apache-2.0), and the transitive swift-collections 1.7.7 (`1fafba0208bc3daf47ecd707fc41d2f40c4337e7`, Apache-2.0), swift-syntax 603.0.2 (`79e4b74a295b6eb74a8b585e3a39d29e70c1dbd1`, Apache-2.0, mlx-swift-lm's macro target only) and yyjson 0.13.0 (`6447536015f3d600f3d65323b10976103b337ca7`, MIT). yyjson is 0.13.0, not the 0.12.0 D2 expected: Xcode 26.0.1 reads swift-transformers' `Package@swift-6.1.swift`, which pins yyjson exactly at 0.13.0 and asks swift-huggingface for `"0.9.0"..<"2.0.0"` (still satisfied by 1.0.1). Its `Xet` trait is off, so swift-xet is not resolved. Unchanged: mlx-swift 0.31.4, swift-huggingface 1.0.1, swift-crypto 4.5.2, swift-asn1 1.7.6, swift-numerics 1.1.1, EventSource 1.6.1.

## Risks / Trade-offs

- K1. Halo's loader is new code on a critical path; a wrong rename or quantization silently degrades output. Mitigation: the parity test against `loadWeights` (opt-in, run by task 9.2 on the dev Mac), and the quick check's protocol test on every download.
- K2. Metal may reject the no-copy page-aligned buffers, or MLX may silently copy tensors whose length is not a page multiple (D7). Mitigation: task 5.2 spike with page-multiple and odd lengths before the loader lands, run on the dev Mac; fallback in D7.
- K3. A 20.4 GB download and two more for `make catalog` on the dev Mac (222 GB free on 2026-12-06). Mitigation: downloads only through Halo's store, once, during lead-scheduled real-model tasks; tests never download.
  - 2026-12-06 (task 1.1): `df -g ~` shows 253 GB available on the dev Mac at baseline.
- K4. Re-authored probe fixtures may not reproduce the research bars (Qwen3.5-4B scored 7/11 on the original 11 tasks, exactly the bar). Mitigation: `gateVersion 1` scores stand alone; if a tier default fails its own bar on the new fixtures, task 10.6 records it and the lead decides whether to adjust the fixture or the bar (Open question 2).
- K5. Preempting background prefill keeps its KV in memory while the interactive job runs. Mitigation: admission counts both; a background job whose KV no longer fits is cancelled with `cancelled` and requeued.
- K6. Linking swift-huggingface into `HaloLLM.xpc` (through `Hub`). Mitigation: guard 6 extension and the offline tokenizer test; no network entitlement change exists to rely on (Halo is not sandboxed).
- K7. The fit formula is unvalidated (models design §2.7). Mitigation: no "Doesn't fit" copy until task 9.4 refits it; admission is the authority.
- K8. A lost guard release would block the model. Mitigation: `DictationController` sends one settled per keyDown, and the service releases on connection invalidation or two missed heartbeats (D9), never on elapsed time, so long hands-free dictations stay protected.
- K9. The gated offer (D16) leaves built views unseen by owners until the first consumer. Mitigation: every gated state is unit-tested and rendered by `make snapshots`, and the consumer change re-reviews the PNGs when it flips the constant.

## Migration Plan

No data migration. Existing installs keep their models; launch now writes stamps after the first full verification of each model (one extra full hash per model, once).

## Open Questions

1. Resolved by the plan review (2026-12-06), see Review decisions: the views ship built and reviewed; Download, Best and Use as Main Model... are gated off by `LanguageModelOffer.isEnabled` until the first consumer (D16).
2. If a tier default misses its own bar on the re-authored fixtures (K4), adjust the fixture or the bar? Default: keep the bar, record the miss, and the tier default stays the main model by D10 with a "with a limit" line.
3. `memory_pressure -S -l critical` may need root on macOS 26.1; the Debug trigger is the fallback for the ladder test (task 9.6 records which worked).

## Review decisions

Plan review of 2026-12-06 (scope, platform, verification and product lenses). Every finding below was checked against the repository and applied unless marked otherwise.

Applied:

- 2026-12-06: Guard staleness is liveness-based: 20 s heartbeats, release on invalidation or two missed heartbeats; the 120 s release is gone (D9, K8, task 3.3, 6.1).
- 2026-12-06: A guard transition never launches `HaloLLM.xpc`; the client sends it only over a live connection and first on every new connection; the budget line reads Metal and VM statistics in the app, and status polls only a live connection (D3, D5, D9, task 7.1).
- 2026-12-06: The guard lives in `ResourceCoordinator`, as synthesis D9 says; the app feeds it from `DictationController.signals()`. Because this matches D9, the synthesis D9 text needs no amendment; task 12.6 amends rows 13 and 14 only (D9).
- 2026-12-06: MLX tests in default `make test` run on the CPU device; the Metal no-copy spike is behind `TEST_RUNNER_HALO_GPU_TESTS=1` (D7, D21, tasks 5.2, 5.3, 13.4). Chosen over a `$(CI)` skip because an opt-in variable cannot be forgotten by a new workflow.
- 2026-12-06: The no-copy spike covers odd lengths and records whether MLX copied; the requirement says page-multiple tensors are zero-copy (D7, K2, specs/llm-service).
- 2026-12-06: HaloUI keeps no dependency; the view state takes HaloUI-local inputs and `ModelsPaneBuilder` maps (D1, task 8.1).
- 2026-12-06: The scratch long form is provenance only; decisions are restated here; task 12.6 amends synthesis rows 13 and 14 and adds the delivery list to report 16 (Context, task 12.6).
- 2026-12-06: `make catalog` builds with `-O` and `GCC_OPTIMIZATION_LEVEL=s`; results record the build and the lint rejects unoptimized speeds (D15, task 10.3, 10.4).
- 2026-12-06: XPC transaction begins with a resident model or queued job and ends when neither remains (D6, D10, task 6.3).
- 2026-12-06: The Details popover is cut (row 14's); facts go on the row (revision, hallmark) and in the status sentence (D16).
- 2026-12-06: Guard 5 covers `Tokenizers`, `Jinja`, `MLXLMCommon` and `MLXLLM` imports and the two manifests; smoke check 12 rejects their symbols outside `HaloLLM.xpc` (D2, tasks 1.4, 1.5).
- 2026-12-06: Roles reuse `ModelRole`; Goal 2 says consumers extend the contract; `jsonSchema` is dropped (no constrained decoding in 3.31.4); `simulatePressure` is listed in the spec (D3, specs/llm-service).
- 2026-12-06: Background checks never borrow the main slot; they wait for an idle or empty slot (D12, task 6.3).
- 2026-12-06: The "Assigned model unavailable" state is in the status order, the view state and a scenario (D16, specs/app-settings).
- 2026-12-06: `.normal` is in both pressure-source masks (D10, task 6.5, 7.1).
- 2026-12-06: The gate runner takes `-HaloGateFixtures`; the fixtures stay out of every bundle (D15, task 10.3).
- 2026-12-06: `HaloLLMEngineTests` declares `resources: [.copy("Fixtures")]` (D1, task 1.3).
- 2026-12-06: Release checks cover the `HaloLLM` binary (gate strings, `simulatePressure` handler) with `test -x` first (D15, D18, tasks 7.3, 10.3).
- 2026-12-06: Every model-touching path runs under one scheduler token, so no job resumes against a released model (D6, task 6.3).
- 2026-12-06: Critical exit drains 300 ms, and the client maps an interruption during a call to `cancelled` (D3, D10, tasks 3.2, 6.5).
- 2026-12-06 (blocking): The service-side stamp check is its own task with tests (`ServiceVerifier`, D6 step 7, task 6.4).
- 2026-12-06: The skipped and passed checks for `LLMRealModelTests` use `"result" : "Skipped"` and `"result" : "Passed"` (tasks 9.2, 13.4).
- 2026-12-06: `LLMRealModelTests` is written in group 6 and only run in group 9; suite names in D7 and D21 match the tasks (task 6.9).
- 2026-12-06: The pause-hook tests can fail: 2.3 holds the pause and counts reads, 4.2 proves no hash by keeping the stamp fields while changing bytes (tasks 2.3, 4.2).
- 2026-12-06: Every scenario named by the verification lens has a test case (tasks 3.x to 10.x).
- 2026-12-06: The dense estimate divides by the checkpoint's safetensors bytes (its calibration basis) and MoE by computed active bytes per token, in one `decodeBytesPerToken` field (D5, D14, task 3.6).
- 2026-12-06: Real-app launches use `open -W -n` after a `pgrep` check (group 9, task 11.1).
- 2026-12-06: Docs verifies check `make catalog`, the opt-in variables and the snapshot count; HaloPlatform/CLAUDE.md gets the 1 s hold-over; Open question 3 points to task 9.6 (tasks 12.2, 12.3).
- 2026-12-06: Open question 1 is resolved by gating Download, Best and Use as Main Model... behind `LanguageModelOffer.isEnabled`, off until the first consumer; the caption names no missing feature (D16, Goal 3). This keeps the lead brief's "a Models settings row showing the active tier is acceptable" and the computed task's "the Settings Language models rows ship here" (the rows ship and show for installed models).
- 2026-12-06: The Settings window keeps 600 by 620 for every pane; the rows use the two-line anatomy that fits; a no-truncation and no-scroll acceptance line is in task 8.4 (D16). Chosen over a per-pane resize because the aligned anatomy fits and a resize adds motion to every tab switch.
- 2026-12-06: Popover, sheet and Remove confirmation render as their own fixture windows; a stacked states fixture and the Release (offer off) state are added; ten entries, twenty PNGs (D16, task 8.4).
- 2026-12-06: Failed, out-of-disk, queued, paused and verifying copy are constants with tests; recovery uses the speech rows' Resume rather than a new Try Again, so the pane has one recovery word (D12, D16).
- 2026-12-06: One `LeavesMacCartouche` with one wording for the whole pane, and the Privacy Policy matches (D12, tasks 8.2, 12.5).
- 2026-12-06: One row anatomy: language model rows use the speech rows' anatomy and slots; progress is on the row, so the separate In progress section is dropped (D16).
- 2026-12-06: One pick (ranking best, else tier default) feeds both the no-model row and Best; `MainModelSelection.resolve` selects the first passing install without a click (D16, task 3.7, 7.1).
- 2026-12-06: Best rows carry lab and speed evidence words, and an installed Best that is not main gets one sentence and Use as Main Model... (D16).
- 2026-12-06: Time figures come from `SpeedEstimator.loadSeconds` and `checkSeconds`, and the clause is omitted without a basis (D14).
- 2026-12-06: Stage announcements and per-row accessibility actions are specified (D16).
- 2026-12-06: The verified SHA-256 hallmark is the one allowed gold; the no-gold test excludes only it (D16, task 8.1).
- 2026-12-06: The stale catalog line has no update instruction (D16).
- 2026-12-06: The 8 GB line says how much to free, and Best is absent on 8 GB (D5, D16).

Applied with a different choice than the finding suggested (reason recorded):

- 2026-12-06: Accessibility finding, "adopt the single List with focusable rows": not adopted. The pane stays the grouped `Form` every other Settings pane uses; a second layout would be a seam. Keyboard reach comes from Keyboard Navigation (the system setting every Settings pane relies on) and per-row VoiceOver custom actions (D16).
- 2026-12-06: Failed download "Try Again": the button is the existing Resume, which already means "continue from kept bytes" on the speech rows (D12).

Rejected: none.

Implementation notes:

- 2026-12-06 (task 2.4): smoke check 12's module pattern now needs a digit after the module name (`(11MLXLMCommon|10Tokenizers|5Jinja)[0-9]`). `EngineVersion`'s memberwise init mangles its `swiftJinja` label by word substitution as `0H5JinjaAC...`, which the old pattern read as a Jinja reference in HaloSpeech and `Halo.debug.dylib`. A real module reference is always followed by the next identifier's length; the tightened pattern still matches 21,820 symbols in `HaloLLM` and none elsewhere.
- 2026-12-06 (task 3.1): every reply-bearing call replies an `LLMReply<Value>` (`value` or `failure(LLMServiceError)`), so a service error reaches the client as is; `unload` replies an empty `LLMAck` so callers can wait for it; `cancel`, `setDictationGuard` and `simulatePressure` stay one-way. `QuickCheckResult.stages` is keyed by stage name (`B`, `B0`, `C`) so it encodes as a JSON object.
- 2026-12-06 (task 3.2): the client maps any `ServiceClientError.connectionFailed` during a call to `cancelled` (NSXPC reports an interruption and an invalidation through the same error handler); an interruption invalidates the connection so the next call opens a new one whose first message is the guard state; `cancel` uses a live connection only.
- 2026-12-06 (task 3.4): `EightGigabyteVerdict.neededBytes` is the constant 4,800,000,000 (the D5 "about 4.8 GB") until task 9.4 refits the formula; `FitEstimator.prefillTransientBytesPerStepToken` is seeded at 1,800,000 bytes from the 4B one-pass peak in gap-whole-stack section 3 (5.44 GB at 36.8k tokens, step 512).
- 2026-12-06 (task 3.6): the bandwidth rule's prefill rate is the decode rate times 15 (the 4B on the M4 Max, 1,800 against 119 tok/s), scaled by the chip's decode and prefill slowdowns where gap-whole-stack 6.1 lists them. The lab path scales the lab chip's rates by both chips' slowdowns. Chip table: M4 Max 546 GB/s, M1 68.25, M2 100, M3 100, M4 120, M5 153, A18 Pro 60.
- 2026-12-06 (task 3.7): the speed target is computed from the same rates: an Ask turn is a 2,000-token prompt and a 100-token reply (under 6 s), notes after stop are a 2,000-token tail and a 400-token reply (10 s on Max-class chips, 60 s elsewhere). Ties need overlapping 90% Wilson intervals on both the Ask and the notes reference sets. A missing local quick check counts as pending (eligible); a failed one does not.
- 2026-12-06 (task 2.2): the registry keeps the task's names `qwen35_4B`, `qwen35_9B` and `qwen36_35BA3B` with a `swift-format-ignore: AlwaysUseLowerCamelCase` line on each, so later tasks and docs that name them stay correct.
- 2026-12-06 (task 4.3): `ModelReadiness.failed` keeps its `ModelStoreFailure`; the kept bytes are `stagedByteCount(_:)` and the D12 sentences stay HaloUI constants (task 8.1, review decision "Failed, out-of-disk, queued, paused and verifying copy are constants"), so `ResourceCoordinatorQueueTests` asserts `.failed(.download)` with the kept bytes rather than the words. A full disk during a download (`ENOSPC` or Cocoa's out-of-space write error) now fails as `.insufficientSpace`, which the row words as "The disk filled up." `queued(position:)` counts the queued downloads ahead, the running one included. Queued and paused entries are skipped by `refresh()`; the queue also waits for a direct `install(_:)` (onboarding, Diagnostics) to end, so only one install runs at a time.
- 2026-12-06 (task 4.4): the HaloCore byte counter of task 2.3 is internal, so `ResourceCoordinatorGuardTests` proves the pause by a 12 MiB verification that is still `.verifying` 300 ms into a held guard and completes after the release; with the hook disabled the same case fails (checked by mutation). `guardChanges()` yields only changes, with no initial value; the release after the 1 s hold-over is a main-actor timer.
