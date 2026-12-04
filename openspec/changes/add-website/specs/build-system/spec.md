# Spec Delta: build-system

## Purpose

Adds the generated web tokens, the site generator and its check, the `make site` and `make site-check` targets, the site checks inside `make lint`, and the GitHub Pages workflow.

## ADDED Requirements

### Requirement: Generated web tokens
`Scripts/gen-design.py` SHALL also write `website/assets/tokens.css` from `Design/System/tokens.json`: colors with light values in `:root`, dark values under `prefers-color-scheme: dark` and in a `.lydite` scope, High Contrast values under `prefers-contrast: more`, and the motion, spacing, radius, type, shadow and size values the site uses. `--check` SHALL report the file when it is out of date, so `make lint` fails.

#### Scenario: Token change
- **WHEN** a color value in `tokens.json` changes and `make design` has not run
- **THEN** `make lint` prints `out of date: website/assets/tokens.css (run make design)` and exits 1

#### Scenario: Regeneration is stable
- **WHEN** `make design` runs twice in a row
- **THEN** the second run writes nothing and `gen-design.py --check` exits 0

### Requirement: Site generator
`Scripts/gen-site.py` (Python standard library only, compatible with Python 3.9) SHALL render the legal pages, write the shared nav and footer partials and the head description region into `index.html` and `404.html` between their `gen-site` markers, and stamp the availability constant from `Scripts/site/site.json`. `make design` SHALL run it after `gen-design.py`, and its `--check` mode SHALL exit 1 with one line per out-of-date file.

#### Scenario: Partial edited by hand
- **WHEN** the footer between the `gen-site:footer` markers in `website/index.html` is edited by hand
- **THEN** `gen-site.py --check` reports `website/index.html` and exits 1

### Requirement: make site
`make site` SHALL serve the site with `/usr/bin/python3 -I -m http.server` bound to 127.0.0.1 on port 8787 from `build/site/`, whose `halo` entry links to `website/`, so the site is at `http://127.0.0.1:8787/halo/` like its production path.

#### Scenario: Local only
- **WHEN** `make site` is running
- **THEN** `http://127.0.0.1:8787/halo/` returns the page and the server listens on no address other than 127.0.0.1

### Requirement: make site-check
`make site-check` SHALL run `gen-design.py --check`, `gen-site.py --check` and `Scripts/site-check.py` with `/usr/bin/python3 -I`. `site-check.py` SHALL print one `FAIL site-check:` line per problem and exit 1, or print `ok site-check`, applying the rules in the following requirements and design.md D25.

#### Scenario: Clean site
- **WHEN** `make site-check` runs on the finished site
- **THEN** it prints `ok site-check` and exits 0

### Requirement: Site check for requests and links
`site-check.py` SHALL fail on an absolute `http(s)` URL other than the repository, the canonical and Open Graph URLs and SVG namespaces, in the site's HTML, CSS, JavaScript and SVG, the legal Markdown and `Scripts/site/`; on a resource reference that is not same-origin; on a network, cookie or storage API in the script; on an `img` without `alt`, a visible `svg` without an accessible name, or a focusable element inside an `aria-hidden` element; and on a broken relative link, asset or fragment.

#### Scenario: Third-party font
- **WHEN** `site.css` gains `@import url(https://fonts.googleapis.com/css2?family=Archivo)`
- **THEN** `make site-check` prints a `FAIL site-check:` line for that URL and exits 1

#### Scenario: Broken link
- **WHEN** `index.html` links to `missing.html`
- **THEN** `make site-check` prints a `FAIL site-check:` line for that link and exits 1

### Requirement: Font license files ship intact
The font license files under `website/assets/fonts/` SHALL be exempt from the site check's content rules only while they are byte-identical to their `HaloUI` sources, because the license text must ship unchanged.

#### Scenario: Font licenses ship intact
- **WHEN** `make site-check` runs on the finished site, whose `OFL-*.txt` files contain the license's own absolute URLs
- **THEN** it does not fail on those URLs, and it fails if either license file differs from its `HaloUI` source

### Requirement: Site check for content and budgets
`site-check.py` SHALL fail on an em dash; a literal color outside `tokens.css` other than the checked `theme-color` values and byte-identical brand copies; "open source" in any checked file (the check builds the phrase from parts so it never matches its own source) or a listed competitor name on the features or 404 page; a stray availability string; a hallmark whose text disagrees with its `data-latency-ms`; missing page metadata; or a page over its byte budget.

#### Scenario: Literal color
- **WHEN** `site.css` gains `color: #ffffff`
- **THEN** `make site-check` prints a `FAIL site-check:` line naming `website/assets/site.css` and the line, and exits 1

#### Scenario: Over budget
- **WHEN** `site.js` grows beyond its budget (16 KB, or at most 24 KB if raised as design.md D10 records)
- **THEN** `make site-check` reports the script budget and exits 1

### Requirement: Site checks in make lint
`make lint` SHALL run `gen-site.py --check` and `site-check.py` in addition to its existing checks, so the CI workflow's `make lint` enforces the site on every pull request.

#### Scenario: CI catches a broken link
- **WHEN** a pull request adds a link to a missing `website/features.html`
- **THEN** the CI job's `make lint` step fails with a `FAIL site-check:` line for that link

### Requirement: GitHub Pages workflow
`.github/workflows/pages.yml` SHALL run on push to `develop` when `website/**` or the workflow changes, and on `workflow_dispatch`. It SHALL pin every action by full commit SHA with the version in a comment, and each job SHALL have a `timeout-minutes` limit. Its build job SHALL hold only `contents: read`, check out without persisted credentials, run `make site-check` and upload `website/` as the Pages artifact; only its deploy job SHALL hold `pages: write` and `id-token: write`.

#### Scenario: Unrelated push
- **WHEN** a commit that touches only `App/` is pushed to `develop`
- **THEN** the Pages workflow does not run

#### Scenario: Least privilege
- **WHEN** the workflow file is read
- **THEN** the top-level permissions are empty, the build job has only `contents: read`, and `pages: write` and `id-token: write` appear only in the deploy job

### Requirement: Documentation of the site
README.md SHALL have a Website section with the site URL and `make site`; CLAUDE.md SHALL list `website/` and `docs/legal/` in the layout, `make site` and `make site-check` in the make targets table, and a rule paragraph for the site; DESIGN.md SHALL describe self-hosted web fonts; and the synthesis section 10 SHALL have a row for `add-website`. `make docs-check` SHALL pass.

#### Scenario: Docs guard
- **WHEN** `make docs-check` runs after the docs are updated
- **THEN** it prints `ok docs-check`
