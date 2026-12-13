# Spec Delta: asr-benchmarks

## Purpose

Defines Halo's reproducible transcription benchmark: the public test sets and their licenses, the data preparation, the runner that drives Halo's real speech engine and cleanup, the scoring with the Open ASR Leaderboard's normalizer, the results files, the bounded experiments, and the Wispr-shaped latency protocol.

## ADDED Requirements

### Requirement: Default public test sets
The default benchmark SHALL use exactly the Open ASR Leaderboard's public English sets whose terms allow a commercial product to use them: AMI-Cleaned, Earnings22-Cleaned-AA-chunked, Voice Arena Monsoon en-IN and Voxpopuli-AA-Cleaned.

#### Scenario: Default sets
- **WHEN** `make bench-data` runs without `BENCH_SETS`
- **THEN** it prepares exactly `ami-cleaned`, `earnings22-chunked`, `monsoon-en-in` and `voxpopuli-cleaned`

### Requirement: Pinned downloads
Every downloaded file SHALL be pinned by repository revision, with its size and SHA-256 committed in `Evals/asr-bench/pins.json`, and checked after download.

#### Scenario: Checksum mismatch
- **WHEN** `make bench-data` downloads a file whose SHA-256 differs from `pins.json`
- **THEN** `prep.py` exits 1 with an error naming the file and both SHA-256 values, writes no cases for that set, and `make` exits 2

### Requirement: Publishable licenses only
`pins.json` SHALL list only sets whose `licenseClass` is `commercial-ok`; `prep.py` SHALL refuse a set id that `pins.json` does not list, and the publish step SHALL refuse any set whose `licenseClass` is not `commercial-ok`.

#### Scenario: Unknown set refused
- **WHEN** `BENCH_SETS=nope make bench-data` runs
- **THEN** `prep.py` exits 1 naming the unknown set before any download, and `make` exits 2

### Requirement: Data stays out of the repository
Downloaded files SHALL go only to the shared Hugging Face cache and prepared clips only to `build/bench/data/`; no audio, Parquet or reference transcript file SHALL be committed.

#### Scenario: Audio tracked by mistake
- **WHEN** a `.wav`, `.flac`, `.mp3`, `.aiff` or `.parquet` file is staged anywhere in the repository and `make lint` runs
- **THEN** lint guard `benchData` fails and names the file

### Requirement: Two labelled network targets
`make bench-data` (the datasets, from huggingface.co) and `make bench-golden` (two PyPI packages through uv) SHALL be the only benchmark targets that use the network; each SHALL print what it fetches and from which host before it starts, and neither SHALL run in CI or `make test`.

#### Scenario: Offline after preparation
- **WHEN** `make bench` runs with the network unavailable after `make bench-data` succeeded once
- **THEN** it completes and makes no network request

#### Scenario: Golden label
- **WHEN** `make -n bench-golden` is printed
- **THEN** it shows the line naming the two packages and pypi.org

### Requirement: Prepared cases
For each set the prep SHALL write 16 kHz mono 16-bit PCM WAV clips and a `cases.jsonl` with one line per clip holding its id, file name, reference text and duration, plus the call id and chunk index for Earnings-22, converting any other audio format with `afconvert` from a temporary file whose extension matches the sniffed format.

#### Scenario: Earnings-22 chunks
- **WHEN** the Earnings-22 set is prepared
- **THEN** `cases.jsonl` has 341 lines across 6 calls, each with `call` and `chunk`, and the six call references are written beside it

#### Scenario: Unknown audio bytes
- **WHEN** a row's audio bytes are not WAV, FLAC or MP3
- **THEN** `prep.py` exits 1 naming the set, the row and the first four bytes

### Requirement: Runner transcribes with Halo's engine
The opt-in `AsrBenchTests` suite SHALL transcribe each prepared clip with Halo's `SpeechEngine` actor constructed with only the plan's Parakeet model (Parakeet Ultra by default), SHALL wait for that engine and the cleanup model to be ready through `prepare()` alone, SHALL fail the run if a session reports another engine, and SHALL append 100 ms chunks of 16 kHz samples and finish as a dictation session with re-warm suppressed.

#### Scenario: Long clip
- **WHEN** a 22 s clip is transcribed in the default variant
- **THEN** the session reports the sliding-window mode and the record's `mode` is `slidingWindow`

#### Scenario: Engine fallback
- **WHEN** `beginSession` returns an engine id other than the plan's
- **THEN** the run fails and names both engine ids

### Requirement: Runner cleans like a dictation
The suite SHALL clean each transcript with the same route decision, cleanup pipeline and casing pass as a dictation into an ordinary text field, with the shipped default cleanup settings, no caret context, and the model request deadline lifted to 10,000 ms, and SHALL record how many model requests took longer than the product's 250 ms.

