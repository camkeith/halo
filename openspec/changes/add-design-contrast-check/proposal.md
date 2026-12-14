# Proposal: add-design-contrast-check

## Why

Touchstone specifies which text, controls and meaningful graphics must remain readable in Limestone, Lydite and High Contrast. Its design values live in both `DESIGN.md` and `Design/System/tokens.json`. The generator checks generated output against JSON and requires selected notch contrast declarations, but does not compare the two sources or measure the general pair list. `ColorTokenTests` and the island suites exercise selected cases in Swift, not the full source contract. A palette can regenerate cleanly while its spec and implementation disagree or while an allowed foreground becomes unreadable.

This is the small item after row 25 in [synthesis §10](../../../docs/research/00-synthesis.md), eligible after `add-app-scaffold` (row 0), not dependent on row 25. It supplies the check for the drift risk in synthesis D19 and §9 R39, repairs what it finds in the sources and runs it in `make lint`, so CI enforces it.

## What Changes

- Add a read-only, offline Python checker and synthetic fixtures under `Scripts/design-contrast/`. It reports mapped color and tint parity, including appearance slots, aliases and named mirrors. It reports drift rather than choosing a value or rewriting either source.
- Require 4.5:1 for text and 3:1 for control boundaries and meaningful graphics, with explicit appearance routing and narrow, named island model exceptions. Require classification of new shared colors and new or changed component color uses. A weaker floor or the wrong role or appearance policy cannot satisfy coverage. The bar label inventory and proxy policy await owner disposition; static models are not renderer evidence.
- Resolve the open owner decisions with the recommended defaults (design.md, Decisions): the O2 mapping set, `ink` and `ink-2` as the only bar label colors on opaque `bar-tint` with the glass proxy advisory (O3), and `ink`, `ink-2` and `ink-3` as the composer's foregrounds on `surface`.
- Repair the live sources: add `island-hull` to the `DESIGN.md` front matter, add `bar-tint.allowedText`, and declare the component pairs the inventory found undeclared in `contrastTests`. Every declared pair already met its floor, so no color value changes and `make design` output is unchanged.
- Run the checker in `make lint` (stdout suppressed, diagnostics on stderr) and its fixture suite as `make design-contrast-check` in CI. Device glass and renderer evidence stay separate owner acceptance.

## Capabilities

- New: `design-contrast`, a source parity and legibility check for Touchstone, enforced by `make lint`.
- Modified capabilities: none. `make lint` gains one call and `make design-contrast-check` is a new target.

## Out of scope

- Changing any color value, the generator, generated artifacts or Swift tests. Device and renderer verification of the floating-bar glass and the island remain owner acceptance.
- Full YAML or DESIGN.md schema validation, inference from Swift or CSS, rendered pixel sampling, and claims of app-wide WCAG conformance. The recommended first-pass boundary excludes non-color parity beyond tint opacity, pending owner disposition; the checker cannot claim complete parity for the full design sources.

## Dependencies and impact

Rebased onto `develop` at `23fbcae8`; no unmerged prerequisites. No added package, app runtime work, network traffic, persistent data or migration. The change adds tooling, source repairs to `DESIGN.md` and `tokens.json` (no value changes), a lint call, a CI step and documentation, not app functionality.
