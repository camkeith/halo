# CLAUDE.md: Halo developer and agent guide

This file is for anyone (human or agent) changing this repository. It records what Halo is, the architecture that has been decided, how work flows through git and OpenSpec, and the rules every change follows. Items marked **(planned)** do not exist yet; do not describe them as available anywhere.

## 1. What Halo is

Halo is a native, local-first macOS app with two jobs:

1. **System-wide dictation** with Wispr Flow parity (push-to-talk, hands-free lock, toggle, pause, cleanup, dictionary, snippets, history, Command Mode), with every step running on the Mac.
2. **Meetings and notes**: bot-free two-track call capture, transcripts, summaries, action items, a searchable encrypted library, and a local agent with built-in and MCP tools.

The source of truth for every decision below is [docs/research/00-synthesis.md](docs/research/00-synthesis.md) (decision table D1 to D33, conflicts resolved, budgets, risks, ordered change list). The design language is [DESIGN.md](DESIGN.md) ("Touchstone"). When this file and the synthesis disagree, the synthesis wins and this file must be fixed in the same change.

Background capture and time views are proposals in [report 15](docs/research/15-always-on-timeline.md). Capture is a separate Recording, Paused and Off source for the local library, not a dictation mode. Connected devices and local learning remain future research. Model selection for Settings, the LLM service, the model browser and Ask is proposed in [report 16](docs/research/16-model-selection.md). The existing model store supplies verified downloads.

## 2. Status

