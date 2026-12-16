# Spec Delta: build-system

## Purpose

Defines the reproducible way Halo is generated, built, signed, tested, linted and checked, on the dev machine and in CI, including the toolchain and dependency pins and the module boundaries every later change must keep.

## ADDED Requirements

### Requirement: Make is the command interface
Every developer and CI action SHALL be a `make` target: `bootstrap`, `generate`, `resolve`, `build`, `test`, `test-core`, `lint`, `format`, `design`, `docs-check`, `smoke`, `run` and `clean`. CI SHALL invoke `make` targets rather than raw build commands, so a flag changes in one place.

#### Scenario: Every target exists
- **WHEN** `make -n <target>` is run for each target listed above
- **THEN** each exits zero

#### Scenario: CI uses make
- **WHEN** the CI workflow files are read
- **THEN** every build, test, lint and check step runs a `make` target

### Requirement: Pinned Xcode toolchain
The required Xcode version SHALL be recorded in `.xcode-version`. `make bootstrap` SHALL fail with an explanatory message when the selected Xcode differs, unless the caller overrides the expected version explicitly, and SHALL install the Metal toolchain component when it is missing.

#### Scenario: Wrong Xcode selected
- **WHEN** the selected Xcode's version differs from the one in `.xcode-version`
- **THEN** `make bootstrap` exits non-zero and prints both versions

#### Scenario: Explicit override
- **WHEN** `make bootstrap XCODE_VERSION=<version>` runs with that Xcode version selected
- **THEN** the version check passes

### Requirement: Generated Xcode project
The Xcode project SHALL be generated from `project.yml` by XcodeGen at the pinned version. `make bootstrap` SHALL install XcodeGen only from a release archive whose SHA-256 matches the pinned checksum, verifying it on every run. The generated project SHALL NOT be committed, except its `Package.resolved`.

#### Scenario: Fresh clone
- **WHEN** a developer clones the repo and runs `make bootstrap`
- **THEN** `Halo.xcodeproj` is generated and `git status` shows no changes

#### Scenario: Tampered tool download
- **WHEN** the downloaded XcodeGen archive's SHA-256 differs from the pinned checksum
- **THEN** `make bootstrap` exits non-zero and does not install it

#### Scenario: Tampered cached archive
- **WHEN** the XcodeGen archive kept from an earlier successful install is modified and `make bootstrap` runs again
- **THEN** `make bootstrap` exits non-zero and leaves no XcodeGen binary installed

### Requirement: Exact dependency pins
Every third-party Swift package that a Halo manifest declares SHALL be pinned to an exact version, and the full resolved graph (including transitive packages) SHALL be committed in `Package.resolved`. Builds and tests SHALL resolve only from that file and SHALL fail rather than pick a different version.

#### Scenario: Resolved file out of date
- **WHEN** a manifest requirement no longer matches the committed `Package.resolved`
- **THEN** `make build` fails instead of resolving a new version, and `make resolve` is the documented way to update the file

### Requirement: Builds go through xcodebuild
The app, its services and every test that links MLX SHALL be built with `xcodebuild`, never with `swift build`, so MLX's Metal shaders are compiled into the product.

#### Scenario: Build the app
- **WHEN** `make build` runs on a machine with the pinned Xcode and the Metal toolchain
- **THEN** it produces `Halo.app` with both services embedded and MLX's Metal library inside `HaloLLM.xpc`

### Requirement: Warnings are errors
Compiler warnings in Halo's own app, service and test targets and in its local packages SHALL be treated as errors, so a warning fails the build that compiles it.

#### Scenario: A warning fails the build
- **WHEN** a Halo source file introduces a compiler warning
- **THEN** the `make build`, `make test`, `make test-core` or `swift build` run that compiles it exits non-zero and names the file

### Requirement: Module boundaries
`HaloCore` SHALL depend on no package and import no UI, ML, media or system-integration framework (AppKit, Cocoa, SwiftUI, UIKit, Core ML, MLX, FluidAudio, AVFoundation, Core Audio, Audio Toolbox, Speech, Metal, Carbon). Only `HaloML` SHALL depend on ML packages. `make lint` SHALL fail when either rule is broken.

#### Scenario: Forbidden import in HaloCore
- **WHEN** a file under `Packages/HaloCore/Sources` adds `import AppKit`, `import Cocoa` or `import class AppKit.NSColor`
- **THEN** `make lint` exits non-zero and names the file

#### Scenario: Package dependency in HaloCore
- **WHEN** `Packages/HaloCore/Package.swift` declares a package dependency
- **THEN** `make lint` exits non-zero and names the manifest

