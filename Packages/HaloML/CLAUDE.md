# HaloML

The only package with machine-learning dependencies. It confines MLX to `HaloLLM.xpc` and FluidAudio to `HaloSpeech.xpc`, so neither ever reaches the app process. `HaloSpeechEngine` is the speech engine behind `HaloSpeech.xpc` (add-speech-service): Parakeet Ultra through FluidAudio on the CPU and Neural Engine, Parakeet TDT v2 as the English fallback, and Apple `SpeechTranscriber` as the zero-download fallback, plus CTC keyword boosting with Parakeet CTC 110M (add-personalization D6). `HaloLLMEngine` still only links MLX, plus a `ModelManager` admission queue for the planned one-resident LLM. The repository guide is the root [CLAUDE.md](../../CLAUDE.md); decisions come from [docs/research/00-synthesis.md](../../docs/research/00-synthesis.md) and `openspec/changes/add-speech-service/design.md`.

## Manifest

- `Package.swift`: swift-tools 6.2, platform macOS 26.0. Warnings are errors in every target.
- Dependencies: `HaloCore` (local path), `mlx-swift` pinned `exact: "0.31.4"` (0.31.5 and later need swift-tools 6.3, Xcode 27), `FluidAudio` pinned `exact: "0.18.5"` with `traits: []` (the engine uses only ASR, which no trait gates).
- Products and targets:
  - `HaloLLMEngine` depends on product `MLX`.
  - `HaloSpeechEngine` depends on products `HaloCore` and `FluidAudio`.
  - `HaloSpeechEngineTests` (test target) depends on `HaloSpeechEngine`, `HaloCore` and `FluidAudio`. `HaloLLMEngineTests` depends on `HaloLLMEngine` only (no MLX load in those tests).
- Resolved pins are committed in `Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`. `Packages/*/Package.resolved` is gitignored.
- FluidAudio 0.18.5 also exports a top-level `ModelRegistry`: a file that imports both modules writes `HaloCore.ModelRegistry`.

## What exists today

