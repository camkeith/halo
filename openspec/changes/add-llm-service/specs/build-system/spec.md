# Spec Delta: build-system

## Purpose

Defines the reproducible way Halo is generated, built, signed, tested, linted and checked, on the dev machine and in CI, including the toolchain and dependency pins and the module boundaries every later change must keep.

## ADDED Requirements

### Requirement: Language model engine pins
`Packages/HaloML/Package.swift` SHALL pin mlx-swift 0.31.4, mlx-swift-lm 3.31.4, swift-transformers 1.4.0 and swift-jinja 3.2.1 exactly, and only `HaloLLMEngine` SHALL depend on mlx-swift-lm, swift-transformers and swift-jinja. `HaloLLM.xpc` SHALL be the only bundle that links them and the only bundle containing MLX's Metal library.

#### Scenario: Pins in the manifest
- **WHEN** `Packages/HaloML/Package.swift` and `Package.resolved` are read
- **THEN** they show exactly those four versions

#### Scenario: Metal library placement
- **WHEN** `make smoke` runs on a built app
- **THEN** check 7 finds MLX's `default.metallib` only inside `HaloLLM.xpc`, and check 12 finds no `MLXLMCommon`, `Tokenizers` or `Jinja` symbols in the app or `HaloSpeech.xpc`

### Requirement: Engine imports stay in the engine
No manifest other than `Packages/HaloML/Package.swift` SHALL name swift-transformers or swift-jinja, and no Swift file outside `HaloLLMEngine` and its tests SHALL import `Tokenizers`, `Jinja`, `MLXLMCommon` or `MLXLLM`; `make lint` SHALL fail when one does.

#### Scenario: Tokenizer import in the speech engine
- **WHEN** a file under `Packages/HaloML/Sources/HaloSpeechEngine` imports `Tokenizers`
- **THEN** lint guard 5 reports it and `make lint` fails

### Requirement: Only the app reaches Hugging Face
No Swift file outside `Packages/HaloModels` SHALL import a `HuggingFace` module or swift-transformers' `Hub` module, and `make lint` SHALL fail when one does.

#### Scenario: Hub import in the engine
- **WHEN** a file under `Packages/HaloML` imports `Hub`
- **THEN** lint guard 6 reports it and `make lint` fails

### Requirement: Opt-in GPU tests
Tests that evaluate MLX on the GPU SHALL run only when `HALO_GPU_TESTS=1` reaches the test process (as `TEST_RUNNER_HALO_GPU_TESTS=1`); MLX tests in a default `make test` SHALL use MLX's CPU device, and no workflow SHALL set the variable.

#### Scenario: Default run skips the GPU spike
- **WHEN** `make test` runs without the variable
- **THEN** the no-copy buffer suite is reported as skipped

### Requirement: Opt-in language model tests
`make test` and CI SHALL run without loading any language model. Tests that load real language models SHALL run only when `HALO_LLM_MODEL_TESTS=1` reaches the test process (as `TEST_RUNNER_HALO_LLM_MODEL_TESTS=1`), SHALL read models only from the installed store without writing to it or downloading, and no workflow SHALL set that variable.

#### Scenario: Default test run
- **WHEN** `make test` runs without the variable on a Mac with a tier default installed
- **THEN** the real-model language suite is reported as skipped and no weights are read

#### Scenario: CI configuration
- **WHEN** the workflow files under `.github/workflows/` are read
- **THEN** none sets `HALO_LLM_MODEL_TESTS`, `TEST_RUNNER_HALO_LLM_MODEL_TESTS`, `HALO_GPU_TESTS` or `TEST_RUNNER_HALO_GPU_TESTS`

### Requirement: Maintainer catalog target
The Makefile SHALL provide `make catalog`, which builds the Debug app with Swift `-O` and C and C++ `-Os` optimization and runs the language model service's gate runner over the installed tier defaults, writes `App/Resources/ModelCatalog.json` and lints it. CI SHALL NOT run it.

#### Scenario: Debug-only runner absent from Release
- **WHEN** a Release build's `HaloLLM` binary is searched for the gate runner's argument names
- **THEN** none is found

#### Scenario: Catalog target listed
- **WHEN** `make docs-check` runs
- **THEN** the `catalog` target named in CLAUDE.md exists in the Makefile