#### Scenario: ML package outside HaloML
- **WHEN** a package manifest other than `Packages/HaloML/Package.swift` names `mlx-swift` or `FluidAudio`, `project.yml` declares a remote package, or a Swift file outside `Packages/HaloML` imports `MLX` (or an `MLX*` module) or `FluidAudio`
- **THEN** `make lint` exits non-zero and names the file

### Requirement: Fast core test loop
`make test-core` SHALL run the `HaloCore` tests with `swift test`, without generating the Xcode project and without models, GPU or network access.

#### Scenario: Core tests on a clean checkout
- **WHEN** `make test-core` runs on a clean checkout with no generated project and no network
- **THEN** the `HaloCore` tests build and pass

### Requirement: Full test suite without models or GPU
`make test` SHALL build with `xcodebuild` and run every unit and integration test in the scheme, including the embedded-service ping test, without downloading models or requiring a usable GPU, and SHALL write a result bundle under `build/`.

#### Scenario: Run the suite
- **WHEN** `make test` runs on a hosted CI runner or the dev machine
- **THEN** all tests pass and `build/Test.xcresult` exists

### Requirement: Signing posture
The app and both services SHALL be signed with the Hardened Runtime enabled and the App Sandbox off, with an ad hoc identity until a Developer ID certificate exists. Release entitlements SHALL NOT disable library validation. Nested code SHALL be signed by Xcode, never with `codesign --deep`.

#### Scenario: Runtime flag on all three bundles
- **WHEN** `codesign -d --verbose=2` is run on `Halo.app`, `HaloSpeech.xpc` and `HaloLLM.xpc` after `make build`
- **THEN** each reports the `runtime` flag and `codesign --verify --strict --deep Halo.app` succeeds

#### Scenario: Release entitlements stay strict
- **WHEN** the Release entitlements file contains `com.apple.security.cs.disable-library-validation`
- **THEN** `make lint` exits non-zero and names that file

### Requirement: Build smoke check
`make smoke` SHALL verify the built product's structure and fail on any mismatch: embedded services, bundle identifiers and versions, minimum macOS 26.0, arm64-only executables, signature and runtime flag, ML runtime confinement, no unexpectedly embedded frameworks, bundled fonts and licenses, the compiled app icon and the menu bar images.

#### Scenario: Smoke check passes on a correct build
- **WHEN** `make smoke` runs after `make build`
- **THEN** it exits zero and prints one passing line per check

#### Scenario: Smoke check catches a missing service
- **WHEN** `HaloLLM.xpc` is absent from the built app
- **THEN** `make smoke` exits non-zero and names the missing service

#### Scenario: Smoke check catches an embedded framework
- **WHEN** a framework bundle is present inside `HaloSpeech.xpc` or `HaloLLM.xpc`
- **THEN** `make smoke` exits non-zero and names that framework

### Requirement: Lint and format
Swift sources SHALL be formatted and linted with the Xcode toolchain's swift-format using the committed `.swift-format` configuration. `make lint` SHALL fail on any violation, on token drift and on brand color violations; `make format` SHALL rewrite sources in place.

#### Scenario: Unformatted source
- **WHEN** a Swift file violates the configured format
- **THEN** `make lint` exits non-zero naming the file, and after `make format` it passes

### Requirement: Documentation guard
`make docs-check` SHALL fail when `README.md`, `CLAUDE.md` or a `Packages/*/CLAUDE.md` mentions a `make` target that does not exist, when an existing `CLAUDE.md` omits a package under `Packages/` or a package lacks its own `CLAUDE.md`, or when an existing `README.md` omits the Xcode version in `.xcode-version`. A missing root doc SHALL produce a warning only.

#### Scenario: Stale make target in docs
- **WHEN** `README.md` mentions `make test-unit` and the Makefile has no such target
- **THEN** `make docs-check` exits non-zero and names `test-unit`

#### Scenario: Docs not written yet
- **WHEN** neither `README.md` nor `CLAUDE.md` exists
- **THEN** `make docs-check` prints a warning for each and exits zero

### Requirement: Continuous integration
On every pull request and every push to `main` or `develop`, GitHub Actions SHALL run docs-check, lint, test-core, build, smoke and test on a GitHub-hosted macOS runner with the pinned Xcode and a read-only token. No workflow triggered by `pull_request` or `pull_request_target` SHALL run on a self-hosted runner.

#### Scenario: Pull request
- **WHEN** a pull request is opened against `develop`
- **THEN** the required CI job runs those six targets on a GitHub-hosted runner and the pull request is marked failing if any of them fails

#### Scenario: Pull request workflows stay on hosted runners
- **WHEN** any workflow file under `.github/workflows/` is triggered by `pull_request` or `pull_request_target`
- **THEN** none of its jobs runs on a self-hosted runner