#### Scenario: Long transcript
- **WHEN** a raw transcript has 41 words
- **THEN** its record's `route` is `rules` and its `reason` is `tooLong`

### Requirement: Runner records and stays opt-in
The suite SHALL run only when `HALO_BENCH` is `1`, SHALL never download or write inside the model store, and SHALL record per clip the raw and cleaned text, the cleanup route and reason, audio seconds, engine milliseconds and final-pass milliseconds.

#### Scenario: Default test run
- **WHEN** `make test` runs without `TEST_RUNNER_HALO_BENCH`
- **THEN** `AsrBenchTests` is skipped and nothing is written under `build/bench/`

#### Scenario: Missing data
- **WHEN** the plan names a set that has not been prepared
- **THEN** the suite skips that set with a message naming `make bench-data` and still runs the prepared sets

#### Scenario: Model store untouched
- **WHEN** a smoke run finishes
- **THEN** no file under the model store is newer than a stamp written before the run

### Requirement: Run metadata per set
One run directory SHALL be built by one or more `make bench` calls; `meta.json` SHALL hold the Mac's chip, memory and macOS build once and, per set, its limit, engine, model revisions, variant, commit, start and end times, load averages and power source, replaced only when that set runs again, and a set's JSON lines file SHALL be truncated when that set starts.

#### Scenario: Re-running one set
- **WHEN** `make bench BENCH_SETS=voxpopuli-cleaned BENCH_RUN=base` runs twice
- **THEN** `voxpopuli-cleaned.jsonl` has one line per clip and `meta.json` keeps the other sets' entries unchanged

#### Scenario: Interrupted replacement
- **WHEN** a set is interrupted after it begins replacing the clip log
- **THEN** the set has no completion entry, the other sets retain their records and metadata, and a retry starts at the first clip

### Requirement: Leaderboard normalizer
Scoring SHALL normalize references and hypotheses with the Open ASR Leaderboard's `EnglishTextNormalizer`, vendored unmodified at a pinned commit with its license and notice, SHALL run on the system Python 3.9 standard library alone, and SHALL record the Python and Unicode versions and the count of characters unassigned in the running Unicode tables.

#### Scenario: Multilingual path guarded
- **WHEN** code under the scorer calls the vendored multilingual normalizer
- **THEN** the `regex` shim raises an error instead of returning text

#### Scenario: Parity inputs within Unicode 13.0
- **WHEN** `make bench-check` runs and a parity input holds a character of category `Cn` under the running interpreter
- **THEN** the selftest fails naming that input

### Requirement: Leaderboard error count
Scoring SHALL count errors with a compound-aware edit distance equal to `kaldialign.edit_distance(..., merge_compounds=True)`, holding only a rolling window of rows, and SHALL report per set the WER as total errors over total reference words, for the raw and the cleaned text.

#### Scenario: Compound words
- **WHEN** the reference is "white paper" and the hypothesis is "whitepaper"
- **THEN** the pair scores 0 errors

#### Scenario: Parity with upstream
- **WHEN** `make bench-check` runs
- **THEN** the stdlib normalizer reproduces every line of `testdata/normalizer-golden.jsonl` and the stdlib aligner every count in `testdata/align-golden.jsonl`, both generated by the real `regex` and `kaldialign` packages

### Requirement: Chunked calls scored per call
Earnings-22 SHALL be scored per call, after joining the call's chunk hypotheses in chunk order with single spaces and skipping empty chunks, against the call's reference.

#### Scenario: Out-of-order chunks
- **WHEN** a run lists a call's chunks in the order 2, 0, 1
- **THEN** the joined hypothesis is chunk 0, then 1, then 2

### Requirement: Dictation-length figure
The report SHALL give a dictation-length WER, raw and cleaned, over every clip of 15 s or less in AMI-Cleaned, Voice Arena Monsoon and Voxpopuli-AA-Cleaned pooled, with its clip count and hours, and SHALL never compare it with a leaderboard number.

#### Scenario: Pooling
- **WHEN** a run holds clips of 9 s, 15 s and 16 s in those sets
- **THEN** the dictation-length figure counts the 9 s and 15 s clips and not the 16 s clip

### Requirement: Comparable reporting
The report SHALL show, per default set, Halo's raw and cleaned WER beside the committed leaderboard row for the same model and set with the leaderboard version and retrieval date, SHALL show a dash when the snapshot or row is missing, and SHALL label any mean of Halo's sets as a mean of four public sets without comparing it to the leaderboard's Average WER.

#### Scenario: Report table
- **WHEN** `bench.py score` reports a run of the four default sets
- **THEN** each row shows clips, hours, words, raw WER, cleaned WER, RTFx, the leaderboard's Parakeet Ultra WER for that set and the difference

#### Scenario: Missing leaderboard row
- **WHEN** the leaderboard snapshot has no row for a set
- **THEN** that row's leaderboard and difference columns show a dash and the score still exits 0

