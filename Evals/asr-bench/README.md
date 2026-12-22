# Run the ASR benchmark

Run these commands from the repository root on an Apple silicon Mac with the project's Xcode toolchain. The suite measures word error rate (WER) before and after Halo's dictation cleanup. Native insertion latency is a separate experiment. CI runs the offline scorer checks.

## Prepare the Mac and data

Install uv for data preparation and golden regeneration (`brew install uv`). Build the Debug app with `make build`, launch it with the command below, and let it finish installing Parakeet Ultra and s1-mini. The benchmark uses the installed models. Allow about 4 GB for downloaded dataset files and 2 GB for prepared clips, in addition to the models, Xcode products and run outputs.

```sh
open build/DerivedData/Build/Products/Debug/Halo.app --args -HaloInstallOnboardingModels YES
make bench-check
make bench-data
```

`make bench-data` downloads the pinned files from huggingface.co. On a fresh uv cache it also needs Python 3.12 and the pinned pyarrow and huggingface_hub packages. To prepare just one set, use `make bench-data BENCH_SETS=voxpopuli-cleaned`. The other network target, `make bench-golden`, uses uv to fetch regex and kaldialign from PyPI (pypi.org and its package file host). Run it when changing the scorer's parity fixtures, inspect the resulting diff, then run `make bench-check`.

| Set ID | Audio | Dataset license |
| --- | --- | --- |
| `ami-cleaned` | AMI far-field meeting recordings | CC BY 4.0 |
| `earnings22-chunked` | Earnings-22 calls, scored against whole-call references | Apache 2.0 on the cleaned dataset cards, derived from Rev's CC BY-SA 4.0 corpus |
| `monsoon-en-in` | Indian-English conversation | CC BY 4.0 |
| `voxpopuli-cleaned` | European Parliament speeches | CC0 for transcribed data |

Preparation verifies each file's revision, size and SHA-256 against the pins. Publication requires `licenseClass` to be `commercial-ok` for every set. Attribution and upstream revisions are recorded in the [pins](pins.json) and [methodology](../../docs/benchmarks/methodology.md).

## Run, score and compare

A full run uses the optimized Debug test harness with cleanup enabled. Use the Xcode and `DERIVED` setting from the preparation build. Use the same run name and checkout for all four sets, one invocation at a time. Each invocation scores the available sets. A short trial can use `BENCH_LIMIT=10` with a separate `BENCH_RUN=trial`.

```sh
(
  set -e
  for set_id in voxpopuli-cleaned earnings22-chunked monsoon-en-in ami-cleaned; do
    make bench BENCH_SETS="$set_id" BENCH_RUN=base
  done
)
```

The artifacts under `build/bench/` let you reproduce a score or diagnose a difference.

| Path | Contents |
| --- | --- |
| `data/<set>/cases.jsonl` | Clip ID, WAV path, reference text and duration. Earnings-22 adds call and chunk IDs and keeps its references in `references.jsonl`. |
| `plan.json` | Selected sets, engine, variant, clip limit, cleanup setting, run name and Git commit. |
| `runs/<run>/<set>.jsonl` | Raw and cleaned hypotheses, clip duration, recognition, cleanup and final timings, inference mode, cleanup route and fallback information. |
| `runs/<run>/meta.json` | Mac and OS, per-set model revisions, configuration, Git commit, load, power and run timestamps. |
| `runs/<run>/report.json` | Scored results, including raw and cleaned WER, short-clip results and the cleanup route breakdown. |

To compare a long-clip experiment on the same audio, run the variant under a new name and request a paired comparison for the matching set. The comparison reports the change in raw WER and its interval. Keep clip-level transcripts and references in the local run directory.

```sh
make bench BENCH_SETS=voxpopuli-cleaned BENCH_VARIANT=split2 BENCH_CLEANUP=0 BENCH_RUN=split2
/usr/bin/python3 -I Evals/asr-bench/bench.py compare build/bench/runs/base build/bench/runs/split2 --sets voxpopuli-cleaned
```

