# Tasks: add-design-contrast-check

Run from the repo root on `feature/add-design-contrast-check`. Here `check.py` means `Scripts/design-contrast/check.py` and the suite means `/usr/bin/python3 -I Scripts/design-contrast/test_check.py` (also `make design-contrast-check`). Synthetic fixture files are created in a temporary directory, never by editing either live source. Owner decisions O1 to O5 and the composer pairing were resolved with the lead defaults recorded in design.md (Owner decisions).

## 1. Preflight

- [ ] 1.1 (owner acceptance) A named design reviewer confirms the composer foregrounds (`ink`, `ink-2`, `ink-3` on `surface`) and the O1 to O5 defaults in design.md. Verify: read back the reviewer's dated note in design.md. The lead defaults are implemented and enforced meanwhile; `openspec validate add-design-contrast-check --strict` is not signoff.
- [x] 1.2 Preflight the existing tools. Verify: `/usr/bin/python3 -I --version` and `openspec --version`; the diff adds no import outside the standard library, no dependency manifest, install hook or vendored code; the suite launches each child with `-I -S`.
  - 2026-12-13 at the rebase onto `develop` `23fbcae8`: Python `3.9.6`, OpenSpec `2.2.0`; both scripts import only the standard library.

## 2. Source parity and input validation

- [x] 2.1 Implement CLI and consumed input readers (D1 to D3). Verify: the suite's `InputTests` exit `0`, covering committed comment and quote syntax, an ordinary Cartesian group, the committed `bar_labels_4.5_device` descriptor, and exit `2` for missing front matter, malformed descriptors, unknown tokens, malformed hex, duplicate keys, unreadable files, unknown slot names, booleans, nonfinite numbers and opacity `1.1`.
- [x] 2.2 Compare slots and mapped values (D2, O2 default). Verify: `/usr/bin/python3 -I Scripts/design-contrast/test_check.py ParityTests MirrorTests` exits `0`: case-only differences, HC fallback and drift, missing base and counterpart, prose-only hull, a clean fixture with every mirror family (`Mapped parity: checked=46 matched=46`), mirror-only drift for the logo ramp, icon ground, graph band, matte stop, inherited button text and tint opacity, the band A alias, a missing mirror section, and exit `2` for a short ramp, an unknown button token and a one-stop matte.

## 3. Coverage and measurements

- [x] 3.1 Implement coverage keys, classifications and restricted fills (D3; O3 and composer defaults). Verify: `CoverageTests` exit `0`, including a removed pair, `text_4.5` renamed `text_3`, the band B label, the fixed-dark dial, widened `gold-wash` and `bar-tint` policies, graphite misuse, unclassified colors and fields, the idle glyph exception, inherited button states, a bar label outside `ink`/`ink-2`, a missing `ink-2` on the bar and notice fills, and a composer fill without its foregrounds.
- [x] 3.2 Implement sRGB contrast, color limits and declaration validation (D3). Verify: `ContrastTests` exit `0` for `21:1`, `1:1`, inclusive floors, rounded-up failure, HC-only failure, chroma, gold bounds, CIE76 and declaration-only drift; a matched fixture now exits `0` with empty stderr.
- [x] 3.3 Implement fixed-dark hull, dial and ribbon checks and the bar proxy (D4). Verify: `ContextTests` exit `0`: both themes with and without HC, near-black hull, dial step, each ribbon endpoint below its floor, quantized alpha-over, and the bar proxy reported as advisory with the device-only matrix listed and no proxy finding.

## 4. Live run and acceptance

- [x] 4.1 Exercise the actual CLI and document it in `Scripts/design-contrast/README.md`. Verify: `CLITests` run the README examples from another directory with byte-identical repeats and an unchanged fixture tree.
- [x] 4.2 Run the checker on the live sources and repair what it finds (D5, R1). Verify: `/usr/bin/python3 -I -S Scripts/design-contrast/check.py` exits `0`.
  - 2026-12-13 on `develop` `23fbcae8` with the O2/O3/composer defaults: exit `1` with two missing counterparts (`island-hull`, `island-hull-dark` absent from the front matter) and missing declarations for `ink` and `ink-2` on `bar-tint` plus seven component pairs (graph node and edge outlines, the idle glyph, the leaves-the-Mac and input error borders, the focused-row glyph). All 296 declared measurements, the hull, dial, ribbon and color limits passed. After R1: `Slot parity: checked=108 matched=108`, `Mapped parity: checked=46 matched=46`, `Coverage: required=83 declared=83 missing=0`, `Declared pair measurements: expected=336 passed=336`, exit `0`. `make design` writes no difference.
- [x] 4.3 Retire the standalone packet tooling (R2). Verify: `live_evidence.py` and the `--capture-live`, `--verify-live` and `--verify-boundary` modes are gone and the suite passes (91 tests).

## 5. Enforcement, docs and owner follow-up

- [x] 5.1 Run the checker in `make lint` and the suite in CI (R3). Verify: `make lint` exits `0`; in the worktree with `text_4.5` renamed `text_3` in `tokens.json`, `make lint` exits nonzero and every failing line is the checker's (`missing-coverage` ... `highest declared floor 3:1`), then the file is restored. CI runs `make design-contrast-check` after `make g0-check`.
- [x] 5.2 Docs and PR. Verify: `README.md`, `CLAUDE.md` (section 2 Exists bullet, the make table, the layout and the token rules), `DESIGN.md` Decisions Log and the checker guide are updated; `make lint`, `make docs-check` and `openspec validate add-design-contrast-check --strict` pass locally; the PR's hosted `build-test` (which runs `make lint`, `make build`, `make smoke`, `make test` and `make design-contrast-check`) is green at the head. The lead merges and archives.
  - 2026-12-13: draft PR #160; hosted `build-test` (20 min, including `make lint` and `make design-contrast-check`) and `website` passed at `52563fbe`. Merge and archive are the lead's.
- [ ] 5.3 (owner acceptance) Floating-bar and island device receipts (O4, O5). Verify: the floating-bar owner records `ink` and `ink-2` legibility on the glass and opaque paths over a white document, black terminal, photo and full-screen video, in both themes and each Reduce Transparency and Increase Contrast combination; the island owner records ghost and processing ribbon and HC rendering on device. Neither is static evidence.
