# Design: add-dictionary-recall-bench

Implements `add-asr-benchmarks` design.md D11 ("Dictionary recall with 1,000 saved terms") on the term-recall harness
of `add-personalization` (D20). Decisions are D1 to D7; the numbers that shaped them are in "Records".

## Context

`add-asr-benchmarks` wrote the protocol and published nothing for it, because the harness belonged to
`add-personalization`, which had not merged. That harness now exists: `Evals/personalization/prep.py` prepares the
dev split of `argmaxinc/contextual-earnings22`, `PersonalizationRecallTests` (stage 1, `HaloSpeechEngineTests`)
transcribes and boosts, and `PersonalizationRecallScoreTests` (stage 2, `HaloPlatformTests`) scores. This change adds
the 1,000-term dictionary to both stages, publishes the figures through `bench.py publish --terms`, and shows them on
How Halo is measured.

The question the benchmark answers is the owner's: with a dictionary of a thousand saved words, how often does a
person's own word reach the transcript, how often does Halo keep a word it already had right, and what does a
dictionary that size cost in wrong names.

## D1. The dictionary: every real name of the split, then drawn terms, committed as indexes

**Decision.** One dictionary per split, of exactly 1,000 terms, drawn once by
`Evals/personalization/dictionary.py draw` and committed as `Evals/personalization/dictionary-dev.json`, which holds
indexes only:

- **Names.** Every distinct name in the split's keyword lists, in first-appearance order (clip id, then the list's
  order), deduped by the match fold. The dev split has 100, so every clip's own call keywords are in the dictionary,
  and the other calls' names are its real distractors.
- **Drawn terms.** Two-word terms, each joining two words that belong to two different names, drawn with
  `random.Random(0)` from the split's word pool until the dictionary holds 1,000. A draw is skipped when its two
  words come from the same name, when its fold is a name's fold or a term already drawn, or when its two words
  appear next to each other in any clip's reference text, so a drawn term is never one of the listed names and never something the speaker said.
- **Order.** One `random.Random(0)` shuffle of all 1,000, which is the order a person's saved dictionary is in and
  which fixes the cold row's boosted terms (D2).
- **Digest.** SHA-256 of the 1,000 terms in stored order. `dictionary.py build` resolves the indexes against the
  prepared `cases.json` into `build/eval/earnings22-dev/dictionary.json` (the terms as text, gitignored, which both
  stages read) and refuses prepared clips that no longer rebuild the same pools.

**Why not the written protocol.** D11 says the distractors are "drawn with `random.Random(0)` from the other calls'
keyword lists until it holds exactly 1,000 terms", and the proposal repeats it. That assumed the dev split had about
100 calls, as `add-personalization`'s design.md records ("100 clips from 100 calls"). It does not: the prepared split
has **9 calls and 100 distinct names in all** (Records R1). There is no way to reach 1,000 real names inside the
split, so the drawing had to change or the figure had to be abandoned. The alternatives were weighed:

- Drawing names from the test split (772 clips, 357 MB) would give real names, but then the *text* of every
  distractor comes from a file nobody has by default: every reproducer, not only the operator who draws once, would
  need that download, because the scoring stages need the terms themselves. Rejected (R2 of add-asr-benchmarks keeps
  the published set reproducible from what `make personalization-eval-data` prepares).
- Committing the distractor names as text is refused by the proposal and by this repository's rules: the names are
  real people and companies from a CC-BY-SA dataset, and no dataset text is committed.
- `Fixture Term 1`, which `add-personalization`'s own 1,000-term timing row uses, is not a name: it cannot be heard,
  it cannot be confused with a name, and publishing a figure measured against it as "1,000 saved terms" would
  overstate the test.

Drawn two-word terms are the honest middle: they are built from the data, they fold and sort like the names around
them, and they are counted and named in the published block (`dictionary.names` 100, `dictionary.drawn` 900) and on
the page, so no reader can take the 1,000 for a thousand real names. Their limit is in D7.

## D2. Cold and warm use histories

`BoostVocabulary.make` sends at most 50 terms to the speech service (screen names, then starred, then by last use),
so a 1,000-term dictionary is mostly *not* boosted, and the protocol has to fix which 50 are. Two rows:

- **Cold.** Nothing starred, nothing used: the vocabulary is the first 50 boostable terms of the stored order. In the
  committed dev drawing that is 5 real names and 45 drawn terms (Records R2). This is a dictionary just saved or
  imported.
- **Warm.** The clip's own call keywords used most recently (newest first, one minute apart), everything else never
  used: the vocabulary is those keywords, then the stored order fills the 50. This is a person who dictates about
  that call often.

