# Proposal: add-design-contrast-check

## Why

Touchstone specifies which text, controls and meaningful graphics must remain readable in Limestone, Lydite and High Contrast. Its design values live in both `DESIGN.md` and `Design/System/tokens.json`. The generator checks generated output against JSON and requires selected notch contrast declarations, but does not compare the two sources or measure the general pair list. `ColorTokenTests` and the island suites exercise selected cases in Swift, not the full source contract. A palette can regenerate cleanly while its spec and implementation disagree or while an allowed foreground becomes unreadable.

This is the small item after row 25 in [synthesis §10](../../../docs/research/00-synthesis.md), eligible after `add-app-scaffold` (row 0), not dependent on row 25. It supplies a standalone check for the drift risk in synthesis D19 and §9 R39. Wiring that check into CI is a separate integration step.

## What Changes

- Add a read-only, offline Python checker and synthetic fixtures under `Scripts/design-contrast/`. It reports mapped color and tint parity, including appearance slots, aliases and named mirrors. It reports drift rather than choosing a value or rewriting either source.
- Require 4.5:1 for text and 3:1 for control boundaries and meaningful graphics, with explicit appearance routing and narrow, named island model exceptions. Require classification of new shared colors and new or changed component color uses. A weaker floor or the wrong role or appearance policy cannot satisfy coverage. The bar label inventory and proxy policy await owner disposition; static models are not renderer evidence.
- Treat fixture, live-source and device evidence separately. A complete, diagnosed live-source finding can be handed off with tracked repair; an invalid input, checker fault or unexplained inventory gap blocks standalone acceptance. Required CI enforcement stays open until the repaired integrated check is wired into lint and proven to propagate failure.

## Capabilities

- New: `design-contrast`, a standalone source parity and legibility check for Touchstone.
- Modified capabilities: none. The existing build and lint entry points do not change.

## Out of scope

- Editing `DESIGN.md`, `Design/System/tokens.json` or generated artifacts; palette repair belongs to their owner in a separate change.
- Makefile, CI, generator, shared lint and Swift test changes. No CI gate is active when this change lands. Lint activation and device/renderer verification remain separately owned follow-ups with tracked receipts, not prerequisites for merging this standalone change.
- Full YAML or DESIGN.md schema validation, inference from Swift or CSS, rendered pixel sampling, and claims of app-wide WCAG conformance. The recommended first-pass boundary excludes non-color parity beyond tint opacity, pending owner disposition; the checker cannot claim complete parity for the full design sources.

## Dependencies and impact

Reads the merged `develop` baseline at `c67bcb47a8115270aa48be6826f3e820b796836f`; no unmerged prerequisites. No added package, app runtime work, network traffic, persistent data or migration. This proposal contains only OpenSpec documents. Implementation adds tooling and documentation, not app functionality.
