# Tasks

## 1. Capture and persistence

- [x] 1.1 Add a small grouping decision to the successful insertion path. Verify same-field and different-field inserts, confirmed final focus after cleanup, token eviction, process change, cancellation, secure fields and unverified insertion outcomes.
  - Signed `3b54fd1a` used the production insertion controller and live accessibility writer with two owned fields in a separate AppKit process. The first two verified insertions shared a group, the second field created its own, and returning to the first field created a new group after the interruption. Each expected transcript and recording survived reopening the encrypted fixture library.
  - `DictationHistorySinkTests` holds cleanup after reading field A, switches focus to field B in the same window, and records three verified outcomes with groups A, B, B. The test fails when history is given the original field for the middle insertion.
- [ ] 1.2 Add the nullable group ID in the migration slot assigned by the data integration owner. Verify migration from a populated encrypted library, reopening, individual edit and deletion, and continued search and playback of unchanged rows.

## 2. History presentation

- [ ] 2.1 Keep groups within the existing day buckets and active filters. Verify same-field adjacency, a different field between matches, midnight, filtered members, a singleton, and keyboard navigation into each child. Reconcile navigation with the current Time Views candidate.
  - An encrypted-store regression uses fixed UUIDs that would split the pair under the old sort. Both one-row and two-row pages retain the confirmed pair across reopen, and the view gives the pair consecutive ordinals. A populated v10 fixture preserves the original order of legacy ties alongside new fractional timestamps.
- [ ] 2.2 Review light and dark whole-window captures of mixed grouped and individual entries. In synthetic TextEdit or scratch browser pages, verify that two fields in one window stay separate and two inserts in the same field are grouped. Run the touched package and hosted suites and strict OpenSpec validation.
  - The signed snapshot pair at `3b54fd1a` covers the grouped Notes entries and standalone rows in both appearances. The rail position includes the ledger's content inset, keeping it clear of both timestamp glyphs. The separately launched AppKit fixture verified the live insertion path.
  - Signed `cac8a263` verified single-click and keyboard opening of individual entries, Copy, exact audio playback, correction, canceled and confirmed deletion, and encrypted reopen. Signed `e27f5275` verified four actual typed insertions into two distinct fields in one isolated Brave window, then checked the exact groups, transcripts, recordings, and order after reopen. App and package product paths in both runs matched `c23c5a43`. The composed candidate retains those product paths. Hosted acceptance remains open. [Member actions](https://github.com/camkeith/halo/issues/46#issuecomment-7619505848) · [Browser insertion](https://github.com/camkeith/halo/issues/46#issuecomment-7620420595)