Both rows are then snapped with the whole 1,000-term dictionary, as `DictationPersonalization` does, so snap sees
every term whatever the boost cap allows. Nothing in the product changes: `BoostVocabulary`, the snap thresholds and
the cleanup route are exactly the shipped ones (out of scope of the proposal).

## D3. Hard and easy terms, and what is counted

- **The split.** For each clip, a spoken name (its `dictionary` field) is **easy** when its fold appears in the plain
  Ultra hypothesis of the same clip, and **hard** otherwise. It is computed from stage 1's `ultra` row, so it is
  fixed per model revision and per clip, and the two rows are scored against the same split.
- **Hard-term recall** is the hard terms a row writes, over all hard terms; **easy-term retention** is the easy terms
  it still writes, over all easy terms. Both as a percent with one decimal.
- **False alarms** are real distractor names (a name of the dictionary that this clip does not speak and that is not
  in its reference text) found in the row's output, reported as a count and per 1,000 reference words.
  `drawnFalseAlarms` counts the drawn terms the same way and is expected to be 0; a figure above 0 is a finding about
  a large dictionary, not a term the speaker said.
- **Cost** per row: snap's p50 per clip, the replacements it made, and `everydayOverwritten` (an everyday word the
  speaker said, written right, that snap replaced), which `add-personalization` already defines.
- Matching is by match fold over consecutive words, as stage 2 already matches names. With 1,000 terms a term-by-term
  walk would fold every output word a thousand times per clip, so the shared `TermRecall` folds each output once and
  prefilters a term by its first word (`TermRecall.Output`).

The gates stay `add-personalization`'s (Ultra plus snap at least 64.0% spoken-name recall, its false alarms at most
Ultra's plus 2, CTC `cbw 1` plus snap at least Ultra plus snap). This change adds no gate: it publishes a
measurement, and a result that argues for a product change becomes its own proposal.

## D4. Where it runs

- **Stage 1** (`PersonalizationRecallTests`) builds the cold and warm glossaries from
  `build/eval/earnings22-<split>/dictionary.json`, asserts each vocabulary is at most 50 terms, rescores the same
  Ultra pass twice more at `cbw 1, minSimilarity 0.6`, and adds `ctcCold`, `ctcWarm`, `coldTerms` and `warmTerms` to
  each hypothesis. Without that file the two rows are nil and the harness runs as before.
- **The run file.** Stage 1 also writes `build/eval/personalization-run.json`: the split, the clip count, the date,
  the Mac (chip, model, memory, macOS and build), the power source, the one-minute loads at the start and end of the
  pass, the `ModelRegistry` pins of Parakeet Ultra and Parakeet CTC 110M, and the dictionary's counts and digest.
  Recall does not depend on load, but the Mac and the pins are what a published figure is about, and stage 2 cannot
  read them from the models it never loads.
- **Stage 2** (`PersonalizationRecallScoreTests`) adds the `terms` section to
  `build/eval/personalization-report.json`: the run, the counts, and the two rows. It returns nil (and the report
  keeps its six rows alone) when the run file or the built dictionary is missing, when their digests disagree, or
  when stage 1 wrote no cold and warm hypotheses, so a report can never carry rows from another dictionary.
- **Offline checks.** `dictionary.py selftest` (run by `make bench-check`, so CI runs it) checks the drawing on
  invented clips: 1,000 terms, every call keyword of all 100 clips in it, no repeat, every drawn term two words from
  two names and in no reference, the same draw twice, a shuffled stored order, a refusal when the prepared clips
  changed, and a refusal when a split holds more names than the dictionary. `TermRecallScoringTests`
  (`HaloPlatformTests`, in every run) checks the pure scoring: the word split, fold matching, a term with no Latin
  fold, the hard and easy split, and the two shares.

## D5. The published figures

`bench.py publish --terms <report>` (`make bench-publish RUN=<run> TERMS=<report>`) adds a `terms` block to
`docs/benchmarks/results.json`: the protocol name, the measurement date, the Mac with its power and one-minute loads,
the dataset with its revision, license and attribution, the speech and boosting model pins, the dictionary's size,
names, drawn count, seed and digest, the clip and term counts, and the two rows with their counts, shares and false
alarms. It refuses a report that is not this protocol, whose dictionary is not 1,000 terms, whose parts do not add up
to it, whose clip count is not 100, that is not the dev split, that was drawn from another dataset revision, that has
no digest, date, Mac field, power source or recorded load, that names no speech and boosting model, whose counts do
not add up, whose rows are not exactly `cold` then `warm`, that claims more than 50 boosted terms or more found terms
than the clips hold, or whose shares do not match their counts. A run whose one-minute load was above 50 keeps its
recall figures and publishes no snap time, as `--wer-only` defers every other timing figure (D9 of
add-asr-benchmarks).

