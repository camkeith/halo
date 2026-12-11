## 1. Prepare the pinned source

- [x] 1.1 Record the two upstream fixes, original and patched hashes, wrapper and LM revisions, and the MLX core gitlink. Verify the committed patch changes only the scheduler and allocator files.
- [x] 1.2 Implement frozen resolution and verified application in an isolated package directory. Test fresh, reused, interrupted, partial, tampered and concurrent invocations, including shared output paths and a no-op incremental build. Verify the ordinary cache and lock remain byte-identical.
- [ ] 1.3 Route each supported MLX-bearing Make entry through the same preparation and output-mutation scope. Verify normal build settings and result files, supported overrides, selected Xcode version keying and clean hosted builds. Verify release-pipeline composition before distribution.

Local fixtures verified fresh, warm, interrupted, partial and modified source, two toolchain keys sharing outputs, signer and result handling, frozen-option refusal and compiler evidence on a no-op build. The exact three-file patch also applied cleanly to the original upstream blobs, matching all six hashes. Task 1.3 still needs an actual hosted build and release-pipeline composition.

## 2. Qualify the Capture candidate

- [ ] 2.1 Independently review the exact applied files and verify compiler dependency paths and sanitizer linkage. Run the original Generator and Loader CPU regressions twice each with zero skips and zero race reports.
- [ ] 2.2 Verify the complete plain and ThreadSanitizer matrix from the same current Capture revision on Xcode 26.0.1. Retain exact revision, coverage, sanitizer and dependency provenance evidence.
- [ ] 2.3 Verify the signed Release build and Metal library placement. Update #86 with the shipping dependency proof and carry the separate Capture hardware gates on #49 and the Capture task ledger. Retire temporary artifacts after retaining compact verified receipts.

## 3. Compose release fixtures

- [x] 3.1 Route the unsigned layout and hosted peer entries through the same inspected backport. Verify source paths and the original layout, compile flags and signing behavior for all three configurations.
- [x] 3.2 Verify that the offline Distribution archive uses the staged backport under the existing network and write restrictions. Check the pristine warmed cache, the dependency lock and the compiled inputs before retaining the non-promotable archive. Exercise corrupt-stage and missing-input refusal.

Release fixture qualification ran at `13028bf5b017fe58089955af0eece412880843f0` on Xcode 26.0.1 (17A400) and Metal 17A324. Fresh Debug, Release and Distribution products passed all three layout inspections. HaloCore compiled for arm64 in each lane, with `HALO_DISTRIBUTION` present only in Distribution. Each retained the arm64 linker's ad hoc signature and failed strict signed-bundle verification as expected. The fresh manual ad hoc hosted build passed strict verification and bound its generated test plan, host, both test bundles and compiler receipt. Its build receipt SHA-256 was `bce53669ff20b4b74607430e5b927f081016425098426f3c7328a4fea8879914`.

Settings-only preflight and the offline archive passed on the internal volume under the original network and write sandbox. A trial on an external disk image stopped at Xcode settings before source preparation. All 9,675 entries of the warmed cache, including file modes, links and bytes, matched before and after the internal run. Its non-promotable receipt SHA-256 was `86691d131e3263197c16bd7049d733a2fd2a3d18abdaccf0a2fc1a832f0e792f`. Fresh mutable Distribution resolution reproduced all 15 pins and both verified binary artifacts.

The five preparation tests and 49 focused release tests passed, including stale ordinary objects, replaced patch and provenance, escaped compiler paths, attempted signing overrides, missing or corrupt inputs, and cache bytes hidden from Git status. Compact local evidence is in `.gstack/codex-artifacts/release-mlx-13028bf5/qualification.json` (SHA-256 `c8bd65ef9810dec8e270ca3233fcfeb4e158ae57255897ff62438a5ba4ddb4dc`).
