# HaloML

The only package with machine-learning dependencies. It confines MLX to `HaloLLM.xpc` and FluidAudio to `HaloSpeech.xpc`, so neither ever reaches the app process. `HaloSpeechEngine` is the speech engine behind `HaloSpeech.xpc` (add-speech-service): Parakeet Ultra through FluidAudio on the CPU and Neural Engine, Parakeet TDT v2 as the English fallback, and Apple `SpeechTranscriber` as the zero-download fallback. `HaloLLMEngine` is the language model engine behind `HaloLLM.xpc` (add-llm-service): one `ModelManager` actor that loads a verified model with Halo's own bounded loader, admits work against free memory, runs interactive work before background work with preemption at step boundaries, yields to dictation through the GPU gate and sheds under memory pressure. The repository guide is the root [CLAUDE.md](../../CLAUDE.md); decisions come from [docs/research/00-synthesis.md](../../docs/research/00-synthesis.md) `openspec/changes/add-speech-service/design.md` and `openspec/changes/add-llm-service/design.md`.

## Manifest

- `Package.swift`: swift-tools 6.2, platform macOS 26.0. Warnings are errors in every target.
- Dependencies: `HaloCore` (local path), `mlx-swift` pinned `exact: "0.31.4"` (0.31.5 and later need swift-tools 6.3, Xcode 27), `mlx-swift-lm` `exact: "3.31.4"` (MIT, the last release on mlx-swift 0.31), `swift-transformers` `exact: "1.4.0"` (Apache-2.0, product `Tokenizers` only), `swift-jinja` `exact: "3.2.1"` (Apache-2.0; 3.3.0 not adopted), `FluidAudio` pinned `exact: "0.18.5"` with `traits: []` (the engine uses only ASR, which no trait gates). swift-transformers' `Tokenizers` links its `Hub` target (and so swift-huggingface 1.0.1) into `HaloLLM.xpc`; it is never called there (add-llm-service D2).
- Products and targets:
  - `HaloLLMEngine` depends on `HaloCore`, `MLX`, `MLXNN`, `MLXLLM`, `MLXLMCommon`, `Tokenizers` and `Jinja`. It never imports `Hub`, `HuggingFace` or `HaloModels`.
  - `HaloSpeechEngine` depends on products `HaloCore` and `FluidAudio`.
  - `HaloSpeechEngineTests` (test target) depends on `HaloSpeechEngine`, `HaloCore` and `FluidAudio`. `HaloLLMEngineTests` depends on `HaloLLMEngine`, `HaloCore` and the same MLX, tokenizer and Jinja products, with `resources: [.copy("Fixtures")]` (a tiny tokenizer). MLX in its default cases runs on the CPU device (`Device.withDefaultDevice(.cpu)` inside `withError`).
- Resolved pins are committed in `Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`. `Packages/*/Package.resolved` is gitignored.
- FluidAudio 0.18.5 also exports a top-level `ModelRegistry`: a file that imports both modules writes `HaloCore.ModelRegistry`.

## What exists today

