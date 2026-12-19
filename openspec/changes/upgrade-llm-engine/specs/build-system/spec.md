# Spec Delta: build-system

## MODIFIED Requirements

### Requirement: Language model engine pins
`Packages/HaloML/Package.swift` SHALL pin mlx-swift 0.33.1, swift-transformers 1.4.0 and swift-jinja 3.3.0 exactly, and mlx-swift-lm by a full commit until a release contains every architecture Halo uses. Only `HaloLLMEngine` SHALL depend on mlx-swift-lm, swift-transformers and swift-jinja. `HaloLLM.xpc` SHALL be the only bundle that links them and the only bundle containing MLX's Metal library. `EngineVersion.current` SHALL name the same pins, with the commit for a revision pin.

#### Scenario: Pins in the manifest
- **WHEN** `Packages/HaloML/Package.swift`, `Package.resolved` and `EngineVersion.current` are read
- **THEN** they name the same four pins

#### Scenario: Metal library placement
- **WHEN** `make smoke` runs on a built app
- **THEN** check 7 finds MLX's `default.metallib` only inside `HaloLLM.xpc`, and check 12 finds no `MLXLMCommon`, `Tokenizers` or `Jinja` symbols in the app or `HaloSpeech.xpc`

### Requirement: Verified MLX backport source
Supported MLX build and test entry points SHALL use the pinned package graph in an isolated package directory, unmodified. The MLX core revision SHALL contain the scheduler and allocator fixes named in `Scripts/mlx-sources.json`.

#### Scenario: Fresh and reused package directories
- **WHEN** an MLX-bearing Make build or test runs with a fresh or reused package directory
- **THEN** it verifies the locked MLX package revisions, the core submodule revision and the hashes of the sources those fixes touch
- **AND** every invocation records the verified revisions, the source hashes and the compiled source directory

#### Scenario: Unexpected package contents
- **WHEN** the prepared source has an unexpected revision or any change
- **THEN** the command fails before building and leaves the ordinary package cache and dependency lock unchanged

#### Scenario: Interrupted frozen resolution
- **WHEN** SwiftPM has recorded the pinned package checkouts but left the verified MLX gitlink uninitialized
- **THEN** the next invocation restores that gitlink in the isolated tree
- **AND** an uninitialized checkout with unrelated contents is preserved and the invocation fails

#### Scenario: Sources that share a base name
- **WHEN** Xcode adds a hash to the object names of sources with the same base name
- **THEN** the build finds the compiler record of each checked source and fails when one is missing or came from another checkout

#### Scenario: Unsupported Xcode action
- **WHEN** a guarded Make entry receives an Xcode query, dry run or additional action
- **THEN** it fails before changing prepared sources, existing products or compiler and signer records

#### Scenario: Concurrent invocations
- **WHEN** two builds use the same prepared package directory
- **THEN** preparation and compilation cannot overlap in a way that exposes a partially prepared checkout to either build
