# Proposal: add-dictionary-recall-bench

## Why

Wispr Flow publishes one dictionary figure: with 1,000 saved terms, Canto-2 recalls 69% of the hardest terms and 92% of easier ones (docs/research/01-wispr-flow.md). The owner asked Halo to beat the benchmarks Wispr uses where a fair comparison exists (2026-12-07). `add-asr-benchmarks` defined the protocol for that comparison but shipped no code for it, because the harness it needs belonged to `add-personalization`, which had not merged (add-asr-benchmarks design.md D11, "Dictionary recall with 1,000 saved terms", and task 6.4). `add-personalization` is now on `develop` (merge `8094181`) with its term-recall harness in `Evals/personalization/`, `PersonalizationRecallTests` and `PersonalizationRecallScoreTests`. This change implements the D11 protocol on that harness and publishes the result next to the word error rates.

## What Changes

- **Data.** The 100 dev-split clips that `make personalization-eval-data` already prepares from `argmaxinc/contextual-earnings22` at revision `59d7f94771cc197984d8038e494c83abeff87282` (CC-BY-SA-4.0; no new download). One dictionary of exactly 1,000 terms: every name of the split's keyword lists (100 of them, so every clip's own call keywords are in it), then two-word distractor terms drawn with `random.Random(0)` from the words of those names, in one shuffled stored order. The drawing is done once by a standard-library script and committed as indexes into pools the prepared clips rebuild, with a digest, never as audio or transcript text. **This corrects D11 of add-asr-benchmarks**, which drew every distractor from "the other calls' keyword lists": the prepared dev split has 9 calls and 100 distinct names in all, not the 100 calls `add-personalization`'s design.md records, so there are no further real names to draw (design.md D1, Records R1). The published block and the page name the 100 real names and the 900 drawn terms.
- **Hard and easy terms.** Hard terms are the spoken names (the clip's `dictionary` field) whose fold Ultra alone does not write in its plain hypothesis; easy terms are the spoken names Ultra alone already writes. The split is computed from the existing stage 1 `ultra` hypothesis, so it is fixed per model revision.
- **The product path with 1,000 saved.** Stage 1 gains a row that boosts with what the product would send for a 1,000-term dictionary: `BoostVocabulary.make` caps a dictation at 50 terms (screen names, then starred, then by last use), so the protocol fixes the use history explicitly. Two rows: **cold** (no term starred or used; the 50 boosted terms are the first 50 of the shuffled dictionary) and **warm** (the clip's call keywords used most recently, as for a person who dictates about that call often). Stage 2 scores both through CTC `cbw 1, minSimilarity 0.6` then snap with the full 1,000-term glossary, as `DictationPersonalization` does.
- **Metrics.** Hard-term recall, easy-term retention and distractor false alarms per 1,000 reference words, per row, with the clip and term counts; the gates stay add-personalization's and are not changed here.
- **Results.** `bench.py publish --terms <report>` adds the `terms` block that add-asr-benchmarks reserved in `docs/benchmarks/results.json` (D8): hard recall, easy retention, false alarms, counts, model revisions, date, Mac and load. The How Halo is measured page shows it with the label "similar protocol, not the same terms", because Wispr's term definitions are unpublished; the website still names no competitor. `bench.py selftest` covers the new publish fields and refusals.
- **Docs.** `Evals/personalization/README.md`, `Evals/asr-bench/README.md`, `docs/benchmarks/methodology.md`, README.md and CLAUDE.md.

## Out of scope

- Changing `BoostVocabulary`, snap thresholds or any other product setting. A result that argues for a change becomes its own proposal and must pass the latency budgets and `make g0`.
- The test split (357 MB) as the published figure; it may be run for confirmation and recorded only.
- Naming Wispr Flow or any other competitor on the website.

## Open questions

1. ~~Which row is the headline on the website, cold or warm?~~ Answered in design.md D6: both rows are published, cold first, with the 50-term boost cap written out beneath them. The features page quotes neither until the owner has read the measured numbers.

## Impact

- Changed: `Packages/HaloML/Tests/HaloSpeechEngineTests/PersonalizationRecallTests.swift` (two boost rows and the run file), `Packages/HaloPlatform/Tests/HaloPlatformTests/PersonalizationRecallScoreTests.swift` (hard and easy split, 1,000-term rows), `Evals/asr-bench/bench.py` (`--terms`), the website's measured tables and `Scripts/site-check.py`'s mirror of their formatting, and the docs above. Added: `Evals/personalization/dictionary.py` with the committed `dictionary-dev.json`, `TermRecallScoring.swift` and its always-run tests, and `make bench-publish TERMS=<file>`. No product code changes.
- Network: none beyond `make personalization-eval-data`, which already exists. Every run stays opt-in and out of CI.
