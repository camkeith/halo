# Tasks: add-change-journal

Conventions for every task:

- Run commands from the repo root of this worktree: `cd "$(git rev-parse --show-toplevel)"`. The branch is `feature/add-change-journal`. Never switch branches, rebase, or stash. Never use `git add -A` or `git add .`. Stage explicit paths. Never touch `.claude/settings.local.json`, and never touch the notwsprflow checkout or any other worktree.
- Do not edit `Packages/HaloData/Sources/HaloData/Migrations/v1.sql`.
- Build and check only through `make` (`make build`, `make smoke`, `make test`, `make lint`, `make docs-check`, `make test-core`, `make generate`). `swift test --package-path Packages/HaloData` is allowed. Never `swift test` for `Packages/HaloML`. Never call `xcodebuild` except through `make`. Run Python as `/usr/bin/python3 -I`.
- A suite verify counts only if its output has a line matching `Suite "?<Suite>"? passed` and no line matching `failed`. Use the command printed on that task.
- A `make test` verify counts only if `xcrun xcresulttool get test-results summary --path build/Test.xcresult` shows `"result" : "Passed"` and `"failedTests" : 0`.
- Do not launch Halo with `make run`, `make snapshots`, or `open`. Do not request a permission, run `tccutil`, or deploy. `make test` in task 12.1 is the only app launch, and it is the existing test host. Tests use a temporary directory and `MemoryKeyStore`. No test uses the network, calls `SecItemAdd`, or writes the real Application Support root.
- No em dashes in source, docs, or commit messages. Do not log the database key, the recovery secret, a note body, or a note title.
- References: decisions D1 to D11 and risks K1 to K11 in `design.md`. Requirements are in `specs/change-journal/spec.md` and `specs/note-history/spec.md`.

## 1. Preflight

- [x] 1.1 Confirm the branch and the frozen v1 file. Verify: `test "$(git branch --show-current)" = feature/add-change-journal && test "$(shasum -a 256 Packages/HaloData/Sources/HaloData/Migrations/v1.sql | awk '{print $1}')" = f06dcfa3ff974a43a170288d74ac5f830a48e25d14e04e37ad8cf3565da554f7 && test -z "$(git diff -- Packages/HaloData/Sources/HaloData/Migrations/v1.sql)"`

## 2. Migration v2

- [x] 2.1 Add `Migrations/v2.sql` and register `v2` after `v1` (D1). Do not edit `v1.sql`. Update `MigrationTests` so the identifier list is `v1` then `v2`, the v1 digest stays pinned, and a new assertion pins the v2 digest. Record that v2 digest under design.md "Dependency pins". Opening twice still does not duplicate a dictation row. Verify: `git diff --exit-code -- Packages/HaloData/Sources/HaloData/Migrations/v1.sql && mkdir -p build && swift test --package-path Packages/HaloData --filter MigrationTests 2>&1 | tee build/MigrationTests.log; grep -E 'Suite "?MigrationTests"? passed' build/MigrationTests.log && ! grep -E '(Test|Suite) .* failed' build/MigrationTests.log`

- [x] 2.2 Keep the existing note, dictation, and meeting writes working after the new columns (D4, D11, K2). `insertNote` may already create a version if task 4.1 has landed; if it has not, this task only proves the migration does not break v1 writes. Verify: `mkdir -p build && swift test --package-path Packages/HaloData --filter 'WriteSearchTests|OpenTests|RetentionTests' 2>&1 | tee build/V1StillPasses.log; grep -E 'Suite "?WriteSearchTests"? passed' build/V1StillPasses.log && grep -E 'Suite "?OpenTests"? passed' build/V1StillPasses.log && grep -E 'Suite "?RetentionTests"? passed' build/V1StillPasses.log && ! grep -E '(Test|Suite) .* failed' build/V1StillPasses.log`

## 3. Section manifests