| Target | File | Content |
|---|---|---|
| `HaloLLMEngine` | `Sources/HaloLLMEngine/MLXLink.swift` | links MLX so its Metal library lands in `HaloLLM.xpc` (smoke check 7) |
| `HaloLLMEngine` | `Sources/HaloLLMEngine/ModelManager.swift`, `ModelManagerParts.swift` | `ModelManager` (actor; every `MLXArray` and model stays inside it): `.main` and `.second` slots, one scheduler token for every model-touching path, admission, beside or borrow, the switch transaction with rollback (D6), interactive before background with preemption at step boundaries (D8), lazy loads on the first request, the XPC transaction held only while a model is resident or a job is queued, the `.critical` handler (cancel, unload, `lastExit = memoryPressure`, exit after a 300 ms drain). `MLXMemoryHooks` and `MachineInfo` are its seams |
| `HaloLLMEngine` | `Sources/HaloLLMEngine/HaloLoader.swift`, `SafetensorsHeader.swift` | Halo's loader (D7): safetensors headers parsed and validated in Swift, `sanitize` run over lazy placeholders to learn the surviving tensors, each pass-through tensor read with `pread` in chunks of at most 32 MiB into a page-aligned `vm_allocate` buffer wrapped without a copy, the guard checked between chunks; a tensor that `sanitize` computes refuses the load (`needsConversion`). 2 threads at utility for background loads, 4 at userInitiated for owner loads |
| `HaloLLMEngine` | `Sources/HaloLLMEngine/MLXResidentModel.swift` | `MLXModelLoader`, the resident model and `MLXStepRunner` (prefill steps and one-token decode over one KV cache) |
| `HaloLLMEngine` | `Sources/HaloLLMEngine/TokenizerBridge.swift` | adapts swift-transformers' `Tokenizers` to `MLXLMCommon.Tokenizer` from a local verified folder only; renders chat templates with ordered `Jinja.Value` tool schemas and `enable_thinking: false` |
| `HaloLLMEngine` | `Sources/HaloLLMEngine/Generator.swift`, `Calibration.swift` | Halo's prefill loop and decode: one `llmStep` signpost per step and `llmFirstToken`; background steps sized by `HaloCore.StepSizer`, seeded by a per-chip calibration stored per model, revision and engine in the service's defaults |
| `HaloLLMEngine` | `Sources/HaloLLMEngine/GPUGate.swift` | the dictation gate in the service: blocks new GPU submissions while held; released by `released`, connection invalidation or two missed 20 s heartbeats (D9) |
| `HaloLLMEngine` | `Sources/HaloLLMEngine/MemoryPolicy.swift`, `MemoryPressureMonitor.swift`, `HostProbes.swift` | MLX's cache limit by memory (256 MiB, 512 MiB, 1 GiB), never a wired limit; the pressure source with `.normal`, `.warning`, `.critical` in its mask; free plus inactive memory and the XPC transaction hook (D10) |
| `HaloLLMEngine` | `Sources/HaloLLMEngine/ServiceVerifier.swift` | the stamp check before every load, a full SHA-256 on a mismatch (paused by the gate), signpost `verify` (D6 step 7, D11) |
| `HaloLLMEngine` | `Sources/HaloLLMEngine/QuickCheck.swift`, `SpeedCheck.swift` | the quick check (stages B0, B and C, guard time excluded) and the speed check (warm-up, then three runs of a 2,048-token prefill and a 128-token decode) (D13, D14) |
| `HaloLLMEngine` | `Sources/HaloLLMEngine/LLMServiceResponder.swift` | the `@objc` object `HaloLLM.xpc` exports for `HaloLLMServiceXPC`; `simulatePressure` runs the handler only in Debug |
| `HaloLLMEngine` | `Sources/HaloLLMEngine/GateRunner.swift`, `GateProbes.swift` | Debug only (`#if DEBUG`): the headless gate runner `make catalog` drives (`-HaloGateCatalog -HaloGateModels -HaloGateFixtures -HaloGateOut -HaloGateBuild`), with the Ask and notes probes over `Evals/llm-gate/`; it writes `App/Resources/ModelCatalog.json` and refuses an unoptimized build that claims `-O` (D15) |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/SpeechEngine.swift` | `SpeechEngine` (actor): engine states, `prepare()`, `startLoadsIfNeeded()`, `prewarm(language:)`, `beginSession(language:kind:)`. Loads nothing in `init`; the first speech-interface message starts the loads, Ultra then v2, one at a time; after the first ready model it begins one XPC transaction so the model stays resident. Signposts `modelLoad` and `prewarm` |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/SpeechServiceResponder.swift` | `SpeechServiceResponder`, the `@objc` object `HaloSpeech.xpc` exports for `HaloSpeechServiceXPC`: concurrent sessions by id (dictation and Always-on), appends in order per session, `finishSession` in the `finalPass` signpost. `ping` never starts a load |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/SpeechRouting.swift` | `SpeechRouting`: only the Apple locale per language and the FluidAudio language hint (none for fr, ja, zh). The engine table lives in `HaloCore` (`SpeechServiceStatus.engine(for:ultra:v2:appleLanguages:)`, add-permissions-onboarding D3), and `SpeechEngine` calls it |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/AneScheduler.swift` | `AneScheduler` (actor) and `AneJobKind` (`dictationFinal`, `alwaysOnLive`, `alwaysOnPost`, `background`): one Core ML job at a time; dictation finals before Always-on live before Always-on post before background; background dropped when busy or inside the 2 s `residencyWindow` |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/DictationSession.swift` | internal Parakeet session: batch up to 15 s (240,000 samples), promoted to a sliding window beyond; sliding appends and finish run through `AneScheduler` as the session's job kind (`dictationFinal`, or `alwaysOnLive` for Always-on); while in batch mode each append asks for a re-warm (at `.userInitiated`, none once `finishSession` has arrived), which the scheduler runs at most once per 2 s window (D6) |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/ParakeetBackend.swift` | `ParakeetBackend`: `configuration()` (`.cpuAndNeuralEngine`), `asrVersion(for:)` (`.ultra` or `.v2`, never `.v3`), `liveLoader`; re-verifies the install directory with `ModelVerifier` before every load and rejects an unlisted `CtcHead.mlmodelc`; the only file that calls FluidAudio's ASR API |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/AppleSpeechBackend.swift` | `AppleSpeechBackend`: `SpeechTranscriber` for locales whose asset is already installed; never downloads or reserves an asset |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/SpeechBackends.swift` | the test seams: `TranscriptionSession`, `ParakeetRunner`, `SlidingSession`, `SpeechRecognizerBackend`, `ParakeetLoader`, `SpeechClock` |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/SpeechLibraryLogging.swift` | `SpeechLibraryLogging.apply()`: FluidAudio's `AppLogger` at `.warning` and above, not mirrored to stderr (its debug lines can contain transcript text) |