- **Exists:** the app scaffold (`openspec/changes/add-app-scaffold`): AppKit app with a status item and an empty main window, `HaloSpeech.xpc` and `HaloLLM.xpc` stubs answering a typed ping, packages `HaloCore`, `HaloUI`, `HaloML`, Makefile, lint and docs guards, CI.
- **Exists:** the model store (`openspec/changes/add-model-store`): `ModelRegistry` pinning Parakeet Ultra and s1-mini by commit, size and SHA-256 (`HaloCore`), the `HaloModels` package with `ModelStore` (resumable verified downloads into `<org>/<name>@<revision>/`) and the app's `ResourceCoordinator` with per-model readiness, which verifies the installed models at launch; a Debug launch argument starts the onboarding downloads. Onboarding and Settings show not-yet-downloaded models as checkbox rows. Parakeet Ultra and s1-mini start checked. The line is "Recommended for this Mac." and hides after a change. The button names the checked download. There is no assistant checkbox. `HardwareModelTiers` maps `hw.memsize` to the synthesis tiers without reading the live Mac in tests.
- **Exists:** the project docs (`openspec/changes/add-project-docs`): README.md, this file, the package guides and the docs guard (`make docs-check`).
- **Exists:** the speech service (`openspec/changes/add-speech-service`): the speech contract and `SpeechServiceClient` in `HaloCore`, the engine in `HaloML`'s `HaloSpeechEngine` hosted by `HaloSpeech.xpc`: Parakeet Ultra resident, Parakeet v2 and Apple `SpeechTranscriber` fallbacks, batch and sliding-window ASR, key-down prewarm, an ANE scheduler with dictation priority, an explicit language per session, `latency` signposts; Debug launch arguments transcribe a WAV file.
- **Exists:** dev signing (`openspec/changes/add-dev-signing`): a local self-signed Debug signing identity in its own keychain (`make dev-signing`, no Apple account), so the designated requirement and TCC grants survive rebuilds; Debug bundle ids `io.github.camkeith.halo.dev` (`.speech`, `.llm`); the Debug-only library-validation exception kept (self-signed code has no Team ID); smoke check 13 (one signer for the app and both services, Release ad hoc).
- **Exists:** main window chrome fix (`openspec/changes/fix-main-window-chrome`): the detail ground runs under the floating sidebar and the toolbar (the detail view owns its scroll view); Debug-only whole-window snapshots (`make snapshots`, `-HaloSnapshotWindows`) and the main-window chrome tests.
- **Exists:** permissions and onboarding (`openspec/changes/add-permissions-onboarding`): the `HaloPlatform` package (permission regimes for macOS 26, 27.0 to 27.2 and 27.3+, control scope detection, System Settings deep links and requests, `HealthReport`, `MicrophoneCapture` and `MicrophoneCheck`); a first-run onboarding window (no account; Microphone with a live level meter, typing and Fn key permissions named per regime with live detection, the Settings guide panel, Quit and Reopen for stale grants, every step skippable; the background model download with rate, time left and a SHA-256 hallmark on the plate's ledger; a local Try it test that records in the window, transcribes through `HaloSpeech.xpc` and shows the measured latency); the health monitor, the status item's attention item and Help › Halo Diagnostics; `DownloadMeter` in `HaloModels`; the routing table and `canServe` in `HaloCore`; the Debug probe `-HaloPermissionProbe <absolute file>`; 44 onboarding, guide and Diagnostics snapshot entries; smoke check 14 and lint guards 7 and 8. The system-wide try-it step (hold Fn in another app) is `add-dictation`'s.
- **Exists:** system-wide dictation (`openspec/changes/add-dictation`): hold, lock, toggle and pause, scope-aware insertion, Paste and Copy Last Transcript, the Any app onboarding step, the microphone picker, and Settings for Dictation and General. Real-app acceptance remains in that change's task list.
- **Exists:** Settings (`openspec/changes/add-app-settings`): General, Dictation, Models, Privacy, Advanced and About. Models uses checkbox rows until a model is installed, then size, revision and hallmark, plus the dictation engine choice, fit in words and storage. Recommended speech and cleanup start checked. The line "Recommended for this Mac." hides after a change. The button names the checked download. There is no assistant checkbox. Privacy Policy and Terms from `docs/legal/` open inside Halo and state that this build stores dictation settings in UserDefaults, keeps the last transcript in memory, and opens an encrypted library. Dictation text is not written into that library. There is no recovery-key screen. A link that leaves the Mac opens in the browser and says so. Marks at 24 pt or larger use the thick hourglass. Meetings, Notes, Ask, model search and the leaderboard are not panes yet. A change that ships a feature adds that feature's Settings rows in the same change.
- **Exists:** the floating bar (`openspec/changes/add-floating-bar`): a non-activating `NSPanel` that renders `DictationState`. Listening fills the thick hourglass from the bottom with the capture's smoothed loudness, in the matte two-stop (mark-light at the top, mark-shadow at the bottom). Writing, after 150 ms, is an ink-3 hourglass with one gold figure-eight streak and no glow; until then the ribbon holds its fill. Ready fills the lower lobe and turns 180 degrees in 240 ms, with the fill staying in the lower lobe. Paused freezes, fades to ink-3 and shows a pause badge. Reduce Motion fades the glyph stills over 120 ms for listening, writing, ready and paused, as well as show and hide. Labels stay for VoiceOver. Meetings and always-on keep this bar.
- **Exists:** the encrypted store (`openspec/changes/add-local-store`): `HaloData`, SQLCipher 4.20.0 linked statically into `Halo.app`, a GRDB 7.12.1 fork, the interim root `~/Library/Application Support/<bundle id>/HaloData.noindex`, login-keychain keys, `recovery.bin` with no recovery screen, schema v1, FTS5 secure-delete, encrypted audio frames, retention, and crypto-shredding. Debug `-HaloSeedStore YES` writes one marker row. The app group container, the data protection keychain, and the recovery-key screen are still planned.
- **Exists:** the change journal (`openspec/changes/add-change-journal`): schema v2, note versions, Undo, Trash with a 30 day purge and Delete now, history thinning, and as-of reads on the encrypted store. The notes UI, the Trash view, and the recovery screen are not built.
- **Exists:** the website (`openspec/changes/add-website`): an Astro static site in `website/` (the features page with seven React islands animated by Motion, a Privacy Policy and Terms of Service rendered from `docs/legal/*.md`, a 404 page), `tokens.css` generated by `make design`, `Scripts/site-check.py`, Terraform in `infra/website/` for a private S3 bucket behind CloudFront with no access logs, `make site`, `site-build`, `site-preview`, `site-check`, `infra-check` and `site-deploy`, and the `website.yml` pull request workflow. Not yet deployed: the lead runs `terraform apply` and the first `make site-deploy` after merge.
- **Exists:** the notch island v1 (`openspec/changes/add-notch-island`): Show Halo in (Automatic, Notch, Floating bar), dictation states on the notch, the dial, notices, Reduce Motion, Increase Contrast, VoiceOver strings and the energy policy. Dial actions are also in the menu bar menu. Meetings and always-on stay on the floating bar. Meeting presence, Strike read-back, extra controls and drag-in are not shipped. Hosted display-link, live AX and on-device checks are still open.
- **Exists:** the capture hub (`openspec/changes/add-capture-hub`): one `CaptureHub` in `HaloPlatform`, owned by `AppDelegate`, is the app's only microphone input. An `AVAudioSinkNode` input (never `installTap`, lint guard 13) runs only while a client demands it (Prepared keeps the orange indicator off), mixes to mono in a lock-free staging ring from the realtime block, and a `halo.capture` drain thread meters per IO cycle, converts once to 16 kHz, keeps a 30 s in-memory history zeroed on stop, and feeds independent readers (`CaptureClient`, roles `.dictation` and `.standard`), each from its own start instant with no pre-roll. Dictation, onboarding's Microphone step and Try it, and the Settings meter are clients; pause releases only one reader's demand; `finishRecording(through:)` ends a recording at the key release instant and replaced the fixed 100 ms `captureTail`. The lifecycle covers sleep and wake, configuration and device changes, `coreaudiod` restarts, stalls and one start retry; the dictation client owns device selection. The paired regression check (`PairedVerdict`, the opt-in `PairedCaptureCheck` on a synthetic input, `insbench capture --hub` and `--paired`, Debug `-HaloLegacyCapture YES`) passed in process; the real-microphone paired run, the real-app paired, indicator and lifecycle runs are deferred to an idle-Mac run in that change's task list. The legacy `MicrophoneCapture` stays as the paired baseline only.
- **Everything else is planned**, in the order listed in the synthesis, section 10.

## 3. Decided architecture

| Area | Decision |
|---|---|
| Language and UI | Swift 6 (strict concurrency, warnings as errors). AppKit lifecycle and windows; SwiftUI views in AppKit hosting; `NSPanel` for the floating bar; TextKit 2 for long transcripts. No Rust, no web views in v1. |
| Processes | All three processes exist. `HaloSpeech.xpc` now hosts ASR (Parakeet through FluidAudio, Apple `SpeechTranscriber` fallback); `HaloLLM.xpc` only answers a ping. The app's `ResourceCoordinator` model readiness and downloads, permission checks, onboarding, and one `CaptureHub` (add-capture-hub) as the only microphone input, shared by dictation, onboarding's level meter and Try it, and the Settings meter (an `AVAudioSinkNode`, never `installTap`, lint guard 13), exist; system-wide hotkeys and insertion also run in the app, and `Halo.app` opens the encrypted library. Remaining work includes VAD, diarization, the cleanup model and MLX models. `Halo.app` (`.regular`): UI, hotkeys, text insertion, audio capture, `ResourceCoordinator`, the only process that opens the database. `HaloSpeech.xpc`: FluidAudio on the ANE, VAD, diarization, and the CPU-only cleanup model. `HaloLLM.xpc`: MLX models (agent, summaries, rewrites, embeddings); first to be shed under memory pressure. No login-item helper. **XPC service bundle ids are permanent** (they key the Core ML cache): the Release ids `io.github.camkeith.halo.speech` and `.llm` never change; Debug uses `io.github.camkeith.halo.dev.speech` and `.dev.llm`, with their own Core ML cache. |
| ASR | Exists: Parakeet Ultra int8 through FluidAudio on the CPU and ANE (`.cpuAndNeuralEngine`), loaded once and kept resident in `HaloSpeech.xpc`. Batch on release up to 15 s (240,000 samples), sliding window (11 s chunks, 2 s context) beyond. English falls back to Parakeet v2 (when installed), then Apple `SpeechTranscriber`; Japanese and Mandarin use `SpeechTranscriber` only when the locale is installed. Settings persists the explicit session language. A stored pin (`engine(for:preferred:...)`) is used only when that engine can serve the language. Key-down prewarm and a 2 s re-warm during a hold. Never v3, never ASR on the GPU. The routing table is `HaloCore`'s `SpeechServiceStatus.engine(for:ultra:v2:appleLanguages:)`, shared by the engine and the app (`canServe`). Planned: VAD and diarization (`add-meeting-capture`), and keyword boosting (`add-personalization`). |
| Cleanup (planned) | Rule pre-pass, then s1-mini Q4_K_M on a source-built llama.cpp CPU library, then a guard with rule fallback. Pinned by commit and SHA-256. Rules only for terminals, code editors, Low Power Mode, non-English. Never give the cleanup model a glossary or screen context. |
| LLM (planned) | mlx-swift-lm in `HaloLLM.xpc`; tier by `hw.memsize`: 8 GB none during calls, 16 GB Qwen3.5-4B, 32 GB Qwen3.5-9B, 48 GB+ Qwen3.6-35B-A3B. Admission control, shedding ladder, interactive work preempts background prefill. |
| Model swapping | Exists: the pinned store. `Halo.app` downloads Hugging Face files pinned to a commit and SHA-256 into `Models/<org>/<name>@<revision>/` with `swift-huggingface` 1.0.1 (resumable, no token, explicit `huggingface.co` host), checks SHA-256 at download and at each launch, and installs with one rename from staging. Planned: user-chosen models and the per-role qualification gate every model passes before use. |
| Retrieval and graph (planned) | SQLite FTS5 plus EmbeddingGemma 2 vectors (256-d in RAM, 768-d rescore), RRF k = 60, recency prior, time windows, state cards and graph tools over a bi-temporal edge table (authored links, attendance, mentions, decisions and action items, owner and agent edits) with an entity and alias index and a review inbox. LLM-extracted relations are display-only suggestions, on only where affordable. |
| Agent and MCP (planned) | Native tool calls with strict validation, provenance guard, autonomous journaled writes inside Halo with Undo, a taint gate that propagates through derived content and classes writes by their effect, per-tool autonomy with destination-bound grants for external effects (networked MCP tools included); MCP client on `modelcontextprotocol/swift-sdk` pinned by revision; servers spawned sandboxed with responsibility disclaim. |
| Storage | Exists: one SQLCipher 4.20.0 database via a GRDB 7.12.1 fork, opened only by `Halo.app`, under the interim root `~/Library/Application Support/<bundle id>/HaloData.noindex`. Raw 256-bit key in the login keychain, sealed to the host UUID, not synchronizable. The key never crosses XPC and is never logged. Encrypted audio frames with per-recording keys, FTS5 secure-delete, 30-day retention. Planned (`add-release-pipeline`): the app group container, the data protection keychain (`AfterFirstUnlockThisDeviceOnly` needs that flag and a provisioning profile), and the one-time move off the interim root. The recovery-key screen is still an open owner decision. |
| macOS integration | Exists (`HaloPlatform`, add-permissions-onboarding): three permission onboarding flows (macOS 26 Accessibility, 27.0 to 27.2 Device Control and Data Access, 27.3+ Input Monitoring then System & App Protection Override), live scope detection (`kAXTrustedCheckOptionTargetBundleIdentifier` through `dlsym`), polled checks every 500 ms while a step, the guide or Diagnostics is visible, health checks at launch, wake and activation, no Screen Recording. Implemented by `add-dictation`: listen-only `CGEventTap` with Input Monitoring for Fn; `KeyboardShortcuts` for recorded chords; scope-aware insertion (paste first, AX write only for native AppKit, read-back verification, clipboard restore after read-back). Implemented by `add-capture-hub`: microphone capture through `CaptureHub` (the `AVAudioEngine` input node pinned with `kAudioOutputUnitProperty_CurrentDevice` into an `AVAudioSinkNode`, never `installTap`, lint guard 13 `noInstallTap`), input running only while a reader or meter demands it, rebuilds on configuration change, `kAudioHardwarePropertyServiceRestarted`, stalls, sleep and wake. |
| Distribution (planned) | Developer ID, Hardened Runtime, notarized DMG, Sparkle 2 updates. Not sandboxed, not on the Mac App Store. Models downloaded on first run, never bundled. Exists: Debug builds signed with a local self-signed identity when `make dev-signing` has run; Release ad hoc until `add-release-pipeline`. The Debug display name stays "Halo" (System Settings lists the bundle's file name, so "Halo Dev" would not reliably show there; onboarding copy uses the name macOS shows); revisit in `add-release-pipeline` (add-permissions-onboarding D18). |
| Platform | Deployment target macOS 26.0, arm64 only. Built with Xcode 26.0.1 today (`.xcode-version`); upgrade to Xcode 27.2 is the planned change `upgrade-toolchain-xcode-27`. |

## 4. Repository layout

```
App/                      Halo app target: main.swift, AppDelegate, menus, windows, status item, entitlements   [exists]
App/FloatingBar/          the dictation bar panel (`NSPanel`) and its snapshot fixtures                         [exists]
App/Island/               notch island panels, dial host and dictation mapping                               [exists]
App/Onboarding/           onboarding flow, progress, model, window, Settings guide panel, ledger, Try it      [exists]
App/Diagnostics/          Diagnostics window and its pure state and report mapping                           [exists]
App/Dictation/            live dictation wiring and target classification                                     [exists]
App/Settings/             Settings window, panes and fixtures                                                 [exists]
App/Legal/                in-app Privacy Policy and Terms                                                     [exists]
AppTests/                 HaloAppTests (hosted by Halo.app)                                                    [exists]
Services/HaloSpeech/      XPC service: speech service (hosts HaloSpeechEngine)                                 [exists]
Services/HaloLLM/         XPC service: LLM engine host                                                         [stub]
Packages/HaloCore/        pure Swift: OSLog loggers, XPC contracts (ping, speech), ServiceClient, SpeechServiceClient, ServiceHost, ping check, model registry, store location, verifier [exists]
Packages/HaloUI/          generated Touchstone tokens, colors, type styles, bundled fonts, views              [exists]
Packages/HaloML/          the only package with ML dependencies: HaloSpeechEngine (FluidAudio) [exists], HaloLLMEngine (MLX) [stub]
Packages/HaloModels/      model store, Hub downloads and ResourceCoordinator readiness; linked by Halo.app only [exists]
Packages/HaloPlatform/    permissions, capture hub, hotkeys, dictation controller, insertion and insbench  [exists]
Design/                   brand assets and Design/System/tokens.json (source of the generated tokens)          [exists]
Scripts/                  install-xcodegen, gen-design.py, lint-guards, smoke-check, docs-check, dev-signing, site-check.py, site-deploy.sh, install-terraform.sh [exists]
openspec/                 OpenSpec changes and specs                                                           [exists]
docs/research/            research reports and the synthesis                                                   [exists]
docs/legal/               Privacy Policy and Terms of Service, canonical Markdown (the site renders it; the app bundles it) [exists]
website/                  Astro static site: pages, layouts, React islands, generated tokens.css, self-hosted fonts, brand copies [exists]
infra/website/            Terraform for the site: private S3 bucket, CloudFront with OAC, headers policy, CSP file, directory-index function [exists]

Packages/HaloData/        GRDB + static SQLCipher store, migrations, FTS, encrypted audio, retention, change journal [exists]
Packages/HaloAgent/       agent loop, tool registry, MCP host, router, policy                                  (planned)
Packages/HaloNotes/       Halo Markdown profile, link and tag extraction, templates (`add-notes-editor`)       (planned)
Services/HaloLink/        launchd agent broker for external read surfaces                                       (planned)
Tools/halo/               `halo` CLI and MCP shim                                                               (planned)
```

Dependency rules (enforced by `make lint` where noted):

- `HaloCore` imports no UI, ML, media or system-integration framework and has no package dependencies (lint guards 1 and 2).
- Only `HaloML` depends on ML packages (lint guard 5). Only `HaloLLM.xpc` links MLX; only `HaloSpeech.xpc` links FluidAudio. The app links neither (`project.yml`). Smoke check 7 keeps MLX's `default.metallib` inside `HaloLLM.xpc`; smoke check 12 rejects FluidAudio symbols in the app and `HaloLLM.xpc`. Smoke check 13 requires one signer for the app and both services and keeps Release ad hoc.
- Only `HaloModels` depends on `swift-huggingface` or imports a `HuggingFace` module, and no service imports `HaloModels`: only the app downloads models (lint guard 6, `hubConfinement`). Only `Halo.app` links `HaloModels` (`project.yml`); the services do not, and `HaloAppTests` imports it without linking it (`link: false`).
- Only `Halo.app` links `HaloPlatform`; no service imports it (lint guard 8, `platformConfinement`). `HaloAppTests` imports it without linking it (`link: false`).
- Only `Halo.app` links `HaloData` (lint guard 9, `storeConfinement`). No service imports it. `HaloAppTests` imports it without linking it (`link: false`). SQLCipher is static in the app (smoke check 15). The database key never crosses XPC and is never logged.
- The brand images in `HaloUI`'s `Resources/Brand/` are byte copies of `Design/Brand/logo/` (lint guard 7, `brandCopies`). `App/Resources/Legal/` is a byte copy of `docs/legal/` (lint guard 12, `legalCopies`). Smoke check 16 checks the built app.
- Services verify models with `HaloCore`'s `ModelVerifier` immediately before loading and compute their own install paths from `ModelRegistry` and `ModelStoreLocation`; no model path crosses XPC (add-speech-service D3).
- No literal colors in `App` or `Packages/HaloUI/Sources` outside the generated tokens and `ColorToken.swift`; use `HaloUI` color tokens (lint guard 3).
- Release entitlements never disable library validation (lint guard 4).
- Each package has its own `Packages/<name>/CLAUDE.md` with its public types, rules and build commands (required by `make docs-check`; see section 10).

## 5. Build, test and check

Requires Xcode 26.0.1 (see `.xcode-version`). Every action has a Makefile target; do not call `xcodebuild` directly in docs or CI.

| Command | Use |
|---|---|
| `make bootstrap` | verify the Xcode version, install the Metal Toolchain and pinned XcodeGen 2.49.0, generate the project |
| `make generate` | regenerate `Halo.xcodeproj` from `project.yml` (the project is not committed, except `Package.resolved`) |
| `make resolve` | create or update package pins; all other builds resolve only from `Package.resolved` |
| `make build` | Debug build into `build/DerivedData`; `BUILD_SETTINGS` passes extra build settings, for example `make build BUILD_SETTINGS='SWIFT_OPTIMIZATION_LEVEL=-O'` for latency measurement (never in CI) |
| `make run` | build and open the app |
| `make smoke` | structural checks of the built bundle; run on a plain build, before `make test` |
| `make test` | full suite through `xcodebuild` (result bundle at `build/Test.xcresult`) |
| `make test-tsan` | same suite with ThreadSanitizer (`-enableThreadSanitizer YES`; result bundle at `build/TestTSan.xcresult`) |
| `make test-core` | `HaloCore` tests with SwiftPM, no Xcode project needed |
| `make lint` | swift-format lint (strict), token check, brand color check, source guards |
| `make format` | swift-format in place |
| `make design` | regenerate `HaloUI` tokens, the accent color and the website's `website/src/styles/tokens.css` from `Design/System/tokens.json` |
| `make docs-check` | docs guard: fails if README.md or CLAUDE.md is missing, and checks that every `make` target named in them and in `Packages/*/CLAUDE.md` exists, CLAUDE.md names every package, each package has a CLAUDE.md, README.md names the pinned Xcode |
| `make clean` | remove `build/` (keeps `.spm/` and `.tools/`) |
| `make dev-signing` | create or reuse the local self-signed Debug signing identity in `~/Library/Developer/HaloDevSigning/` and append its keychain to the user search list (idempotent) |
| `make dev-signing-remove` | remove that identity and its keychain, and restore the search list |
| `make snapshots` | Debug only: render every registered window in light and dark to `build/snapshots/` for review; launches through `open` so windows are key, and fails on `key=false` or an unfinished run |
| `make site` | website: `npm ci` when the lock is newer than `node_modules`, then `astro dev` on 127.0.0.1:8787 |
| `make site-build` | website: `npm ci`, then `astro build` into `website/dist/` (gitignored) with `SITE_URL` (default `http://127.0.0.1:8787/`) |
| `make site-preview` | website: `make site-build`, then `astro preview` on 127.0.0.1:8787 with the production CSP header; visual QA uses it |
| `make site-check` | website: `gen-design.py --check`, `make site-build`, `astro check` (hints fail too) and `Scripts/site-check.py` over `dist/`; every step runs, the target fails if any did |
| `make infra-check` | `terraform fmt -check`, `init -backend=false` and `validate` in `infra/website/` with the pinned Terraform 1.17.2 (installed by `Scripts/install-terraform.sh` with its SHA-256); no AWS call |
| `make site-deploy` | lead only: `Scripts/site-deploy.sh` builds with the CloudFront origin from `terraform output`, syncs `dist/` to S3 and invalidates CloudFront; refuses a dirty tree or missing outputs |

Rules:

- HaloPlatform's only third-party dependency is KeyboardShortcuts 3.1.0. Only `Packages/HaloPlatform/Sources/HaloPlatform` imports it (guard 11, `shortcutsConfinement`). Guard 10 (`inputSafety`) checks the input APIs. Smoke check 10 checks the bundled listening image. The insertion harness entry point is `swift run --package-path Packages/HaloPlatform insbench`.
- Use `swift build` or `swift test` only for `Packages/HaloCore`, `Packages/HaloUI`, `Packages/HaloModels`, `Packages/HaloPlatform` and `Packages/HaloData`, never for `Packages/HaloML` (MLX needs the Xcode build for its Metal library).
- The paired capture check `PairedCaptureCheck` in `HaloPlatform` is opt-in: `HALO_PAIRED_CAPTURE=1` (with `HALO_PAIRED_OUT=<file>` for its JSON lines) runs it on a synthetic input; never set that variable in CI. `-HaloLegacyCapture YES` (Debug only) runs dictation on the legacy `MicrophoneCapture` path for paired real-app measurements. Lint guard 13 (`noInstallTap`) rejects `installTap(` and `installAudioTap(` in every Swift file except the legacy `MicrophoneCapture.swift`.
- Tests never use the network. The only network tests are the opt-in `HubNetworkTests` and `RegistryPinTests` in `HaloModels`, run with `HALO_NETWORK_TESTS=1 swift test --package-path Packages/HaloModels --filter 'HubNetworkTests|RegistryPinTests'` (about 2.3 MB into temporary directories); never set that variable in CI.
- `make test` runs inside the hosted `Halo.app` (`HaloAppTests` uses `TEST_HOST`). When the app is a test host (`XCTestConfigurationFilePath` is set) it creates no `ResourceCoordinator`, no `SpeechServiceClient`, and no `LocalStore`, so tests never touch the real model store or the real library and the speech service loads no model; model tests and store tests pass their own temporary root.
- `HaloSpeechEngineTests` runs only through `make test` (it is in `HaloML`). Its real-model suite `RealModelTests` is opt-in: `TEST_RUNNER_HALO_MODEL_TESTS=1 make test` reads the installed store (Parakeet Ultra required), never writes or downloads; never set that variable in CI.
- Run Python as `/usr/bin/python3 -I`.
- Never sign with `codesign --deep`.
- `make smoke` check 14 (`microphone`) requires the `audio-input` entitlement and `NSMicrophoneUsageDescription` in the built app, and check 16 (`legal`) requires the bundled Privacy Policy and Terms to match `docs/legal`. `make lint` runs lint guards 7 (`brandCopies`), 8 (`platformConfinement`) and 12 (`legalCopies`) with the others.
- No test requests a permission, opens System Settings, starts the real microphone or writes the app's real defaults domain (tests use `UserDefaults(suiteName:)`). Never run `tccutil`. A Debug launch with `-HaloPermissionProbe <absolute file>` writes the current permission answers as JSON and exits; launch it through `open` so macOS attributes it to Halo.
- Build and run Debug through `make`; Xcode GUI builds sign ad hoc and do not match TCC grants (add-dev-signing K1).
- MLX compiles take minutes and saturate the CPU; do not run them during latency benchmarks.
- A change is done when `make lint`, `make build`, `make smoke`, `make test` and `make docs-check` pass.

## 6. Git flow

- `main`: released code only. `develop`: integration branch. Both protected (planned: branch protection is an owner action).
- Every change is one branch `feature/<openspec-change-name>` cut from `develop`, merged back into `develop` by pull request after an independent review.
- Releases: `release/<version>` from `develop`, merged to `main` and tagged `v<version>`, then merged back to `develop`. Hotfixes: `hotfix/<name>` from `main`.
- Commits use Conventional Commits: `type: short description`, types `feat`, `fix`, `chore`, `refactor`, `docs`, `test`, `style`, `perf`; lowercase, imperative, no trailing period, first line under 72 characters.
- Stage explicit paths. Never commit `.claude/settings.local.json`, secrets, model weights, `build/`, `.spm/` or `.tools/`.
- Pin GitHub Actions by commit SHA.

## 7. OpenSpec workflow

All feature work goes through OpenSpec (`openspec/`, schema `spec-driven`; CLI is the global npm package `@fission-ai/openspec`).

1. **Propose:** `openspec/changes/<name>/` with `proposal.md` (why, what, out of scope), `specs/<capability>/spec.md` (requirements and scenarios), `design.md` (decisions and risks, citing the synthesis), and `tasks.md` (checkbox tasks, each with a verify step).
2. **Review** the proposal independently before implementation; record decisions in `design.md`.
3. **Apply:** implement on `feature/<name>`, ticking `tasks.md` as the durable ledger.
4. **Archive** after merge, so `openspec/specs/` holds the current truth.

Change names follow the ordered list in the synthesis, section 10 (for example `add-speech-service`, `add-dictation`, `add-floating-bar`, `add-local-store`). Re-check every dependency pin against its upstream release before a change starts.

## 8. Conventions

- **Concurrency:** Swift 6 language mode; actors for services and coordinators; nothing blocks the main thread on the hotkey or insertion path.
- **Logging:** `HaloLog` (OSLog, subsystem `io.github.camkeith.halo`); never log transcript text, its length, audio, clipboard contents or keys. Use signposts for latency on `HaloLog.signposter` (category `latency`: `prewarm`, `finalPass`, `modelLoad`, `endOfSpeechToText`, `keyToAudio`, `endOfSpeechToInserted`, `captureClose`). FluidAudio's own logger is capped at `.warning` and not mirrored to the console (`SpeechLibraryLogging.apply()` before first use), because its debug lines can contain transcript text.
- **XPC:** typed contracts in `HaloCore`; services are clients of nothing in the app; PCM and results cross XPC, the database key never does, and the database key is never logged.
- **Design:** follow `DESIGN.md`. Gold means only "listening" or "provenance". No glow, shimmer or pulse. Colors, type and spacing come from generated tokens; regenerate with `make design`, never edit `Generated/` by hand.
- **UI review:** 79 registry entries produce 158 PNGs. Every UI change registers its new windows in `App/WindowSnapshot.swift`, runs `make snapshots`, and reviews the whole-window PNGs in light and dark (frame, toolbar and sidebar included, not only the SwiftUI view). Column views own a scroll view that fills the column and paint `ground` under the sidebar and toolbar; in the main window, never use titlebar-separator, toolbar-style, toolbar-background or custom blur code to hide a band (fix-main-window-chrome D2, D3). Capture needs an awake, unlocked GUI session; `TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1 make test` skips the chrome capture test locally when it cannot have one.
- **Privacy:** no telemetry, no network call that the user did not enable, no Screen Recording, one AX context read per dictation at most. Anything that leaves the Mac is labelled in the UI. Transcript text may cross XPC (service to app) but never reaches a log. The launch health line (`health regime= mic= typing= ...`) and Diagnostics' Copy Report contain codes only: no device names, paths, bundle ids or user text.
- **Dependencies:** exact version or revision pins; record license and source in the change's `design.md`. GPL and AGPL projects may be studied for techniques but their code must not be copied.
- **Settings:** a change that ships a feature adds that feature's Settings rows in the same change. Do not add a pane for a feature that is not built.
- **Models:** never bundled; pinned by revision and SHA-256 in `ModelRegistry`; attribution (CC-BY, the s1-mini naming clause) is shown in About. The store root is interim `~/Library/Application Support/io.github.camkeith.halo/Models` (`add-local-store` moves it to the app group container), spelled only in `ModelStoreLocation.defaultRoot()`; never inside the repository, `~/.cache/huggingface` or `Caches`. Never write inside an install directory: a new revision is a new directory and repair goes through staging.
- **Tests:** Swift Testing for unit and integration tests; XCTest only for UI and performance tests. Model, GPU and latency tests belong to the planned nightly self-hosted workflow, never to pull-request CI.
- **Writing:** no em dashes in code comments, docs or commit messages.
- **Website (`website/`, `infra/website/`, add-website):** the site makes no third-party requests at runtime: fonts are self-hosted WOFF2 subsets, no CDN, embed or external script; it sets no cookies, runs no analytics and keeps no access logs (the Privacy Policy promises it, and `site-check` rule 13 rejects logging in the Terraform). Colors, type and motion come from the generated `website/src/styles/tokens.css` (`make design`; `make lint` fails when it is stale); no literal colors elsewhere in `website/src`. Pages are prerendered and read fully without JavaScript; React and Motion load only in the demonstration islands (`client:visible`), within the JavaScript budget of 110 KB gzip on the features page and none on the other pages. Dependencies are exact pins, at least 7 days old when chosen, with the lockfile committed and `ignore-scripts`. Every inline script or style hash lives in `infra/website/content-security-policy.txt`, which `site-check` keeps exact. Agents never run `terraform apply`, `terraform plan` with real credentials, `make site-deploy` or any other AWS write; only `make infra-check` (fmt, init without a backend, validate). The lead applies Terraform and runs `make site-deploy` from a clean `develop`. Honesty: describe features only as the synthesis does, show figures only as illustrative values in a demo hallmark, never call Halo open source, never name a competitor, never claim the Mac App Store. `docs/legal/*.md` is canonical: the site renders it, and the app bundles it. A website change is done when `make site-check` and `make infra-check` pass, with `make lint` and `make docs-check`.

## 9. Design System

The design system is **Touchstone**, specified in [DESIGN.md](DESIGN.md) (prose plus front matter) and [Design/System/tokens.json](Design/System/tokens.json) (the machine-readable tokens; DESIGN.md front matter wins on conflict). `Design/System/preview.html` and `Design/System/screens/` are its visual reference.

- **The one rule:** gold means Halo is listening, or proof of where words came from (hallmarks, citation anchors, cited spans). Nothing else is gold: never buttons, selection, links, rules or decoration.
- **Neutrals:** cool mineral stone at OKLCH chroma 0.010 or lower. Light appearance is **Limestone**, dark is **Lydite**; Halo follows the system appearance and both are first-class.
- **Accent:** **graphite** is the interaction and emphasis color and the app's `AccentColor` asset (toggles, focus, prominent buttons, focused selection). Selection is neutral.
- **Typefaces:** **Archivo** (bundled variable font) for the brand display voice; **SF Pro** (system) for controls and human words; **New York** (system serif) for machine-written words; **Martian Mono** (bundled variable font) for timers, timestamps, hallmarks, model ids and code. Nothing is set below 11pt.
- **Tokens in code:** `make design` runs `Scripts/gen-design.py`, which writes `Packages/HaloUI/Sources/HaloUI/Generated/Tokens.swift` (`HaloTokens`), `App/Resources/Assets.xcassets/AccentColor.colorset/Contents.json` and `website/src/styles/tokens.css` from `tokens.json`. Never edit `Generated/` by hand; change `tokens.json` and regenerate. `make lint` fails when the generated files are out of date.
- **Brand assets:** `Design/Brand/` holds the mark, lockups and banner (`logo/`), the Icon Composer icon and classic icon set (`AppIcon/`), menu bar templates (`MenuBar/`), floating bar glyphs (`Glyphs/`) and the generator plus the color lint (`source/`, run by `make lint` as `Design/Brand/source/lint_colors.py`). See `Design/Brand/README.md`.
- **Public repository:** never commit Apple icons (for example a preview sheet built with `HALO_SYS_ICONS`) or other third-party assets. The only third-party files are the two OFL fonts bundled in `HaloUI` with their licenses, and the website's WOFF2 subsets of the same fonts with the same license files.

## 10. Documentation rule

**README.md and CLAUDE.md MUST be updated in every change that merges a feature** (and `Packages/<name>/CLAUDE.md` when a package changes or is added). Move items from planned to available only when they ship. `make docs-check` enforces part of this.

Each package documents itself in `Packages/HaloCore/CLAUDE.md`, `Packages/HaloUI/CLAUDE.md`, `Packages/HaloML/CLAUDE.md`, `Packages/HaloModels/CLAUDE.md`, `Packages/HaloPlatform/CLAUDE.md` and `Packages/HaloData/CLAUDE.md`. `make docs-check` fails when a package's CLAUDE.md is missing, when CLAUDE.md does not name a package, when a doc names a `make` target that does not exist, or when README.md does not name the Xcode in `.xcode-version`. It also fails when README.md or CLAUDE.md is missing (`add-project-docs`).

## 11. Owner decisions pending

Apple Developer Program enrollment, the macOS and Xcode 27.2 upgrade on the dev Mac, a LICENSE, meeting audio retention, the recovery key experience, a base-chip test Mac (M1 8 GB and a base 16 GB) for the nightly brain and latency gates, layer D per tier, and rewrite autonomy on 16 GB. Defaults adopted until then are listed in the synthesis, section 11.