- [x] 3.1 Implement the split, SHA-256 address, LZFSE compress and decompress, ref counts, and `section_seen` (D2, D3, K1). `SectionManifestTests` covers the long-heading round trip (more than 8192 UTF-8 bytes after the heading, stored as more than one section), the one-piece body (`# a`, a newline, and 4097 bytes of 0x01), two notes sharing one body, a raw note delete leaving no blob for that body, a shared blob surviving one note's purge, the last reference deleting the blob, a stable `section_seen` time, a second note's own time, and no zero `ref_count`. Verify: `mkdir -p build && swift test --package-path Packages/HaloData --filter SectionManifestTests 2>&1 | tee build/SectionManifestTests.log; grep -E 'Suite "?SectionManifestTests"? passed' build/SectionManifestTests.log && ! grep -E '(Test|Suite) .* failed' build/SectionManifestTests.log`

- [x] 3.2 Backfill one baseline version for a note row that has none, without changing `note.body`, and do nothing on a second run (D4). Put this in `SectionManifestTests` or `MigrationTests`. Verify: `mkdir -p build && swift test --package-path Packages/HaloData --filter 'SectionManifestTests|MigrationTests' 2>&1 | tee build/Backfill.log; grep -E 'Suite "?SectionManifestTests"? passed' build/Backfill.log && grep -E 'Suite "?MigrationTests"? passed' build/Backfill.log && ! grep -E '(Test|Suite) .* failed' build/Backfill.log`

## 4. Change sets and field changes

- [x] 4.1 Journal `insertNote` and a body edit (D4). `ChangeSetTests` asserts one version on insert, no change set for a dictation insert, a body token absent from `change_set` and `change_field`, a title-only edit that does not increase `SUM(stored_bytes)`, and a stored message that keeps its template key and contains neither the old nor the new title. Rendering includes the live title and, after purge, does not include the old title. Verify: `mkdir -p build && swift test --package-path Packages/HaloData --filter ChangeSetTests 2>&1 | tee build/ChangeSetTests.log; grep -E 'Suite "?ChangeSetTests"? passed' build/ChangeSetTests.log && ! grep -E '(Test|Suite) .* failed' build/ChangeSetTests.log`

- [x] 4.2 Re-run the v1 write suite now that insert goes through the journal (K2). Verify: `mkdir -p build && swift test --package-path Packages/HaloData --filter WriteSearchTests 2>&1 | tee build/WriteSearchTests.log; grep -E 'Suite "?WriteSearchTests"? passed' build/WriteSearchTests.log && ! grep -E '(Test|Suite) .* failed' build/WriteSearchTests.log`

## 5. Taint

- [x] 5.1 Store UTF-16 run lists and enforce the commit rules (D5, K5). `TaintTests` covers `A😀B` offsets 1 and 3, a run past the end that writes nothing, an agent empty list on tainted text that writes nothing, an owner edit that splits a third-party run, an owner insertion labeled third-party, an owner clear of a middle span, and an agent clear that writes nothing. Verify: `mkdir -p build && swift test --package-path Packages/HaloData --filter TaintTests 2>&1 | tee build/TaintTests.log; grep -E 'Suite "?TaintTests"? passed' build/TaintTests.log && ! grep -E '(Test|Suite) .* failed' build/TaintTests.log`

## 6. Undo

- [x] 6.1 Implement three-way body undo, title compare-and-swap, and undo by `turn_id` (D6, K4). `UndoTests` covers `alpha\n` to `alpha\nbeta\n` and back, the owner line `gamma\n` surviving that undo, a same-line owner edit that is kept, a title restore, a later title that is kept, one change set that reverts the body and keeps a later title, a two-edit turn returning to `alpha\n`, and a different turn's note staying put. Verify: `mkdir -p build && swift test --package-path Packages/HaloData --filter UndoTests 2>&1 | tee build/UndoTests.log; grep -E 'Suite "?UndoTests"? passed' build/UndoTests.log && ! grep -E '(Test|Suite) .* failed' build/UndoTests.log`

