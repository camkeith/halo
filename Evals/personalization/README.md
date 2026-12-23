# Term-recall harness (add-personalization D20)

Measures how often the names a speaker says reach the transcript, on real earnings-call speech, for Parakeet Ultra
alone, with CTC word boosting at two thresholds, and with Halo's snap pass after each. It is opt-in: nothing here runs
in `make test` by default, in `make build` or in CI.

## Prerequisites

- uv: `brew install uv` (`make bootstrap` does not install it). The prep is the one place this change runs Python
  outside `/usr/bin/python3`, because reading Parquet needs pyarrow.
- Parakeet Ultra and Parakeet CTC 110M installed in the model store. Install the CTC model from Settings › Dictionary
  (word boosting) or, in a Debug build, by launching the app with `-HaloInstallModel parakeet-ctc-110m-coreml`.
- Network for the prep only: about 46 MB into the shared Hugging Face cache (`HF_HOME` unset).

## Data

`make personalization-eval-data` runs `prep.py` with pinned pyarrow 26.0.1 and huggingface_hub 2.5.0, then
`dictionary.py build` (standard library, no network). It downloads
the dev split of `argmaxinc/contextual-earnings22` at revision `59d7f94771cc197984d8038e494c83abeff87282`
(`data/dev-00000-of-00001.parquet`, 46,449,980 bytes), checks its SHA-256, and writes to `build/eval/earnings22-dev/`:

- `<n>.wav`: 100 clips, 16 kHz mono, trimmed from 15.0 s to 14.9 s so each is one encoder window (the dictation path).
- `transcripts/`: Rev's aligned transcripts of the same calls at commit `c05ab6fd8b4b627d123c922a22a39e993dd37635`, checked
  against one combined SHA-256 per split.
- `cases.json`: per clip the reference `text`, `dictionary` (the names spoken in it) and `keywords` (the whole call's
  list of names, about 20, most not spoken in the clip), the `call`, the clip's `start`, and `speakers` (who says each
  spoken name, found in Rev's transcript by the words around it; a name that cannot be placed is left out).

- `dictionary.json`: the 1,000-term dictionary of the recall benchmark, resolved from the committed indexes (below).

The data is Rev's Earnings-22 through argmaxinc, CC-BY-SA-4.0. It stays in `build/` (gitignored) and is never
committed or bundled.

`HALO_EARNINGS_SPLIT=test make personalization-eval-data` prepares the 772-clip test split instead (357 MB, design R6);
pass the same variable to both stages below (`TEST_RUNNER_HALO_EARNINGS_SPLIT=test` for stage 1).

## Stages

1. Hypotheses (`PersonalizationRecallTests` in `HaloSpeechEngineTests`):

   ```
   TEST_RUNNER_HALO_MODEL_TESTS=1 make test
   ```

   Transcribes each clip with Ultra, and with CTC boosting using the call's `keywords` as the vocabulary at
   `cbw 1, minSimilarity 0.6` (Halo's setting) and at `cbw 0, minSimilarity 0.7`, and writes
   `build/eval/personalization-hypotheses.json` with the boost session build time per clip.

2. Scores (`PersonalizationRecallScoreTests` in `HaloPlatformTests`):

   ```
   HALO_MODEL_TESTS=1 swift test --package-path Packages/HaloPlatform --filter PersonalizationRecallScoreTests
   ```

   Scores six rows (each hypothesis with and without snap, the call's `keywords` as the dictionary, the spell checker
   for common words): spoken-name recall, exact-casing recall and distractor false alarms. Writes
   `build/eval/personalization-report.json` with snap's p50 per clip (call lists, and a 1,000-term dictionary) and
   the spell checker's first-lookup and per-clip cost. `everydayOverwritten` counts everyday words, capitalized ones
   included, that were heard right and that snap then replaced: 0 on both splits with the call lists, and with the
   1,000-term dictionary 0 of 3,387 on dev and 7 of 26,243 on test. Gates: Ultra plus snap recall at least 64.0%, its distractor
   false alarms at most Ultra's plus 2, and CTC `cbw 1` plus snap recall at least Ultra plus snap's.

Both stages skip with a message when their input files are missing, and neither touches the network. The gates were set on
the dev split; the test split does not meet the first two (Ultra plus snap 61.9%, with more than 2 extra false alarms).

## Dictionary recall with 1,000 saved terms (add-dictionary-recall-bench)

How often a dictionary of a thousand saved words puts a person's own word in the transcript, how often a word the
speech model already had right survives, and what the dictionary costs in wrong names.

`dictionary.py` draws that dictionary once and resolves it for the harness. It is standard library only and never
uses the network:

```sh
/usr/bin/python3 -I Evals/personalization/dictionary.py draw      # once per split: writes dictionary-<split>.json
/usr/bin/python3 -I Evals/personalization/dictionary.py build     # every run: writes build/eval/.../dictionary.json
/usr/bin/python3 -I Evals/personalization/dictionary.py selftest  # offline checks, also run by make bench-check
```

The committed `dictionary-dev.json` holds **indexes only**: no name, transcript or audio is ever committed. It names
every term either as one index into the split's name pool (every distinct name of its keyword lists, in first
appearance order) or as two indexes into that pool's word pool. `build` resolves them against the prepared
`cases.json`, checks the SHA-256 of the resolved terms, and writes the terms the two stages read; prepared clips that
rebuild other terms are refused.

