# Proposal: add-speech-service

## Why

Halo's core loop is "speak, release, text appears", and every later dictation change needs a speech engine to call. Today `HaloSpeech.xpc` only answers a ping and FluidAudio is linked but unused. The model store (`add-model-store`, merged in 846e2ef) installs Parakeet Ultra on disk and verifies it, but nothing loads it. This change is row 5 of the synthesis change list (`docs/research/00-synthesis.md` section 10): "FluidAudio engine in `HaloSpeech.xpc`: Ultra resident, v2 fallback, key-down prewarm, ANE scheduler with dictation priority, batch and sliding-window ASR, PCM over XPC, SpeechTranscriber fallback, explicit language setting, latency signposts". It depends only on change 4 (`add-model-store`) and has no owner gate. `add-permissions-onboarding` (6) and `add-dictation` (7) both depend on it.

## What Changes

- **Typed speech contract (in `HaloCore`):** a `HaloSpeechServiceXPC` protocol that extends the existing ping protocol with `prepare`, `prewarm`, `beginSession`, `appendAudio`, `finishSession` and `cancelSession`. Audio crosses XPC as raw 16 kHz mono Float32 PCM; structured values (`DictationLanguage`, `SpeechSessionRequest`, `Transcript`, `SpeechServiceStatus`, `SpeechServiceError`) cross as JSON `Data`, like `PingReply`. A `SpeechServiceClient` actor gives the app typed async calls. The client re-sends `prepare` when its connection is interrupted, so a crashed service reloads before the next key-down. `ServiceHost` and `ServiceListenerDelegate` learn to export a service-specific interface.
- **Explicit language, never detected:** every session names one `DictationLanguage` (the 25 Parakeet Ultra languages plus Japanese and Mandarin); there is no "auto" value. This contract is how this change meets the row's "explicit language setting"; the persisted user setting moves to `add-dictation`, its first reader, and synthesis section 10 row 7 is updated to say so (design.md D4). Japanese and Mandarin always go to Apple `SpeechTranscriber`, and only when its locale asset is already installed (synthesis D25, R17).
- **Speech engine (in `HaloML`'s `HaloSpeechEngine`):**
  - Parakeet Ultra loaded when the service receives its first speech request (the app's `prepare` after launch, or a `prewarm` or `beginSession`; a ping alone loads nothing) from its verified store directory on the CPU and Neural Engine (never the GPU), warmed once, and kept resident: the service holds an XPC transaction so it is never idle-exited (D3, R4).
  - Parakeet TDT v2 (English) as the first fallback when it is installed, then Apple `SpeechTranscriber` (zero download) when its locale is installed. Never v3.
  - Batch transcription on release for utterances up to 15 s; a session that passes 15 s moves to FluidAudio's `SlidingWindowAsrManager` (11 s chunks, 2 s context) and finishes with `finish()` (D3, gap-long-hands-free-dictation-pipeline section 2.4). Every Ultra language except French passes FluidAudio's language hint (script and letter filter) on both paths.
  - A key-down `prewarm` that runs an encoder-only dummy call when the model has been idle long enough for the Neural Engine to release it, and a re-warm during long holds (synthesis section 2.2 step 1).
  - A small ANE scheduler: one Core ML submission at a time, a pending dictation final always runs before background work, and a prewarm never queues ahead of a final. Meeting priority classes join it in `add-meeting-capture`.
  - FluidAudio's own logging is capped at warnings and kept off the console, so its debug lines (which can contain transcript text) never reach a log.
- **Model registry:** a third pinned entry, Parakeet TDT v2 Core ML (`FluidInference/parakeet-tdt-0.6b-v2-coreml` at `ee09c569f73759e6d44c9bd16766f477b2b36d39`, 21 files, 464,413,247 bytes, CC-BY-4.0), tracked by `ResourceCoordinator` but **not** in the onboarding set.
- **Decision on `add-model-store` open question 1:** the service re-verifies every model with `ModelVerifier` before it loads it, and computes the install directory itself from `HaloCore`; it never accepts a model path over XPC (design.md D3).
- **Latency signposts:** `os_signpost` intervals for the key-down prewarm, the service's final pass, the app's end-of-speech-to-text round trip and model loads, plus one `.notice` line per event with millisecond values and no text. One measured p50/p95 on the dev Mac, from an optimized build (`make build BUILD_SETTINGS='SWIFT_OPTIMIZATION_LEVEL=-O'`, a new pass-through variable in the Makefile), is recorded in design.md against the budget (p50 at most 70 ms up to 3 s and at most 85 ms up to 6.5 s, p95 at most 160 ms up to 15 s on an M4 Max, synthesis section 7 as amended by this change).
- **App wiring:** the app asks the service to `prepare` after its launch-time model refresh and logs the status. Debug builds gain two launch arguments: `-HaloTranscribeFile <wav>` (streams a 16 kHz mono WAV to the service at real-time pace, writes the transcript next to it and logs timings) and `-HaloInstallModel <id>` (installs one registry model, used to install v2 for acceptance).
- **Tests:** offline unit tests with fake backends (routing, scheduler, session promotion, fallback while a model compiles, PCM ordering over a real in-process XPC connection, error replies, logging policy). Real-model tests run only with `HALO_MODEL_TESTS=1` (through `xcodebuild` as `TEST_RUNNER_HALO_MODEL_TESTS=1 make test`), read the already-installed store, synthesize speech with `/usr/bin/say` into a temporary folder, and never download anything. CI never sets the variable.
- **Docs:** README.md, CLAUDE.md (including the status line: `add-project-docs` and `add-model-store` are merged and exist; `add-notch-island` is a merged proposal not yet applied), `Packages/HaloCore/CLAUDE.md`, `Packages/HaloML/CLAUDE.md`, `Packages/HaloModels/CLAUDE.md`.

## Capabilities

### New Capabilities

- `speech-service`: how `HaloSpeech.xpc` loads and keeps speech models ready, which engine serves which language, how audio and results cross XPC, how latency is made visible, and what the app can ask of it.

### Modified Capabilities

None in `openspec/specs/` (empty until earlier changes are archived). This change adds requirements to the `build-system` capability introduced by `add-app-scaffold` (opt-in real-model tests) and to the `model-store` capability introduced by `add-model-store` (the v2 registry entry outside the onboarding set), as ADDED requirements.

## Out of scope (deferred, with the change that owns each)

- Microphone capture, the prepared audio unit, hotkeys and the key-down event itself, pause, the dictation state machine, insertion (`add-dictation`). This change exposes the calls those need (`prewarm`, sessions, PCM).
- The persisted language setting and its picker (`add-dictation` for the setting, `add-floating-bar` for the bar's picker). Here the language is a required field of every session (design.md D4 records the hand-off; task 10.5 adds it to synthesis row 7).
- Streaming confirmed or volatile text back to the app for a live preview (`add-floating-bar` with `add-dictation`); this change returns text at `finishSession` only.
- Downloading Apple `SpeechTranscriber` locale assets, managing the five-locale reservation cap, and whether v2 downloads in the background after onboarding (`add-permissions-onboarding`).
- VAD, always-on, meeting capture, two tracks, meeting priority classes in the scheduler, diarization (`add-meeting-capture`). CTC keyword boosting and the dictionary (`add-personalization`). Cleanup and s1-mini loading (`add-dictation-cleanup`).
- Compiling in a warm child process, watching the Core ML cache and OS build for invalidation, and the low-disk warning (gap-runtime-process-topology section 5.5 items 3, 4 and 7). The synthesis names no owner; design.md open question 3 proposes one.
- Memory budgets, footprint polling over XPC and the shedding ladder in `ResourceCoordinator` (`add-llm-service`, add-model-store design.md D2).
- A separate Debug bundle id so development never evicts the user's Core ML cache (`add-dev-signing`); peer code-signing requirements on the XPC connection (`add-release-pipeline`).
- Arabic and Hindi (Qwen3-ASR, v1.1), Parakeet Unified and Nemotron (license), Whisper, any GPU ASR path.

## Dependencies

- `add-model-store` (merged, 846e2ef): `ModelRegistry`, `ModelStoreLocation`, `ModelVerifier`, `ResourceCoordinator`, the installed Ultra on the dev Mac.
- `add-app-scaffold` (merged): the services, `HaloCore` XPC host and client, `HaloML` with FluidAudio 0.18.5 linked into `HaloSpeech.xpc` only.
- No owner gate. No new third-party package: FluidAudio stays at 0.18.5 (the latest release on 2026-12-02); Speech, Core ML and AVFoundation are Apple frameworks.

## Impact

- New: `Packages/HaloCore/Sources/HaloCore/Speech/` (contract, client) and tests; `Packages/HaloML/Sources/HaloSpeechEngine/` sources replacing the link stub; `Packages/HaloML/Tests/HaloSpeechEngineTests/`; `App/SpeechDebugTrigger.swift`.
- Modified: `Packages/HaloCore/Sources/HaloCore/ServiceHost.swift`, `HaloLog.swift`, `Models/ModelRegistry.swift` and their tests; `Packages/HaloML/Package.swift` (test target); `Services/HaloSpeech/main.swift`; `App/AppDelegate.swift`; `project.yml` (scheme test target); `Makefile` (`BUILD_SETTINGS` pass-through for the optimized latency build); `docs/research/00-synthesis.md` (section 10 row 7 gains the persisted language setting); `Packages/HaloModels/Tests/HaloModelsTests/ResourceCoordinatorTests.swift` if it assumes two registry models; README.md, CLAUDE.md, three package CLAUDE.md files.
- Runtime: `HaloSpeech.xpc` now stays alive while Halo runs, holds about 35 to 40 MB of process memory for Ultra (plus about 30 MB for v2 when installed) and 578 MB of Neural Engine memory while Ultra is in use (released about 11 s after the last call), measured in gap-whole-stack-budget-min-hardware section 2.2.
- Disk: none by default. v2 adds 464 MB only when a developer installs it (`-HaloInstallModel`).
- Network: none. The service never downloads; the opt-in model tests read the installed store; Apple locale assets are not requested by this change.