### Requirement: Cleanup attribution
The report SHALL split each set's cleaned-minus-raw WER difference by cleanup route and SHALL list, by id only, the model-route clips whose cleaned WER exceeds raw by more than 20 points. Earnings-22 SHALL be omitted from this list because the pinned reference transcripts cover whole calls only.

#### Scenario: Route split
- **WHEN** a set has clips on the model, rules and no-cleanup routes
- **THEN** the report gives one difference per route and the listed ids carry no text

#### Scenario: Earnings-22 cleanup attribution
- **WHEN** the report includes Earnings-22
- **THEN** it shows the cleanup effect by route using whole-call references and explains next to the per-clip reporting that Earnings-22 is not listed because it has no chunk-level references

### Requirement: Timings carry their conditions
RTFx and millisecond figures SHALL be printed and stored with the Mac's chip, memory, macOS build, power source and load averages, and RTFx SHALL never be shown as a ratio to the leaderboard's RTFx.

#### Scenario: Report footer
- **WHEN** a report is printed
- **THEN** its footer states the leaderboard version, the chip, the power source and the load averages at start and end

### Requirement: Paired comparison of runs
`bench.py compare` SHALL compare two runs of the same set clip by clip (call by call for Earnings-22), report the WER difference with a 95% paired bootstrap interval from 1,000 resamples with seed 0 and the number of clips whose mode differs, and call a difference whose interval contains 0 "no detectable difference".

#### Scenario: Identical runs
- **WHEN** a run is compared with itself
- **THEN** the difference is 0.00 points, the interval is [0.00, 0.00], 0 clips changed mode and the verdict is "no detectable difference"

#### Scenario: An Earnings-22 call is incomplete
- **WHEN** either run lacks one or more prepared chunks from the call
- **THEN** the call is reported as unmatched and excluded from the paired metrics

### Requirement: Published results file
`docs/benchmarks/results.json` SHALL hold only aggregate numbers from one complete default run: the date, the Mac's model, chip, memory, macOS build, power and loads, Halo's commit, engine and model revisions, the normalizer commit, the scorer's Python and Unicode versions, the cleanup deadline and the count of requests over 250 ms, the dictation-length figure, and per set its repository id, revision, license, attribution, clips, hours, words, raw and cleaned WER and RTFx.

#### Scenario: Transcripts never published
- **WHEN** a complete default run is published
- **THEN** the results file contains no `raw`, `cleaned` or reference text field and no URL

### Requirement: Publish refusals
Publication SHALL validate and score one snapshot. It SHALL refuse partial or capped runs, non-default engines or variants, sets outside `commercial-ok`, missing Mac fields, or missing or inconsistent commit, acoustic model, cleanup model, or FluidAudio provenance. Latency receipts SHALL meet 300 ms p50 and 500 ms p95 limits. Refusal SHALL preserve the prior results file.

#### Scenario: Capped run
- **WHEN** `make bench-publish RUN=<run>` names a run made with `BENCH_LIMIT=20`
- **THEN** `bench.py` exits 1 with "a capped run cannot be published", `make` exits 2, and `docs/benchmarks/results.json` is unchanged

#### Scenario: One capped set among four
- **WHEN** a run has four sets and one of them was run with a limit
- **THEN** the publish step refuses it

#### Scenario: Duplicate clip hides a missing clip
- **WHEN** a publication run repeats a clip ID while omitting another ID from the same prepared dataset
- **THEN** publication fails and `docs/benchmarks/results.json` stays unchanged

### Requirement: Bounded experiments do not change dictation
Experiments to close a gap with the leaderboard SHALL run only inside the benchmark (an engine choice and a two-window split for clips over 15 s and at most 30 s), SHALL be recorded with their paired intervals whatever they show, and SHALL NOT change the dictation path, engine settings or cleanup routing in the product.

#### Scenario: Split variant
- **WHEN** a plan sets `variant` to `split2` and a clip is 22 s long
- **THEN** the clip is cut once at the centre of the quietest 200 ms window between 7 s and 15 s and transcribed as two batch sessions joined with a space, while clips of 15 s or less run as in the default variant

#### Scenario: Latency harness source confinement
- **WHEN** the change's diff against the current `develop` base is listed for `App`, `Services`, all package source files and `project.yml`
- **THEN** it lists exactly `App/SpeechDebugTrigger.swift` and `AccessibilityClient.swift`, `DebugScratchDocument.swift` and `TextInserter.swift` under `Packages/HaloPlatform/Sources/HaloPlatform/Insertion/`
- **AND** the file-transcription entry point and scratch helpers compile only with `DEBUG`, and Release compiles the shared direct AX read-back used by ordinary insertion
- **AND** ordinary direct AX insertion still verifies a matching write, takes its configured fallback once for an unchanged field, and ends without a second write when the field changes without verification

