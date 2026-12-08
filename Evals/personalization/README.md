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

`make personalization-eval-data` runs `prep.py` with pinned pyarrow 26.0.1 and huggingface_hub 2.5.0. It downloads
the dev split of `argmaxinc/contextual-earnings22` at revision `59d7f94771cc197984d8038e494c83abeff87282`
(`data/dev-00000-of-00001.parquet`, 46,449,980 bytes), checks its SHA-256, and writes to `build/eval/earnings22-dev/`:

- `<n>.wav`: 100 clips, 16 kHz mono, trimmed from 15.0 s to 14.9 s so each is one encoder window (the dictation path).
- `cases.json`: per clip the reference `text`, `dictionary` (the names spoken in it) and `keywords` (the whole call's
  list of names, about 20, most not spoken in the clip).

The data is Rev's Earnings-22 through argmaxinc, CC-BY-SA-4.0. It stays in `build/` (gitignored) and is never
committed or bundled.

`HALO_EARNINGS_SPLIT=test make personalization-eval-data` prepares the 266-clip test split instead (357 MB, design R6);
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
   the spell checker's first-lookup and per-clip cost. Gates: Ultra plus snap recall at least 64.0%, its distractor
   false alarms at most Ultra's plus 2, and CTC `cbw 1` plus snap recall at least Ultra plus snap's.

Both stages skip with a message when their input files are missing, and neither touches the network.
