# Spec Delta: build-system

## Purpose

Defines the reproducible way Halo is generated, built, signed, tested, linted and checked, on the dev machine and in CI, including the toolchain and dependency pins and the module boundaries every later change must keep.

## ADDED Requirements

### Requirement: Hub client confinement guard
`make lint` SHALL fail when a package manifest other than `Packages/HaloModels/Package.swift` names `swift-huggingface`, when a Swift file outside `Packages/HaloModels` imports a `HuggingFace` module, or when a Swift file under `Services/` imports `HaloModels`. Each failure SHALL name the file and line.

#### Scenario: Hub import in a service
- **WHEN** a Swift file under `Services/HaloLLM/` contains `import HuggingFace`
- **THEN** `make lint` exits non-zero and prints `FAIL hubConfinement` with that file

#### Scenario: Access-level import
- **WHEN** a Swift file under `Services/` contains `internal import HaloModels`, or a Swift file outside `Packages/HaloModels` contains `public import HuggingFace`
- **THEN** `make lint` exits non-zero and prints `FAIL hubConfinement` with that file

#### Scenario: Clean tree
- **WHEN** only `Packages/HaloModels` names and imports the Hub client
- **THEN** the guard prints `ok hubConfinement`

### Requirement: Network tests are opt-in
`make test` and CI SHALL run without network access to Hugging Face and SHALL never download a model. Tests that contact Hugging Face SHALL run only when `HALO_NETWORK_TESTS=1` is set, SHALL download at most a few megabytes, never a weight file, and SHALL write only to a temporary directory they remove.

#### Scenario: Default test run
- **WHEN** `make test` runs without `HALO_NETWORK_TESTS`
- **THEN** the network suites are reported as skipped and no request reaches `huggingface.co`

#### Scenario: CI configuration
- **WHEN** the workflow files under `.github/workflows/` are read
- **THEN** none sets `HALO_NETWORK_TESTS`
