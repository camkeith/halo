# Spec Delta: build-system

## Purpose

Adds the CPU-only llama.cpp build to the speech service and the checks that keep it static, CPU-only and confined, plus the make targets for the dictation load gate.

## ADDED Requirements

### Requirement: Vendored CPU-only llama.cpp
The repository SHALL contain llama.cpp tag `b12887` (commit `e89795bf78b5642f851d208c18e80de01eabbc3a`) as a source drop in `Packages/HaloML/Vendor/LlamaCPU/` (a local package named `LlamaCPU` with one target `CLlama` and an explicit module map over one public C header directory), produced only by `Scripts/vendor-llama.sh`, which verifies the commit and contains no generated unity file and no absolute path into its temporary clone.

#### Scenario: Vendor script verifies the commit
- **WHEN** `Scripts/vendor-llama.sh` clones a tag whose commit is not `e89795bf78b5642f851d208c18e80de01eabbc3a`
- **THEN** it exits non-zero and changes nothing in the vendor tree

### Requirement: llama.cpp build properties
The build SHALL compile the vendored llama.cpp with optimization in every configuration, with the CPU weight-repacking path, no GPU backend and no dynamically loaded backend, and SHALL link it statically into `HaloSpeech.xpc` only. The build and CI SHALL NOT run CMake or download llama.cpp.

#### Scenario: Backend features
- **WHEN** the llama.cpp runtime test reads the system info
- **THEN** it reports `DOTPROD = 1`, `REPACK = 1` and `LLAMAFILE = 1` and exactly one backend device, of type CPU

#### Scenario: CI build
- **WHEN** CI runs `make build` on a clean checkout
- **THEN** llama.cpp is compiled from the committed sources with no network access and no CMake

### Requirement: llama.cpp smoke check
`make smoke` SHALL fail when any bundle Mach-O contains a ggml Metal symbol, when the app binary, its Debug dylib or `HaloLLM.xpc` defines `llama_process` or `ggml_init`, when any `.so`, `libggml*` or `libllama*` file is in the bundle, or, in a Debug build whose `HaloSpeech` image has the symbol, when `ggml_vec_dot_q4_K_q8_K` contains no `sdot` instruction.

#### Scenario: Smoke on a Debug build
- **WHEN** `make smoke` runs on a Debug build of this change
- **THEN** check 17 `llama-confinement` passes along with checks 1 to 16

#### Scenario: A loose backend bundle
- **WHEN** a `libggml-cpu.so` file is placed inside a copy of the built app and `make smoke` checks that copy
- **THEN** check 17 fails and names the file

### Requirement: llama.cpp lint guard
`make lint` SHALL fail when a manifest other than `Packages/HaloML/Package.swift` and the vendored manifest names the vendored package, or when a Swift file outside `HaloSpeechEngine` and its tests imports `CLlama`.

#### Scenario: Import outside the engine
- **WHEN** a Swift file in `Packages/HaloPlatform` imports `CLlama`
- **THEN** `make lint` fails guard 5

### Requirement: Dictation load gate targets
The Makefile SHALL provide `make g0`, which builds Debug with Swift optimization, synthesizes the fixtures, runs the Debug fixture feed in Halo and prints the gate report, failing when the gate fails; and `make g0-check`, which tests the report's percentiles and each gate clause on in-memory cases and committed sample data without building or launching the app. CI SHALL run `make g0-check`.

#### Scenario: Offline check
- **WHEN** `make g0-check` runs on a machine without a Halo build
- **THEN** it exits 0 after checking the nearest-rank percentile, that 199 pairs, a p95 of 501 ms, a background step p99 of 151 ms and a p50 ratio of 1.06 each fail, that a ratio of exactly 1.05 passes, and that the passing sample passes and the failing sample fails

### Requirement: Opt-in model and latency suites
The real-model cleanup harness SHALL run only when `TEST_RUNNER_HALO_MODEL_TESTS=1` is set, and its latency assertions only when `TEST_RUNNER_HALO_CLEANUP_LATENCY=1` is also set; CI SHALL set neither, and `make test` SHALL need no model, no network and no download.

#### Scenario: CI test run
- **WHEN** CI runs `make test`
- **THEN** the rule harness and the llama.cpp backend test run and the model harness is skipped
