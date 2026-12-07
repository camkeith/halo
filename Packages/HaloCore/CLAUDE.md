# HaloCore

Pure Swift code shared by `Halo.app`, `HaloSpeech.xpc` and `HaloLLM.xpc`: the logging identity, the XPC contracts (the service ping, the speech contract and the LLM contract), the client and host sides of each, the pure LLM logic (the dictation guard, budget and fit, step sizing, the speed estimator, the catalog and its ranking), and the model registry, store location and verifier, which any process can use to check a model before loading it. The app checks after install, and `HaloSpeech.xpc` re-verifies every model immediately before loading it and computes its install directory itself (add-speech-service D3). It is the one package every process links, so it stays small and free of UI, ML and media code. The repository guide is the root [CLAUDE.md](../../CLAUDE.md); decisions come from [docs/research/00-synthesis.md](../../docs/research/00-synthesis.md).

## Manifest

- `Package.swift`: swift-tools 6.2, platform macOS 26.0, product `HaloCore`, targets `HaloCore` and `HaloCoreTests`. Warnings are errors in both targets.
- No package dependencies. Imports today: `Foundation`, `os` and `CryptoKit` (an Apple framework, used by `ModelVerifier`).

## Public types that exist today

| Type | File | Role |
|---|---|---|
| `HaloLog` | `Sources/HaloCore/HaloLog.swift` | OSLog subsystem `io.github.camkeith.halo` and the loggers `app`, `xpc`, `ui`, `speech`, `llm`, `models`, `store` |
| `HaloLog.signposter` | `Sources/HaloCore/HaloLog.swift` | `OSSignposter`, category `latency`: the intervals `prewarm`, `finalPass`, `modelLoad` (service) and `endOfSpeechToText` (app); `HaloLLM.xpc` adds `verify`, `modelLoad`, `warmUp`, `llmStep` (one per prefill or decode step, role and token count public) and the event `llmFirstToken` |
| `ServiceKind` | `Sources/HaloCore/ServiceContract.swift` | `.speech`, `.llm`; derives a service's bundle id from the app's (`<app id>.speech`, `<app id>.llm`): a Release app gives `io.github.camkeith.halo.speech` and `.llm`, a Debug app (`io.github.camkeith.halo.dev`) gives `io.github.camkeith.halo.dev.speech` and `.dev.llm` |
| `PingReply` | `Sources/HaloCore/ServiceContract.swift` | kind, version, build, process id; crosses XPC as JSON `Data` |
| `HaloServiceXPC` | `Sources/HaloCore/ServiceContract.swift` | the `@objc` protocol both services export (`ping(withReply:)`) |
| `ServiceClientError` | `Sources/HaloCore/ServiceContract.swift` | `connectionFailed`, `badReply` |
| `ServiceClient` | `Sources/HaloCore/ServiceClient.swift` | actor owning one lazily created `NSXPCConnection`; `embedded(_:)` for the app, `init(kind:endpoint:)` for tests. Shares connection setup and the once-only reply with `SpeechServiceClient` through the internal `XPCConnection` (`XPCConnection.swift`) |
| `ServiceHost` | `Sources/HaloCore/ServiceHost.swift` | `run(kind:)`, the entry point of each service's `main.swift` (the LLM service); `run(kind:interface:makeResponder:)` for a service that exports a larger protocol: it builds the `PingResponder` and hands it to `makeResponder` |
| `ServiceListenerDelegate`, `PingResponder` | `Sources/HaloCore/ServiceHost.swift` | export the responder on each accepted connection (`init(responder:makeInterface:)`, an `@Sendable` interface factory, default the ping interface); answer a ping |
| `DictationLanguage` | `Sources/HaloCore/Speech/SpeechContract.swift` | the 27 explicit languages (25 Parakeet Ultra languages, `ja`, `zh`), no `auto`; `isUltraLanguage` |
| `SpeechAudioFormat` | `Sources/HaloCore/Speech/SpeechContract.swift` | PCM over XPC: `sampleRate` 16,000, mono, little-endian Float32; `data(from:)`, `samples(from:)` (throws `invalidAudio` on a partial sample) |
| `SpeechEngineID`, `SpeechEngineState`, `SpeechServiceStatus` | `Sources/HaloCore/Speech/SpeechContract.swift` | `ultra`, `parakeetV2`, `appleSpeech`; `notInstalled`, `loading`, `ready`, `failed`; the `prepare` reply. `SpeechServiceStatus.engine(for:ultra:v2:appleLanguages:)` is the one routing table (English Ultra, v2, Apple; de, fr, es, pt, it Ultra, Apple; the other Ultra languages Ultra only; ja and zh Apple only; nil means `noEngine`), moved here from `HaloML` (add-permissions-onboarding D3) so the engine and the app share one copy; `engine(for:)` applies it to a status, and `canServe(_:)` (`engine(for:) != nil`) tells onboarding's Try it whether a session in that language would start now |
| `SpeechSessionKind`, `SpeechSessionRequest`, `SessionStartOutcome`, `TranscriptionMode`, `Transcript`, `TranscriptionOutcome` | `Sources/HaloCore/Speech/SpeechContract.swift` | `dictation` or `alwaysOn`; session id, language, kind and optional `preferredEngine` (nil is Automatic); `started(engine)` or `failed`; `batch` or `slidingWindow`; text, engine, language, mode, audio and decode milliseconds; `transcribed` or `failed`. `engine(for:preferred:...)` uses the pin only when `canServe` says that engine can take the language |
| `SpeechServiceError` | `Sources/HaloCore/Speech/SpeechContract.swift` | `noEngine(language)`, `sessionNotFound`, `invalidAudio`, `engineFailed(description:)` |
| `SpeechJSONMessage` | `Sources/HaloCore/Speech/SpeechContract.swift` | `jsonData()` and `init(jsonData:)` for the values that cross XPC as JSON `Data` |
| `HaloSpeechServiceXPC` | `Sources/HaloCore/Speech/SpeechContract.swift` | the speech service's `@objc` protocol, extends `HaloServiceXPC`: `prepare`, `prewarm`, `beginSession`, `appendAudio`, `finishSession`, `cancelSession` |
| `SpeechServiceClient` | `Sources/HaloCore/Speech/SpeechServiceClient.swift` | actor, the app's typed side: `embedded()`, `init(endpoint:)` for tests; throws `SpeechServiceError` from a reply or `ServiceClientError`; wraps `finishSession` in the `endOfSpeechToText` signpost and logs one `.notice` line without text; on interruption sends `prepare` again |
| `ServicePingCheck` | `Sources/HaloCore/ServicePingCheck.swift` | pings a list of clients concurrently and logs each round trip; the app's launch diagnostic |
| `ModelFile`, `ModelSpec` | `Sources/HaloCore/Models/ModelSpec.swift` | a model pinned to one Hugging Face commit: `id`, `repo` (`org/name`), 40-hex `revision`, files with size and SHA-256, license, attribution, `totalBytes` |
| `ModelRegistry` | `Sources/HaloCore/Models/ModelRegistry.swift` | the compiled-in pins: `parakeetUltra`, `s1MiniQ4KM`, `parakeetV2` (add-speech-service D10; in `all`, not in `onboarding`), `onboarding` (Ultra and s1-mini, in that order), `all` (all three), and `languageModels` (`qwen35_4B`, `qwen35_9B`, `qwen36_35BA3B`, the tier defaults from add-llm-service D4, ids equal to `HardwareModelTiers.qwen4B`, `qwen9B`, `qwen35B`; in neither `all` nor `onboarding`). `ModelSpec` and `ModelFile` are `Codable` and `Hashable` |
| `HardwareTier`, `ModelRole`, `RoleRecommendation`, `HardwareModelRecommendation`, `HardwareModelTiers` | `Sources/HaloCore/Models/HardwareModelTiers.swift` | the synthesis section 2.5 tiers from `hw.memsize` bytes (`recommend(memoryBytes:)`). A 24 GiB Mac uses the 32 GB tier (Qwen3.5-9B) because that tier's meeting need fits and the 48 GB need does not. `defaultSelection` checks Parakeet Ultra and s1-mini, and an assistant only when its id is already downloadable. `visibleLine` is "Recommended for this Mac." while the checks match, or the unavailable line when memory cannot be read |
| `ModelStoreLocation` | `Sources/HaloCore/Models/ModelStoreLocation.swift` | `defaultRoot()` (interim `~/Library/Application Support/io.github.camkeith.halo/Models`, the only place the root is spelled; spelled from `HaloLog.subsystem`, not the bundle id, so Debug (`io.github.camkeith.halo.dev`) and Release share one store, add-dev-signing D6), `installDirectory`, `stagingDirectory`, `hubCacheDirectory`; creates nothing |
| `ModelVerifier` | `Sources/HaloCore/Models/ModelVerifier.swift` | `verifyFile(_:at:)` and `verify(_:in:)`, each also with `shouldPause:` (polled between 4 MiB reads; sleeps 50 ms while true, so the dictation guard pauses hashing, add-llm-service D11): exists (`ENOENT` or `ENOTDIR` is `missingFile`, other errors `unreadable`), no symbolic link in its repository-relative folders, regular file, not a symbolic link, size, then SHA-256 in 4 MiB reads |
| `ModelIntegrityError` | `Sources/HaloCore/Models/ModelVerifier.swift` | `missingFile`, `notRegularFile`, `unreadable` (any I/O error other than "no such file", for example `EACCES` on a parent folder), `sizeMismatch`, `checksumMismatch`; repo-relative paths |
| `VerifiedStamp` | `Sources/HaloCore/Models/VerifiedStamp.swift` | size, inode and modification time per file plus `hashedAt`, written as JSON at `<root>/.stamps/<org>/<name>@<revision>.json` (outside every install directory) after a full verification; `matches` lets a launch or a load skip the full hash. `ModelStoreLocation.stampFile(for:root:)` names the file (add-llm-service D11) |
| `HaloLLMServiceXPC` and the LLM contract | `Sources/HaloCore/LLM/LLMContract.swift` | the LLM service's `@objc` protocol, extends `HaloServiceXPC`: `status`, `activate`, `generate`, `cancel`, `setDictationGuard`, `quickCheck`, `speedCheck`, `unload`, `simulatePressure` (Debug-only body). JSON values: `LLMMessage`, `LLMRequest` (role is `ModelRole`; `rewrite` and `agent` interactive, `notes` and `embeddings` background), `LLMResult`, `LLMFinish`, `LLMStats`, `ModelSlot` (`main`, `second`), `LoadInitiator`, `ActivateRequest`, `SwitchOutcome` (`ready`, `selected`, `queued`, `refused`), `LLMResidency`, `LLMServiceStatus`, `LLMLastExit`, `LLMPressure`, `LLMServiceError`, `QuickCheckResult`, `SpeedMeasurement`, `LLMReply` (value or failure) and `LLMAck`; `LLMJSONMessage` encodes them (add-llm-service D3) |
| `EngineVersion` | `Sources/HaloCore/LLM/EngineVersion.swift` | the mlx-swift, mlx-swift-lm, swift-transformers and swift-jinja versions; `current` keys quick check, speed and catalog results; `Scripts/catalog-lint.py` checks it against `Package.resolved` |
| `LLMServiceClient` | `Sources/HaloCore/LLM/LLMServiceClient.swift` | actor, the app's typed side, like `SpeechServiceClient`. It never opens a connection only to send the guard: it stores the guard state, sends it first on every new connection and on each transition while a connection is live, and re-sends `held` every 20 s as a heartbeat. An interruption during a call maps to `cancelled` (add-llm-service D3, D9) |
| `DictationGuard` | `Sources/HaloCore/LLM/DictationGuard.swift` | pure state machine: `keyDown(session)` holds; `settled(session, at:)` releases 1 s after settled; unmatched `settled` ignored; overlapping sessions hold until the last settles; no elapsed-time release. `ResourceCoordinator` (HaloModels) owns the one app-wide instance (add-llm-service D9) |
| `LLMBudget`, `FitEstimator`, `ModelGeometry`, `Admission`, `ResidencyPlanner`, `ResidencyPlan`, `EightGigabyteVerdict` | `Sources/HaloCore/LLM/LLMBudget.swift` | the language model budget (16 GB and up: `min(workingSet, memsize - 8 GiB) - 2 GiB`; none below 16 GiB), the refitted resident-memory formula (add-llm-service D5, task 9.4), admission against free plus inactive memory (1 GiB margin, 0.5 GiB below 16 GiB), beside or borrow for a second model, and the 8 GB "Close other apps to free about N GB." verdict |
| `StepSizer` | `Sources/HaloCore/LLM/StepSizer.swift` | closed-loop background prefill step: `clamp(80 ms / EWMA(ms per token), 16, 512)`, EWMA weight 0.3, halved after a step over 120 ms or a thermal rise; interactive steps are 512 (D8) |
| `SpeedEstimator`, `SpeedEstimate`, `ChipProfile`, `ModelArchitectureClass` | `Sources/HaloCore/LLM/SpeedEstimator.swift` | the one function for a speed figure: measured here, else the lab figure scaled by chip, else the bandwidth rule (dense `0.65 x bandwidth / decodeBytesPerToken`, MoE `0.33 x`), labelled "est."; `loadSeconds` and `checkSeconds` are nil before a load has been measured here (D14) |
| `ModelCatalog`, `CatalogEntry`, `LabResult`, `Score`, `GateJob`, `Harness`, `Wilson`, `CatalogRanking`, `MainModelPick`, `MainModelSelection` | `Sources/HaloCore/LLM/ModelCatalog.swift` | the bundled catalog (schema 1) and its decoding; 90% Wilson intervals; `CatalogRanking.mainModel` (eligible entries, clean passes first, notes then Ask reference scores, smaller memory; ties by overlapping intervals, where this Mac's tier default moves first; Best is the first that meets this chip's speed target); `MainModelSelection.resolve` (tier default when installed and checked, else the best checked install, else none) (D15, D16) |

