# HaloModels

Model store and resource coordination for `Halo.app`. It is the only package that imports the Hugging Face client (`swift-huggingface`), and only the app links it: the services load models from verified install directories and never download (`add-model-store` design.md D1, D2). The repository guide is the root [CLAUDE.md](../../CLAUDE.md); decisions come from [docs/research/00-synthesis.md](../../docs/research/00-synthesis.md) and `openspec/changes/add-model-store/design.md`.

Decision (design.md D2, 2026-12-02): this package is the permanent home of `ResourceCoordinator`. `add-speech-service` left the class unchanged (its design.md D11). `add-llm-service` added run-time registration of language models, a one-at-a-time download queue with pause and resume, verified stamps, and the one app-wide dictation guard (synthesis D9). The memory budget, admission and the shedding ladder live in `HaloCore` and `HaloLLM.xpc` (add-llm-service D5, D10), not here.

The registry (`HaloCore`'s `ModelRegistry`) tracks five models: Parakeet Ultra and s1-mini (`onboarding`, installed in that order), Parakeet TDT v2 (`parakeet-tdt-v2-coreml`, 464 MB, the optional English fallback from `add-speech-service` D10) and Parakeet CTC 110M (`parakeet-ctc-110m-coreml`, 103 MB, word boosting from `add-personalization` D6, in `ModelRegistry.personalization`, downloaded from Settings › Dictionary or Models), and Qwen3-Embedding 0.6B (`qwen3-embedding-0.6b-4bit-dwq`, 347 MB, search by meaning from `add-context-retrieval` D8, in `ModelRegistry.retrieval`, downloaded from Settings › Models). The last three are in `ModelRegistry.all` but not in `onboarding`. `ModelRegistry.meetings` adds Silero VAD (`silero-vad-coreml`, 1.1 MB), LocalVQE (`localvqe-coreml`, 19.6 MB) and the speaker separation model (`speaker-diarization-coreml`, 21.6 MB, add-meeting-speakers, downloaded only by its Download button in Settings › Meetings, Set Up Meetings (and the first-use window before the first meeting) or the Speakers sheet, never by onboarding) for meeting capture (add-meeting-capture D17), in neither `all` nor `onboarding`, so the onboarding ledger, `DownloadChoice` and the Models pane never list them. The app creates `ResourceCoordinator` with `ModelRegistry.all + ModelRegistry.meetings`, so it tracks, verifies at launch and installs all six; the meeting models are downloaded from Settings › Meetings and the first-use window, and Remove All Models removes both lists. The app also registers `ModelRegistry.languageModels` (the three Qwen tier defaults) plus the bundled catalog's entries at launch with `register(_:)`. `HaloSpeech.xpc` loads the installed Parakeet models itself, after re-verifying them with `ModelVerifier`; it never imports this package.

## Manifest

- `Package.swift`: swift-tools 6.2, platform macOS 26.0, product `HaloModels`, targets `HaloModels` and `HaloModelsTests`. Warnings are errors in both targets.
- Dependencies: `HaloCore` (local path) and `swift-huggingface` pinned `exact: "1.0.1"` (URL `https://github.com/huggingface/swift-huggingface.git`, product `HuggingFace`, no traits, so Xet and SwiftNIO stay out). Both targets use the `HuggingFace` product; the test target also depends on `HaloModels` and `HaloCore`.
- Resolved pins are committed in `Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`. `Packages/*/Package.resolved` is gitignored, so `swift test --package-path Packages/HaloModels` resolves the transitive dependencies (`eventsource`, `swift-crypto`, `swift-asn1`) on its own within their upstream ranges; it is a fast loop only. `make test` builds from the committed pins and is the run that counts.

## Public types

| Type | File | Role |
|---|---|---|
| `ModelFileSource` | `Sources/HaloModels/ModelFileSource.swift` | protocol: `download(repo:revision:path:to:progress:)` and `discardPartialData(repo:)`; the seam that keeps `make test` offline (D5) |
| `HubModelFileSource` | `Sources/HaloModels/HubModelFileSource.swift` | the real source: one `HubClient` with host `https://huggingface.co`, `bearerToken: nil` and a `HubCache` at `<root>/.hub`; resumes `.incomplete` blobs with HTTP `Range`; `discardPartialData` removes `.hub/models--<org>--<name>` and its `.locks` folder |
| `ModelStore` | `Sources/HaloModels/ModelStore.swift` | writes a `VerifiedStamp` after every full verification and `checkStamp(_:)` reads it (only `stat` runs; add-llm-service D11); `install(_:onProgress:)` (D7 steps 1 to 7: disk check, staging, per-file SHA-256, unlisted staged files removed, one rename; a corrupt install that could not be moved to staging fails with `fileSystem` before any request) and `verifyInstalled(_:)`, both `@concurrent` so hashing never runs on the caller's actor; calls for one spec must not overlap (both may move its directories), which `ResourceCoordinator` guarantees; `ModelStore.live()` uses `ModelStoreLocation.defaultRoot()` |
| `InstalledState` | `Sources/HaloModels/ModelStore.swift` | `.notInstalled`, `.verified(URL)`, `.corrupt(ModelIntegrityError)`; a corrupt install is moved back to staging so the next install fetches only the bad files |
| `ModelStoreFailure` | `Sources/HaloModels/ModelStoreFailure.swift` | `integrity`, `insufficientSpace(requiredBytes:availableBytes:)`, `download(description:)`, `fileSystem(description:)`; `install` throws only this or `CancellationError` |
| `ModelReadiness` | `Sources/HaloModels/ResourceCoordinator.swift` | `.missing`, `.queued(position:)`, `.downloading(completedBytes:totalBytes:)`, `.paused(completedBytes:totalBytes:)`, `.verifying`, `.ready(URL)`, `.failed(ModelStoreFailure)` |
| `DownloadMeter` | `Sources/HaloModels/DownloadMeter.swift` | pure: `record(completedBytes:at:)` keeps (instant, bytes) samples; `bytesPerSecond` over the last 3 s and `secondsLeft(totalBytes:)`, both nil until the samples span 1 s, so the first figures are not noise; a count that goes backwards starts over (add-permissions-onboarding D8). The onboarding ledger feeds it from `ResourceCoordinator` readiness |
| `ModelReview` | `Sources/HaloModels/ModelReview.swift` | add-model-browser D4: `inspect(repository:)` reads a repository's file list at its current commit, then its small settings files at that commit, and returns an `AddedModel` whose every file has a SHA-256, or throws `ModelReviewRefusal`. One `ModelEgressPolicy` permit covers all of it. It never asks for a weight file or for anything Halo does not keep, and with a weight index it keeps only the weights the index names |
| `HubSearch`, `HubSearchError` | `Sources/HaloModels/HubSearch.swift` | `start(.search(words))`, `start(.popular)` and `more(_:)` over `/api/models?filter=mlx`: names and monthly downloads, 30 a page, 10 pages, 256 KB a reply. Creating one sends nothing; the cursor is checked against the query and dies with its permit |
| `HubMetadataHTTP`, `HubHost` (internal) | `Sources/HaloModels/HubMetadataHTTP.swift` | the transport of both: ephemeral session, no cookies, credentials or cache, `Accept-Language: en`, a byte limit, no automatic redirect. `HubHost.sameHostRedirect` is the only way one is followed, and only a settings file does it, once |
| `ResourceCoordinator` | `Sources/HaloModels/ResourceCoordinator.swift` | `@MainActor @Observable`; `readiness` per `ModelSpec.ID` (default `ModelRegistry.all`, the four models; the app passes `ModelRegistry.all + ModelRegistry.meetings`; all `.missing` at start), `refresh()`, `install(_:)` (returns the install's `Task`), `cancel(_:)`, `verify(_:)`, `remove(_:)`, `redownload(_:)`, `stagedByteCount(_:)` (D9, add-app-settings); `register(_:)`, `enqueue(_:)`, `pause(_:)`, `resume(_:)` (the queue), `requestDownload(_:)` (a row's Download button: re-download when ready or failed, `resume` when queued or paused, otherwise `install`); `keyDown(session:)`, `settled(session:at:)`, `isGuardHeld`, `guardChanges()` (the dictation guard) (add-llm-service D9, D12); `installCompletions` (add-model-self-test D6) |

## Store layout (design.md D3)

```
<root> = ModelStoreLocation.defaultRoot()   (HaloCore; interim ~/Library/Application Support/io.github.camkeith.halo/Models)
  <org>/<name>@<revision>/...               installed: complete, verified, never modified in place
  .staging/<org>/<name>@<revision>/...      in progress: files land and are verified here, then one rename
  .hub/                                     swift-huggingface cache: .incomplete blobs for resume, removed after install
```

After an install, empty `.staging/` and `.hub/` folders are removed with `rmdir`, so a finished store holds only install directories. Before the rename, staged files the manifest does not list are removed.

The root is created by the first install (never at launch) and marked `isExcludedFromBackup`. Before any request, `install` needs the bytes not yet verified in staging plus 1 GiB of `volumeAvailableCapacityForImportantUsage`.

`make release-fixtures SUITE=models` exercises the Distribution relocation worker with explicit test roots and a pinned fixture manifest. Each private `.relocation-<UUID>` wrapper holds a lease and a claim bound to the model and directories before it writes payload bytes. Retry validates the claim and incomplete inventory before retiring an abandoned stage. Busy stages, old unclaimed stages and stages with foreign entries stay in place. The worker publishes the payload without replacing a completed install. A retry after publication verifies the destination again before refreshing its stamp.

The fixtures also check canonical root separation, including case and Unicode aliases on volumes where those spellings resolve to the same directory. A refused destination keeps any existing stamp untouched. The live startup owner must gate use of preexisting destination stamps on successful admission.

## Rules

- Only `Halo.app` links `HaloModels` (`project.yml`); the services do not, and `HaloAppTests` imports it without linking it (`link: false`).
- No token, explicit host: `HF_TOKEN`, `HF_ENDPOINT` and token files are never read. The default session is `URLSessionConfiguration.ephemeral` with `urlCache = nil`, so nothing lands in `URLCache.shared`.
- Never write inside an install directory. A new revision is a new directory; repair goes through staging.
- A repository someone named is a stranger's: decode a reply strictly and with a bound, check a path, a size and a count before using it (`AddedModel.isWellFormed`), and never log a search word, a `model_type`, or a name before the model is on the list. From then on its id is in the log lines of its download and checks, as any model's is (add-model-browser D11). Its fixtures are live replies, listed with their date in `Tests/HaloModelsTests/Fixtures/hub/README.md`; tests never use the network.
- Every new model is a `ModelRegistry` entry in `HaloCore`, with repo, commit, sizes and SHA-256 copied from its change's design.md.
- Lint guard 6 (`hubConfinement`, `Scripts/lint-guards.sh`, run by `make lint`): no other `Package.swift` names `swift-huggingface`; no Swift file outside `Packages/HaloModels` imports a `HuggingFace*` module; no Swift file under `Services/` imports `HaloModels`.
- `make test` hosts its tests in `Halo.app`; when the app is a test host it creates no coordinator, so tests never touch the real store (D3, D11). Every test here passes its own temporary root.

## ResourceCoordinator and readiness (design.md D9)

- States: `.missing` (nothing installed, or an install was cancelled), `.downloading(completedBytes:totalBytes:)` (progress sampled every 250 ms; already verified staged files count as completed), `.verifying` (only during `refresh()`; an install verifies files as they land), `.ready(installDirectory)`, `.failed(ModelStoreFailure)`.
- `refresh()` starts `ModelStore.verifyInstalled` for every model without an install in flight at once, so each reads `.verifying` from the start: never a network request, nothing created when nothing is installed, and an interrupted install in staging reports `.missing` with staging untouched. A corrupt install becomes `.failed(.integrity(...))` and is moved back to staging.
- `install(_:)` is called by the app only: onboarding's Get Started and the ledger's Download Models and Try Again (add-permissions-onboarding D8), the Diagnostics model rows' Download and Try Again (D11), the Debug launch arguments (D11), and the Models pane later. `-HaloInstallOnboardingModels YES` installs `ModelRegistry.onboarding` one at a time; `-HaloInstallModel <id>` installs one `ModelRegistry.all` or `ModelRegistry.meetings` id, for example `-HaloInstallModel parakeet-tdt-v2-coreml` or `silero-vad-coreml` (add-speech-service D11; an unknown id logs an error and installs nothing). After either, the app sends the speech service `prepare` so it loads what was installed. Release builds have neither argument. It returns nil when the model is `.ready`, returns the running task when one is in flight, and otherwise starts one `Task` per id and returns it; the task ends `.ready`, `.failed` or, on `cancel(_:)`, `.missing` with the received bytes kept. `install` right after `cancel` starts a new install that waits for the cancelled one to stop, and the cancelled one then writes no state. A progress update from an install that ended or was replaced is dropped.
- At most one store operation runs per model (D9): an `install` waits for a running `refresh` verification of that model, two `refresh` calls share one verification, and `refresh` skips a model with an install. `ModelStore.verifyInstalled` and `install` may both move a corrupt install to staging, so overlapping them could delete good staged files.
- Each transition logs once on `HaloLog.models` at `.notice` with the id and state name, every interpolation `privacy: .public`. A failure adds its reason: the case and repo-relative path, the byte counts, or for `download` and `fileSystem` the error description with the home folder written as `~`. Progress is never logged.
- `installCompletions: [ModelSpec.ID: Int]` (add-model-self-test D6) counts installs in this process: only `install(_:)`'s task increments it, when its outcome is `.ready` (a download, a repair after an integrity failure, or `redownload(_:)`). `refresh()` and `verify(_:)` pass through `.verifying` to `.ready` without touching it, and a failed or cancelled install leaves it unchanged. The app's model self-test observes it (and reads the guard as its quiet gate) to check a newly installed model; whether a model runs stays an app-side fact, so this package keeps no speech dependency.
- `refresh()` and `register(_:)` read a model whose stamp still matches as `.ready` without hashing; a missing or mismatched stamp falls back to the full hash. Queued and paused entries are skipped by `refresh()` (add-llm-service D11).

## Download queue (add-llm-service D12)

- `enqueue(id)` checks the remaining bytes against the volume's free space first and returns `.insufficientSpace` instead of queueing; otherwise the model reads `.queued(position:)` (the downloads ahead, the running one included) and the head starts. One download runs at a time, and the queue also waits for a direct `install(_:)` (onboarding, Diagnostics) to end.
- `pause(id)` cancels the running install and reads `.paused(completedBytes:totalBytes:)` from the staged bytes; `resume(id)` queues it again; `cancel(id)` removes it from the queue and keeps the staged bytes. Settings' Download buttons (Models rows, Dictionary's word boosting) call `requestDownload(id)`, so a queued or paused model never starts a second transfer beside the running one.
- The queue (ids and paused flags) persists in the injected `UserDefaults` under `models.downloadQueue`. After a relaunch every entry reads `.paused`; nothing resumes until Resume.
- A full disk during a download (`ENOSPC` or Cocoa's out-of-space write error) fails as `.insufficientSpace`.

## Dictation guard (add-llm-service D9)

- The coordinator owns the one app-wide `DictationGuard` (synthesis D9). `AppDelegate` feeds it from `DictationController.signals()` (this package does not import `HaloPlatform`): `keyDown(session:)` holds, `settled(session:at:holdOver:)` releases 1 s after settled through a main-actor timer, or at once for a voice command (add-voice-commands D3).
- `isGuardHeld` and `guardChanges()` (changes only, no initial value) are what background work reads; the app's `LanguageModelCoordinator` forwards them to `HaloLLM.xpc` and owns no guard of its own.
- Every install and launch verification passes `shouldPause` to `ModelVerifier`, so hashing waits while you dictate.

## Tests (`Tests/HaloModelsTests/`)

| Suite | Network | Covers |
|---|---|---|
| `DownloadMeterTests` | no | synthetic samples: a steady rate and its time left, no figure before 1 s, a stall drops the rate, a count that goes backwards starts over |
| `ModelStoreTests` | no (`FakeModelFileSource`) | fresh install at the pinned revision (no `.staging` or `.hub` left), no second request, staged files reused, failure on file 3 and retry, wrong bytes and a retry that requests the file again, insufficient space, cancellation, backup exclusion, `verifyInstalled` (verified, not installed, flipped byte repaired by one request with unlisted files dropped, symbolic link), a corrupt install that cannot move fails before any request |
| `ResourceCoordinatorQueueTests` | no (`FakeModelFileSource`) | queue order and positions, one download at a time, pause and resume from kept bytes, a Download request on a queued or paused model, cancel, the disk check, a full disk, a relaunch that restores the queue paused |
| `ResourceCoordinatorGuardTests` | no | the guard holds from keyDown until 1 s after settled, overlapping sessions, `guardChanges()`, and a 12 MiB verification that waits while the guard is held |
| `ResourceCoordinatorTests` | no (`FakeModelFileSource`) | initial `.missing`, downloading then ready, one set of requests for two `install` calls, failure, cancel then resume, `refresh` (ready, missing, flipped byte, interrupted install) with zero requests, `refresh` during an install, `install` right after `cancel`, `install` during a `refresh` and two overlapping `refresh` calls on a corrupt install (32 MiB first file, so the checks overlap) each requesting only the bad file, and `installCompletions` (one count per completed install; none for `refresh`, `verify`, a failed or a cancelled install) |
| `HubResumeTests` | no (`URLProtocol` stub) | `HubModelFileSource` resumes with `Range: bytes=262144-`; every request, `HEAD` included, goes to `https://huggingface.co` at the revision with no `Authorization`, even with `HF_TOKEN` and `HF_ENDPOINT` set (the scheme's test action in `project.yml` sets both for `make test`; the test never calls `setenv`) |
| `HubNetworkTests` | opt-in | real install of `superwhisper/s1-mini-GGUF` `NOTICE` (507 bytes) into a temporary root |
| `RegistryPinTests` | opt-in | every `ModelRegistry.all`, `ModelRegistry.meetings` and `ModelRegistry.languageModels` file (Ultra, s1-mini, v2, CTC 110M and the three language models, 77 files, plus the 9 Silero VAD and LocalVQE files and the 21 speaker separation files) against the Hub: commit, size, linked SHA-256, or a re-hash of the small non-LFS files (about 4.3 MB) |

The opt-in suites run only with `HALO_NETWORK_TESTS=1`, never in `make test` or CI:

```sh
HALO_NETWORK_TESTS=1 swift test --package-path Packages/HaloModels --filter 'HubNetworkTests|RegistryPinTests'
```

They write only to temporary directories and never use `~/.cache/huggingface`.

## Build and test

| Command | Use |
|---|---|
| `swift test --package-path Packages/HaloModels` | allowed fast loop; this package links no MLX or FluidAudio |
| `make test` | the full suite through `xcodebuild`, including `HaloModelsTests` |
| `make lint` | swift-format lint and the source guards |
| `make resolve` | updates the pins after a manifest change |
