# HaloML

The only package with machine-learning dependencies. It confines MLX to `HaloLLM.xpc` and FluidAudio to `HaloSpeech.xpc`, so neither ever reaches the app process. `HaloSpeechEngine` is the speech engine behind `HaloSpeech.xpc` (add-speech-service): Parakeet Ultra through FluidAudio on the CPU and Neural Engine, Parakeet TDT v2 as the English fallback, and Apple `SpeechTranscriber` as the zero-download fallback. It also hosts the s1-mini cleanup model on a vendored, CPU-only llama.cpp (add-dictation-cleanup); the speech service only runs the model, and the rule passes, the guard and the fallback run in the app (`HaloCore`'s `CleanupPipeline`). `HaloLLMEngine` still only links MLX, plus a `ModelManager` admission queue for the planned one-resident LLM. The repository guide is the root [CLAUDE.md](../../CLAUDE.md); decisions come from [docs/research/00-synthesis.md](../../docs/research/00-synthesis.md) and `openspec/changes/add-speech-service/design.md`.

## Manifest

- `Package.swift`: swift-tools 6.2, platform macOS 26.0. Warnings are errors in every target.
- Dependencies: `HaloCore` (local path), `mlx-swift` pinned `exact: "0.31.4"` (0.31.5 and later need swift-tools 6.3, Xcode 27), `FluidAudio` pinned `exact: "0.18.5"` with `traits: []` (the engine uses only ASR, which no trait gates), and the vendored `LlamaCPU` (local path `Vendor/LlamaCPU`).
- `Vendor/LlamaCPU/` is llama.cpp tag `b12887` (commit `e89795bf78b5642f851d208c18e80de01eabbc3a`, MIT) as a static source drop: one C/C++ target `CLlama` (C11, C++17, `-O3` even in Debug, links `Accelerate`), CPU only, with the defines its `VENDOR.md` records (`GGML_USE_CPU`, `GGML_USE_CPU_REPACK`, `GGML_USE_ACCELERATE`, `GGML_USE_LLAMAFILE` and the rest). `include/module.modulemap` exposes `llama.h` and `ggml-cpu.h`. Re-vendor only with `Scripts/vendor-llama.sh` (it checks the commit, reads a reference CMake configure, and rewrites the tree); never edit the tree by hand and never run CMake in the build.
- Products and targets:
  - `HaloLLMEngine` depends on product `MLX`.
  - `HaloSpeechEngine` depends on products `HaloCore`, `FluidAudio` and `CLlama`.
  - `HaloSpeechEngineTests` (test target) depends on `HaloSpeechEngine`, `HaloCore`, `HaloCleanupEval` (the cleanup harness types, tests only), `FluidAudio` and `CLlama`. `HaloLLMEngineTests` depends on `HaloLLMEngine` only (no MLX load in those tests).
- Resolved pins are committed in `Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`. `Packages/*/Package.resolved` is gitignored.
- FluidAudio 0.18.5 also exports a top-level `ModelRegistry`: a file that imports both modules writes `HaloCore.ModelRegistry`.

## What exists today

| Target | File | Content |
|---|---|---|
| `HaloLLMEngine` | `Sources/HaloLLMEngine/MLXLink.swift` | `import MLX` only, so MLX and its Metal library link into `HaloLLM.xpc` |
| `HaloLLMEngine` | `Sources/HaloLLMEngine/ModelManager.swift` | `ModelManager` (actor) and `LLMRequestKind` (`interactive`, `background`): one job at a time on the planned resident LLM; queued interactive work preempts queued background |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/SpeechEngine.swift` | `SpeechEngine` (actor): engine states, `prepare()`, `startLoadsIfNeeded()`, `prewarm(language:)`, `beginSession(language:kind:)`. Loads nothing in `init`; the first speech-interface message starts the loads, Ultra then v2, then s1-mini (`cleanup`), one at a time, and every `prepare()` retries a model that is not installed or failed; `status.cleanup` reports the s1-mini state; after the first ready model it begins one XPC transaction so the model stays resident. Signposts `modelLoad` and `prewarm` |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/SpeechServiceResponder.swift` | `SpeechServiceResponder`, the `@objc` object `HaloSpeech.xpc` exports for `HaloSpeechServiceXPC`: concurrent sessions by id (dictation and Always-on), appends in order per session, `finishSession` in the `finalPass` signpost; `cleanup` decodes a `CleanupModelRequest`, asks the `CleanupModel` (`modelFailed` for a request that does not decode) and logs `cleanupLine(reply:threads:)`: `cleanup model result=<code> modelMs=<n or none> threads=<n>`. `ping` never starts a load |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/SpeechRouting.swift` | `SpeechRouting`: only the Apple locale per language and the FluidAudio language hint (none for fr, ja, zh). The engine table lives in `HaloCore` (`SpeechServiceStatus.engine(for:ultra:v2:appleLanguages:)`, add-permissions-onboarding D3), and `SpeechEngine` calls it |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/AneScheduler.swift` | `AneScheduler` (actor) and `AneJobKind` (`dictationFinal`, `alwaysOnLive`, `alwaysOnPost`, `background`): one Core ML job at a time; dictation finals before Always-on live before Always-on post before background; background dropped when busy or inside the 2 s `residencyWindow` |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/DictationSession.swift` | internal Parakeet session: batch up to 15 s (240,000 samples), promoted to a sliding window beyond; sliding appends and finish run through `AneScheduler` as the session's job kind (`dictationFinal`, or `alwaysOnLive` for Always-on); while in batch mode each append asks for a re-warm (at `.userInitiated`, none once `finishSession` has arrived), which the scheduler runs at most once per 2 s window (D6) |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/ParakeetBackend.swift` | `ParakeetBackend`: `configuration()` (`.cpuAndNeuralEngine`), `asrVersion(for:)` (`.ultra` or `.v2`, never `.v3`), `liveLoader`; re-verifies the install directory with `ModelVerifier` before every load and rejects an unlisted `CtcHead.mlmodelc`; the only file that calls FluidAudio's ASR API |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/AppleSpeechBackend.swift` | `AppleSpeechBackend`: `SpeechTranscriber` for locales whose asset is already installed; never downloads or reserves an asset |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/SpeechBackends.swift` | the test seams: `TranscriptionSession`, `ParakeetRunner`, `SlidingSession`, `SpeechRecognizerBackend`, `ParakeetLoader`, `SpeechClock` |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/Cleanup/LlamaRuntime.swift` | `LlamaRuntime`: `start()` drops every llama.cpp and ggml log message and initializes the backend once; `systemInfo` and `backendDevices()` for the tests. With `CleanupEngine.swift`, the only Swift file that imports `CLlama` |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/Cleanup/CleanupEngine.swift` | `CleanupModel` (the responder's seam), `CleanupEngine` (actor, a model host): `load(root:)` verifies the s1-mini install with `ModelVerifier` (no llama call when the file is absent or fails) and loads with the D7 parameters (`n_gpu_layers` 0, mmap, repack off and `n_ctx` 1,024 at 8 GiB, else 2,048, 8 threads with 8 or more P-cores, else at most 4); `generate` replies `modelNotReady`, `tooLong`, `deadline`, `modelFailed` or the trimmed text with `modelMilliseconds`. The pure `prompt(control:text:)`, `fits(prefix:turn:maxTokens:nCtx:)` and `maxTokens(inputTokens:)`. `LlamaCleanupHost` decodes the prompt prefix once and keeps it, trims the KV cache back to it per request, uses only the extended batch API (`llama_batch_ext_*`, `llama_process`), samples greedily, and stops at an end-of-generation token, `maxTokens` or the deadline (abort callback plus a check per token). `LlamaThread`: every llama call on one dedicated `.userInitiated` thread |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/SpeechLibraryLogging.swift` | `SpeechLibraryLogging.apply()`: FluidAudio's `AppLogger` at `.warning` and above, not mirrored to stderr (its debug lines can contain transcript text) |

`project.yml` wires `HaloSpeech` to `HaloSpeechEngine` and `HaloLLM` to `HaloLLMEngine`; the `Halo` app target does not depend on HaloML. `Services/HaloSpeech/main.swift` calls `SpeechLibraryLogging.apply()` and `LlamaRuntime.start()`, creates the live `SpeechEngine` and runs `ServiceHost.run(kind:interface:makeResponder:)` with a `SpeechServiceResponder`.

## Tests

`Tests/HaloSpeechEngineTests/` (Swift Testing, fakes in `Fakes.swift`): `RoutingTests`, `AneSchedulerTests`, `DictationSessionTests`, `SpeechEngineTests` (including the cleanup load order and retry), `SpeechServiceResponderTests` (including the cleanup reply and log line), `SpeechLibraryLoggingTests`, `LinkTests`, `LlamaRuntimeTests` (the CPU features `DOTPROD`, `REPACK`, `LLAMAFILE` and exactly one backend device, the CPU), `CleanupEngineTests` (the prompt, the token budget, the parameters, and verify-before-load with a counting loader). They need no model, no network and no Apple speech asset, and run only through `make test` (the scheme lists `HaloML/HaloSpeechEngineTests`), never `swift test`. `Tests/HaloLLMEngineTests/ModelManagerTests.swift` covers the admission queue (also through `make test`).

The real-model suite `RealModelTests` is opt-in: `TEST_RUNNER_HALO_MODEL_TESTS=1 make test` (xcodebuild passes `TEST_RUNNER_`-prefixed variables to the test process without the prefix). Its `cleanupSmoke` loads the installed s1-mini and runs the model card's example through `CleanupPipeline` (needs s1-mini installed). It reads the installed store, never writes or downloads, and synthesizes its audio with `/usr/bin/say` into a temporary directory. CI never sets the variable.

`CleanupHarnessTests` is opt-in the same way (needs s1-mini installed): for each `CleanupStyle` it runs the 83 cases of `Evals/cleanup/cases.jsonl` through `CleanupRouting`, `CleanupPipeline` with `CleanupEngine` and the casing pass with no context, writes one result line per case to `build/cleanup-harness/<style>.jsonl`, and asserts the D12 gates. Its fidelity runs lift the request deadline to 10 s so a busy Mac cannot turn a model answer into the fallback. With `TEST_RUNNER_HALO_CLEANUP_LATENCY=1` and `make test BUILD_SETTINGS='SWIFT_OPTIMIZATION_LEVEL=-O'`, `modelLatency` asserts model-route p50 at most 150 ms and p95 at most 250 ms for cases of 25 words or fewer and prints the 26 to 40 word figures, the per-token decode time (`LlamaCleanupHost.lastGeneration`, numbers only) and the machine.

## Rules

- Load only from verified store directories: the engine computes each install directory itself with `ModelStoreLocation.installDirectory(for:root:)` from `HaloCore`'s `ModelRegistry`, and re-verifies it with `HaloCore`'s `ModelVerifier` in the service immediately before loading (add-speech-service D3, deciding add-model-store open question 1). No model path crosses XPC, and the service never downloads.
- CPU and Neural Engine only (`.cpuAndNeuralEngine`); never `.all`, never the GPU for ASR. Never Parakeet v3.
- Call `SpeechLibraryLogging.apply()` before anything touches FluidAudio. Halo's own speech lines are `.notice` with `privacy: .public` values and never contain transcript text, its length, or audio. A failed model's error description (it can name the install path) is logged only with `privacy: .private`.
- Apple speech assets are never downloaded or reserved here; the service uses only locales already installed.
- The `HaloSpeech` Core ML (e5) cache lives under the service's bundle id: `~/Library/Caches/io.github.camkeith.halo.dev.speech/` in Debug and `~/Library/Caches/io.github.camkeith.halo.speech/` in Release. The first Debug load after a bundle id or OS change is a compile (about 10 s for Ultra on an M4 Max), logged as `compile`; sessions use the fallbacks until it finishes (add-speech-service D3, add-dev-signing D6).
- The cleanup model runs on the CPU only: no `GGML_METAL`, no Metal source in the vendor tree, no `GGML_BACKEND_DL` and no loose `.so` libraries; `CLlama` links statically into `HaloSpeech` only. Use only the extended batch API (`llama_batch_ext_*`, `llama_process`); `llama_batch_get_one`, `llama_batch_init`, `llama_batch_free`, `llama_encode` and `llama_decode` are deprecated at the pin and never called. Call `LlamaRuntime.start()` before any llama call, so the library logs nothing. Every llama call runs on the one `.userInitiated` `LlamaThread`, never on the cooperative pool, with ggml's default `GGML_SCHED_PRIO_NORMAL` (the higher ggml priorities are real-time on macOS). Re-verify the install before each load. The cleanup log line has codes and milliseconds only, never the text, its length or a token count. The route, the guard and the rule fallback live in the app, not here.
- Core ML work on the Parakeet models goes through `AneScheduler`, including each sliding-window chunk decode. Dictation uses `dictationFinal`. Always-on live hops and the stretch final use `alwaysOnLive`.

## Dependency rules

- Lint guard 5 (`mlConfinement`, `Scripts/lint-guards.sh`, run by `make lint`): no other `Package.swift` names mlx-swift, ml-explore or FluidAudio; `project.yml` declares no remote package; no Swift file outside `Packages/HaloML` imports `MLX*` or FluidAudio.
- Smoke check 7 (`metallib-confinement`): MLX's `default.metallib` exists in `HaloLLM.xpc` and nowhere else in the app.
- Smoke check 12 (`fluidaudio-confinement`): no FluidAudio symbols in the app executable, its Debug dylib or `HaloLLM.xpc`.
- Smoke check 11: no frameworks embedded inside the services.
- Pin dependencies by exact version or revision, and record license and source in the change's `design.md`.
- Models are never bundled. They are installed by `Halo.app` through `HaloModels` into `ModelStoreLocation` install directories (`<root>/<org>/<name>@<revision>/`, pinned by revision and SHA-256 in `HaloCore`'s `ModelRegistry`); the engines load only from those directories and never download (lint guard 6, `hubConfinement`: no `HuggingFace` import outside `Packages/HaloModels`, no `HaloModels` import under `Services/`).

## Build

Build HaloML only through Xcode: `make build` (then `make smoke` on that product, before `make test`). Never use `swift build` or `swift test` here; SwiftPM does not build MLX's Metal library. MLX compiles take minutes and saturate the CPU, so do not run them during latency benchmarks. `make resolve` updates the pins; every other build resolves only from `Package.resolved`.

## Planned

- (planned) Meeting job classes in `AneScheduler`, VAD and diarization (`add-meeting-capture`).
- (planned) CTC keyword boosting (`add-personalization`).
- (planned) Warm-child Core ML compile and cache watching (add-speech-service design.md open question 3).
- (planned) `HaloLLMEngine` on mlx-swift-lm: tier detection, model load/swap, shedding (`add-llm-service`). `ModelManager` admission already exists.
- (planned) Toolchain upgrade to Xcode 27.2 with mlx-swift 0.33.x and FluidAudio traits declared in a local manifest (`upgrade-toolchain-xcode-27`).