### Requirement: End-to-end latency protocol
`make bench-latency` SHALL measure end of speech to inserted text through Halo's speech service, cleanup and insertion into TextEdit with the add-dictation file harness for 3 s, 6 s and 10 s spoken fixtures, at least 30 trials each, SHALL end each launch by quitting the instance it started after the harness writes its output file, a timeout or interruption, and SHALL refuse to start when this build's Halo is already running.

#### Scenario: Fixtures
- **WHEN** `make -n bench-latency` is printed
- **THEN** it names the fixtures `latency-3s`, `latency-6s` and `latency-10s`, launches with `-HaloTranscribeFile`, `-HaloTranscribeRepeat 30` and `-HaloTranscribeInsertBundle com.apple.TextEdit`, and delegates process ownership to the LaunchServices launcher

#### Scenario: Launch instance ownership

- **WHEN** LaunchServices returns a new application instance from the exact build with a matching launch identity
- **THEN** the launcher waits for its transcript and confirms that this instance has stopped before the recipe can summarize its log
- **WHEN** the instance or its executable cannot be verified, or a different process takes its PID
- **THEN** the launcher fails without stopping the unproven process and the last complete summary remains intact
- **WHEN** the owning recipe is interrupted or the transcript deadline expires
- **THEN** the launcher stops only its verified instance and returns failure
- **WHEN** interruption occurs while the LaunchServices request is pending
- **THEN** the launcher waits for the response before stopping a returned instance whose ownership it can verify

#### Scenario: TextEdit scratch ownership

- **WHEN** the focused window belongs to a different document in the same TextEdit process, its document URL is unavailable, or the scratch path no longer names the file the recipe created
- **THEN** the Debug insertion refuses the trial before the AX write and sends no keystrokes or clipboard text
- **WHEN** the recipe's private scratch file still owns the focused editable element
- **THEN** the AX write targets that exact element and an unverified trial cannot replace the last complete latency summary

#### Scenario: Scratch admission refuses

- **WHEN** a scratch insertion launch cannot identify one running TextEdit process or its scratch file identity is invalid
- **THEN** the recipe observes its recorded per-run refusal marker and fails without waiting for the transcription timeout or replacing the last complete latency summary
- **WHEN** the marker or its private directory becomes unavailable or loses its recorded identity
- **THEN** the recipe ends the wait immediately and preserves the last complete latency summary

#### Scenario: Scratch cleanup

- **WHEN** the recipe exits with a replaced scratch file, directory or refusal marker, or with a foreign entry in the scratch directory
- **THEN** cleanup preserves the replaced and foreign entries and removes only the recorded files and their empty directory
- **WHEN** the private launcher directory is renamed and its path is replaced
- **THEN** cleanup preserves the replacement directory and its entries

#### Scenario: Recipe terminates
- **WHEN** `make bench-latency LATENCY_REPEAT=1 LATENCY_INSERT=NO` runs with no Halo instance from this build running
- **THEN** it returns with exit 0 and no instance of this build remains

### Requirement: Latency summary
`latency.py` SHALL summarize `dictation done` log lines into per-fixture count, nearest-rank p50 and p95 of inserted trials, max, outcomes, routes, target app, load and power, and SHALL state that the audio came from a file, so neither microphone buffering nor the capture hub is included.

#### Scenario: Summary from log lines
- **WHEN** `latency.py` reads 30 `dictation done` lines with `outcome=inserted` and known `endToInsertMs` values
- **THEN** it writes the nearest-rank p50 and p95 of those values and the count 30

#### Scenario: Failed trials
- **WHEN** one of the lines has an outcome other than `inserted`
- **THEN** the summary counts it under its outcome and excludes it from the percentiles

#### Scenario: Unverified public latency
- **WHEN** a latency summary has fewer than 30 verified TextEdit direct writes for any fixture, mixes insertion routes, or lacks the recorded load, AC power, or file-harness note
- **THEN** publication fails and `docs/benchmarks/results.json` stays unchanged

### Requirement: Offline selftest in CI
`make bench-check` SHALL run without network, models or datasets on the system Python, SHALL check normalizer and aligner parity, the chunk merge, WER arithmetic, the dictation-length pooling, the bootstrap, the publish refusals, the latency summary, the pin check and the vendored files' SHA-256 against committed fixtures only, and SHALL fail on any failure.

#### Scenario: Broken merge
- **WHEN** the chunk merge is changed to join chunks out of order
- **THEN** `bench.py selftest` exits 1 on the committed chunk-merge case and `make bench-check` fails

#### Scenario: Snapshot refresh
- **WHEN** `Evals/asr-bench/leaderboard.json` is edited
- **THEN** the selftest's result is unchanged, because it reads `testdata/leaderboard.json`
