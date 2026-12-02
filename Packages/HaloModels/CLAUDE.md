# HaloModels

Model store and resource coordination for `Halo.app`. It is the only package that imports the Hugging Face client (`swift-huggingface`), and only the app links it: the services load models from verified install directories and never download (`add-model-store` design.md D1, D2). The repository guide is the root [CLAUDE.md](../../CLAUDE.md); decisions come from [docs/research/00-synthesis.md](../../docs/research/00-synthesis.md) and `openspec/changes/add-model-store/design.md`.

## Manifest

- `Package.swift`: swift-tools 6.2, platform macOS 26.0, product `HaloModels`, targets `HaloModels` and `HaloModelsTests`. Warnings are errors in both targets.
- Dependencies: `HaloCore` (local path) and `swift-huggingface` pinned `exact: "1.0.1"` (URL `https://github.com/huggingface/swift-huggingface.git`, product `HuggingFace`, no traits, so Xet and SwiftNIO stay out). Both targets use the `HuggingFace` product; the test target also depends on `HaloModels` and `HaloCore`.
- Resolved pins are committed in `Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`. `Packages/*/Package.resolved` is gitignored.

## What exists today

| File | Content |
|---|---|
| `Sources/HaloModels/HubLink.swift` | `import HuggingFace` only, so the Hub client links into `Halo.app` |
| `Tests/HaloModelsTests/HubLinkTests.swift` | checks that `Repo.ID(rawValue:)` parses a repo id |

There are no public types yet.

## Dependency rules

- Only `Halo.app` links `HaloModels` (`project.yml`); the services and `HaloAppTests` do not.
- Lint guard 6 (`hubConfinement`, `Scripts/lint-guards.sh`, run by `make lint`): no other `Package.swift` names `swift-huggingface`; no Swift file outside `Packages/HaloModels` imports a `HuggingFace*` module; no Swift file under `Services/` imports `HaloModels`.

## Build and test

| Command | Use |
|---|---|
| `swift test --package-path Packages/HaloModels` | fast loop; this package links no MLX or FluidAudio, so SwiftPM is allowed here |
| `make test` | the full suite through `xcodebuild`, including `HaloModelsTests` |
| `make lint` | swift-format lint and the source guards |
| `make resolve` | updates the pins after a manifest change |

## Planned

- (planned) `ModelFileSource`, `HubModelFileSource`, `ModelStore` and `ModelStoreFailure`: resumable, verified, atomic installs of registry models (`add-model-store` tasks, group 3).
- (planned) `ResourceCoordinator` and `ModelReadiness`: per-model readiness for the app and the onboarding UI (`add-model-store` tasks, group 4).
