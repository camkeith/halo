# HaloPlatform

macOS integration for `Halo.app`: the permission regimes, control scope detection, System Settings deep links and requests, the health report, microphone capture and the microphone check (`add-permissions-onboarding` design.md D3 to D6, D10, D11). Hotkeys, insertion and AX context are planned here (`add-dictation`). The repository guide is the root [CLAUDE.md](../../CLAUDE.md); decisions come from [docs/research/00-synthesis.md](../../docs/research/00-synthesis.md) and `openspec/changes/add-permissions-onboarding/design.md`.

## Manifest

- `Package.swift`: swift-tools 6.2, platform macOS 26.0, product `HaloPlatform`, targets `HaloPlatform` and `HaloPlatformTests`. Warnings are errors in both targets.
- Dependencies: `HaloCore` (local path) only. Apple frameworks only otherwise; no third-party package.

## Public types that exist today

| Type | File | Role |
|---|---|---|

## Rules

- Only `Halo.app` links `HaloPlatform` (`project.yml`); the services never import it. `HaloAppTests` imports it without linking it (`link: false`), like `HaloCore` and `HaloUI`.
- Lint guard 8 (`platformConfinement`, `Scripts/lint-guards.sh`, run by `make lint`): no `Packages/*/Package.swift` other than this package's names `HaloPlatform`, and no Swift file under `Services/` imports it.
- Nonisolated by default; API that must run on the main thread is marked `@MainActor`.
- No test requests a permission, opens System Settings, starts the real microphone or uses the network.
- No log line carries device names, paths, bundle ids, transcript text or audio.

## Build and test

| Command | Use |
|---|---|
| `swift test --package-path Packages/HaloPlatform` | the package tests with SwiftPM; no Xcode project needed |
| `make test` | the full suite through `xcodebuild`, including `HaloPlatformTests` |
| `make lint` | swift-format lint and the source guards |

## Planned

- (planned) The listen-only event tap, recorded shortcuts, text insertion and the per-target scope check (`add-dictation`).