The dev split has 9 calls and 100 distinct names in all, so the dictionary is **100 real names and 900 drawn terms**:
two-word terms that join words of two different names, drawn with `random.Random(0)`, never folding to a name or to
each other and never appearing in a clip's reference text. The drawn terms make the dictionary a thousand terms long,
which is what the 50-term boost cap, snap's cost and the risk to everyday words depend on; none is one of those names,
and every published figure names both counts (design.md D1 and D7).

Both stages then score two use histories of that one dictionary:

- **cold**: nothing starred, nothing used, so Halo boosts the first 50 terms of the stored order (5 real names in the
  committed drawing).
- **warm**: the clip's own call keywords used most recently, so Halo boosts those first.

Each row is snapped with the whole 1,000-term dictionary, as a dictation is. Stage 2 reports hard-term recall (names
Ultra alone did not write), easy-term retention (names it did) and distractor false alarms per 1,000 reference words,
in the report's `terms` section, beside the run's Mac, loads and model pins from
`build/eval/personalization-run.json`. To publish it next to the word error rates:

```sh
make bench-publish RUN=<run> TERMS=build/eval/personalization-report.json
```

`bench.py publish --terms` refuses anything but a whole dev-split run of 100 clips against the committed 1,000-term
drawing, and How Halo is measured draws the table only once the block exists.

## Learned spellings (add-word-calibration D16)

Does a spelling learned from one clip help the same speaker in another? For each speaker and name said in two or more
clips, the harness learns from the first clip with the rules "Teach Halo your words" uses, and scores the others. The dev
split has 12 such pairs, too few to compare, so this runs on the test split. After stage 1:

```
HALO_MODEL_TESTS=1 HALO_EARNINGS_SPLIT=test swift test --package-path Packages/HaloPlatform --filter PersonalizationCalibrationTests
TEST_RUNNER_HALO_MODEL_TESTS=1 TEST_RUNNER_HALO_EARNINGS_SPLIT=test make test
HALO_MODEL_TESTS=1 HALO_EARNINGS_SPLIT=test swift test --package-path Packages/HaloPlatform --filter PersonalizationCalibrationTests
```

The first run learns (`calibration-spellings.json`, `calibration-lessons.json`), the second transcribes the held-out clips
with the learned spellings in the boost vocabulary, and the third scores (`calibration-report.json`).

Measured 2026-12-18 on 147 speaker and name pairs from 84 speakers, 245 held-out occurrences in 222 clips:

| Spoken-name recall on the held-out clips | Without | With learned spellings | False alarms |
|---|---|---|---|
| Ultra plus snap | 59.6% | 62.4% (7 gained, 0 lost) | 16, then 16 |
| CTC `cbw 1` plus snap | 78.0% | 79.2% (3 gained, 0 lost) | 30, then 30 |

Of the 147 first clips, 52 had the name right, 17 gave a spelling, 19 gave only everyday words, 57 were unclear, 1 was
more than three words and 1 was another name. A false alarm is another name of the call written where nobody said it. Over all 522 clips of the calls that
taught something, whoever speaks, Ultra plus snap goes from 51 false alarms to 52 with the spellings saved by default, and
to 69 if every common-word form is accepted as well.

False alarms count only names, so they cannot show an everyday word that was lost. The report therefore also counts
everyday words (known to the Mac's spell checker, capitalized ones such as "Monday" included) that the speaker said, the
model had right and snap then replaced with a name: 0 with the spellings saved by default and 15 if every common-word form
is accepted, over the same 522 clips. That is why those stay off until the person decides. The count covers snap, not words
CTC boosting replaces.

Limits: these are names in spontaneous earnings calls learned from one clip, not a person reading a short sentence twice,
so the numbers show that learned spellings carry over between clips of one speaker, not how much the feature gives one
person. The sample is small: 7 and 3 names. Before capitalized words
counted as everyday words, 26 first clips gave a spelling and the rows read 62.9% and 80.0%; this data had no everyday word
replaced then either, so it does not prove that the stricter rule helps, only what it costs.
