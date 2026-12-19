## Context

Halo pins mlx-swift 0.31.4 (`dc43e62d7055353c7f99fa071a4e71d29dfddc44`), mlx-swift-lm 3.31.4 (`bd4b7434e6bdb588c7ef55706ff8904cb7fd4c57`), and the MLX core gitlink `ce45c52505c8158ea48d2a54e8caae05efd86bfe`. Recent official MLX Swift releases require a newer Swift toolchain. GitHub Actions run 48869261501 verifies a different toolchain and graph. The focused Xcode 26 proof verified core fixes `a3a610bb890ef3ebabbce8dd019328517ec5bc98` and `1fd565f699df298424892001a14b069ae15b11c3` as the combined patch with SHA-256 `ad1af83797b7c38305d13a049e0ee735485ca6cec3c29784a40d722a5856f797`.

## Goals / Non-Goals

Preserve the supported Make build and test interface and exact Xcode 26 dependency versions. Keep this change scoped to the source preparation required for Capture's full sanitizer gate. Direct IDE builds with an independent package cache and the Xcode 27 toolchain rollout are separate changes.

## Decisions

1. Commit the three-file backport, attribution and expected source hashes. Use an isolated directory keyed by the dependency lock, patch and the selected Xcode version and build number. Resolve in the final path because SwiftPM may write absolute Git object alternates. Use frozen resolution and verify the wrapper and LM revisions, the wrapper's core gitlink, the actual core checkout and the source hashes. Publish an atomic verification marker after preparation and recheck the source on each invocation. Accept pristine or exactly prepared input and distinguish interrupted first preparation from unexpected changes. Keep regular `make resolve` and its ordinary `.spm` independent.
2. Route `make build`, `make test` and `make test-tsan` through one mandatory preparation command. Serialize shared preparation and output paths across all mutations, including signer-dependent service cleanup, result replacement, compilation, signer stamps and verification. Preserve test selection, optimization and signing settings. Reject overrides of the prepared package path and frozen resolver flags before side effects. Keep run, snapshots, catalog and G0 on the guarded build entry. The release-pipeline composition applies the same validated backport through the entry points below.
3. Store compact hashes for the locked and patched sources, compiler dependency records, both test summaries and sanitizer linkage. Confirm the compiled source path on a clean build and associate warm objects with that compiler evidence. Start hosted verification with an empty prepared directory. Only add a shared cache after proving its entries can relocate safely. The alternate matrix is diagnostic evidence for its own toolchain and dependency graph.

## Release-pipeline composition

- Route `release-lane-build` and `release-lane-archive` through the same patch preparation as normal builds. Preserve the unsigned Debug, Release and Distribution fixtures, the `Distribution` archive scheme and its arm64 and compiler-condition settings. Exercise the effective compiler dependencies in each lane, including the archive's intermediates path.
- Route the hosted peer's `build-for-testing` in `Scripts/release_fixtures.py` through the prepared source and verify the compiler receipt before accepting the host and engine test bundle fingerprints. Preserve the existing test plan and its later `test-without-building` invocation.
- For `release-offline`, retain `Scripts/release_preflight.py`'s byte verification of the pristine copied cache and its relocation of SwiftPM Git alternates. Apply and verify the backport in the private copied cache after pristine verification and before compiling its Distribution archive. Bind the backport and compiler evidence to the existing non-promotable receipt. The offline lane still denies network and leaves the warmed cache and tracked lock untouched.
- Preserve release source binding by including the backport files and its preparation code among checked build inputs. Use the existing private offline stage for preparation and evidence so the outer sandbox does not need another writable location. Exercise refusal on a changed input, a mismatched compiler path or a missing offline package. Verify the signing and launch behavior of each release fixture entry point.

## Risks / Trade-offs

- SwiftPM can reset a checkout after resolution. Verify the effective source after compilation and gate success on compiler evidence in qualification. A lock protects invocations that share a preparation directory.
- Release and fixture scripts have independent invocation paths on the release-pipeline branch. Verify those when composing that branch before signing a distribution archive.
- A declared immutable fork would also cover independent IDE workspaces. It requires published wrapper and core revisions and a compatible LM dependency that resolves to the same wrapper. Remove the overlay through an OpenSpec update once a supported immutable dependency or a qualified toolchain upgrade is available.

## Retired patch

upgrade-llm-engine D4 (2026-12-18): the pinned MLX core (0.32.5) contains both fixes, so the patch, its provenance file and the patching step are gone. The isolated package directory, the source and compiler checks, the locks and the flag rules stay, in `Scripts/mlx_sources.py` and `Scripts/mlx-sources.json`.