Tests (Swift Testing) live in `Tests/HaloCoreTests/`: `ContractTests`, `ServiceClientTests`, `ServicePingCheckTests`, `SpeechContractTests` (including the routing table with `.failed` engine states and `canServe`), `SpeechServiceClientTests`, `RegistryTests`, `ModelStoreLocationTests`, `ModelVerifierTests`, `HardwareModelTiersTests` (injected byte counts, never the live Mac), and for the LLM service `ModelSpecCodingTests`, `VerifiedStampTests`, `VerifierPauseTests`, `LLMContractTests`, `LLMServiceClientTests`, `DictationGuardTests`, `LLMBudgetTests` (including the nine refit rows), `StepSizerTests`, `SpeedEstimatorTests` and `CatalogRankingTests` (including the D10 default on 16, 32, 48 and 64 GB with a fixture catalog and the bundled catalog on 48 GiB), with anonymous-listener helpers in `TestListeners.swift`. The model tests are offline and use temporary directories; none touches the real store root.

## Dependency rules

Enforced by `Scripts/lint-guards.sh`, which `make lint` runs:

- Guard 1 (`haloCoreImports`): no Swift file under `Sources/` imports AppKit, Cocoa, SwiftUI, UIKit, CoreML, any `MLX*`, FluidAudio, any `AV*`, any `CoreAudio*`, AudioToolbox, Speech, any `Metal*` or Carbon.
- Guard 2 (`haloCoreManifest`): `Package.swift` declares no `.package(` dependency.
- Guard 5 (`mlConfinement`): no file outside `Packages/HaloML` imports MLX or FluidAudio.
- The import patterns of guards 1, 5 and 6 accept attributes and a Swift 6 access level (`public import`, `internal import`, ...).

Further rules from the root CLAUDE.md:

- Never log transcript text, clipboard contents or keys.
- Registry pins come from design.md of the change that adds a model (for the onboarding pair, `add-model-store` D4; for v2, `add-speech-service` D10); always a full 40-hex commit with per-file size and SHA-256, never a branch name. Copy the values, never retype them.
- XPC contracts are typed and live here. PCM and results may cross XPC; the database key never does, and it is never logged.
- `HaloAppTests` imports HaloCore without linking it (`link: false` in `project.yml`); its symbols come from the Halo test host. Do not add a `HaloCore.framework` (smoke check 11 fails on one).

## Build and test

| Command | Use |
|---|---|
| `make test-core` | `swift test --package-path Packages/HaloCore`; no Xcode project needed |
| `make test` | the full suite through `xcodebuild`, including `HaloCoreTests` |
| `make lint` | swift-format lint and the source guards above |
| `make format` | swift-format in place |

## Planned

- (planned) Streaming, tools in the request and the Command Mode guard exemption, added to the LLM contract by the changes that consume them (`add-command-mode`, `add-meeting-notes`, `add-agent`).
- (planned) Peer code-signing requirements on the XPC connections (`add-release-pipeline`).
