# Design: add-design-contrast-check

## Context

[Synthesis §10](../../../docs/research/00-synthesis.md#10-ordered-openspec-changes-for-v1) asks for a token contrast test and a `DESIGN.md` to JSON comparison. D19 establishes Touchstone and §9 R39 calls out design drift as new surfaces land. [Report 14 §7 and §13](../../../docs/research/14-second-brain.md) supplies the Strata use case and the design review risk. [Report 13 §6.2](../../../docs/research/13-notch-island.md#62-palette-resolution-black-hull-stone-inlay-gold-signal) and merged `add-notch-island` D11 and §6.3 describe the fixed-dark notch and its hover affordance. [DESIGN.md](../../../DESIGN.md), Colors, Elevation & Depth, Do's and Don'ts, and its front matter specify the actual palette, render cases and thresholds. Synthesis §11 sets no owner gate for this checker.

## Decisions

### D1. A standalone read-only command (synthesis §10)

`/usr/bin/python3 -I Scripts/design-contrast/check.py` runs from the repo root with default inputs resolved relative to the script's repository, not the caller's working directory. `--design PATH` and `--tokens PATH` independently replace those defaults for fixtures. No writes, cache, subprocesses, imports from the app or generator, or network. Exit `0` for a clean static check, `1` for parity, coverage or measurement findings, and `2` for invalid arguments or unreadable or structurally invalid inputs. Invalid data is a diagnostic, not an empty passing matrix. Findings are stable and sorted by rule, token or pair, and appearance. Include the source/key and both expected and observed values for parity; for measurement include group, pair, system appearance, effective slots if different, observed ratio and floor. Print a summary of passes, failures and advisory or device-only checks. A value printed at two decimals must not imply a passing verdict if it failed before rounding; use extra precision near the floor.

### D2. Explicit shared colors, not a best-effort intersection (D19; R39)

Read only the initial `---`-delimited front matter; do not scrape prose, tables, historical measurements, or Markdown examples for values. Use a small reader for the repository's `colors` map and the `components` scalar fields used by D3 and D4. Accept the committed shape (space indentation, comments, quoted `#RRGGBB` and color references), compare hex case-insensitively, and reject duplicate keys, malformed hex, unsupported syntax in consumed fields, and a missing or empty consumed section. Use the standard JSON decoder with duplicate-key rejection and validate the shape of all consumed groups and fields, including finite opacity and thresholds. The reader is not a YAML implementation.

Map `color.<token>.{light,dark,lightHC,darkHC}` to front-matter `colors.<token>` with suffixes empty, `-dark`, `-hc`, `-hc-dark` respectively. Require both base slots and both counterparts for new shared colors, and compare HC overrides when declared. Resolve regular fallback for absent HC slots as `ColorToken.value(for:)` does. If one source explicitly repeats its regular value for HC, matching fallback in the other is parity, not a second color; a differing effective HC value is a failure. Reject ambiguous key/slot mappings. The finite non-isomorphic mappings are:

| DESIGN.md name | JSON counterpart |
|---|---|
| `strata-band-a` / `strata-band-a-dark` | `color.ground.light` / `.dark` (documented alias) |
| `logo-1` through `logo-8` | `logoRamp.stops[0]` through `[7]` (illustration, parity only) |
| `icon-ground-top`, `icon-ground-bottom`, `icon-ground-dark` | `appIcon.groundTop`, `.groundBottom`, `.darkVariantGround` (parity only) |
| `components.floating-bar.tintOpacity` | `floatingBar.tintOpacity` (numeric parity; input for D4) |

Other missing shared entries on either side are findings. In particular, `color.island-hull` is present at the base but has no front-matter counterpart. Its value in prose does not satisfy front-matter parity. Do not silently exempt it or add its front-matter entries here. Front matter wins on conflict, but measurement uses JSON, the source of the generated runtime tokens. Report parity and measured findings independently whenever inputs remain evaluable.

### D3. Contract coverage and calculation (D19; R39; DESIGN.md Do's and Don'ts)

Use `contrastTests` as the pair inventory. Expand each supported `fg` by `bg` group as a Cartesian product. A `_4.5` or `_3` suffix sets the floor; unknown group shapes, empty arrays, duplicate entries within an array, unresolved references and unsupported alternatives are errors, not skipped work. Require ordinary `light`, `dark`, `lightHC` and `darkHC` runs. Fixed-dark notch groups use effective `dark` or `darkHC` for both system themes (D4). Report real group/pass/fail counts; duplicate rules in separate declared groups may be reported separately.

Pin the minimum **pair** inventory, not just the group names. General text: `ink`, `ink-2`, `ink-3`, `gold-ink`, `success`, `warning`, `error`, `info` on `ground`, `surface`, `sunken`, `selection`. Restricted fills: the declared `allowedText` on `gold-wash`, `sidebar-selection`, `control-pressed` and `strata-band-b`, with current sets preserved as minima and disallowed uses rejected; `on-graphite` on all three graphite fill states. Non-text: `border`, both matte stops and `graphite` on `ground`, `surface`, `sunken`; `border` and `ink-3` on band B; `on-error` on `error`; `graphite-pressed` on `ground` and `surface`. Preserve the merged hull groups and dial cases from `contrastTests` (D4). Audit explicit component `backgroundColor` with `textColor`, `secondaryTextColor`, `tertiaryTextColor` and `placeholderColor` in the same front-matter entry, expanding references and aliases. For fill-only variants, audit a small named map of inherited or external text uses: primary hover and pressed use `on-graphite`, secondary hover uses `ink`, Strata A/B use `ink`, `ink-2`, `ink-3`, and floating bar/notice use `ink` and `ink-2`. `rule` is decorative only, never a text fill. Component relationships not declared in the front matter or this map are still a design-review responsibility; do not infer inheritance from names or scan source-code uses. Tests must prove that dropping a required pair or introducing an uncovered explicit text fill cannot exit `0`.

Decode 8-bit sRGB channels as `c = byte / 255`; linearize at `0.04045` with `c / 12.92` below or at the cutoff and `((c + 0.055) / 1.055)^2.4` above it. Relative luminance is `0.2126 R + 0.7152 G + 0.0722 B` for linear RGB; ratio is `(lighter + 0.05) / (darker + 0.05)`. Compare unrounded ratios to the floors, with equality passing and no large-text exemption. Also check the DESIGN.md color limits: gold-ink's light slots no lighter by relative luminance than `#815923` and dark slots no darker than `#cfb077`; neutral OKLCH chroma at most `0.010` (ground family, rule/border, inks, selection fills, pressed fill, graphite family, on-graphite, bar-tint, Strata bands and black hull); warning to gold-ink CIE76 distance at least `40` in the two base appearances. Check HC warning separation as advisory, not as a newly invented hard floor. Use the in-tree brand lint's OKLab transform as the mathematical reference, and CIELAB relative to D65 with the sRGB to XYZ matrix for CIE76. Illustrative colors are not normal text or neutral inputs; the existing brand lint still owns assets.

### D4. Render contexts that are not plain palette pairs (D19; R39)

- **Floating bar:** use `ink` and `ink-2` only, as specified in DESIGN.md Colors and the JSON device group. Gate these on opaque `bar-tint` (Reduce Transparency) and a deterministic sRGB alpha-over proxy using the source opacity against black, white and `#7d7f80`. Blend encoded channels, round proxy channels to nearest 8-bit (half up), then linearize for contrast. The photo color is one flat sample, not a photograph test. List live white document, black terminal, photo and video checks as device-only with both accessibility switches per DESIGN.md; neither the proxy nor a clean report is a glass measurement.
- **Notch:** in all system appearances use the dark family; honor HC overrides and fallback. Require both declared opaque hull groups. The dial hover step is a `1.25:1` state-change floor, not a WCAG control-boundary exception or a reason to weaken a text pair. Evaluate it with dark-family slots and retain its separate `ink` on `sidebar-selection` check.
- **Ribbon:** measure actual `island.ghostOpacity`, `island.processingRibbonMarkLight` and `island.processingRibbonMarkShadow` over the hull with the same quantized alpha-over as `IslandContrast.overBlack`. Use hard floors from merged `GhostContrastTests` and `ProcessingRibbonContrastTests`: ghost `mark-light` at least `3:1`, ghost `mark-shadow` at least `1.75:1`, each displayed processing stop at least `3:1`. The JSON rendition `stops` are historical measurements, not floors; the `processing60` shadow and `processing72` light entries are not the displayed stop/opacity combinations. Do not gate these cross-combinations or reinterpret their values as exceptions. No new blanket waiver for alpha or disabled states. The existing Swift checks still own chamber-edge snapshots and runtime behavior.

### D5. Separate the tool gate from palette repair (synthesis §10 and R39)

Make a passing fixture from representative synthetic input, including actual schema shapes and the non-isomorphic mappings. Inject one fault at a time in temporary files, not in the checkout sources. Compare repeat runs byte-for-byte. Run on the actual repository separately and record exact exit and findings under Measurement gates at apply time. No ignored baseline or relaxed floor. If it fails on existing sources, report the failure to the design owner and do not wire shared lint; a subsequent owner change repairs the sources and an integrator reruns the standalone check before making it required.

## Dependency pins

| Component | Pin or compatibility | License and source |
|---|---|---|
| Checker and fixture harness | No added dependency, vendored package, lockfile or installer | In-repo code with Python standard library only |
| Existing Python tooling | `/usr/bin/python3 -I`; compatibility baseline observed as `3.9.6`, not a download or runtime lock; accept newer system Python | PSF License Version 2, [upstream v3.9.6 license](https://github.com/python/cpython/blob/v3.9.6/LICENSE) and [release](https://www.python.org/downloads/release/python-396/). Upstream 3.9 is EOL; do not install it for this check. |
| Existing proposal validator only | `@fission-ai/openspec` `2.2.0` observed; no new toolchain pin | MIT, [release metadata](https://registry.npmjs.org/@fission-ai/openspec/2.2.0) |

No Google DESIGN.md CLI, YAML dependency, Swift package or npm package is added to implement the checker.

## Risks / Trade-offs

| ID | Risk | Mitigation |
|---|---|---|
| K1 | A permissive parser silently omits values or new pair shapes (R39). | Validate the consumed shape, reject ambiguity, require minimum pairs and prove missing-coverage cases (D2, D3). |
| K2 | Treating notch colors as ordinary Limestone, or historical measurements as floors, rejects valid rendered states (D19; report 13 §6.2). | Use fixed-dark slots and live token opacities; test the one documented ghost exception separately (D4). |
| K3 | A proxy pass is mistaken for evidence of rendered glass or all component states (D19). | Report device-only coverage separately and keep app review and renderer checks in their owning changes (D3, D4). |
| K4 | Existing drift blocks a shared pipeline on day one, or a broad allowlist hides new drift (R39). | Run standalone, keep strict findings visible and sequence cleanup before required lint (D5). |
| K5 | Adding every color on every fill punishes deliberately restricted Touchstone uses (D19). | Check declared use pairs and explicit text fills, not an all-palette Cartesian product (D3). |

## Measurement gates

| Gate | Pass condition for implementation |
|---|---|
| Parity and input integrity | Matched fixture exits `0`; isolated value mismatch, missing counterpart and coverage loss exit `1`; duplicate, malformed or unreadable input exits `2`. Output identifies the source or missing pair and appearance where applicable. |
| Legibility and color rules | Complete declared matrix, including HC and fixed-dark routing. Synthetic pass and below-floor cases for `4.5`, `3`, `1.25` and `1.75`, both mark renditions, opacity composition, gold luminance, neutral chroma and warning separation. Exact threshold accepted; rounded-up failure remains failure. |
| Repeatability | Equal fixture inputs produce byte-identical output and the same exit status; fixtures leave both source files untouched. |
| Baseline triage and future integration | Record the actual live report with checked counts, exit and full findings. A nonzero result is not a pass; PM can accept the standalone tool while repairs are separately tracked. Required lint waits for exit `0` on the repaired integrated tree. |

No runtime performance or G0 gate applies: this tooling is not shipped in the app and adds no background work (synthesis §7 and R29). No contrast measurements or fixture results are claimed by this proposal.

## Owner decisions

1. Who owns existing source drift and when is strict lint enabled? **Default:** design owner reconciles sources in a separate change; the integration lead enables required lint only after the standalone live run exits `0`. Do not make `island-hull` an exception.
2. How broad is parity for the first pass? **Default:** shared colors and tint opacity, plus the explicit aliases in D2. Keep typography, motion, spacing and general YAML parity out of this proposal.
3. Who signs off on live Liquid Glass? **Default:** the floating-bar UI/QA owner retains DESIGN.md's live matrix; the static tool never records it as passed.

## Integration

- Proposal: writes only the four OpenSpec files under `openspec/changes/add-design-contrast-check/`. Apply: new checker, test harness and local documentation under `Scripts/design-contrast/`; no shared implementation files. The normal feature-merge status notes in `README.md` and `CLAUDE.md` are root-doc edits for the merge owner, not this proposal or the isolated tool packet.
- Read-only shared inputs: `DESIGN.md` and `Design/System/tokens.json`. Leave `Scripts/gen-design.py`, `Packages/HaloUI/Sources/HaloUI/Generated/Tokens.swift`, the generated AccentColor asset and `website/src/styles/tokens.css` unchanged. Keep `ColorTokenTests`, `IslandTokenTests` and the rendered/Swift island checks intact.
- Future integration seam: the lead chooses a call site in `Makefile` (`lint`) or `Scripts/lint-guards.sh` after palette repair; `.github/workflows/ci.yml` already invokes shared lint. No changes here to any of those files or `website.yml`/`xcode-27-canary.yml`. Row 25's GPU workflow is unrelated.
- **Migration identifiers:** none reserved, added, or renumbered. No database, app schema, XPC contract or generated token format changes. All repository references are from `develop` at `c67bcb47a8115270aa48be6826f3e820b796836f`; there is no dependency on unmerged work.
