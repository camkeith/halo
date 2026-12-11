## Why

The default Xcode 26.0.1 Capture test scheme exposed unsynchronized access in the MLX scheduler and Metal allocator. The two upstream fixes passed four focused ThreadSanitizer invocations when backported to the shipping MLX revision. The complete Xcode 27.2 matrix passed on a newer dependency graph. Capture still needs a reproducible fix and full verification on the pinned toolchain.

## What Changes

- Prepare the immutable upstream source plus an audited three-file backport for each supported MLX build and test entry point.
- Verify the resolved package revisions, MLX submodule revision, and exact patch before building. Verify that the compiler used the prepared source.
- Qualify the complete Capture scheme in plain and sanitizer modes and verify the signed Release bundle and Metal library placement.

## Capabilities

### New Capabilities

### Modified Capabilities

- `build-system`: Define the verified source preparation for the pinned MLX dependency in Make targets and CI.

## Impact

The Halo build wrapper, pinned source, CI caches, dependency provenance and build documentation change. Xcode 26.0.1, the macOS deployment target, the exact package versions and model policy stay fixed. Tracking issue is #86 and the Capture integration candidate is #49.
