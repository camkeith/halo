# Design: add-model-store

## Context

Sources, cited by section. "Synthesis" is `docs/research/00-synthesis.md`; report names drop the `docs/research/` prefix and `.md`.

| Decision input | Source |
|---|---|
| Change scope: registry, `Models/<repo>@<revision>/`, resumable downloads with `swift-huggingface`, SHA-256 at download and load, readiness in `ResourceCoordinator`, onboarding download of Ultra and s1-mini; depends on change 0 only; no gate | synthesis section 10, row 4 |
| Models are downloaded on first run, never bundled; pinned by revision and SHA-256 | synthesis D23, D8, D11; CLAUDE.md section 8 "Models" |
| The app process owns "cross-process memory budget, model download/verify, readiness state" through `ResourceCoordinator`; services load what the app prepared | gap-runtime-process-topology section 1 (decision table and diagram); synthesis D2 |
| Fixed model paths, never rewrite weight files in place, replace by writing a new directory and switching atomically; a new path, inode or re-download forces a Core ML recompile | gap-runtime-process-topology section 5.5 item 6 and section 5.3 |
| Layout `Models/<repo>@<revision>/`, excluded from backup, verified at download and load; final home is the app group container; shared HF cache only as an opt-in, weaker path | synthesis section 2.7 and section 3 row "Model storage"; gap-local-data-protection sections 7.1, 9.1, 9.3 item 4, section 10 row "05 vs 08 model storage" |
| Interim data root before a Team ID exists | synthesis section 2.7 last paragraph, section 11 |
| `swift-huggingface`: `.incomplete` blobs, `Range` resume, Python-compatible `HubCache` with a fixed directory, no background sessions; completion checks size and ETag only, no SHA-256 | 05-local-llm-hf section 6.2, section 6.4, verification table row 8 and "Missed" item 7 |
| Tokens only with explicit consent; Halo's defaults are not gated | 05-local-llm-hf section 6.5 |
| Network is explicit; no telemetry | synthesis section 8 item 2; CLAUDE.md section 8 "Privacy" |
| Qualification gate runs after download, per role (not in this change) | gap-hf-model-swap-qualification section 4, section 8 item 1; synthesis D11 |
| s1-mini runs in `HaloSpeech.xpc`; on-disk sizes of the speech models | gap-whole-stack-budget-min-hardware TL;DR item 9, section 2.2 |
| Disk pressure on the dev Mac; low free space purges Core ML caches | synthesis R22, R4; gap-runtime-process-topology section 5.5 item 7 |
| Pins proven earlier on this toolchain include `swift-huggingface` 0.13.0; re-check every pin before a change starts | `openspec/changes/add-app-scaffold/design.md` context table; CLAUDE.md section 7 |

What exists today (read for this plan): `Packages/HaloCore` (swift-tools 6.2, no package dependencies, `HaloLog`, the XPC contract and ping), `Packages/HaloML` (MLX and FluidAudio link stubs, linked only by the services), `Packages/HaloUI`, the AppKit app (`App/AppDelegate.swift` starts the window, status item and a launch ping), `project.yml` (XcodeGen; local packages only), `Scripts/lint-guards.sh` (guards 1 to 5; guard 5 forbids remote packages in `project.yml`), `Scripts/docs-check.sh` (every package needs a CLAUDE.md and must be named in CLAUDE.md), and CI that runs `make docs-check`, `lint`, `test-core`, `build`, `smoke`, `test` on GitHub-hosted `macos-26`.

## Goals / Non-Goals

**Goals**
- A pinned, compiled-in registry with per-file size and SHA-256 for Parakeet Ultra (Core ML) and s1-mini Q4_K_M.
- One function that names the store root, so `add-local-store` can move it to the group container.
- Resumable downloads of exactly the listed files at the pinned commit, verified per file, installed with one atomic rename.
- Verification before use, available to every process.
- Readiness state per model in the app's `ResourceCoordinator`, observable by the coming onboarding UI.
- `make test` stays offline and needs no large download; real network only behind an opt-in variable.

**Non-Goals** (see proposal "Out of scope" for the owning change): loading any model, onboarding or settings UI, HF search and arbitrary repos, tokens, the qualification gate, the group container, Offline switch, About attribution UI, storage management, Xet transport, background sessions.

## Decisions

### D1. The app downloads and verifies; services will load from verified directories

`Halo.app` owns the registry, the downloads and the readiness state (gap-runtime-process-topology section 1: "model download/verify, readiness state: `Halo.app` (`ResourceCoordinator`)"). `HaloSpeech.xpc` and `HaloLLM.xpc` never talk to the network for models; they will receive or compute a verified directory and may re-verify it with the shared `HaloCore` verifier before loading (D6). This keeps one network identity, one place that writes model files, and the services' sandbox-free but network-free role intact. Enforced by lint guard 6 (D10).

