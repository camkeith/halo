# Spec Delta: website

## Purpose

Defines the Halo website: its pages, copy, design, build and checks. This delta adds the measured Benchmarks section, the How Halo is measured page and the rules that keep their figures honest, and modifies add-website's features page and honesty requirements to allow Halo's own reproducible measurements.

## ADDED Requirements

### Requirement: Benchmarks section
The features page SHALL have a Benchmarks section with the H2 "Measured, not promised.", static markup with no JavaScript, that reads `docs/benchmarks/results.json` at build time and shows, as a table, first the dictation-length figure and then each published set's plain name, a one-line description of its audio, Halo's word error rate before cleanup (`werRaw`), clips and hours, under a column header that says lower is better.

#### Scenario: Figures from the results file
- **WHEN** the built features page is checked
- **THEN** every figure in the Benchmarks section carries a `data-measured` pointer and its text equals the formatted value at that pointer in `docs/benchmarks/results.json`

#### Scenario: Dictation-length row first
- **WHEN** the section is read
- **THEN** its first row is the dictation-length figure, pointing at `/short/werRaw`

### Requirement: Benchmarks caption
The section's caption SHALL say that the figure is speech recognition before cleanup, as the speech model wrote it, that it ran entirely on the Mac with no network use, the Mac's chip, memory, macOS version and the date, that it is scored with the Open ASR Leaderboard's normalizer, and that anyone can repeat it with the commands in How Halo is measured, linking `/benchmarks/` on the same site.

#### Scenario: Required phrases
- **WHEN** `make site-check` scans the built Benchmarks section
- **THEN** it finds "lower is better", "before cleanup" and "no network use", or the check fails

### Requirement: Optional benchmark rows
The Benchmarks section SHALL show latency only when the results file contains `latency`, as "End of speech to text in the app: <p50> typical, <p95> for the slowest 1 in 20, <n> trials, audio from a file into TextEdit (direct write).", SHALL show RTFx nowhere on the features page, and SHALL show no placeholder for a figure that is absent.

#### Scenario: No latency yet
- **WHEN** the results file has no `latency` entry
- **THEN** the section shows no latency row and no placeholder for one

#### Scenario: Latency present
- **WHEN** the results file has `latency`
- **THEN** the latency row names the target app and route, and each of its figures carries `data-measured`

### Requirement: Demo hallmarks never undercut a measurement
When the results file contains `latency`, every demonstration hallmark's `data-latency-ms` on the features page SHALL be at least the smallest published p50.

#### Scenario: Faster demo than measured
- **WHEN** the smallest published p50 is above a demo hallmark's `data-latency-ms`
- **THEN** `make site-check` fails naming the hallmark and the p50

### Requirement: Benchmarks look
The Benchmarks section SHALL follow Touchstone with no gold, glow or motion, SHALL name no competitor, and SHALL wrap rather than truncate at 390 px in light and dark.

#### Scenario: Light, dark and phone width
- **WHEN** the section is viewed at 1440 and 390 px in light and dark
- **THEN** every row is readable, nothing scrolls horizontally, no number is cut, and nothing is gold

### Requirement: How Halo is measured page
The site SHALL have a page titled "How Halo is measured" at `/benchmarks/`, rendered from `docs/benchmarks/methodology.md`, that states what is measured, the pipeline and model revisions, raw and cleaned scoring with the lifted cleanup deadline, the normalizer with the Python and Unicode versions, the hardware, date, power and load, the reproduce commands, and what the benchmark does not measure.

#### Scenario: No competitor
- **WHEN** `make site-check` scans the built page
- **THEN** no name on the competitor list appears in it

### Requirement: Benchmark sources named as text
The How Halo is measured page SHALL name each set's Hugging Face repository id, revision, license and attribution, the leaderboard and the normalizer's repository as plain text, and SHALL link no other site than the repository.

#### Scenario: Sources as text
- **WHEN** the page names a dataset, the leaderboard or the normalizer's repository
- **THEN** it names it as plain text without a URL and points to `Evals/asr-bench/pins.json` in the repository for the full sources

### Requirement: Methodology figures and raw file
The page's measured tables (raw and cleaned WER side by side per set, the dictation-length figure, RTFx when not null, latency when present, and the published leaderboard row for the model Halo runs, labelled as a different implementation on other hardware) SHALL be generated from `docs/benchmarks/results.json`, and the site SHALL serve that file unchanged at `/benchmarks/results.json`.