How Halo is measured shows one table with the two rows: names the speech model missed that the dictionary recovers,
names it already wrote that are kept, and wrong names per 1,000 words. The paragraph under it names the 100 real
names and the drawn terms, says Halo sends at most 50 terms to the speech model, and carries the label the proposal
asks for: "A published figure elsewhere uses a similar protocol, not the same terms, so it is not compared here." No
competitor is named anywhere on the site. The table is drawn only when the block exists, so nothing is shown until it
has been measured. Recall and retention are formatted as a percent with one decimal and false alarms per 1,000 words
with two, in `format()` and in `Scripts/site-check.py`'s mirror of it, with that mirror's own self-test.

## D6. Open question 1: which row is the headline

**Answer: both rows are published, cold first.** The proposal's default was cold, because it assumes nothing about
the person's history. Publishing cold alone would hide the reason it is low (the 50-term cap, not the dictionary),
and publishing warm alone would assume a history the reader does not have. The table therefore carries both, in the
order cold then warm, with the cap written out beneath it; the features page quotes neither until the owner has read
the measured numbers.

## D7. What the figure does not show

- The 900 drawn terms are none of the split's listed names (a drawn pair can still be somebody's name). They make the
  dictionary a thousand terms long, which is what the 50-term cap, snap's cost over 1,000 entries and the risk to
  everyday words depend on, but a two-word term competes less for a spoken name than a real one-word name would. The false-alarm figure is therefore counted on the 100 real names
  and reported per 1,000 reference words; `drawnFalseAlarms` is reported beside it.
- The clips are nine spontaneous earnings calls, not one person's dictation, and the names are their names, not a
  person's own words.
- The test split (772 clips) may be run for confirmation and recorded, never published (proposal, out of scope).
- Nothing here measures how quickly the words appear; `make bench-latency` does that.

## Risks

| # | Risk | Handling |
|---|---|---|
| R1 | The drawn dictionary is read as a thousand real names | Both counts are in the published block, in the page's paragraph and in both READMEs; D7 states the limit |
| R2 | The prepared clips change and the committed indexes mean other terms | `dictionary.py build` and stage 2 check the SHA-256 digest of the resolved terms and refuse a mismatch; the drawing pins the dataset revision |
| R3 | A figure is published that was not measured | The table is drawn only when the block exists, `publish --terms` refuses an incomplete report, and the timing figure is dropped under load |
| R4 | Dataset names or transcripts reach git | The committed drawing holds integers only, checked by the selftest; the resolved terms are written under `build/` (gitignored); lint guard 14 keeps dataset files out |
| R5 | The two extra rescores slow stage 1 enough to change it | They reuse the same Ultra pass and add two boost sessions of 50 terms per clip; stage 1 already records each session's build time, and the harness is opt-in and off the dictation path |
| R6 | The cold row is mistaken for a Halo limit that applies to small dictionaries | The paragraph says the cap is 50 of 1,000; a person with 50 saved words has every word boosted |

## Records

- **R1, the prepared dev split (2026-12-21, M4 Max, 48 GB, macOS 26.1).** `make personalization-eval-data` wrote 100
  clips and 169 spoken-name pairs. The clips come from **9 calls**, whose keyword lists hold **100 distinct names**
  (1,462 entries in all) over **108 distinct words**; 97 of the 100 names are spoken somewhere, and 11 names are more
  than one word. This is the evidence for D1. `add-personalization`'s design.md records "100 clips from 100 calls",
  which the prepared data does not bear out; that line is wrong about the calls, not about the clips.
- **R2, the committed drawing (seed 0).** 100 names and 900 drawn terms from the 108 words, digest
  `331264f248a96f9c37b28b295114cec6478e3824a5ad30155ef952ef03bc57ea`, 13.9 KB of indexes. The first 50 of the stored
  order hold 5 names, so the cold row boosts 5 real names and 45 drawn terms.
- **R3, checks run on this branch.** `make bench-check` (`ok bench-check`, `ok dictionary-check`),
  `swift test --package-path Packages/HaloPlatform --filter TermRecallScoringTests` (8 tests), `astro build`,
  `astro check` (0 errors) and `Scripts/site-check.py` (`ok site-check`), plus one build with a sample `terms` block
  in `HALO_BENCH_RESULTS` whose only failure was the expected "differs from docs/benchmarks/results.json".
- **The measurement itself is an owner run** (tasks 3.2 and add-asr-benchmarks 6.2 and 6.3): stage 1 needs
  `make test` with Parakeet Ultra and Parakeet CTC 110M installed on the owner's Mac, and the published figure and
  the latency rows need an idle Mac on AC power. No figure is published until then.