## Publish accuracy and measure timing

`make bench-publish RUN=base WER_ONLY=1` writes aggregate accuracy and provenance to [results.json](../../docs/benchmarks/results.json) with timing deferred. Publication checks completeness, configuration, consistent versions and licenses. Use an uncapped default run with cleanup enabled. This target writes the repository file locally.

For native timing, schedule an idle Mac on AC power with Accessibility permission for the Debug app. Quit the instance of Halo from this build. `make bench-latency` opens a fresh, private scratch document in TextEdit and inserts three synthesized fixtures, 30 trials each. Keep that document focused through the run. Halo checks its exact file identity at each write and refuses a trial if focus or file ownership changes. Inspect `build/bench/latency.json` for inserted counts, routes, p50, p95, maximum, load and power. The protocol requires 30 successful `axWrite` insertions per fixture and evaluates p50 against 300 ms and p95 against 500 ms. For a termination check without inserting, run `make bench-latency LATENCY_REPEAT=1 LATENCY_INSERT=NO`. That run writes `build/bench/latency-diagnostic.json` and preserves the insertion summary. The launcher confirms the exact Halo instance has stopped before accepting each fixture.

For throughput, repeat the four-set loop on the idle machine with `BENCH_RUN=base-idle`. After validating both measurements, use the idle run and its latency file together. Publishing timing requires recorded one-minute loads of 50 or less at the start and end of each dataset run. Use `WER_ONLY=1` when load is higher or missing.

```sh
make bench-publish RUN=base-idle LATENCY=build/bench/latency.json TERMS=build/eval/personalization-report.json
make site-check
```

WER scores words. RTFx compares audio duration with recognition time. The TextEdit fixture measures end of speech to insertion. The leaderboard's nine-set average and GPU RTFx, and vendor claims with different hardware, scoring or timing endpoints, cannot serve as like-for-like comparisons for these results.

## Maintain the reference and follow-ups

[leaderboard.json](leaderboard.json) is a hand-written reference snapshot. To refresh it, use the [Open ASR Leaderboard Space](https://huggingface.co/spaces/hf-audio/open_asr_leaderboard), record the Space revision and version, and find the table by its Gradio `elem_id` `leaderboard-table`. Match rows by model name and columns by dataset name, transcribe the numeric values using the existing schema, and check the revised rows against the pinned table. Run `make bench-check` before regenerating the report.

The [dictionary recall benchmark](../../openspec/changes/add-dictionary-recall-bench/proposal.md) tests 100 contextual Earnings-22 clips against one dictionary of 1,000 saved terms, counting recall of names the baseline missed, retention of names it recognized and distractor false alarms, for a cold and a warm use history. Its harness is the term-recall harness in [Evals/personalization](../personalization/README.md); run both stages there, then publish its report beside the word error rates with `make bench-publish RUN=<run> TERMS=build/eval/personalization-report.json`. Publication requires the whole dev split: 100 clips against exactly 1,000 terms, of which 100 are the calls' real names and 900 are drawn terms, both counts published. The proposed Voice Arena dictation follow-up requires owner approval for internal use of its non-commercial split. It would score raw and cleaned words against spoken text, then cleaned WER and normalized exact match against intended text. Its results stay local. The [protocol](../../openspec/changes/add-asr-benchmarks/design.md) explains the differences from proprietary scoring.

## Remove local data

Remove `build/bench/data/` to discard the prepared clips and references. Keep `build/bench/runs/` if you need the hypotheses and metadata again. To remove all local run artifacts, delete `build/bench/` and `build/Bench.xcresult`. Downloads also occupy the shared Hugging Face Hub cache. Use its cache manager to list cached dataset revisions and remove only the pinned revisions of the four repositories named in [pins.json](pins.json), accounting for the separate Earnings-22 reference repository and the shared AMI/VoxPopuli repository. Other projects may use those revisions.