#### Scenario: Raw results file
- **WHEN** the site is built
- **THEN** `dist/benchmarks/results.json` is byte-identical to `docs/benchmarks/results.json`

### Requirement: Accessible benchmark tables
Every benchmark table SHALL use `table`, `caption`, `th` with `scope` and `abbr` with a title for WER and RTFx, and on `/benchmarks/` each table SHALL sit in a focusable, captioned region (`role="region"`, `tabindex="0"`, `aria-labelledby`) that may scroll inside itself at 390 px while the page never scrolls horizontally.

#### Scenario: Table semantics
- **WHEN** `make site-check` scans the built features and benchmarks pages
- **THEN** every benchmark table has a `caption` and scoped `th` cells, and every table on `/benchmarks/` is inside a focusable captioned region, or the check fails

### Requirement: Differences in words
Each difference from the published row SHALL be written in words (for example "0.31 points higher than the published score"), never as a bare signed number and never by color alone.

#### Scenario: Difference in words
- **WHEN** the built `/benchmarks/` page contains a bare signed difference such as "+0.31" as text
- **THEN** `make site-check` fails

### Requirement: Results fixture for review only
For visual review of the optional rows, the build SHALL read the path in a nonempty `HALO_BENCH_RESULTS` in place of `docs/benchmarks/results.json`. Neither `make site-check` nor `make site-deploy` SHALL set the variable. Deployment SHALL reject an inherited override and verify the built results against the committed file before uploading.

#### Scenario: Fixture build caught
- **WHEN** the site is built with `HALO_BENCH_RESULTS=Evals/asr-bench/testdata/results-full.json` and `Scripts/site-check.py` runs on it
- **THEN** it fails because `dist/benchmarks/results.json` differs from `docs/benchmarks/results.json`

#### Scenario: Deploying with a fixture override
- **WHEN** `make site-deploy` inherits a nonempty `HALO_BENCH_RESULTS`
- **THEN** it exits before the build and tells the caller to unset the variable

#### Scenario: Built results differ before upload
- **WHEN** the deployment build finishes and `website/dist/benchmarks/results.json` differs by any byte from `docs/benchmarks/results.json`
- **THEN** deployment fails before uploading any file

## MODIFIED Requirements

### Requirement: One features page
The features page (`/`, built from `website/src/pages/index.astro`) SHALL contain, in this order, a sticky nav, a hero, six feature sections (Dictation as one scene of Hold, Let go and Lands; Meetings; Second brain; Ask; the floating bar and the notch island; On this Mac), the Benchmarks section and a footer, with the copy given in add-website design.md D4 and, for the Benchmarks section, add-asr-benchmarks design.md D12.

#### Scenario: Section order
- **WHEN** the page is loaded at 1440 by 900
- **THEN** the `main` element contains exactly the hero, the six feature sections in the order above and the Benchmarks section, every feature H2 matches add-website design.md D4 word for word, and the Benchmarks H2 is "Measured, not promised."

#### Scenario: Features page exclusions
- **WHEN** the features page is built
- **THEN** it contains no testimonials, pricing, blog, team section, newsletter or email capture, cookie banner or FAQ

#### Scenario: Nav over scrolled content
- **WHEN** the page is scrolled 200 px at 390 and at 1440 px wide
- **THEN** the sticky nav shows its opaque surface overlay and bottom rule, so no hero content shows through it

#### Scenario: Page length
- **WHEN** the page is measured after every demo has finished
- **THEN** its scroll height is at most 9,000 px at 1440 by 900 and at most 13,000 px at 390 by 844

### Requirement: Honest content
The site SHALL describe only features recorded in the synthesis or research report 14, SHALL show figures only inside demo hallmarks and demo UI, which the footer calls examples, or as Halo's own reproducible measurements read from `docs/benchmarks/results.json` with their date and Mac and a link to How Halo is measured, SHALL NOT use the words "open source", and SHALL NOT name or compare competitors or third-party apps on the features or benchmarks pages.

#### Scenario: Footer disclosure
- **WHEN** the footer is read on any page
- **THEN** it contains "Figures in the demonstrations are examples, not measurements; figures under Benchmarks are measurements, explained in How Halo is measured." with "How Halo is measured" linking `/benchmarks/`, and "This page sets no cookies and loads nothing from other sites."

#### Scenario: Date and Mac present
- **WHEN** `make site-check` runs on the built site
- **THEN** both the Benchmarks section and `/benchmarks/` contain the results file's `measured` date and `mac.chip`, or the check fails