`project.yml` wires `HaloSpeech` to `HaloSpeechEngine` and `HaloLLM` to `HaloLLMEngine`; the `Halo` app target does not depend on HaloML. `Services/HaloLLM/main.swift` applies `MemoryPolicy`, branches to the gate runner on `-HaloGateCatalog` in Debug only, and runs `ServiceHost.run(kind:interface:makeResponder:)` with an `LLMServiceResponder` over one `ModelManager` and `GPUGate`. `Services/HaloSpeech/main.swift` calls `SpeechLibraryLogging.apply()`, creates the live `SpeechEngine` and runs `ServiceHost.run(kind:interface:makeResponder:)` with a `SpeechServiceResponder`.

## Tests

`Tests/HaloSpeechEngineTests/` (Swift Testing, fakes in `Fakes.swift`): `RoutingTests`, `AneSchedulerTests`, `DictationSessionTests`, `SpeechEngineTests`, `SpeechServiceResponderTests`, `SpeechLibraryLoggingTests`, `LinkTests`. They need no model, no network and no Apple speech asset, and run only through `make test` (the scheme lists `HaloML/HaloSpeechEngineTests`), never `swift test`. `Tests/HaloLLMEngineTests/` (also only through `make test`): `SafetensorsHeaderTests`, `HaloLoaderTests` (parity with `loadWeights` on a tiny quantized `qwen3` on the CPU device), `TokenizerBridgeTests` (offline), `GPUGateTests`, `GeneratorTests`, `ModelManagerTests`, `ServiceVerifierTests`, `CalibrationTests`, `MemoryPressureTests`, `QuickCheckTests`, `SpeedCheckTests`, `LLMServiceResponderTests` and `GateProbeScoringTests`, with fakes in `Fakes.swift`. None needs a model, the network or the GPU.

The real-model suite `RealModelTests` is opt-in: `TEST_RUNNER_HALO_MODEL_TESTS=1 make test` (xcodebuild passes `TEST_RUNNER_`-prefixed variables to the test process without the prefix). It reads the installed store, never writes or downloads, and synthesizes its audio with `/usr/bin/say` into a temporary directory. CI never sets the variable.

Two more opt-in suites live in `HaloLLMEngineTests`; CI sets neither variable and both report Skipped in a default run:

- `LLMRealModelTests`: `TEST_RUNNER_HALO_LLM_MODEL_TESTS=1 make test`. Reads the installed language models (Qwen3.5-4B required, the 9B and the 35B-A3B used when installed), never writes or downloads; cases `loaderParity`, `generateRoundTrip`, `okProtocol`, `quickCheckPasses`, `speedCheckRates`, `preemptionAtStepBoundary`, `guardPausesDecode`, `fitRefit`. It skips a model that admission would not let run beside what the Mac is doing.
- `NoCopyBufferTests`: `TEST_RUNNER_HALO_GPU_TESTS=1 make test`. Wraps page-aligned buffers in MLX arrays on the GPU and checks that no copy happens (add-llm-service D7).

## Rules

