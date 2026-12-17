# Tasks

## 1. Reconstruct the research harness independently

- [x] 1.1 Reconstruct the fixed world, generator, questions and grading in `Evals/brain/` from the design and published benchmark. Document reconstruction differences. Regenerate Corpus S twice in clean directories and compare bytes and hashes. Assert the base inventory, 60 additional linked notes, planted changes, recurring meetings, ≥150 paired questions, valid evidence IDs, all eleven strata and strict required/stale-answer fixtures.
  - Verified with `cd Evals/brain && python3 -B -m unittest -v`. Two fresh generations matched committed fixture bytes and SHA-256 values, with 154 sources and 151 questions across eleven strata.
- [x] 1.2 Add an offline `make brain-check` with deterministic paired statistics and G1–G3 boundary cases. Reject duplicate/missing pairs and skipped strata. Check tied, all-win, stale-answer and one-stratum regression fixtures against independent hand calculations. Document seeds, model controls and aggregate reports.
  - Verified with `make brain-check`, `make docs-check` and strict OpenSpec validation. The scorer passed paired completeness, deterministic output, McNemar and G1–G3 arithmetic fixtures. The report exercises the G3 formulas on Corpus S only.
- [ ] 1.3 Build a synthetic-only CI entry point and workflow lint guard. Prove direct, aliased and parameterized real-corpus attempts fail before data access. Wire an explicit local-only Corpus R target with encrypted questions and per-question results. Test against a temporary encrypted store and scan logs and artifacts for planted private markers.
  - The fixed synthetic CI step and offline workflow guard are implemented. Fixtures cover both YAML extensions, referenced local composite actions, private entry points, Make aliases and parameterized commands. The lexical check does not interpret arbitrary shell. The encrypted local runner, native refusal before store access and private-marker acceptance remain open.

## 2. Qualify dependencies and persistence

- [ ] 2.1 Verify the row 13 admission and guard APIs, row 15a manifest and retained history, and row 17 transcript blocks, decisions, citations, source taint and Redact. Record the integrated SHA, migration prefix and required tests. Keep integration pending until all producer contracts execute.
  - On the composed base `83163d0a2`, the Ask-enabled migration prefix ends at `v19-ask-meeting-citation-writes`. Notes already stores ordered manifest pieces, first-written timestamps and per-version taint. Meetings supplies stable transcript blocks, remapping and generation-checked citation reads with Redact. The decision and action-item producer and integrated retrieval acceptance remain open.
- [ ] 2.2 Qualify MLXEmbedders on the pinned toolchain and coordinate row 3 if required. Pin EmbeddingGemma 2 and Qwen3-Embedding fallback metadata and credits. Exercise revision, hash, prefix, dimensionality, corruption, explicit download and Offline revocation cases. Verify known-vector parity for each usable model and run notices checks.
- [x] 2.3 Append the assigned encrypted migration and indexes. Test empty, populated predecessor and interrupted upgrades, reopen twice, compare every predecessor digest, and verify the query plans for source, interval and pending-work lookups. Document the migration and rollback in HaloData.
  - Registered `v20-context-retrieval` after the Ask-enabled predecessor. All 21 predecessor SQL digests match the composed base. The six-suite run passed 61 tests, including blank and populated libraries, transactional rollback and retry, two reopens, FTS deletion, closed-vector invalidation and indexed source, interval and work lookups. The HaloData guide records the rollback options.
- [ ] 2.4 Build section and turn-window chunking, retained intervals and lexical-only closed chunks. Verify unchanged text, repeat edits, late sections, heading moves, missing history, speaker boundaries, Unicode ranges and imported provenance through reopen.
  - The note and finalized-transcript projections are implemented. Their tests cover exact source ranges, first-written timestamps, point and interval anchors, bounded text windows, and strongest source provenance. The writer commits up to eight passages and their anchors atomically and preserves existing rows and vectors on retry. The focused writer, projection and note lifecycle run passed 13 tests. The historical writer uses the direct journal successor to bound validity after thinning. Resumable backfill and app reads remain open.
