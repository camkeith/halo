# Proposal: add-design-contrast-check

## Why

Touchstone specifies which text, controls and meaningful graphics must remain readable in Limestone, Lydite and High Contrast. Its design values live in both `DESIGN.md` and `Design/System/tokens.json`. The generator checks generated output against JSON and requires selected notch contrast declarations, but does not compare the two sources or measure the general pair list. `ColorTokenTests` and the island suites exercise selected cases in Swift, not the full source contract. A palette can regenerate cleanly while its spec and implementation disagree or while an allowed foreground becomes unreadable.

This is the small item after row 25 in [synthesis §10](../../../docs/research/00-synthesis.md), eligible after `add-app-scaffold` (row 0), not dependent on row 25. It supplies a standalone check for the drift risk in synthesis D19 and §9 R39. Wiring that check into CI is a separate integration step.

## What Changes

- Add a read-only, offline Python checker and synthetic fixtures under `Scripts/design-contrast/`. It compares explicitly shared color values, including appearance slots and documented aliases, and measures declared contrast pairs. It reports drift rather than choosing a value or rewriting either source.
- Require 4.5:1 for declared text and 3:1 for control boundaries and meaningful graphics, including checked High Contrast variants. Verify required pair coverage, backgrounds declared for text in design components, and narrowly scoped Touchstone rules and island exceptions. Model the floating-bar tint only as an approximation; keep live glass and system-drawn materials in device QA.
- Treat the fixture suite and the live-source run as separate evidence. The suite must prove that a matching fixture passes and that a mismatch or below-threshold pair fails with a useful diagnostic. The live-source run must report real findings, including any pre-existing drift, without suppressing them to make the branch green.

## Capabilities

- New: `design-contrast`, a standalone source parity and legibility check for Touchstone.
- Modified capabilities: none. The existing build and lint entry points do not change.

## Out of scope

- Editing `DESIGN.md`, `Design/System/tokens.json` or generated artifacts; palette repair belongs to their owner in a separate change.
- Makefile, CI, generator, shared lint and Swift test changes. No CI gate is active when this change lands.
- Full YAML or DESIGN.md schema validation, non-color token parity except tint opacity used in a measurement, inference from Swift or CSS, rendered pixel sampling, and claims of app-wide WCAG conformance.

## Dependencies and impact

Reads the merged `develop` baseline at `c67bcb47a8115270aa48be6826f3e820b796836f`; no unmerged prerequisites. No added package, app runtime work, network traffic, persistent data or migration. This proposal contains only OpenSpec documents. Implementation adds tooling and documentation, not app functionality.
