## 1. Prepare the pinned source

- [x] 1.1 Record the two upstream fixes, original and patched hashes, wrapper and LM revisions, and the MLX core gitlink. Verify the committed patch changes only the scheduler and allocator files.
- [x] 1.2 Implement frozen resolution and verified application in an isolated package directory. Test fresh, reused, interrupted, partial, tampered and concurrent invocations, including shared output paths and a no-op incremental build. Verify the ordinary cache and lock remain byte-identical.
- [ ] 1.3 Route each supported MLX-bearing Make entry through the same preparation and output-mutation scope. Verify normal build settings and result files, supported overrides, selected Xcode version keying and clean hosted builds. Verify release-pipeline composition before distribution.

Local fixtures verified fresh, warm, interrupted, partial and modified source, two toolchain keys sharing outputs, signer and result handling, frozen-option refusal and compiler evidence on a no-op build. Recovery fixtures cover a SwiftPM state file saved before the final checkout, and reject a changed pin or modified source before retry. Output overrides that could reuse stale compiler evidence are rejected before preparation, including alternate object roots and xcconfig files. The exact three-file patch also applied cleanly to the original upstream blobs, matching all six hashes. Task 1.3 still needs an actual hosted build and release-pipeline composition.

Architecture fixtures verify that contradictory architecture and platform overrides, including extra destinations, cannot reuse stale arm64 compiler records or mutate prepared outputs. Supported optimization, test selection, signing, parallelism, arm64 settings and absolute MacOSX SDK paths remain accepted. These are local fixture checks, not hosted build qualification.

The preparation regressions also exercise all outer checkouts present with an empty MLX gitlink. A pinned local Xcode 26.0.1 probe confirmed that frozen resolution can reuse the wrapper without initializing the gitlink. Recovery restores only the verified, empty gitlink and refuses unrelated contents. Query, dry-run and extra action arguments are refused before changing warm artifacts. Nine build-driver tests passed, including supported build settings, parallelism and test selection.

## 2. Qualify the Capture candidate

- [x] 2.1 Independently review the exact applied files and verify compiler dependency paths and sanitizer linkage. Run the original Generator and Loader CPU regressions twice each with zero skips and zero race reports.
  Verified on Capture `b5521f734a5b6c0aee351abc111acab3d68a1380` with macOS 26.1 and Xcode 26.0.1. The reviewed patch, all 14 pin revisions, compiler dependency and TSan instrumentation evidence, signed bundles and selected test binary were checked. Two package-only runs each passed the original Generator iterator test and three HaloLoader CPU regressions with zero skips or race reports. The generated full plan is retained for task 2.2.
- [ ] 2.2 Verify the complete plain and ThreadSanitizer matrix from the same current Capture revision on Xcode 26.0.1. Retain exact revision, coverage, sanitizer and dependency provenance evidence.
- [ ] 2.3 Verify the signed Release build and Metal library placement. Update #86 with the shipping dependency proof and carry the separate Capture hardware gates on #49 and the Capture task ledger. Retire temporary artifacts after retaining compact verified receipts.