- [ ] 2.5 Wire source generation checks, purge registration and cache eviction. Race delayed workers and paged reads against Trash/restore, purge, Forget, Redact, retention, thinning and history removal. Scan every affected table, FTS, caches and citations after checkpoint and reopen.
  - The v21 and v22 migrations fence note and meeting revisions and erase affected derived data and work. The 97-test run covers editing, history thinning plus WAL truncation, Vault Forget, retranscription, Redact, Trash and restore. Audio-only retention preserves meeting passages. The writer tests reject a stale source snapshot after editing and a snapshot from a prior library session. The production queue, in-memory eviction and turn-bound citation erasure remain open.

## 3. Embed and retrieve locally

- [ ] 3.1 Add the typed embedding operation to HaloLLM under the existing scheduler. Test admission failure, model switch, incompatible vectors, pressure, thermal step sizing and zero new GPU submissions through guard release. Document model and scheduling rules in the affected package guides.
- [ ] 3.2 Backfill earlier libraries in bounded resumable pages with progress and cancellation. Verify restart during each stage, simultaneous source edits, no duplicate vectors, short reader lifetime, P5/P6 power and capture rules and 8 GB lexical-only meeting behavior.
  - `v24-retrieval-projection` persists a seed checkpoint and per-source projection offsets in SQLCipher. It scans up to 32 source IDs per step and commits up to eight passages with the checkpoint. The 104-test integrated run verifies restart after discovery and after a partial note page, parking during projection and before write, cancellation, revision changes, Trash and restore, purge, retranscription and Redact. Source text is still projected one note version or finalized meeting at a time, with admission checks between sections and transcript windows. The app scheduler, user-visible progress, bounded-reader performance and device power/capture verification remain open.
- [ ] 3.3 Extend Swift query parsing for time windows, history cues and As of. Test injected clocks, year boundaries, daylight-saving changes, unresolved references, repeating events, scope intersection and version validity at the exact transition.
- [ ] 3.4 Implement scoped BM25 and Accelerate ranking, rescoring, fusion, recency and diversity. Compare deterministic fixtures with a scalar reference, including out-of-scope competition, stable ties, absent vectors, closed-text eligibility, date-only requests and recency disabled inside windows.

## 4. Connect user surfaces

- [ ] 4.1 Connect Ask, Quick Ask and read-only `search_memory` to paged, budgeted results. Extend AskRetriever and citation-opening tests for current-chat exclusion, selected folders, attachment limits, exact spans, preserved maximum taint across mixed passages and summaries, version labels, removed sources and rejection of citation IDs outside the turn.
- [ ] 4.2 Add Related notes and earlier-version controls. Verify loading, empty, cancellation and unavailable states, source navigation, keyboard order, VoiceOver and light/dark window captures. Update product, design, privacy and bundled documentation and run `make docs-check` and legal-copy checks.

## 5. Acceptance

- [ ] 5.1 Schedule synthetic nightly runs on a qualified host. Verify the workflow guard, then complete the first production-path Corpus S run. Report G1 paired bounds and per-stratum deltas and G2 stale rates and time-window lift against plain hybrid separately for each tier. Hold defaults lacking passing evidence.
- [ ] 5.2 Run G3 through the local-only target against encrypted Corpus R on the owner’s Mac. Verify Find@5 and MRR against the design thresholds, encrypted per-question storage and aggregate-only output. Record missing real evidence as pending.
- [ ] 5.3 Measure cold-cache retrieval at 50,000 chunks against the 20 ms p95 overhead budget. Run `make g0` for all four real conditions on M4 Max before merge and base hardware before release. Verify the paired counts, both fixtures, loaded work, bootstrap ratio, absolute latency, step, drain and lock-wait thresholds from the design.
- [ ] 5.4 Run integrated build, lint, smoke, package and hosted tests with nonempty required suites, `make brain-check`, `make g0-check`, strict OpenSpec validation and diff checks. Record independent review and per-gate receipts, including unresolved hardware or producer dependencies.

## Workflow follow-up

- Archive after integration and validate the resulting main spec.
