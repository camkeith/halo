## 1. Prepare the pinned source

- [ ] 1.1 Record the two upstream fixes, original and patched hashes, wrapper and LM revisions, and the MLX core gitlink. Verify the committed patch changes only the scheduler and allocator files.
- [ ] 1.2 Implement frozen resolution and verified application in an isolated package directory. Test fresh, reused, partial, tampered and concurrently accessed source. Verify the ordinary cache and lock remain byte-identical.
- [ ] 1.3 Route every supported MLX-bearing Make entry through the same preparation, build and verification scope. Confirm documented local, hosted and signed Release entry points use the prepared source. Verify release-pipeline composition before distribution.

## 2. Qualify the Capture candidate

- [ ] 2.1 Independently review the exact applied files and verify compiler dependency paths and sanitizer linkage. Run the original Generator and Loader CPU regressions twice each with zero skips and zero race reports.
- [ ] 2.2 Verify the complete plain and ThreadSanitizer matrix from the same current Capture revision on Xcode 26.0.1. Retain exact revision, coverage, sanitizer and dependency provenance evidence.
- [ ] 2.3 Verify the signed Release build and Metal library placement, run the existing Capture hardware gates, and update #86, #49 and the Capture task ledger with the results. Retire temporary artifacts after retaining compact verified receipts.