Alternative rejected: let each service download its own models (FluidAudio's `AsrModels.downloadAndLoad`, mlx-swift-lm's `#hubDownloader`). That spreads network access to three processes, uses library-chosen cache paths (`~/.cache/huggingface` or the library's own folder), and cannot give the onboarding step one readiness signal.

### D2. Package layout: pure types in `HaloCore`, the Hub client in a new `HaloModels`

| Where | What | Why |
|---|---|---|
| `Packages/HaloCore/Sources/HaloCore/Models/ModelSpec.swift` | `ModelFile` (repo-relative `path`, `size: Int64`, `sha256: String`), `ModelSpec` (`id`, `repo` as `"org/name"`, `revision` 40 lowercase hex, `files`, `license`, `attribution`, computed `totalBytes`) | Every process needs the same manifest to verify before load; `HaloCore` is the one package all three processes link |
| `.../Models/ModelRegistry.swift` | `ModelRegistry.parakeetUltra`, `ModelRegistry.s1MiniQ4KM`, `ModelRegistry.onboarding` (both, in that order), `ModelRegistry.all` | One source of truth for pins (D4) |
| `.../Models/ModelStoreLocation.swift` | `defaultRoot()`, `installDirectory(for:root:)`, `stagingDirectory(for:root:)`, `hubCacheDirectory(root:)` | The single function `add-local-store` changes (D3) |
| `.../Models/ModelVerifier.swift` | `ModelVerifier.verifyFile(_:at:)` and `ModelVerifier.verify(_:in:)`, throwing `ModelIntegrityError` (`missingFile`, `notRegularFile`, `unreadable`, `sizeMismatch`, `checksumMismatch`, each with the repo-relative path) | Load-time verification from any process (D6) |
| `HaloLog.models` (category `models`) in `HaloLog.swift` | readiness transitions and install outcomes | One predicate for the app and, later, the services |
| new `Packages/HaloModels` (product `HaloModels`) | `ModelFileSource` protocol and `HubModelFileSource` (swift-huggingface), `ModelStore` (install pipeline, D5 to D8), `ResourceCoordinator` (D9), `ModelStoreFailure` | Model store and resource coordination for the app; the only package that imports `HuggingFace`; linked only by `Halo.app` |
| `App/AppDelegate.swift` | create the coordinator, `refresh()` at launch, Debug launch argument (D11) | App wiring only |

`HaloCore` gains an `import CryptoKit` (an Apple framework, not a package dependency; lint guards 1 and 2 still hold). `HaloModels` depends on `HaloCore` (local path) and `swift-huggingface` (exact 1.0.1). Guard 5 stays satisfied because the remote package is declared in a package manifest, not in `project.yml`. Swift Testing suites live in `Packages/HaloCore/Tests/HaloCoreTests/` and `Packages/HaloModels/Tests/HaloModelsTests/`; the latter is added to the `Halo` scheme's test targets so `make test` runs it. `HaloModels` has no MLX or FluidAudio, so `swift test --package-path Packages/HaloModels` is allowed for fast loops (CLAUDE.md section 5 is updated to say so); `make test` remains the gate.

Decision (2026-12-02): `HaloModels` is the permanent home of `ResourceCoordinator`. Its purpose is "model store and resource coordination", not only "Hub client". `add-speech-service` and `add-llm-service` add memory budgets, XPC footprint polling and the shedding ladder (gap-runtime-process-topology sections 1 and 4.4) to this class in this package, talking to the services through `HaloCore`'s `ServiceClient`; they do not move the class, so `add-permissions-onboarding`'s `import HaloModels` stays valid.

Alternatives rejected: putting `ResourceCoordinator` in the app target (its tests would need the hosted `HaloAppTests` bundle and `link: false` plumbing for a second package); putting the downloader in `HaloML` (linked only by the services, against D1); adding `swift-huggingface` to `project.yml` (guard 5 forbids remote packages there, and the guard is the point).

### D3. Store root and layout

```
<root> = ModelStoreLocation.defaultRoot()
       = ~/Library/Application Support/io.github.camkeith.halo/Models     (interim; isExcludedFromBackup = true)
  <org>/<name>@<revision>/<repo-relative files>      installed: complete, verified, never modified in place
  .staging/<org>/<name>@<revision>/<files>           in progress: files land here, one by one, and are verified
  .hub/                                              swift-huggingface HubCache: .incomplete blobs for resume
```

- `defaultRoot()` is the only place the root is spelled. It uses `FileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)` and the constant `io.github.camkeith.halo` (the same constant as `HaloLog.subsystem`, not `Bundle.main.bundleIdentifier`), so the app, both services and Debug and Release builds resolve the same folder. Models are public, verified files, so sharing them between Debug and Release saves 1.1 GB and causes no harm. `add-local-store` replaces the body of this one function with the group container path and migrates (synthesis section 2.7; gap-local-data-protection section 9.1 settles the final home as `Models/` in the container).
- The directory name is `<org>/<name>@<revision>`: synthesis section 2.7 writes `<repo>@<revision>` and a repo id is `org/name`, so the org becomes a folder. HF repo names cannot contain `@` or `/` beyond the one separator, so the name is unambiguous.
- The root is marked `isExcludedFromBackup` when the store creates it (gap-local-data-protection section 7.1 policy: models are re-downloadable). Not Spotlight-excluded and not encrypted: model files are public (gap-local-data-protection section 1, asset A10).
- Never inside the repository, never `~/.cache/huggingface`, never `Caches` (purgeable; 05-local-llm-hf section 6.4). Tests always pass an explicit temporary root. `HaloAppTests` is hosted by `Halo.app` (`TEST_HOST`), so `make test` runs `applicationDidFinishLaunching`; when the process is a test host (`ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil`) the app creates no `ResourceCoordinator` and never touches the real root (D11).
- Startup must not create the root or touch the network; the root is created by the first install.

### D4. Registry: what ships, pinned today

All values below were read from the Hub API on 2026-12-02 (`/api/models/<repo>?blobs=true` and `/api/models/<repo>/tree/<revision>?recursive=true`). For LFS files the SHA-256 is the LFS `oid` (and the `X-Linked-Etag` the resolve endpoint returns); for small non-LFS files it was computed from a download of that file at the pinned commit.

**Parakeet Ultra, Core ML** (`id: "parakeet-ultra-coreml"`): repo `FluidInference/parakeet-ultra-coreml`, revision `95eaa59a39d4394f047a4dc5cce480388a60d1b6` (HEAD of `main`, 2026-09-24; the revision `gap-long-hands-free-dictation-pipeline` measured as `95eaa59a`), not gated, license CC-BY-4.0, attribution "Parakeet Ultra by Moondream (moondream/parakeet-ultra, a post-training of NVIDIA parakeet-tdt-0.6b-v3), Core ML conversion by FluidInference. CC BY 4.0." The file set is what FluidAudio 0.18.5 `AsrModels.loadLocal(from:version: .ultra)` reads (`ModelNames.ASR.requiredModelsV3()`: `Preprocessor`, `Encoder`, `Decoder`, `JointDecisionv3` `.mlmodelc`, plus `parakeet_vocab.json`). `README.md`, `.gitattributes`, `config.json` and the duplicate `parakeet_v3_vocab.json` are not downloaded. 18 files, 632,162,964 bytes:

| Path | Bytes | SHA-256 |
|---|---:|---|
| `Decoder.mlmodelc/analytics/coremldata.bin` | 243 | `fe92b6cfaa012abd5248c0bc877832f19807015abffc60d87b8ccc8ccb48b3b5` |
| `Decoder.mlmodelc/coremldata.bin` | 560 | `3b06e66768f0df7e21795f50e2b29300e33eeb1a2579dc42c695279c2d308497` |
| `Decoder.mlmodelc/model.mil` | 13110 | `956f600207f88396017ca5c96cfa3acd5bfee60835a5b44b762e033a8fb28955` |
| `Decoder.mlmodelc/weights/weight.bin` | 23604992 | `02a0d219f281b9665bc10c8768649403b2eebbbf4b44c627041d948e0de11bb4` |
| `Encoder.mlmodelc/analytics/coremldata.bin` | 243 | `d87101d824d6723cf95304da33755c3c60e762663b9ef2b0c4bd0aa166a09a0d` |
| `Encoder.mlmodelc/coremldata.bin` | 514 | `397a84a4062f563cbc5f56077c674f09a61d85be5090f61d2f1932afb92ac0fe` |
| `Encoder.mlmodelc/model.mil` | 1002653 | `f5d601568a4171d99a314c0fe3f6bc67715da2623732a3fb566e050ea83e5848` |
| `Encoder.mlmodelc/weights/weight.bin` | 594211328 | `315ba01f33cadbf601d43ac7f5c86208b7aa75fdaa34705c9869d5abe3521c9b` |
| `JointDecisionv3.mlmodelc/analytics/coremldata.bin` | 243 | `68d38ca646aebafa7a9329e2efda50f5767c49e89fdb5f77f212072bb66f97c4` |
| `JointDecisionv3.mlmodelc/coremldata.bin` | 592 | `5e3af5a4ce686f6c237cadbd9284e10d333bc0e1546633cd0e430e6194044bc4` |
| `JointDecisionv3.mlmodelc/model.mil` | 11777 | `791b3c3cf3eb2079c84623fc880f6bba008d1366e5f8b03e9a8ed8bd4d7194a0` |
| `JointDecisionv3.mlmodelc/weights/weight.bin` | 12642764 | `3f310b85b82341c53ec383025ab094a4e462ee1c592e1ad7c6bfe39cff66ca25` |
| `Preprocessor.mlmodelc/analytics/coremldata.bin` | 243 | `c9beeb989c8d66f8be11df59bc6df277ec76cee404f6865b46243835ef562f6d` |
| `Preprocessor.mlmodelc/coremldata.bin` | 486 | `dbde3f2300842c1fd51ef3ff948a0bcffe65ffd2dca10707f2509f32c1d65b1d` |
| `Preprocessor.mlmodelc/metadata.json` | 2841 | `2a98699e22d279dd37fa1d238aeb1c6db1df0d6fad687775324157689d8f3acf` |
| `Preprocessor.mlmodelc/model.mil` | 28181 | `4b8518a956450fec57f06c2a21bdffc26973f7f1fa6842fb38fe917f896b6b93` |
| `Preprocessor.mlmodelc/weights/weight.bin` | 491072 | `129b76e3aeafa8afa3ea76d995b964b145fe83700d579f6ff42c4c38fa0968ea` |
| `parakeet_vocab.json` | 151122 | `7ec60e05f1b24480736ec0eed40900f4626bce1fa9a60fd700ec7e2a59198735` |

**s1-mini Q4_K_M, GGUF** (`id: "s1-mini-q4km"`): repo `superwhisper/s1-mini-GGUF`, revision `34add00a48a2e5d24e5a4ee5405a99620a3a240c` (HEAD of `main`, 2026-08-28; the GGUF commit synthesis D8 names; the base-model commit `88f6b158...` in D8 is the safetensors repo and is not downloaded), not gated, license "Apache-2.0 with an additional naming term" (`cardData.license` is `other`; the `LICENSE` file is Apache-2.0 plus the ADDITIONAL TERM), attribution "S1-mini by Superwhisper, a derivative of Qwen3-0.6B (Alibaba Cloud, Apache-2.0)". `LICENSE` and `NOTICE` are downloaded with the weights so the naming term travels with the file (synthesis R13). 3 files, 484,232,348 bytes:

| Path | Bytes | SHA-256 |
|---|---:|---|
| `s1-mini-q4_k_m.gguf` | 484219808 | `3b41ebe2502cbd03e811d5d16b022f5ab551eda58d62597d152f89535003c634` |
| `LICENSE` | 12033 | `f715982df6ce767ae64864d74b95644e5d658aab54717dbceeb252eb3cbcb421` |
| `NOTICE` | 507 | `6eb1e98a0d0046dd1b71da19d3b64ebccc12622e7d62e5efcad10298b4d66292` |

The onboarding set totals 1,116,395,312 bytes (README's "about 1.7 GB for speech and cleanup models" also counts v2, VAD and other speech models that later changes add). A `RegistryTests` suite asserts structure offline (40-hex revisions, 64-hex digests, unique relative paths without `..` or a leading `/`, unique ids, the totals above). An opt-in `RegistryPinTests` (D12) re-checks every entry against the Hub.

### D5. Downloading with `swift-huggingface` 1.0.1

`HubModelFileSource` wraps one `HubClient`:

```swift
HubClient(session: session, host: URL(string: "https://huggingface.co")!, bearerToken: nil,
          cache: HubCache(cacheDirectory: ModelStoreLocation.hubCacheDirectory(root: root)))
```

- **Explicit host, no token.** The `host:` initializer ignores `HF_ENDPOINT`, and `bearerToken: nil` maps to `TokenProvider.none`, so Halo never reads `HF_TOKEN` or `~/.cache/huggingface/token` (05-local-llm-hf section 6.5: only with consent; both onboarding repos are public and not gated).
- **Per file, at the pinned commit:** `downloadFile(at: path, from: repoID, to: stagingFile, revision: spec.revision, progress: progress)`. Only registry paths are requested; no snapshot listing, no glob.
- **Resume:** the client streams into `<root>/.hub/models--<org>--<name>/blobs/<etag>.incomplete`; a later call for the same file sends `Range: bytes=<offset>-` (1.0.1, PR #98; source read at `Sources/HuggingFace/Hub/HubClient+Files.swift`, `downloadFile`). Resume needs the cache, which is why the cache is not `nil`. On completion the client moves the blob into `blobs/` and copies it to the staging destination; on APFS `FileManager.copyItem` clones, so this does not double disk use (measured: free space unchanged after copying a 1 GiB file on the dev Mac, 2026-12-02).
- **Why 1.0.1 and not the proven 0.13.0:** the resume behavior this change specifies landed in 1.0.1 ("Resume interrupted downloads from where they stopped", #98, 2026-11-18). 1.0.1 declares swift-tools 6.1, its CI runs Swift 6.2 on Xcode 26.3, and a throwaway SwiftPM probe on this Mac (Xcode 26.0.1, Swift 6.2.0, `treatAllWarnings(as: .error)`) compiled the exact call above and downloaded and hashed `superwhisper/s1-mini-GGUF@34add00a.../NOTICE` correctly. `swift-transformers` 1.4.0 (the planned pin for `add-llm-service`) accepts `swift-huggingface` `0.8.1..<2.0.0`, so 1.0.1 does not block that change. The 1.0.0 breaking changes (`HTTPClientError` struct, `Provider` and `Capability` structs, bucket renames) do not touch the file-download API used here.
- **Xet off:** the `Xet` trait is not enabled (default off), so `swift-xet`, `async-http-client` and SwiftNIO are not resolved (probe `Package.resolved`: `eventsource`, `swift-asn1`, `swift-crypto`, `swift-huggingface` only). Plain HTTPS resolve works for Xet-backed files: checked 2026-12-02, the Ultra encoder answers `302` to `us.aws.cdn.hf.co` with `X-Linked-Etag` equal to its SHA-256, and the CDN honors a `Range` request with `206`.
- **Session:** `HubModelFileSource` takes a `URLSession` so tests can install a `URLProtocol` stub; the client builds its per-download session from that configuration, so the stub sees every request. The default session is built from `URLSessionConfiguration.ephemeral` with `urlCache = nil` and `requestCachePolicy = .reloadIgnoringLocalCacheData`: the Hub's resolve responses carry no `Cache-Control`, so a `.default` session could keep heuristic copies of small model files and HEAD responses in `URLCache.shared` under `~/Library/Caches`, outside the store, and could serve a repair download from that cache. Resume does not depend on `URLCache` (it uses the `.incomplete` blob).
- **What the library does not do,** and Halo does: SHA-256 checks (D6), disk space checks (D8), the atomic install (D7), and cleaning `.hub` after an install.

`ModelFileSource` is the seam (`download(repo:revision:path:to:progress:)` and `discardPartialData(repo:)`); the fake in tests writes known bytes or fails on demand. It exists because `make test` must be offline, not for flexibility.

### D6. SHA-256 at download and before use

- **Verifier:** `ModelVerifier.verifyFile` checks, in order: the path exists (an `lstat` through `FileManager.attributesOfItem`: `ENOENT` or `ENOTDIR` is `missingFile`, any other error, for example `EACCES` on a parent folder, is `unreadable`); no folder of the file's repository-relative path is a symbolic link; it is a regular file and not a symbolic link (`URLResourceValues.isRegularFile`, `isSymbolicLink`); its size equals the manifest size (cheap rejection before hashing); its CryptoKit `SHA256` over 4 MiB `FileHandle` reads equals the manifest digest. Any I/O error after the existence check (reading resource values, opening or reading the file, for example `EACCES`, `EIO`, or the file removed between the stat and the read) throws `unreadable(path:)`, never `checksumMismatch`, so a permission problem is not reported as corrupt bytes. `verify(_:in:)` runs it for every manifest file and throws the first failure. Extra files in the directory are ignored. Measured on the dev Mac 2026-12-02: SHA-256 of 1 GiB took 0.41 s (warm page cache, release build), so verifying the 1.12 GB onboarding set costs about half a second plus cold reads.
- **At download:** each file is verified right after it lands in staging. A mismatch deletes the staged file and calls `discardPartialData(repo:)`, which removes `<root>/.hub/models--<org>--<name>` (otherwise the client's cache fast path would hand back the same bad blob), then fails the install with `integrity(.checksumMismatch(path))`. Nothing reaches the install directory.
- **Before use:** `ResourceCoordinator.refresh()` verifies every installed registry model at launch, off the main actor, and reports `ready` only after the check passes in this launch. A future service may call the same `ModelVerifier.verify` before loading; whether it does, or trusts the app's check passed over XPC, is decided in `add-speech-service` (open question 1).
- **Failure before use:** the corrupt install directory is renamed back to its staging path (replacing any older staging directory), readiness becomes `failed(integrity(...))`, and the next `install` re-verifies every staged file and downloads only the ones that fail. Staged items the manifest does not list are removed before the rename (D7 step 5), so a repaired install carries no stray file. If the rename to staging fails (for example a permission error), the corrupt directory stays in place and `install` fails with `fileSystem` before any request, instead of downloading everything and then failing the rename. This repairs one bad file without re-downloading 600 MB and never edits an installed directory in place.

### D7. Atomic install, never in place

Install order for one spec: (1) if the install directory exists and verifies, return it; if it is corrupt and could not be moved to staging, fail with `fileSystem` before any request; (2) disk check (D8); (3) create the root (mark it excluded from backup) and the staging directory; (4) for each manifest file: if the staged file verifies, count it and continue, else delete it, download it, verify it (D6); (5) remove staged items the manifest does not list, create `<root>/<org>/` and `rename` the staging directory to `<org>/<name>@<revision>` (same volume, so atomic); (6) remove `<root>/.hub/models--<org>--<name>` and its lock folder, then `rmdir` (removes only an empty folder, so another install in progress keeps its files) `.staging/<org>/`, `.staging/`, `.hub/.locks/` and `.hub/`, so a finished store holds only install directories; (7) return the install directory. If the install directory appears during the run (another process), the rename fails and the store re-verifies and returns the existing directory. An installed directory is never written again; a different revision is a different directory (gap-runtime-process-topology section 5.5 item 6).

### D8. Disk space check before downloading

Before any request, the store sums the sizes of manifest files that are not already verified in staging, adds a 1 GiB margin, and compares with `volumeAvailableCapacityForImportantUsage` of the root (or its nearest existing parent). If short, the install fails at once with `insufficientSpace(requiredBytes:availableBytes:)` and no network request is made. The capacity reader is injected (`@Sendable (URL) throws -> Int64`) so a test can force the failure. One copy, not two, is counted because the staging copy is an APFS clone (D5). The 25 GB "dictation may pause" warning (gap-runtime-process-topology section 5.5 item 7) is UI and belongs to `add-speech-service` or onboarding.

### D9. `ResourceCoordinator` and readiness

```swift
public enum ModelReadiness: Sendable, Equatable {
    case missing
    case downloading(completedBytes: Int64, totalBytes: Int64)
    case verifying
    case ready(URL)
    case failed(ModelStoreFailure)
}
public enum ModelStoreFailure: Error, Sendable, Equatable {
    case integrity(ModelIntegrityError)
    case insufficientSpace(requiredBytes: Int64, availableBytes: Int64)
    case download(description: String)
    case fileSystem(description: String)
}
@MainActor @Observable public final class ResourceCoordinator {
    public private(set) var readiness: [ModelSpec.ID: ModelReadiness]   // every ModelRegistry.all id; starts .missing
    public init(store: ModelStore, models: [ModelSpec] = ModelRegistry.all)
    public func refresh() async          // verify installed models; no network
    @discardableResult public func install(_ id: ModelSpec.ID) -> Task<Void, Never>?   // nil when ready; the running task when installing
    public func cancel(_ id: ModelSpec.ID)    // keeps partial bytes; state returns to .missing
}
```

- `@MainActor @Observable` because its only reader is UI (onboarding, later the Models pane and menu bar); the work (hashing, downloads) runs in `ModelStore`, a `Sendable` struct whose async methods run off the main actor. `ModelStore.install` and `ModelStore.verifyInstalled` are marked `@concurrent` (Swift 6.2) so this stays true if a later change enables `NonisolatedNonsendingByDefault` ("approachable concurrency"), under which a plain nonisolated async method would run on the calling main actor and hash 1.1 GB there. `Observation` is a Swift standard library module, not UI, so `HaloModels` imports no UI framework.
- `install` starts one `Task` per id and records it; progress comes from a `Progress` per file that the store samples every 250 ms into `downloading(completedBytes:totalBytes:)` (already verified files count as completed). A progress update that reaches the main actor after the id has left the task table (finished, failed or cancelled) is dropped, so a late update can never overwrite `ready`, `failed` or `missing`. Files are verified as they land, so an install never shows `verifying`; `refresh()` does. Outcomes: `ready(installDirectory)`, `failed(...)`, or `missing` on cancellation.
- `refresh` starts the check of every id without an install in flight at once (each runs off the main actor), so every checked model reads `verifying` from the start of `refresh` instead of `missing` until its turn; it skips ids with an install in flight; an install directory that verifies becomes `ready`, a missing one `missing`, a failing one `failed` (with the D6 re-staging).
- At most one store operation runs per id (code review, 2026-12-02). `verifyInstalled` and `install` step 1 both move a corrupt install to staging, deleting older staging first, so two overlapping checks of one corrupt install could delete the good files the first one staged. The coordinator therefore keeps a verification table next to the install table: two `refresh` calls share one verification task, `install` chains on a running verification before calling the store, and `refresh` skips ids with an install. `install` returns its task, so a caller can wait for it (the D11 trigger installs the onboarding set one model at a time). `install` right after `cancel` starts a new task that first waits for the cancelled one to stop; a token per install keeps the cancelled task's final state and late progress from overwriting the new one. Cross-process overlap stays out of scope: only the app installs (D1), and step 5 accepts an install directory another process verified.
- This is the "readiness state in `ResourceCoordinator`" of the synthesis row. Budgets, footprints over XPC and the shedding ladder (gap-runtime-process-topology section 4.4) join it, in this package, in `add-speech-service` and `add-llm-service` (D2 decision); nothing here anticipates their shape.
- Every transition is logged once at `.notice` on `HaloLog.models` with the model id and state name, and failures with the reason: the case with the repo-relative path (`integrity`), the byte counts (`insufficientSpace`), or the error description (`download`, `fileSystem`) with the home folder written as `~`; every interpolation marked `privacy: .public`. `.notice` because `log show` hides `.info` lines without `--info` and keeps them only in memory buffers, and `.public` because interpolated strings are otherwise printed as `<private>` (both checked on macOS 26.1; the scaffold's ping log follows the same rule). Progress is not logged. Nothing logged is secret: ids, state names, public repo-relative paths, byte counts, and error descriptions of a token-free client (public Hub URLs, store paths under `~`).

### D10. Lint guard 6: `hubConfinement`

`Scripts/lint-guards.sh` gains guard 6, reported as `hubConfinement`: no `Packages/*/Package.swift` other than `Packages/HaloModels/Package.swift` names `swift-huggingface`; no Swift file outside `Packages/HaloModels` imports `HuggingFace` (any `HuggingFace*` module, with the same import regex shape as guard 5); no Swift file under `Services/` imports `HaloModels`. This encodes D1 (only the app downloads). When `add-llm-service` pulls `swift-huggingface` in through `swift-transformers` for tokenizers, it either keeps `HuggingFace` imports out of `HaloML` (load from directories) or amends this guard in its own design.

The spec states this as behavior lint can check (services do not download, do not import `HaloModels` or a `HuggingFace` module, and load only from store install directories), not as "services do not contain the Hub client": `swift-transformers` 1.4.0's `Hub` target depends on the `HuggingFace` product and `Tokenizers` depends on `Hub`, so `HaloLLM.xpc` will link `HuggingFace` symbols once `add-llm-service` lands even though it never downloads. The `nm` check in task 5.1 (no `HuggingFace` symbols in either service) is a check of this change only, not a permanent smoke check.

### D11. Debug trigger: one launch argument

When the app is a test host (`XCTestConfigurationFilePath` is set, D3), `AppDelegate` creates no coordinator, runs no `refresh()` and skips the trigger. Otherwise, in Debug builds only (`#if DEBUG`), after `refresh()` finishes `AppDelegate` checks `ProcessInfo.processInfo.arguments` for the adjacent pair `-HaloInstallOnboardingModels` `YES` and, if present, installs each `ModelRegistry.onboarding` id in order, waiting for each install's task before starting the next, so each disk space check (D8) sees the bytes the previous install used. It reads the process arguments, not `UserDefaults`, so a persisted `defaults write io.github.camkeith.halo HaloInstallOnboardingModels -bool YES` can never start a 1.1 GB download on a plain launch. A human or an agent runs `open build/DerivedData/Build/Products/Debug/Halo.app --args -HaloInstallOnboardingModels YES` and reads progress from the unified log. No menu item, no window: the onboarding UI is `add-permissions-onboarding`'s job, and a launch argument needs no UI to remove later. Release builds compile the trigger out. XcodeGen's Debug preset defines `SWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG`; task 5.1 checks that the trigger's key string is present in the Debug product.

### D12. Tests: offline by default, network only on request

| Suite (Swift Testing) | Package | Network | Covers |
|---|---|---|---|
| `RegistryTests` | HaloCore | no | structure and totals of `ModelRegistry` (D4) |
| `ModelStoreLocationTests` | HaloCore | no | `defaultRoot()` ends with `Library/Application Support/io.github.camkeith.halo/Models`; install, staging and hub paths for a spec under a given root |
| `ModelVerifierTests` | HaloCore | no | pass; missing file; symbolic link; unreadable file (mode `000`); size mismatch; same size with one changed byte (checksum mismatch); extra file ignored |
| `ModelStoreTests` | HaloModels | no (fake source) | fresh install; every request at `spec.repo` and `spec.revision`; staged files reused (fake records no request for them); a real failure on file 3 keeps files 1 and 2 staged and the retry requests only file 3; bad bytes rejected and cache discarded; insufficient space fails before any request; cancellation keeps staging; already installed returns without requests; corrupt install re-staged; root excluded from backup |
| `HubResumeTests` | HaloModels | no (`URLProtocol` stub) | `HubModelFileSource` against a stubbed Hub: first GET dies after 256 KiB of a 1 MiB file; second call sends `Range: bytes=262144-` and gets `206`; the staged file's SHA-256 equals the stub body's; with `HF_TOKEN` and `HF_ENDPOINT=https://example.invalid` set for the whole `make test` run by the scheme's test action in `project.yml` (the test never calls `setenv`, which would race with suites running in parallel), every request (HEAD included) goes to `https://huggingface.co/halo-test/stub/resolve/<revision>/blob.bin` with no `Authorization` |
| `ResourceCoordinatorTests` | HaloModels | no (fake source) | initial `missing`; `install` shows `downloading` at a deterministic suspended point, then `ready`, and stays `ready`; duplicate `install` starts one task; a download failure ends `failed(.download)`; `cancel` returns to `missing`; `refresh` reports `ready`, `missing` and `failed` with zero source requests; an interrupted install (staged files plus a partial file) reports `missing` after `refresh` on a new coordinator, with zero requests and staging unchanged |
| `HubNetworkTests` | HaloModels | **opt-in** `HALO_NETWORK_TESTS=1` | real install of a one-file spec (`superwhisper/s1-mini-GGUF@34add00a...`, `NOTICE`, 507 bytes) into a temporary root through the real `HubModelFileSource` |
| `RegistryPinTests` | HaloModels | **opt-in** `HALO_NETWORK_TESTS=1` | for each registry file: `HEAD` on the resolve URL (redirects not followed) returns `X-Repo-Commit` equal to the revision and `X-Linked-Size` equal to the manifest size; when the unquoted `X-Linked-Etag` is 64 lowercase hex (an LFS or Xet SHA-256) it must equal the manifest digest; when it is 40 hex (the git blob SHA-1 the Hub sends for non-LFS files, checked 2026-12-02 on `NOTICE` and `parakeet_vocab.json`) the file is fetched into memory and hashed (8 files, about 1.3 MB). Never fetches a weight file |

Opt-in suites use `@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_NETWORK_TESTS"] == "1"))`. Run them with `HALO_NETWORK_TESTS=1 swift test --package-path Packages/HaloModels --filter 'HubNetworkTests|RegistryPinTests'` (under `xcodebuild` the variable would need the `TEST_RUNNER_` prefix; CI sets neither). They write only to a temporary directory they delete, so they neither use nor fill `~/.cache/huggingface` (Halo never reads that cache; total download about 1.3 MB). `RegistryPinTests` deliberately goes beyond the lead note's "one tiny file" allowance: the 8 non-LFS digests were hashed by hand when the registry was written and the Hub exposes only their git SHA-1, so re-hashing them (about 1.3 MB, opt-in only) is the one way to re-check those pins later. Real Ultra and s1-mini downloads happen only in the manual acceptance task 5.4 (and the `NOTICE` re-download in 5.5), never in `make test`.

- 2026-12-02 (task 3.2): no substitution needed. `URLProtocol` does deliver a partial body before a failure, but only if the failure is sent after the client has written those bytes: a failure sent right after the body made `URLSession` drop the undelivered bytes (the `.incomplete` blob stayed at 0 bytes). The stub therefore waits, up to 5 s, until the client's `.incomplete` blob (path from `HubCache.incompleteBlobPath`) holds 262,144 bytes, then fails; `HubResumeTests` passes in about 0.1 s.
- 2026-12-02 (task 3.6): `HALO_NETWORK_TESTS=1` run on the dev Mac: `HubNetworkTests` and `RegistryPinTests` passed (21 registry files: `X-Repo-Commit`, `X-Linked-Size`, linked SHA-256 or re-hash all match D4); `~/.cache/huggingface/hub` held 1 `s1-mini` entry before and after. The very first run hit a transient stall (every request timed out at 60 s at once while `curl` to the same URLs answered in 50 ms); four reruns passed in under 1 s each.

## Dependency pins

Checked against upstream on 2026-12-02 (GitHub API, raw manifests, HF API).

| Package | Pin | License | Source and evidence |
|---|---|---|---|
| `huggingface/swift-huggingface` | `.package(url: "https://github.com/huggingface/swift-huggingface.git", exact: "1.0.1")` (the `.git` spelling `swift-transformers` 1.4.0 uses, so SwiftPM sees one URL per identity), tag commit `84ced3d4fa31b1bc8c74f420d346f690cb6b0f35`, released 2026-11-18 (latest) | Apache-2.0 (GitHub license API) | https://github.com/huggingface/swift-huggingface.git ; `Package.swift` at 1.0.1: swift-tools 6.1, macOS 13+, product `HuggingFace`, trait `Xet` (off). Probe build and run on Xcode 26.0.1 (D5) |
| `mattt/EventSource` (transitive) | resolved 1.6.1 in the probe; `from: "1.0.0"` upstream | MIT | https://github.com/mattt/EventSource |
| `apple/swift-crypto` (transitive) | resolved 4.5.2 in the probe; upstream range `1.0.0..<5.0.0` (5.2.0 exists but is excluded) | Apache-2.0 | https://github.com/apple/swift-crypto |
| `apple/swift-asn1` (transitive of swift-crypto) | resolved 1.7.6 in the probe | Apache-2.0 | https://github.com/apple/swift-asn1 |
| `huggingface/swift-xet`, `mattt/Replay` | not resolved (trait-gated and test-only) | Apache-2.0 / MIT | listed in swift-huggingface's manifest only |

`make resolve` creates the real pins in `Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`; task 1.4 records the resulting list here and stops if Xcode resolves anything beyond the probe's four (for example SwiftNIO through `swift-xet`). Not part of this change: mlx-swift-lm 3.31.4 and swift-transformers 1.4.0 (proven earlier, `add-llm-service`); no FluidAudio or MLX change.

- 2026-12-02 (task 1.4): `make resolve` pins in `Package.resolved`: `eventsource` 1.6.1, `fluidaudio` 0.18.5, `mlx-swift` 0.31.4, `swift-asn1` 1.7.6, `swift-crypto` 4.5.2, `swift-huggingface` 1.0.1 (revision `84ced3d4fa31b1bc8c74f420d346f690cb6b0f35`), `swift-numerics` 1.1.1. Nothing beyond the probe's four new pins; `make build` on Xcode 26.0.1 compiled swift-huggingface 1.0.1 and built no `NIOCore` object.

Model pins: D4 (both repos `gated: false`; checked 2026-12-02).

## Risks / Trade-offs

| # | Risk | Mitigation |
|---|---|---|
| K1 | `swift-huggingface` 1.0.1 was built here only by SwiftPM, not by Xcode 26.0.1 inside `Halo.xcodeproj` | task 1.4 builds it through `make build` before any feature code; fallback recorded there: pin 1.0.0 is not useful (no resume), so stop and report instead of silently downgrading |
| K2 | Xcode resolves `swift-xet` and SwiftNIO despite the trait being off, growing `Package.resolved` and CI cache | task 1.4 lists the pins; extra packages are acceptable only if unbuilt (check `build/DerivedData` for `NIOCore` objects) and are recorded here |
| K3 | Resume relies on the library's `.incomplete` file; an interrupted file restarts if the Hub changes the CDN identity | weights are addressed by commit and `X-Linked-Etag`; the worst case is a restart of one file, never a corrupt install (D6) |
| K4 | Verifying at every launch costs about 0.5 s CPU plus cold reads for 1.1 GB, and would be about 10 s for a 20 GB LLM | acceptable now (off the main actor, `.utility`); open question 2 for `add-llm-service` |
| K5 | The interim root lives outside the app group container, so another same-user process could swap weights | integrity is checked by SHA-256 at load; `add-local-store` moves the root into the container (gap-local-data-protection section 9.1) |
| K6 | Debug and Release share the store (constant root) | intended: public, verified files; a Debug build can never weaken a Release install because every load verifies |
| K7 | Disk pressure on the dev Mac (synthesis R22) during the manual acceptance download | D8 check before any byte; the manual task requires at least 3 GB free |
| K8 | A model's attribution must be shown (CC-BY, s1-mini naming term) and this change shows nothing | registry carries `license` and `attribution`; `LICENSE` and `NOTICE` are installed with s1-mini; display is `add-release-pipeline` (third-party notices) |
| K9 | `HubClient` prints a warning to stdout for background sessions | Halo passes an ephemeral-configuration session (D5), not a background one; nothing to print |

- 2026-12-02 (task 5.4, K4): real onboarding install on the dev Mac (M4 Max, macOS 26.1): both models downloaded in parallel from 02:36:25.3 to 02:44:18.2, a wall time of 7 min 53 s (s1-mini ready at 7 min 19 s, Parakeet Ultra at 7 min 53 s); 21 files, about 1.0 GB on disk. Relaunch verification (page cache warm, right after the install): Parakeet Ultra 0.245 s, s1-mini 0.187 s, 0.432 s for both, no TCP connection. Across a `make test` the two install directories kept inode and mtime; the task's `grep -cE 'verifying|downloading'` printed `10`, all from `ResourceCoordinatorTests`' fake id `test-coordinated` in the `xctest` process (temporary roots), and `0` for lines naming `parakeet-ultra-coreml` or `s1-mini-q4km`, so the 5.4 verify now filters on those ids. This run predates code review fix C2: both installs then started at once. The trigger now installs Parakeet Ultra and then s1-mini (D11), so a fresh run takes about the sum of the two download times rather than the longer one; the run was not repeated because the models are installed and the trigger only re-verifies them.

## Migration Plan

No user data exists yet. The interim root is new. `add-local-store` changes `ModelStoreLocation.defaultRoot()` to the group container and moves `<root>` (a rename on the same volume; Core ML recompiles once because the paths change, gap-runtime-process-topology section 5.3). Rollback of this change: delete `~/Library/Application Support/io.github.camkeith.halo/Models`.

## Open Questions

None blocks this change; each has an adopted default.

1. Do services re-hash before loading, or trust the app's check passed over XPC? Default here: the verifier is in `HaloCore` so either works; `add-speech-service` decides.
2. For multi-GB LLMs, cache a verification record keyed by (inode, size, modification date) instead of hashing at every launch? Default: hash every time; `add-llm-service` revisits with a measurement.
3. Should an interrupted onboarding download resume automatically at the next launch? Default: no; the user (onboarding) asks again and the bytes on disk are reused, so no network happens without a request.

## Review decisions

Plan review, 2026-12-02. Every finding was checked against the repo or upstream before applying (`project.yml` `TEST_HOST`; a live `HEAD` on `NOTICE@34add00a` returned `307`, `content-length: 280`, `x-linked-size: 507`, `x-linked-etag: "493d92b0..."` (40 hex); `swift-transformers` 1.4.0 `Package.swift` names `https://github.com/huggingface/swift-huggingface.git` and the `HuggingFace` product). None was rejected.

| # | Finding | Decision |
|---|---|---|
| 1 | Hosted `make test` runs `refresh()` on the real store | Accepted: test host creates no coordinator (D3, D11, task 5.1); task 5.4 checks inode, mtime and logs across a `make test` |
| 2 | Spec "services SHALL not contain the Hub client" conflicts with `swift-transformers` | Accepted: requirement restated as lint-checkable behavior; `nm` check in 5.1 labeled as this change only (D10) |
| 3 | `ResourceCoordinator`'s long-term home unsettled | Accepted: dated decision in D2; package purpose "model store and resource coordination" in tasks 1.3, 3.7, 4.3 |
| 4 | `RegistryPinTests` exceeds "one tiny file" (nit) | Accepted as a recorded, deliberate deviation (D12): the non-LFS digests can only be re-checked by hashing |
| 5 | Non-LFS `X-Linked-Etag` is a git SHA-1 | Accepted: compare only 64-hex values, hash 40-hex files, size from `X-Linked-Size` (D12, task 3.5) |
| 6, 12 | `log show` hides `.info`; values redacted | Accepted: `.notice` with `privacy: .public` (D9, task 4.1 with a grep verify) |
| 7, 13 | Task 3.5 offline verify can never pass | Accepted: suite-specific skip patterns and `mkdir -p build` |
| 8 | URL spelling differs from `swift-transformers` (nit) | Accepted: `.git` URL (task 1.3, pin table) |
| 9 | Default session writes to `URLCache.shared` (nit) | Accepted: ephemeral configuration, `urlCache = nil` (D5, task 3.2) |
| 10 | Typed throws has no I/O error case (nit) | Accepted: `unreadable(path:)` (D2, D6, task 2.4, spec) |
| 11 | Make off-main hashing explicit (nit) | Accepted: `@concurrent` on `install` and `verifyInstalled` (D9, tasks 3.3, 3.4) |
| 14 | No offline check of revision, host or `HF_ENDPOINT` | Accepted: fake records `(repo, revision, path)`; `HubResumeTests` asserts every URL with `HF_ENDPOINT` set |
| 15 | "Downloads only on request" rests on `lsof` | Accepted: `ResourceCoordinatorTests` asserts zero requests from `refresh()` and covers the interrupted-install relaunch |
| 16 | `.downloading(total, total)` check is timing dependent | Accepted: assert at a suspended point; late progress dropped (D9, tasks 4.1, 4.2) |
| 17 | Failure paths tested only by pre-staging | Accepted: real failure on file 3 in `ModelStoreTests`; `.failed(.download)` in `ResourceCoordinatorTests` |
| 18 | Task 3.1 verify skips the test target (nit) | Accepted: `swift build --build-tests` |
| 19 | Trigger honors a persisted default (nit) | Accepted: trigger reads `ProcessInfo.processInfo.arguments` (D11); 5.3 also checks the key is absent; CLAUDE.md test notes mention the test host |
| 20 | D12 cites task 5.3 for real downloads (nit) | Accepted: now 5.4 and 5.5 |

## Code review decisions

Code review, 2026-12-02. Each item was checked against the code before it was fixed or skipped.

| # | Finding | Decision |
|---|---|---|
| C1 | `install` during a `refresh`, or two `refresh` calls, run `checkInstalled` concurrently for one corrupt install and can delete its good staged files | Fixed: per-id serialization in `ResourceCoordinator` (D9). `ResourceCoordinatorTests` covers both cases with a 32 MiB first file and a 5 ms offset; with the serialization removed both fail (5 of 5 runs) |
| C2 | Debug trigger starts both installs at once, each checking space alone (nit, reported twice) | Fixed: `install` returns its task and the trigger awaits each in order (D11) |
| C3 | `install` right after `cancel` is dropped (nit) | Fixed: a new install waits for the cancelled one; tokens keep the old task from writing state (D9) |
| C4 | Symbolic link check is time of check to time of use and covers only the last component (nit) | Skipped: verification guards against corruption, not a same-user writer, who could swap a file after any check; K5 covers the interim root, and load-time checks belong to `add-speech-service` (open question 1) |
| C5 | `swift test --package-path Packages/HaloModels` resolves unpinned transitive dependencies (nit) | Documented in `Packages/HaloModels/CLAUDE.md`: fast loop only, `make test` uses the committed pins; a second tracked `Package.resolved` would drift from the Xcode one |
| C6 | `ModelSpec.name` falls back to the whole repo without a slash (nit) | Fixed: `name` is the text after the first slash, mirroring `org`; `RegistryTests` checks the split |
| C7 | Root CLAUDE.md: HaloCore layout line, Processes row and status line out of date (nits) | Fixed |
| C8 | Offline tests do not assert the onboarding repositories and commits (nit) | Fixed: `RegistryTests.onboardingSetOrder` checks repos, commits, licenses and totals |
| C9 | "next install downloads it from the start" and "Stored preference" only partly covered (nit) | First fixed: `ModelStoreTests` retries after wrong bytes and expects that file requested again. Second skipped: the trigger reads only `ProcessInfo.processInfo.arguments` (D11) and manual task 5.3 checks the key; an automated test would write the real app's defaults domain from the test host |

Code review, second round, 2026-12-02.

| # | Finding | Decision |
|---|---|---|
| C10 | Guard 6 misses Swift 6 access-level imports (`public import HuggingFace`, `internal import HaloModels`); guards 1 and 5 share the pattern | Fixed: the import patterns of guards 1, 5 and 6 accept an optional access level after attributes; probes with `internal import HaloModels`, `@preconcurrency public import HuggingFace`, `package import MLX` and `private import AppKit` each print `FAIL` for their guard |
| C11 | A finished install leaves empty `.staging/` and `.hub/.locks/` folders (nit) | Fixed: D7 step 6 `rmdir`s the bookkeeping folders |
| C12 | `HubResumeTests` calls `setenv`/`unsetenv` while other suites run in parallel (nit) | Fixed: the scheme's test action sets `HF_TOKEN` and `HF_ENDPOINT` (D12); `swift test` runs it with the ambient environment |
| C13 | A corrupt install that cannot be moved to staging leads to a full download that always fails (nit) | Fixed: `install` fails with `fileSystem` before any request (D6, D7 step 1) |
| C14 | Readiness reads `missing` for installed models until `refresh` reaches them (nit) | Fixed: `refresh` starts every check at once (D9) |
| C15 | Verifier checks symbolic links only on the leaf; `EACCES` on a parent reads as `missingFile` (nit) | Fixed: folders of the repository-relative path are checked, and only `ENOENT` or `ENOTDIR` is `missingFile` (D6). This narrows C4's skip; the time-of-check point of C4 still stands |
| C16 | Repair carries unlisted files into the new install (nit) | Fixed: D7 step 5 removes staged items the manifest does not list |
| C17 | Empty `// 7.` comment; unused public `ModelStore.root`; unused `Hashable` on `ModelFile` and `ModelSpec` (nits) | Fixed: comment completed, `root` private, `Hashable` dropped |
| C18 | Task 5.4 record describes parallel installs (nit) | Fixed: the record notes it predates C2 |
| C19 | `download` and `fileSystem` failures log no reason, which the readiness spec asks for (nit) | Fixed: their description is logged with the home folder as `~` (D9) |
| C20 | HaloCore CLAUDE.md says every process already verifies before loading (nit) | Fixed: the verifier is available to every process; the services' use is planned (open question 1) |
