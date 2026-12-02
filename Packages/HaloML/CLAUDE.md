# HaloML

The only package with machine-learning dependencies. It confines MLX to `HaloLLM.xpc` and FluidAudio to `HaloSpeech.xpc`, so neither ever reaches the app process. Today both targets are link stubs. The repository guide is the root [CLAUDE.md](../../CLAUDE.md); decisions come from [docs/research/00-synthesis.md](../../docs/research/00-synthesis.md).

## Manifest

- `Package.swift`: swift-tools 6.2, platform macOS 26.0. Warnings are errors.
- Products and targets:
  - `HaloLLMEngine` depends on product `MLX` of `mlx-swift`, pinned `exact: "0.31.4"` (0.31.5 and later need swift-tools 6.3, Xcode 27).
  - `HaloSpeechEngine` depends on product `FluidAudio` of `FluidAudio`, pinned `exact: "0.18.5"`, with `traits: []` (traits stay off until `add-speech-service`).
- Resolved pins are committed in `Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`. `Packages/*/Package.resolved` is gitignored.
- No test target yet.

## What exists today

| Target | File | Content |
|---|---|---|
| `HaloLLMEngine` | `Sources/HaloLLMEngine/MLXLink.swift` | `import MLX` only, so MLX and its Metal library link into `HaloLLM.xpc` |
| `HaloSpeechEngine` | `Sources/HaloSpeechEngine/FluidAudioLink.swift` | `import FluidAudio` only, so FluidAudio links into `HaloSpeech.xpc` |

There are no public types yet. `project.yml` wires `HaloSpeech` to `HaloSpeechEngine` and `HaloLLM` to `HaloLLMEngine`; the `Halo` app target does not depend on HaloML.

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

- (planned) `HaloSpeechEngine`: Parakeet Ultra through FluidAudio on the ANE, VAD, diarization, and the s1-mini cleanup model on a source-built llama.cpp CPU library (`add-speech-service`, `add-dictation-cleanup`).
- (planned) Loading verifies the install directory before use, either with `HaloCore`'s `ModelVerifier` in the service or by trusting a check the app passes over XPC (`add-model-store` design.md open question 1, decided in `add-speech-service`).
- (planned) `HaloLLMEngine`: `ModelManager` on mlx-swift-lm, tier detection, admission control and shedding (`add-llm-service`).
- (planned) Toolchain upgrade to Xcode 27.2 with mlx-swift 0.33.x and FluidAudio traits declared in a local manifest (`upgrade-toolchain-xcode-27`).