- Load only from verified store directories: the engine computes each install directory itself with `ModelStoreLocation.installDirectory(for:root:)` from `HaloCore`'s `ModelRegistry`, and re-verifies it with `HaloCore`'s `ModelVerifier` in the service immediately before loading (add-speech-service D3, deciding add-model-store open question 1). No model path crosses XPC, and the service never downloads.
- CPU and Neural Engine only (`.cpuAndNeuralEngine`); never `.all`, never the GPU for ASR. Never Parakeet v3.
- Call `SpeechLibraryLogging.apply()` before anything touches FluidAudio. Halo's own speech lines are `.notice` with `privacy: .public` values and never contain transcript text, its length, or audio. A failed model's error description (it can name the install path) is logged only with `privacy: .private`.
- Apple speech assets are never downloaded or reserved here; the service uses only locales already installed.
- The `HaloSpeech` Core ML (e5) cache lives under the service's bundle id: `~/Library/Caches/io.github.camkeith.halo.dev.speech/` in Debug and `~/Library/Caches/io.github.camkeith.halo.speech/` in Release. The first Debug load after a bundle id or OS change is a compile (about 10 s for Ultra on an M4 Max), logged as `compile`; sessions use the fallbacks until it finishes (add-speech-service D3, add-dev-signing D6).
- Core ML work on the Parakeet models goes through `AneScheduler`, including each sliding-window chunk decode. Dictation uses `dictationFinal`. Always-on live hops and the stretch final use `alwaysOnLive`.

## Loader rules (add-llm-service D7)

- Every load goes through `ServiceVerifier` first and then `HaloLoader`; never call mlx-swift-lm's `loadWeights` or `LLMModelFactory` loading on the service path (tests use `loadWeights` only as the parity reference).
- Read only the tensors the text path keeps after `sanitize`; never read a vision tensor.
- Reads are chunked at 32 MiB at most and check the guard between chunks; owner loads use 4 threads at userInitiated, background loads 2 at utility.
- Every MLX call on the service path runs inside `withError` (mlx-swift's default handler exits the process).
- Never log prompt or output text, text lengths or paths with the home folder; `HaloLog.llm` lines carry ids, bytes, milliseconds, token counts and codes only.

## Dependency rules

- Lint guard 5 (`mlConfinement`, `Scripts/lint-guards.sh`, run by `make lint`): no other `Package.swift` names mlx-swift, ml-explore, FluidAudio, swift-transformers or swift-jinja; `project.yml` declares no remote package; no Swift file outside `Packages/HaloML` imports `MLX*` or FluidAudio, and no Swift file outside `Sources/HaloLLMEngine` and `Tests/HaloLLMEngineTests` imports `Tokenizers`, `Jinja`, `MLXLMCommon` or `MLXLLM`.
- Smoke check 7 (`metallib-confinement`): MLX's `default.metallib` exists in `HaloLLM.xpc` and nowhere else in the app.
- Smoke check 12 (`ml-confinement`): no FluidAudio symbols in the app executable, its Debug dylib or `HaloLLM.xpc`, and no `MLXLMCommon`, `Tokenizers` or `Jinja` symbols in the app executable, its Debug dylib or `HaloSpeech.xpc`.
- Smoke check 11: no frameworks embedded inside the services.
- Pin dependencies by exact version or revision, and record license and source in the change's `design.md`.
- Models are never bundled. They are installed by `Halo.app` through `HaloModels` into `ModelStoreLocation` install directories (`<root>/<org>/<name>@<revision>/`, pinned by revision and SHA-256 in `HaloCore`'s `ModelRegistry`); the engines load only from those directories and never download (lint guard 6, `hubConfinement`: no `HuggingFace*` or `Hub` import outside `Packages/HaloModels`, no `HaloModels` import under `Services/`).

## Build

Build HaloML only through Xcode: `make build` (then `make smoke` on that product, before `make test`). Never use `swift build` or `swift test` here; SwiftPM does not build MLX's Metal library. MLX compiles take minutes and saturate the CPU, so do not run them during latency benchmarks. `make resolve` updates the pins; every other build resolves only from `Package.resolved`.

## Planned

- (planned) Meeting job classes in `AneScheduler`, VAD and diarization (`add-meeting-capture`).
- (planned) CTC keyword boosting (`add-personalization`).
- (planned) The s1-mini cleanup model on a source-built llama.cpp CPU library (`add-dictation-cleanup`).
- (planned) Warm-child Core ML compile and cache watching (add-speech-service design.md open question 3).
- (planned) Streaming, tool calls in the contract and the Command Mode exemption (their consumers); embeddings (`add-context-retrieval`); owner-added models and stages A to D for them (`add-model-browser`); constrained decoding with mlx-swift-lm 3.33 (`upgrade-toolchain-xcode-27`).
- (planned) Toolchain upgrade to Xcode 27.2 with mlx-swift 0.33.x and FluidAudio traits declared in a local manifest (`upgrade-toolchain-xcode-27`).
