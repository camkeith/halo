# HaloCore

Pure Swift code shared by `Halo.app`, `HaloSpeech.xpc` and `HaloLLM.xpc`: the logging identity, the XPC contracts (the service ping and the speech contract), the client and host sides of both, and the model registry, store location and verifier, which any process can use to check a model before loading it. The app checks after install, and `HaloSpeech.xpc` re-verifies every model immediately before loading it and computes its install directory itself (add-speech-service D3). It is the one package every process links, so it stays small and free of UI, ML and media code. The repository guide is the root [CLAUDE.md](../../CLAUDE.md); decisions come from [docs/research/00-synthesis.md](../../docs/research/00-synthesis.md).

## Manifest

- `Package.swift`: swift-tools 6.2, platform macOS 26.0, products `HaloCore` and `HaloCleanupEval`, targets `HaloCore`, `HaloCleanupEval` and `HaloCoreTests`. Warnings are errors in every target.
- `HaloCleanupEval` (`Sources/HaloCleanupEval/`) holds the cleanup harness types (`CleanupCase`, `CleanupScore`; add-dictation-cleanup D12). It is for tests only: `HaloCoreTests` and `HaloSpeechEngineTests` depend on it, and neither `Halo.app` nor a service links it (`project.yml` never names it).
- No package dependencies. Imports today: `Foundation`, `os` and `CryptoKit` (an Apple framework, used by `ModelVerifier`).

## Public types that exist today

