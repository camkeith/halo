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
`site-check.py` SHALL reject unapproved absolute HTTP(S) URLs, cross-origin resource references in the built site and uses of network, cookie or storage APIs in Halo's own website code. The benchmarks page SHALL name its data sources as plain text and link to no other site than the repository.

#### Scenario: URL scan scope and exceptions
- **WHEN** the checker scans built HTML, CSS and SVG, website sources, legal Markdown, benchmark Markdown (`docs/benchmarks/*.md`), infrastructure files and the website workflow
- **THEN** it rejects every absolute HTTP(S) URL except the repository URL, canonical and Open Graph URLs for `SITE_URL`, and SVG namespaces

#### Scenario: Third-party font
- **WHEN** `website/src/styles/site.css` gains `@import url(https://fonts.googleapis.com/css2?family=Archivo)`
- **THEN** `make site-check` prints a `FAIL site-check:` line for that URL and exits 1

#### Scenario: Dataset link on the benchmarks page
- **WHEN** `docs/benchmarks/methodology.md` or the built `benchmarks/index.html` gains a link to `https://huggingface.co/datasets/hf-audio/open-asr-leaderboard`
- **THEN** `make site-check` prints a `FAIL site-check:` line for that URL and exits 1

### Requirement: Site check for content
`site-check.py` SHALL reject em dashes, literal colors in website sources outside `tokens.css`, inline `style` attributes in built HTML, `theme-color` values that differ from `ground`, prohibited claims and competitor names, stray availability strings, hallmark text that disagrees with `data-latency-ms`, missing footer disclosure and missing page metadata.

#### Scenario: Prohibited claims and names
- **WHEN** the checker scans content
- **THEN** it rejects "open source" in any checked file, building the phrase from parts to avoid matching its own source, and rejects any listed competitor name on the built features, benchmarks or 404 page

#### Scenario: Missing benchmark disclosure
- **WHEN** the footer omits "Figures in the demonstrations are examples, not measurements; figures under Benchmarks are measurements, explained in How Halo is measured."
- **THEN** the content check fails

#### Scenario: Literal color
- **WHEN** `website/src/styles/site.css` gains `color: #ffffff`
- **THEN** `make site-check` prints a `FAIL site-check:` line naming that file and line, and exits 1

#### Scenario: Competitor on the benchmarks page
- **WHEN** the built `benchmarks/index.html` contains a name on the competitor list
- **THEN** `make site-check` prints a `FAIL site-check:` line naming the page and exits 1

### Requirement: Website CI triggers and permissions
`.github/workflows/website.yml` SHALL run on pull requests that change any website workflow input. It SHALL run on `ubuntu-latest` with only `contents: read` permission and a `timeout-minutes` limit, and SHALL NOT deploy.

#### Scenario: Website workflow inputs
- **WHEN** a pull request changes any of `website/**`, `infra/website/**`, `docs/legal/**`, `docs/benchmarks/**` (including results and methodology read at build time), `Design/System/tokens.json`, `Design/Brand/**` (including brand copies and live mark geometry), `Scripts/gen-design.py`, `Scripts/site-check.py`, `Scripts/site-deploy.sh`, `Makefile` or `.github/workflows/website.yml`
- **THEN** the website workflow runs

#### Scenario: Unrelated pull request
- **WHEN** a pull request changes only `App/`
- **THEN** the website workflow does not run

#### Scenario: Published results
- **WHEN** a pull request changes only `docs/benchmarks/results.json`
- **THEN** the website workflow runs `make site-check`