| Target | File | Content |
|---|---|---|
| `HaloLLMEngine` | `Sources/HaloLLMEngine/MLXLink.swift` | `import MLX` only, so MLX and its Metal library link into `HaloLLM.xpc` |
| `HaloLLMEngine` | `Sources/HaloLLMEngine/ModelManager.swift` | `ModelManager` (actor) and `LLMRequestKind` (`interactive`, `background`): one job at a time on the planned resident LLM; queued interactive work preempts queued background |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/SpeechEngine.swift` | `SpeechEngine` (actor): engine states, `prepare()`, `startLoadsIfNeeded()`, `prewarm(language:)`, `beginSession(language:kind:)`. Loads nothing in `init`; the first speech-interface message starts the loads, Ultra then v2, one at a time; after the first ready model it begins one XPC transaction so the model stays resident. Signposts `modelLoad` and `prewarm` |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/SpeechServiceResponder.swift` | `SpeechServiceResponder`, the `@objc` object `HaloSpeech.xpc` exports for `HaloSpeechServiceXPC`: concurrent sessions by id (dictation and Always-on), appends in order per session, `finishSession` in the `finalPass` signpost. `ping` never starts a load. `setVocabulary` builds the session's boost session in a child task (a `PendingBoost`; ignored for an unknown id or once finish began); `prepareBoosting` loads or releases the boosting model; status reports `boosting` |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/WordBoosting.swift` | `WordBoosting` (actor, `SpeechEngine.boosting`): the boosting model's state, loaded only while the app asks (`request(enabled:)`, the last request wins), verified with `ModelVerifier` against `ModelRegistry.parakeetCtc110m` immediately before loading, released when disabled; builds one boost session per vocabulary and logs `boost ready terms= ms=` |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/CtcBoostBackend.swift` | `CtcBoostBackend`, the live `BoostBackend` and the only file that calls FluidAudio's boosting API: `CtcModels.loadDirect(from:variant: .ctc110m)` (the encoder on the CPU and Neural Engine, never `.all` or the GPU), one cached `CtcTokenizer`, pre-tokenized `ctcTokenIds`, and `VocabularyBoostingSession` at `thresholds` `cbw 1, minSimilarity 0.6` (the synthesis values, not the library's defaults) |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/SpeechRouting.swift` | `SpeechRouting`: only the Apple locale per language and the FluidAudio language hint (none for fr, ja, zh). The engine table lives in `HaloCore` (`SpeechServiceStatus.engine(for:ultra:v2:appleLanguages:)`, add-permissions-onboarding D3), and `SpeechEngine` calls it |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/AneScheduler.swift` | `AneScheduler` (actor) and `AneJobKind` (`dictationFinal`, `alwaysOnLive`, `historyPass`, `alwaysOnPost`, `background`): one Core ML job at a time; dictation finals before Always-on live before history passes (retry and recovery, add-dictation-history D9, queued and never dropped) before Always-on post before background; background dropped when busy or inside the 2 s `residencyWindow` |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/DictationSession.swift` | internal Parakeet session: batch up to 15 s (240,000 samples), promoted to a sliding window beyond; with a vocabulary, a batch finish waits at most 30 ms (`boostWait`) for the boost session and rescores in the same scheduler job as the decode inside a `boost` signpost, and a promotion opens the sliding window with the boost session when it is ready (else `boost skipped reason=late`), collecting the windows' CTC replacements into `Transcript.boostReplacements`; sliding appends and finish run through `AneScheduler` as the session's job kind (`dictationFinal`, `alwaysOnLive` for Always-on, or `historyPass` for a `history` session); while in batch mode each append asks for a re-warm (at `.userInitiated`, none once `finishSession` has arrived), which the scheduler runs at most once per 2 s window (D6) |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/ParakeetBackend.swift` | `ParakeetBackend`: `configuration()` (`.cpuAndNeuralEngine`), `asrVersion(for:)` (`.ultra` or `.v2`, never `.v3`), `liveLoader`; re-verifies the install directory with `ModelVerifier` before every load and rejects an unlisted `CtcHead.mlmodelc`; the only file that calls FluidAudio's ASR API. `ParakeetRunner.transcribe` returns a `ParakeetPass` (text and FluidAudio's token timings, which rescoring needs), and `makeSlidingSession(language:boost:)` configures vocabulary boosting between `loadModels` and `startStreaming` |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/AppleSpeechBackend.swift` | `AppleSpeechBackend`: `SpeechTranscriber` for locales whose asset is already installed; never downloads or reserves an asset |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/SpeechBackends.swift` | the test seams: `TranscriptionSession`, `ParakeetRunner` (`ParakeetPass`), `SlidingSession`, `SpeechRecognizerBackend`, `ParakeetLoader`, `SpeechClock`, and for boosting `BoostBackend`, `BoostModel`, `BoostSession` and `BoostRescore` |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/SpeechLibraryLogging.swift` | `SpeechLibraryLogging.apply()`: FluidAudio's `AppLogger` at `.warning` and above, not mirrored to stderr (its debug lines can contain transcript text) |

`project.yml` wires `HaloSpeech` to `HaloSpeechEngine` and `HaloLLM` to `HaloLLMEngine`; the `Halo` app target does not depend on HaloML. `Services/HaloSpeech/main.swift` calls `SpeechLibraryLogging.apply()`, creates the live `SpeechEngine` and runs `ServiceHost.run(kind:interface:makeResponder:)` with a `SpeechServiceResponder`.

## Tests

`Tests/HaloSpeechEngineTests/` (Swift Testing, fakes in `Fakes.swift`): `RoutingTests`, `AneSchedulerTests`, `DictationSessionTests` (including boosting on batch and promoted sliding sessions, the 30 ms wait and the late skip), `SpeechEngineTests`, `SpeechServiceResponderTests` (`setVocabulary` and `prepareBoosting`), `CtcBoostBackendTests` (fakes only: not installed, verification failure, load, release, session build), `SpeechLibraryLoggingTests`, `LinkTests`. They need no model, no network and no Apple speech asset, and run only through `make test` (the scheme lists `HaloML/HaloSpeechEngineTests`), never `swift test`. `Tests/HaloLLMEngineTests/ModelManagerTests.swift` covers the admission queue (also through `make test`).

