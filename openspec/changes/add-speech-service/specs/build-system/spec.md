# Spec Delta: build-system

## Purpose

Defines the reproducible way Halo is generated, built, signed, tested, linted and checked, on the dev machine and in CI, including the toolchain and dependency pins and the module boundaries every later change must keep.

## ADDED Requirements

### Requirement: Real-model tests are opt-in
`make test` and CI SHALL run without loading any downloaded model. Tests that load real models SHALL run only when `HALO_MODEL_TESTS=1` reaches the test process (through `xcodebuild` as `TEST_RUNNER_HALO_MODEL_TESTS=1`), SHALL read models only from the already-installed store without writing to it or downloading anything, and SHALL create any audio they need at run time in a temporary directory they remove. No audio file SHALL be committed.

#### Scenario: Default test run
- **WHEN** `make test` runs without `TEST_RUNNER_HALO_MODEL_TESTS`, including on a Mac where Parakeet Ultra is installed
- **THEN** the real-model suite is reported as skipped and no Core ML model from the store is opened, neither by the tests nor by the speech service that the test host launches

#### Scenario: Opt-in run
- **WHEN** `TEST_RUNNER_HALO_MODEL_TESTS=1 make test` runs on a Mac with Parakeet Ultra installed
- **THEN** the real-model suite runs, synthesizes speech with `/usr/bin/say` into a temporary directory, and passes

#### Scenario: CI configuration
- **WHEN** the workflow files under `.github/workflows/` are read
- **THEN** none sets `HALO_MODEL_TESTS` or `TEST_RUNNER_HALO_MODEL_TESTS`

### Requirement: Speech engine tests run through Xcode
The `HaloML` package's speech engine tests SHALL be part of the `Halo` scheme's test action, so `make test` runs them, and SHALL never be run with `swift test`.

#### Scenario: Suite membership
- **WHEN** `make test` finishes
- **THEN** its result bundle lists the `HaloSpeechEngineTests` suites

### Requirement: Extra build settings for measurement builds
The Makefile SHALL accept an optional `BUILD_SETTINGS` variable, empty by default, whose value is passed to every `xcodebuild` build and test call as build settings, so a developer can make an optimized build of the Debug configuration for latency measurement without calling `xcodebuild` directly. CI SHALL NOT set it.

#### Scenario: Default build unchanged
- **WHEN** `make build` runs without `BUILD_SETTINGS`
- **THEN** the `xcodebuild` command line is the same as before this change

#### Scenario: Optimized measurement build
- **WHEN** `make build BUILD_SETTINGS='SWIFT_OPTIMIZATION_LEVEL=-O'` runs
- **THEN** the Debug app is built with Swift optimization for every target, including the FluidAudio package, and still contains its Debug-only launch arguments
