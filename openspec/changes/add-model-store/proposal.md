# Proposal: add-model-store

## Why

Every model Halo runs is downloaded on first run and never bundled (synthesis D23), pinned by revision and SHA-256 (D8, D11), and stored as `Models/<repo>@<revision>/` (synthesis section 2.7, conflict row "Model storage"). Nothing in the repository can fetch, verify or locate a model today, so the next changes cannot start: `add-speech-service` (synthesis section 10, change 5) needs Parakeet Ultra on disk, `add-dictation-cleanup` (change 11) needs s1-mini, and `add-permissions-onboarding` (change 6) needs a download API and a readiness signal to drive its first-run step. This change is row 4 of the synthesis change list: "model registry, `Models/<repo>@<revision>/`, resumable downloads (`swift-huggingface`), SHA-256 at download and load, readiness state in `ResourceCoordinator`, onboarding download of Ultra and s1-mini". It depends only on `add-app-scaffold` (merged) and has no owner gate.

## What Changes

- **Model registry (pure, in `HaloCore`):** a compiled-in list of pinned models. Each entry names a Hugging Face repo, a full 40-character commit, every file Halo needs from it with its byte size and SHA-256, and its license and attribution text. Two entries ship: Parakeet Ultra Core ML (`FluidInference/parakeet-ultra-coreml` at `95eaa59a39d4394f047a4dc5cce480388a60d1b6`, 18 files, 632,162,964 bytes, CC-BY-4.0) and s1-mini Q4_K_M (`superwhisper/s1-mini-GGUF` at `34add00a48a2e5d24e5a4ee5405a99620a3a240c`, 3 files, 484,232,348 bytes, Apache-2.0 with the "S1-mini" by "Superwhisper" naming term). Both are the onboarding set.
- **Store location and layout (in `HaloCore`):** one function returns the store root. Until `add-local-store` provides the app group container (it needs a Team ID that does not exist yet), the root is the interim per-user folder `~/Library/Application Support/io.github.camkeith.halo/Models`, excluded from Time Machine. Installed models live at `<root>/<org>/<name>@<revision>/`; in-progress downloads live under `<root>/.staging/` and `<root>/.hub/`. An installed model directory is never modified in place.
- **SHA-256 verifier (in `HaloCore`, CryptoKit):** checks that every manifest file exists as a regular file with the right size and digest. Any process can call it before loading; the app calls it at download and at launch.
- **New package `HaloModels`** (linked only by `Halo.app`): downloads the listed files at the pinned commit through `swift-huggingface` 1.0.1 (resumable `.incomplete` blobs with HTTP range requests), verifies each file as it lands, refuses to start when the volume lacks the space, and moves a fully verified model into place with one atomic rename. It also holds `ResourceCoordinator` (its permanent home; later changes add memory budgets there), the app's readiness state per model (`missing`, `downloading` with byte counts, `verifying`, `ready` with the verified directory, `failed` with a reason), with `refresh()`, `install(_:)` and `cancel(_:)`.
- **App wiring:** `Halo.app` creates the coordinator at launch and runs `refresh()` (local verification only, no network). Debug builds accept one launch argument, `-HaloInstallOnboardingModels YES`, that installs the onboarding set; it is the only trigger in this change. The onboarding screen belongs to `add-permissions-onboarding`.
- **Guards and tests:** lint guard 6 (`hubConfinement`) keeps the Hub client inside `HaloModels` and keeps services from importing `HaloModels`. `make test` stays offline: file-source fakes plus a `URLProtocol` stub that proves a broken transfer resumes with a `Range` request. One opt-in test (`HALO_NETWORK_TESTS=1`, never in CI) downloads the 507-byte `NOTICE` file from `superwhisper/s1-mini-GGUF`, and an opt-in pin check compares the registry with the Hub without downloading weights.
- **Docs:** README.md, CLAUDE.md, a new `Packages/HaloModels/CLAUDE.md`, and updates to `Packages/HaloCore/CLAUDE.md` and `Packages/HaloML/CLAUDE.md`.

## Capabilities

### New Capabilities

- `model-store`: how Halo knows which model files it needs, where it keeps them, how it downloads and resumes them, how it proves their integrity at download and before use, and how the app reports each model's readiness.

### Modified Capabilities

None in `openspec/specs/` (empty until `add-app-scaffold` is archived). This change adds requirements to the `build-system` capability introduced by `add-app-scaffold` (lint guard for the Hub client, opt-in network tests) as ADDED requirements.

## Out of scope (deferred, with the change that owns each)

- Loading models: Ultra in `HaloSpeech.xpc` (`add-speech-service`), s1-mini on the llama.cpp CPU build (`add-dictation-cleanup`), LLMs (`add-llm-service`). How a service receives the verified directory (over XPC or by computing it from the shared location function) is decided there.
- Parakeet v2 fallback, Silero VAD, the CTC keyword spotter, the diarizer, LocalVQE, tier LLMs and EmbeddingGemma 2: each change that uses a model adds its registry entry.
- Onboarding UI, progress UI, the Models settings pane, storage management and deletion (`add-permissions-onboarding`, `add-model-browser`).
- Hugging Face search, arbitrary user repos, gated models, tokens and OAuth, the per-role qualification gate, capability records (`add-model-browser`).
- Reusing `~/.cache/huggingface` (an opt-in, weaker path per gap-local-data-protection section 9.1; `add-model-browser` if ever).
- The app group container and migration of the interim root (`add-local-store`); the Offline switch (privacy settings, later change); About-window attribution display (`add-release-pipeline` third-party notices; the registry carries the text now).
- Xet transport (`swift-huggingface` `Xet` trait), background `URLSession` downloads, automatic resume on relaunch without a new request.

## Dependencies

- `add-app-scaffold` (merged): app target, `HaloCore`, `project.yml`, Makefile, lint guards, CI.
- No owner gate. No Team ID needed (interim root).

## Impact

- New: `Packages/HaloModels/` (manifest, sources, tests, CLAUDE.md); `Packages/HaloCore/Sources/HaloCore/Models/` (registry, location, verifier) and tests; `HaloLog.models`.
- Modified: `project.yml` (package, app dependency, scheme test target), `Halo.xcodeproj/.../Package.resolved` (swift-huggingface 1.0.1 and its resolved dependencies), `Scripts/lint-guards.sh` (guard 6), `App/AppDelegate.swift`, README.md, CLAUDE.md, `Packages/HaloCore/CLAUDE.md`, `Packages/HaloML/CLAUDE.md`.
- New third-party code in the app process: `swift-huggingface` 1.0.1 (Apache-2.0) and what it resolves to (`EventSource` MIT, `swift-crypto` and `swift-asn1` Apache-2.0 in a SwiftPM probe; design.md section "Dependency pins").
- Network: only when a download is requested, only to `huggingface.co` and the CDN hosts it redirects to, never with a token.
- Disk: about 1.12 GB for the onboarding set in the interim root (outside the repository and outside `~/.cache/huggingface`).
