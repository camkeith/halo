# Spec Delta: build-system

## Purpose

Defines the Makefile targets, CI steps, lint guards and site checks. This delta adds the benchmark targets, the CI selftest and the benchmark data guard, and extends add-website's site checks and website workflow to the benchmark pages and results file.

## ADDED Requirements

### Requirement: Benchmark targets
The Makefile SHALL provide `bench-data` (download and prepare; network), `bench` (run `AsrBenchTests` with an optimized build at lowered priority, then score), `bench-check` (offline selftest), `bench-publish`, `bench-golden` (regenerate parity goldens through uv; network) and `bench-latency` (the idle-Mac latency run).

#### Scenario: Missing uv
- **WHEN** `make bench-data` or `make bench-golden` runs and `uv` is not on the PATH
- **THEN** the recipe prints "uv not found; install it with brew install uv" and fails, and `make` exits 2

### Requirement: Bench run options
`make bench` SHALL accept `BENCH_SETS`, `BENCH_ENGINE`, `BENCH_VARIANT`, `BENCH_LIMIT` and `BENCH_RUN`, compute a default run id once per invocation, write the options to `build/bench/plan.json` with the git commit, and score that same run when the tests finish.

#### Scenario: Smoke run
- **WHEN** `make bench BENCH_SETS=voxpopuli-cleaned BENCH_LIMIT=20` runs after `make bench-data` with Parakeet Ultra and s1-mini installed
- **THEN** it writes 20 lines to `build/bench/runs/<run>/voxpopuli-cleaned.jsonl`, a `meta.json` and a `report.json` in the same run directory, and prints the set's raw and cleaned WER

### Requirement: Benchmarks stay out of CI and make test
Only `make bench-check` SHALL run in CI; `bench-data`, `bench`, `bench-publish`, `bench-golden` and `bench-latency` SHALL NOT be called by `make test`, `make build` or any workflow.

#### Scenario: Workflows
- **WHEN** `.github/workflows/` is searched for `make bench`
- **THEN** the only match is the `make bench-check` step in `ci.yml`

### Requirement: Benchmark data guard
`make lint` SHALL fail when git tracks any `.wav`, `.flac`, `.mp3`, `.aiff` or `.parquet` file, or when a vendored normalizer file under `Evals/asr-bench/vendor/` differs from the SHA-256 recorded in its `NOTICE.md`.

#### Scenario: Edited vendored file
- **WHEN** one character of the vendored `normalizer.py` changes
- **THEN** `make lint` fails and names the file and both SHA-256 values

## MODIFIED Requirements

### Requirement: Site check for URLs and requests
`site-check.py` SHALL fail on an absolute `http(s)` URL other than the repository, the `SITE_URL` canonical and Open Graph URLs and SVG namespaces, in the built HTML, CSS and SVG and in the website sources, the legal Markdown, the benchmarks Markdown (`docs/benchmarks/*.md`), the infrastructure files and the workflow; on a resource reference in the built site that is not same-origin; and on a network, cookie or storage API in Halo's own website code. The benchmarks page names its data sources as plain text and links no site other than the repository.

#### Scenario: Third-party font
- **WHEN** `website/src/styles/site.css` gains `@import url(https://fonts.googleapis.com/css2?family=Archivo)`
- **THEN** `make site-check` prints a `FAIL site-check:` line for that URL and exits 1

#### Scenario: Dataset link on the benchmarks page
- **WHEN** `docs/benchmarks/methodology.md` or the built `benchmarks/index.html` gains a link to `https://huggingface.co/datasets/hf-audio/open-asr-leaderboard`
- **THEN** `make site-check` prints a `FAIL site-check:` line for that URL and exits 1

### Requirement: Site check for content
`site-check.py` SHALL fail on an em dash; a literal color in the website sources outside `tokens.css`, a `style` attribute in the built HTML, or `theme-color` values that differ from `ground`; "open source" in any checked file (built from parts so the check never matches its own source) or a listed competitor name on the built features, benchmarks or 404 page; a stray availability string; a hallmark whose text disagrees with its `data-latency-ms`; a missing footer line "Figures in the demonstrations are examples, not measurements; figures under Benchmarks are measurements, explained in How Halo is measured."; or missing page metadata.

#### Scenario: Literal color
- **WHEN** `website/src/styles/site.css` gains `color: #ffffff`
- **THEN** `make site-check` prints a `FAIL site-check:` line naming that file and line, and exits 1

#### Scenario: Competitor on the benchmarks page
- **WHEN** the built `benchmarks/index.html` contains a name on the competitor list
- **THEN** `make site-check` prints a `FAIL site-check:` line naming the page and exits 1

### Requirement: Website CI triggers and permissions
`.github/workflows/website.yml` SHALL run on pull requests that change `website/**`, `infra/website/**`, `docs/legal/**`, `docs/benchmarks/**` (the results file and How Halo is measured, which the site reads at build time), `Design/System/tokens.json`, `Design/Brand/**` (the brand copies and the live mark geometry), `Scripts/gen-design.py`, `Scripts/site-check.py`, `Scripts/site-deploy.sh`, the `Makefile` or the workflow itself, on `ubuntu-latest` with only `contents: read` and a `timeout-minutes` limit, and SHALL NOT deploy.

#### Scenario: Unrelated pull request
- **WHEN** a pull request changes only `App/`
- **THEN** the website workflow does not run

#### Scenario: Published results
- **WHEN** a pull request changes only `docs/benchmarks/results.json`
- **THEN** the website workflow runs `make site-check`
