## ADDED Requirements

### Requirement: Verified MLX backport source

Supported MLX build and test entry points SHALL use the pinned package graph with the audited scheduler and allocator backport applied in an isolated package directory.

#### Scenario: Fresh and reused package directories

- **WHEN** an MLX-bearing Make build or test runs with a fresh or reused package directory
- **THEN** it verifies the locked MLX package revisions and the core submodule revision, applies the exact committed patch if the checkout is pristine, and verifies the hashes of the prepared sources
- **AND** every invocation records the verified revisions, patch hash and compiled source directory

#### Scenario: Unexpected package contents

- **WHEN** the prepared source has an unexpected revision, partial patch or unrelated change
- **THEN** the command fails before building and leaves the ordinary package cache and dependency lock unchanged

#### Scenario: Interrupted frozen resolution

- **WHEN** SwiftPM has recorded the pinned package checkouts but left the verified MLX gitlink uninitialized
- **THEN** the next invocation restores that gitlink in the isolated tree before applying the backport
- **AND** an uninitialized checkout with unrelated contents is preserved and the invocation fails

#### Scenario: Unsupported Xcode action

- **WHEN** a guarded Make entry receives an Xcode query, dry run or additional action
- **THEN** it fails before changing prepared sources, existing products or compiler and signer records

#### Scenario: Concurrent invocations

- **WHEN** two builds use the same prepared package directory
- **THEN** preparation and compilation cannot overlap in a way that exposes a partially prepared checkout to either build

### Requirement: Capture backport verification

Halo SHALL verify the MLX backport through the complete Capture test scheme on its pinned toolchain.

#### Scenario: Clean verification on the pinned toolchain

- **WHEN** a clean Capture candidate is qualified for release
- **THEN** the complete plain and ThreadSanitizer suites pass, the repeated Generator and Loader regressions run without skips or race reports, and compiler dependency records identify the prepared source
- **AND** the signed Release smoke check locates MLX's Metal library only inside `HaloLLM.xpc`