The real-model suite `RealModelTests` is opt-in: `TEST_RUNNER_HALO_MODEL_TESTS=1 make test` (xcodebuild passes `TEST_RUNNER_`-prefixed variables to the test process without the prefix). It reads the installed store, never writes or downloads, and synthesizes its audio with `/usr/bin/say` into a temporary directory. CI never sets the variable.

The term-recall harness's stage 1, `PersonalizationRecallTests` (add-personalization D20), runs under the same variable (`.serialized`): after `make personalization-eval-data`, with Ultra and Parakeet CTC 110M installed, it transcribes the 100 Earnings-22 dev clips with Ultra and with CTC boosting at `cbw 1, 0.6` and `cbw 0, 0.7` (the call's keywords as the vocabulary) and writes `build/eval/personalization-hypotheses.json` with the boost session build time. It finds the repository from `#filePath`, skips with a message when the cases or the CTC model are missing, and never uses the network. `HaloPlatform`'s `PersonalizationRecallScoreTests` scores it (stage 2).

## Rules

- Load only from verified store directories: the engine computes each install directory itself with `ModelStoreLocation.installDirectory(for:root:)` from `HaloCore`'s `ModelRegistry`, and re-verifies it with `HaloCore`'s `ModelVerifier` in the service immediately before loading (add-speech-service D3, deciding add-model-store open question 1). No model path crosses XPC, and the service never downloads.
- CPU and Neural Engine only (`.cpuAndNeuralEngine`); never `.all`, never the GPU for ASR or boosting. Never Parakeet v3.
- Boosting is English only (another language logs `boost skipped reason=language`) and at most 50 terms per dictation; the app sends no vocabulary for a `history` pass. The vocabulary arrives only through `setVocabulary`, is held in memory for that session and is never logged. Boost lines come only from `HaloCore`'s `PersonalizationLogLine` (`boost ready`, `boost result`, `boost skipped`).
- Call `SpeechLibraryLogging.apply()` before anything touches FluidAudio. Halo's own speech lines are `.notice` with `privacy: .public` values and never contain transcript text, its length, or audio. A failed model's error description (it can name the install path) is logged only with `privacy: .private`.
- Apple speech assets are never downloaded or reserved here; the service uses only locales already installed.
- The `HaloSpeech` Core ML (e5) cache lives under the service's bundle id: `~/Library/Caches/io.github.camkeith.halo.dev.speech/` in Debug and `~/Library/Caches/io.github.camkeith.halo.speech/` in Release. The first Debug load after a bundle id or OS change is a compile (about 10 s for Ultra on an M4 Max), logged as `compile`; sessions use the fallbacks until it finishes (add-speech-service D3, add-dev-signing D6).
- Core ML work on the Parakeet models goes through `AneScheduler`, including each sliding-window chunk decode. Dictation uses `dictationFinal`. Always-on live hops and the stretch final use `alwaysOnLive`. A `history` session (retry or recovery) uses `historyPass` and re-warms at `.utility`; it has its own responder slot, so it never cancels or replaces a dictation.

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
- (planned) The s1-mini cleanup model on a source-built llama.cpp CPU library (`add-dictation-cleanup`).
- (planned) Warm-child Core ML compile and cache watching (add-speech-service design.md open question 3).
- (planned) `HaloLLMEngine` on mlx-swift-lm: tier detection, model load/swap, shedding (`add-llm-service`). `ModelManager` admission already exists.
- (planned) Toolchain upgrade to Xcode 27.2 with mlx-swift 0.33.x and FluidAudio traits declared in a local manifest (`upgrade-toolchain-xcode-27`).
