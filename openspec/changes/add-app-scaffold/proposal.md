# Proposal: add-app-scaffold

## Why

Halo has research, a brand and a design system, but no code. Every later change (dictation, meetings, the local LLM, the agent, the context graph) needs the same foundation first: a signed, hardened `Halo.app` with its two embedded XPC services, a module layout that keeps MLX and Core ML out of the fast test loop, the ML runtimes pinned and proven in their final processes, design tokens available in Swift, and build, test, lint and CI commands that behave the same on the dev machine and on GitHub Actions. Building that skeleton once, with no product features, lets each feature change stay small and reviewable.

## What Changes

- Add an XcodeGen 2.49.0 `project.yml` (generated `Halo.xcodeproj` gitignored, its `Package.resolved` committed) with an AppKit-lifecycle `Halo` app target, two embedded XPC service targets (`HaloSpeech`, `HaloLLM`) and a hosted test target. Swift 6 language mode with warnings as errors in Halo's own code, macOS 26.0 deployment target, arm64 only, Hardened Runtime on, App Sandbox off, ad hoc signing until a Developer ID certificate exists. Bundle identifier `io.github.camkeith.halo`; services `io.github.camkeith.halo.speech` and `io.github.camkeith.halo.llm`.
- Add three local Swift packages: `HaloCore` (pure Swift: OSLog subsystem and categories, the typed XPC ping contract, client and service host), `HaloUI` (generated Touchstone tokens, colors that resolve per appearance, type styles per face, bundled Archivo and Martian Mono with their OFL licenses, the empty main window views), and `HaloML` (the only package with ML dependencies, at exact versions: `HaloLLMEngine` links mlx-swift 0.31.4 into `HaloLLM.xpc`, `HaloSpeechEngine` links FluidAudio 0.18.5 into `HaloSpeech.xpc`).
- The app launches as a regular app with standard app, Edit, View and Window menus, a template menu bar item and an empty main window (sidebar plus an empty-state detail) styled per `DESIGN.md` in light and dark, using the `Halo.icon` app icon. As this change's diagnostic, it pings both XPC services after launch and logs each round trip with OSLog.
- Each XPC service is a stub that answers a typed ping with its kind, version, build and process id. No models are downloaded or loaded.
- Add tooling: a `Makefile` (bootstrap, generate, resolve, build, test, test-core, lint, format, design, docs-check, smoke, run, clean), an XcodeGen install verified by SHA-256 on every run, `.xcode-version`, a `swift-format` configuration, a stdlib-only token generator with a drift check, lint guards (HaloCore boundaries, literal colors, Release entitlements), a docs-check guard, a build smoke check, a GitHub Actions CI workflow (build plus tests on GitHub-hosted runners, no models, no GPU), and a separate Xcode 27.2 canary workflow that runs on pushes to `develop`, weekly and on demand.
- Add tests: Swift Testing suites for `HaloCore` (contract, codec, in-process XPC round trip, error paths) and `HaloUI` (color resolution, fonts and type styles), and one hosted integration test that pings both real embedded services.

Out of scope (later changes): `README.md` and `CLAUDE.md` content (the scaffold must not create or edit either), a `LICENSE` (owner decision pending), the LLM stack beyond mlx-swift (mlx-swift-lm, swift-huggingface, swift-transformers, with pins recorded in `design.md`), model download and loading, stable development signing, dictation, hotkeys, audio capture, the floating bar, permissions onboarding, the local store and where user data lives, the agent and MCP, Sparkle, the notarization and release pipeline, the self-hosted GPU test workflow, and the design-token contrast test. Resolved 2026-12-07 by `add-license`: Halo's own code is under the PolyForm Small Business License 1.0.0 (LICENSE at the root, plain words in LICENSING.md).

## Capabilities

### New Capabilities

- `app-shell`: how `Halo.app` launches and presents itself: activation policy, standard menus, menu bar status item, main window and empty states, appearance, containment of service failures, and logging identity.
- `xpc-services`: the embedded `HaloSpeech.xpc` and `HaloLLM.xpc` processes, their identities, which ML runtime each may contain, and the typed request and reply contract the app uses to reach them.
- `design-system`: how the Touchstone tokens, type styles, fonts and licenses from `Design/` reach the app, and how drift and literal styling values are caught.
- `build-system`: the reproducible commands, toolchain and dependency pins, warnings policy, module boundaries, signing posture, lint, docs guard and CI that every later change builds on.

### Modified Capabilities

None. `openspec/specs/` is empty; this is the first change.

## Impact

- New top-level files and folders: `project.yml`, `Makefile`, `.xcode-version`, `.swift-format`, `App/`, `Services/HaloSpeech/`, `Services/HaloLLM/`, `AppTests/`, `Packages/HaloCore/`, `Packages/HaloUI/`, `Packages/HaloML/`, `Scripts/`, `.github/workflows/ci.yml`, `.github/workflows/xcode-27-canary.yml`, `Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.
- Modified: `.gitignore` (generated project, `.spm/`, `.tools/`). `Design/` is read, never written, by the build.
- New third-party code in the build: mlx-swift 0.31.4 (with its one transitive package, swift-numerics) and FluidAudio 0.18.5 with its optional traits off, plus the Archivo and Martian Mono font files (SIL OFL 1.1). Dev tooling: XcodeGen 2.49.0 (MIT), swift-format from the Xcode toolchain.
- CI: two new GitHub Actions workflows on the public repo `camkeith/halo`, GitHub-hosted runners only (free for public repos).
- No user data, no network calls at runtime, no TCC prompts.