| Type | File | Role |
|---|---|---|
| `HaloLog` | `Sources/HaloCore/HaloLog.swift` | OSLog subsystem `io.github.camkeith.halo` and the loggers `app`, `xpc`, `ui`, `speech`, `llm`, `models`, `store`, `notes` (add-notes-editor D24: codes, counts and durations only) |
| `HaloLog.signposter` | `Sources/HaloCore/HaloLog.swift` | `OSSignposter`, category `latency`: the intervals `prewarm`, `finalPass`, `modelLoad` (service), `endOfSpeechToText` (app) and `editorKeystroke` (HaloUI's `HaloTextView`, add-notes-editor D5) |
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
| `SpeechSessionKind`, `SpeechSessionRequest`, `SessionStartOutcome`, `TranscriptionMode`, `Transcript`, `TranscriptionOutcome` | `Sources/HaloCore/Speech/SpeechContract.swift` | `dictation`, `alwaysOn` or `history` (a retry or crash-recovery pass over stored audio with its own service slot, so it never replaces a dictation; add-dictation-history D9; a request without `kind` decodes as `dictation`); session id, language, kind and optional `preferredEngine` (nil is Automatic); `started(engine)` or `failed`; `batch` or `slidingWindow`; text, engine, language, mode, audio and decode milliseconds; `transcribed` or `failed`. `engine(for:preferred:...)` uses the pin only when `canServe` says that engine can take the language |
| `SpeechServiceError` | `Sources/HaloCore/Speech/SpeechContract.swift` | `noEngine(language)`, `sessionNotFound`, `invalidAudio`, `engineFailed(description:)` |
| `SpeechJSONMessage` | `Sources/HaloCore/Speech/SpeechContract.swift` | `jsonData()` and `init(jsonData:)` for the values that cross XPC as JSON `Data` |
| `HaloSpeechServiceXPC` | `Sources/HaloCore/Speech/SpeechContract.swift` | the speech service's `@objc` protocol, extends `HaloServiceXPC`: `prepare`, `prewarm`, `beginSession`, `appendAudio`, `finishSession`, `cancelSession` |
| `SpeechServiceClient` | `Sources/HaloCore/Speech/SpeechServiceClient.swift` | actor, the app's typed side: `embedded()`, `init(endpoint:)` for tests; throws `SpeechServiceError` from a reply or `ServiceClientError`; `finishSession(sessionID:kind:)` (default `.dictation`) wraps the call in the `endOfSpeechToText` signpost and logs one `.notice` line without text, while a `.history` pass skips the signpost and logs `historyPass ms= engine=` so it never mixes into dictation latency; on interruption sends `prepare` again |
| `Fineness` | `Sources/HaloCore/Fineness.swift` | add-dictation-history D6: `measure(raw:output:)` compares words (runs of non-whitespace, exact) with the common prefix and suffix matched first and the middle diffed; nil when either middle exceeds `maximumMiddleWords` (2,000). `perMille` rounded down, `yourPercent` (100 only when unchanged, else at most 99), `cleanedPercent`, `line` ("100% your words" or "96% your words, 4% cleaned up"), `compactLine` (nil at 1000), `popover` ("fineness 962"). The definition `add-dictation-cleanup` uses |
| `TitleKey` | `Sources/HaloCore/Notes/TitleKey.swift` | add-notes-editor D2: `make(_:)` is NFC, case folded with `folding(options: [.caseInsensitive], locale: nil)`, whitespace runs collapsed to one space and trimmed; diacritics stay significant. Titles, aliases, ghost nodes and property names compare through it, never with SQLite `lower()` |
| `ServicePingCheck` | `Sources/HaloCore/ServicePingCheck.swift` | pings a list of clients concurrently and logs each round trip; the app's launch diagnostic |
| `ModelFile`, `ModelSpec` | `Sources/HaloCore/Models/ModelSpec.swift` | a model pinned to one Hugging Face commit: `id`, `repo` (`org/name`), 40-hex `revision`, files with size and SHA-256, license, attribution, `totalBytes` |
| `ModelRegistry` | `Sources/HaloCore/Models/ModelRegistry.swift` | the compiled-in pins: `parakeetUltra`, `s1MiniQ4KM`, `parakeetV2` (add-speech-service D10; in `all`, not in `onboarding`), `onboarding` (Ultra and s1-mini, in that order), `all` (all three) |
| `HardwareTier`, `ModelRole`, `RoleRecommendation`, `HardwareModelRecommendation`, `HardwareModelTiers` | `Sources/HaloCore/Models/HardwareModelTiers.swift` | the synthesis section 2.5 tiers from `hw.memsize` bytes (`recommend(memoryBytes:)`). A 24 GiB Mac uses the 32 GB tier (Qwen3.5-9B) because that tier's meeting need fits and the 48 GB need does not. `defaultSelection` checks Parakeet Ultra and s1-mini, and an assistant only when its id is already downloadable. `visibleLine` is "Recommended for this Mac." while the checks match, or the unavailable line when memory cannot be read |
| `ModelStoreLocation` | `Sources/HaloCore/Models/ModelStoreLocation.swift` | `defaultRoot()` (interim `~/Library/Application Support/io.github.camkeith.halo/Models`, the only place the root is spelled; spelled from `HaloLog.subsystem`, not the bundle id, so Debug (`io.github.camkeith.halo.dev`) and Release share one store, add-dev-signing D6), `installDirectory`, `stagingDirectory`, `hubCacheDirectory`; creates nothing |
| `ModelVerifier` | `Sources/HaloCore/Models/ModelVerifier.swift` | `verifyFile(_:at:)` and `verify(_:in:)`: exists (`ENOENT` or `ENOTDIR` is `missingFile`, other errors `unreadable`), no symbolic link in its repository-relative folders, regular file, not a symbolic link, size, then SHA-256 in 4 MiB reads |
| `CleanupStyle`, `CleanupControl` | `Sources/HaloCore/Cleanup/CleanupContract.swift` | `standard`, `casual`, `veryCasual` with `controlValue` (`semi-formal`, `semi-casual`, `casual`; no `formal`, it expands contractions); style, lists and email, rendered by `controlLine` as `[Styling: <v>] [Structure: prose\|lists] [Context: general\|email]` (add-dictation-cleanup D2) |
| `CleanupModelRequest`, `CleanupModelReply`, `CleanupModelFailure` | `Sources/HaloCore/Cleanup/CleanupContract.swift` | the model host's JSON messages (`SpeechJSONMessage`): the rule-pre-passed text, the control and the deadline; the model's text or one failure (`modelNotReady`, `tooLong`, `deadline`, `modelFailed`) with the model milliseconds |
| `CleanupRoute`, `CleanupReason`, `CleanupGuardTrip`, `CleanupOutcome` | `Sources/HaloCore/Cleanup/CleanupContract.swift` | `model`, `rules`, `none`; why a dictation took its route or fell back (`off`, `rulesOnlyApp`, `lowPower`, `language`, `tooLong`, `modelNotReady`, `guardTripped`, `deadline`, `modelFailed`, `serviceUnavailable`); the guard's trip codes; the pipeline's result (app-side only, never on XPC) |
| `CleanupRules` | `Sources/HaloCore/Cleanup/CleanupRules.swift` (data in `CleanupLanguageRules.swift`) | the D3 rule pre-pass `apply(_:language:terminal:)` (protected emails, URLs and identifiers; per-language filled pauses; repeats; "scratch that"; unambiguous spoken punctuation; tidy), one table each for en, de, fr, es, pt, it, nl, a generic set and a no-space set for ja and zh; `lineCommands` (the `none` route), `removeDashes` (no automatic em dashes), `finishStyle` (Very casual) |
| `SpokenNumbers` | `Sources/HaloCore/Cleanup/SpokenNumbers.swift` | English spelled numbers to every value they could mean (units, teens, tens, scales, ordinals, "half past", year pairs, consecutive groups as one figure) and `digitValues`, for the guard |
| `CleanupGuard` | `Sources/HaloCore/Cleanup/CleanupGuard.swift` | `check(input:output:)`, the D4 checks in order (`emptyOutput`, `markdownEscape`, `lostIdentifier`, `novelWord`, `lengthRatio`, `lostWord`, `unappliedCorrection`) against the raw transcript; nil means the model's output may be used. A negated contraction ("didn't") is kept only by itself or its expansion with "not", never by its bare verb |
| `CaretContext` | `Sources/HaloCore/Cleanup/CaretContext.swift` | up to 16 UTF-16 units before and 8 after the caret plus an element token; memory only, never logged, stored or sent over XPC |
| `CasingPass` | `Sources/HaloCore/Cleanup/CasingPass.swift` | the D5 leading space, first letter and trailing punctuation from the caret context, with the language variants (German keeps capitals, French narrow no-break spaces, Dutch IJ, no spaces for ja and zh); without context only French spacing; rules-only apps never reach it (no caret read) |
| `CleanupRouting` | `Sources/HaloCore/Cleanup/CleanupRouting.swift` | the D8 route table `route(enabled:language:rulesOnlyApp:lowPower:words:)`, `modelWordLimit` 40, `deadlineMilliseconds` 250, `isRulesOnly`, `wordCount`, and the bundle id lists `terminalBundleIDs` (moved from `HaloPlatform`'s `AppClass`, which now refers to it), `emailBundleIDs` and `defaultRulesOnlyBundleIDs` |
| `CleanupPipeline` | `Sources/HaloCore/Cleanup/CleanupPipeline.swift` | `run(transcript:language:route:reason:control:terminal:generate:)`, the one pipeline: line commands for `none`; otherwise the pre-pass, on the model route `generate`, the dash pass, the guard and the rule fallback; then the style finish |
| `CleanupCase`, `CleanupScore` (product `HaloCleanupEval`, tests only) | `Sources/HaloCleanupEval/` | one line of `Evals/cleanup/cases.jsonl` with every D12 field; the mechanical score (major, under-clean, correction applied, instruction kept), case- and punctuation-insensitive, whole words, with a change between digits and letters as a word break ("3:15pm" holds "3:15") |
| `ModelIntegrityError` | `Sources/HaloCore/Models/ModelVerifier.swift` | `missingFile`, `notRegularFile`, `unreadable` (any I/O error other than "no such file", for example `EACCES` on a parent folder), `sizeMismatch`, `checksumMismatch`; repo-relative paths |

Tests (Swift Testing) live in `Tests/HaloCoreTests/`: `ContractTests`, `ServiceClientTests`, `ServicePingCheckTests`, `SpeechContractTests` (including the routing table with `.failed` engine states and `canServe`), `SpeechServiceClientTests` (including the `.history` pass without the `endOfSpeechToText` interval), `FinenessTests`, `TitleKeyTests`, `RegistryTests`, `ModelStoreLocationTests`, `ModelVerifierTests`, `HardwareModelTiersTests` (injected byte counts, never the live Mac), the cleanup suites `CleanupContractTests`, `CleanupRulesTests`, `CleanupGuardTests`, `CasingPassTests`, `CleanupRoutingTests`, `CleanupPipelineTests`, `CleanupScoreTests`, `CleanupCasesTests` (the D12 checks on `Evals/cleanup/cases.jsonl`, read through a path built from `#filePath`) and `CleanupRulesHarnessTests` (all 83 cases on the rules route with the casing pass and no context: 0 major), with anonymous-listener helpers in `TestListeners.swift`. The model tests are offline and use temporary directories; none touches the real store root.

## Dependency rules

Enforced by `Scripts/lint-guards.sh`, which `make lint` runs:

- Guard 1 (`haloCoreImports`): no Swift file under `Sources/` imports AppKit, Cocoa, SwiftUI, UIKit, CoreML, any `MLX*`, FluidAudio, any `AV*`, any `CoreAudio*`, AudioToolbox, Speech, any `Metal*` or Carbon.
- Guard 2 (`haloCoreManifest`): `Package.swift` declares no `.package(` dependency.
- Guard 5 (`mlConfinement`): no file outside `Packages/HaloML` imports MLX or FluidAudio.
- The import patterns of guards 1, 5 and 6 accept attributes and a Swift 6 access level (`public import`, `internal import`, ...).

Further rules from the root CLAUDE.md:

- Cleanup (add-dictation-cleanup D1): the rules, the guard, the casing pass, the routing and the pipeline are pure (no I/O, no logging) and run in `Halo.app`. The speech service only hosts the model: it receives the pre-passed text, the control line and the deadline, and returns the model's text or a failure code. No glossary, screen text or caret context crosses XPC.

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

- (planned) The typed contract for the LLM engine (`add-llm-service` in the synthesis, section 10). The LLM service answers only the ping today.
- (planned) Peer code-signing requirements on the XPC connections (`add-release-pipeline`).