- [x] 6.2 Carry taint through that merge (D5, D6). Extend `TaintTests` or `UndoTests`: an agent third-party insertion plus an owner first-party line undoes to the owner line still first-party, and a restored span takes the earlier version's label. Verify: `mkdir -p build && swift test --package-path Packages/HaloData --filter 'UndoTests|TaintTests' 2>&1 | tee build/UndoTaint.log; grep -E 'Suite "?UndoTests"? passed' build/UndoTaint.log && grep -E 'Suite "?TaintTests"? passed' build/UndoTaint.log && ! grep -E '(Test|Suite) .* failed' build/UndoTaint.log`

## 7. Trash, Delete now, and retention

- [x] 7.1 Implement Trash, restore, the 30 day purge, and Delete now (D7). `TrashTests` uses `2026-01-01T00:00:00Z`, `2026-01-30T23:59:59Z`, and `2026-01-31T00:00:00Z`. Search hides a trashed note and shows it after restore. Delete now does not come back through restore. An untrashed note created on 1 January is readable on 31 January. A dictation expiry writes no change set. Verify: `mkdir -p build && swift test --package-path Packages/HaloData --filter 'TrashTests|RetentionTests' 2>&1 | tee build/TrashTests.log; grep -E 'Suite "?TrashTests"? passed' build/TrashTests.log && grep -E 'Suite "?RetentionTests"? passed' build/TrashTests.log && ! grep -E '(Test|Suite) .* failed' build/TrashTests.log`

- [x] 7.2 Purge overrides an agent pin (D7). `TrashTests` includes an agent change inside `pin_until` whose note is deleted now: Undo reports a skip, and the agent token is absent from `section_blob`. Verify: `mkdir -p build && swift test --package-path Packages/HaloData --filter TrashTests 2>&1 | tee build/PinPurge.log; grep -E 'Suite "?TrashTests"? passed' build/PinPurge.log && ! grep -E '(Test|Suite) .* failed' build/PinPurge.log`

## 8. Derived data, remove from history, and the purge scan

- [x] 8.1 Add the registry and the journal handler (D9, K9). `DerivedDataTests` registers a handler that records the note id, purges, and sees that call. A handler that throws leaves the body readable. Remove from history keeps the current body, drops an older unique token from every remaining version, and Undo of that change reports a skip. Verify: `mkdir -p build && swift test --package-path Packages/HaloData --filter DerivedDataTests 2>&1 | tee build/DerivedDataTests.log; grep -E 'Suite "?DerivedDataTests"? passed' build/DerivedDataTests.log && ! grep -E '(Test|Suite) .* failed' build/DerivedDataTests.log`

- [x] 8.2 Add the standing purge scan (D7, K3, K9). `PurgeScanTests` follows add-local-store D7: commit the purge, `wal_checkpoint(TRUNCATE)` with both frame counts at 0, list every application table in `sqlite_master`, read every text column, and walk decrypted pages including freelist pages. The unique token is absent. A tombstone row may remain and must not contain the token. Verify: `mkdir -p build && swift test --package-path Packages/HaloData --filter PurgeScanTests 2>&1 | tee build/PurgeScanTests.log; grep -E 'Suite "?PurgeScanTests"? passed' build/PurgeScanTests.log && ! grep -E '(Test|Suite) .* failed' build/PurgeScanTests.log`

## 9. Thinning and the storage cap

- [x] 9.1 Implement the horizon and agent pins (D8, K6). `ThinningTests` uses the absolute instants in D8, including the young pair, the hour fixture, the day fixture, the agent version kept at `2026-02-24T00:00:00Z`, and the same pair expired at `2027-01-15T12:00:00Z`. An expired owner undo does not change the current body. Verify: `mkdir -p build && swift test --package-path Packages/HaloData --filter ThinningTests 2>&1 | tee build/ThinningTests.log; grep -E 'Suite "?ThinningTests"? passed' build/ThinningTests.log && ! grep -E '(Test|Suite) .* failed' build/ThinningTests.log`

- [x] 9.2 Implement the report and the cap (D8, K7, K11). `StorageCapTests` asserts a nil cap of `2147483648`, drops an unpinned non-current version when the measured cap is below the combined blobs and at least the pinned blobs, and leaves a pinned version in place with `overCap` set when the pinned blobs alone exceed the cap. Thinning frees `stored_bytes` for a blob whose last reference went away and leaves no `ref_count` of 0. Verify: `mkdir -p build && swift test --package-path Packages/HaloData --filter StorageCapTests 2>&1 | tee build/StorageCapTests.log; grep -E 'Suite "?StorageCapTests"? passed' build/StorageCapTests.log && ! grep -E '(Test|Suite) .* failed' build/StorageCapTests.log`

## 10. As of and recovery

- [x] 10.1 Implement as-of reads (D10). `AsOfTests` reads the earlier body between two versions, returns nil before the first version, reads a trashed note, and returns nil after purge. Verify: `mkdir -p build && swift test --package-path Packages/HaloData --filter AsOfTests 2>&1 | tee build/AsOfTests.log; grep -E 'Suite "?AsOfTests"? passed' build/AsOfTests.log && ! grep -E '(Test|Suite) .* failed' build/AsOfTests.log`

- [x] 10.2 Prove recovery unlock still reads note versions (D10). `JournalRecoveryTests` removes the memory-store keys, unlocks with the secret, and reads the current body and an as-of of the earlier version. A wrong secret writes no key and leaves the database file bytes unchanged. Verify: `mkdir -p build && swift test --package-path Packages/HaloData --filter 'JournalRecoveryTests|RecoveryTests' 2>&1 | tee build/JournalRecovery.log; grep -E 'Suite "?JournalRecoveryTests"? passed' build/JournalRecovery.log && grep -E 'Suite "?RecoveryTests"? passed' build/JournalRecovery.log && ! grep -E '(Test|Suite) .* failed' build/JournalRecovery.log`

## 11. Docs

- [x] 11.1 Update `Packages/HaloData/CLAUDE.md` so the public journal types, migration `v2`, the interim root, and the still-missing recovery screen are accurate. Update root `CLAUDE.md` section 2 so this change is exists, and section 4 so `HaloData` includes the journal. Update `README.md` so the encrypted library sentence says note history and Undo exist and that the notes UI, Trash view, and recovery screen do not. Verify: `for t in change_set section_seen thinHistory v2.sql; do grep -q "$t" Packages/HaloData/CLAUDE.md || exit 1; done && for t in add-change-journal Trash; do grep -q "$t" CLAUDE.md || exit 1; done && grep -q 'note history' README.md && grep -q 'recovery screen' README.md && make docs-check`

## 12. Final checks

- [x] 12.1 Run the CI sequence. Verify: `make docs-check && make lint && make test-core && make build && make smoke && make test && xcrun xcresulttool get test-results summary --path build/Test.xcresult | grep -q '"result" : "Passed"' && xcrun xcresulttool get test-results summary --path build/Test.xcresult | grep -q '"failedTests" : 0'`

- [x] 12.2 Spec and hygiene. Verify: `openspec validate add-change-journal --strict && bad=$({ git diff --name-only; git ls-files --others --exclude-standard; } | while IFS= read -r f; do [ -f "$f" ] && grep -l $'\xe2\x80\x94' "$f"; done); test -z "$bad" && git diff --exit-code -- Packages/HaloData/Sources/HaloData/Migrations/v1.sql && test -z "$(grep -RIn --include='*.swift' -e 'RecoveryKey' -e 'recovery key' App Packages/HaloUI/Sources || true)"`
