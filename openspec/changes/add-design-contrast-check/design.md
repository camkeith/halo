# Design: add-design-contrast-check

## Context

[Synthesis §10](../../../docs/research/00-synthesis.md#10-ordered-openspec-changes-for-v1) asks for a token contrast test and a `DESIGN.md` to JSON comparison. D19 establishes Touchstone and §9 R39 calls out design drift as new surfaces land. [Report 14 §7 and §13](../../../docs/research/14-second-brain.md) supplies the Strata use case and the design review risk. [Report 13 §6.2](../../../docs/research/13-notch-island.md#62-palette-resolution-black-hull-stone-inlay-gold-signal) and merged `add-notch-island` D11 and §6.3 describe the fixed-dark notch and its hover affordance. [DESIGN.md](../../../DESIGN.md), Colors, Elevation & Depth, Do's and Don'ts, and its front matter specify the actual palette, render cases and thresholds. Synthesis §11 sets no owner gate for this checker.

## Decisions

### D1. A read-only command run by `make lint` (synthesis §10)

`/usr/bin/python3 -I Scripts/design-contrast/check.py` runs from the repo root with default inputs resolved relative to the script's repository, not the caller's working directory. `--design PATH` and `--tokens PATH` independently replace those defaults for fixtures. No writes, cache, subprocesses, imports from the app or generator, or network. Exit `0` for a clean static check, `1` for parity, coverage or measurement findings, and `2` for invalid arguments or unreadable or structurally invalid inputs. Invalid data is a diagnostic, not an empty passing matrix. Findings are stable and sorted by rule, token or pair, and appearance. Include the source/key and both expected and observed values for parity; for measurement include group, pair, system appearance, effective slots if different, observed ratio and floor. Print a summary of passes, failures and advisory or device-only checks. A value printed at two decimals must not imply a passing verdict if it failed before rounding; use extra precision near the floor.

Report both finding classes wherever evaluable and return `2` if invalid input is present. Account separately for expected, measured, passed, failed, incomplete, advisory and device-only checks; incomplete checks never count as passes. Exit `0` requires complete hard coverage. `make lint` calls it once with stdout discarded, so a clean run is silent and a finding prints its diagnostic on stderr and fails lint.

### D2. Mapped color and tint parity, not full source parity (D19; R39)

Read only the initial `---`-delimited front matter; do not scrape prose, tables, historical measurements, or Markdown examples for values. Use a small reader for the repository's `colors` map and `components` scalars. Enumerate every component field containing a color reference or literal, including unknown field names, before consulting the reviewed D3 inventory; also read the tint opacity used by D4. Accept the committed shape (space indentation, comments, quoted `#RRGGBB` and color references), compare hex case-insensitively, and reject duplicate keys, malformed hex, unsupported syntax in consumed fields, and a missing or empty consumed section. Use the standard JSON decoder with duplicate-key rejection and validate the shape of all consumed groups and fields, including finite opacity and thresholds. The reader is not a YAML implementation.

Map `color.<token>.{light,dark,lightHC,darkHC}` to front-matter `colors.<token>` with suffixes empty, `-dark`, `-hc`, `-hc-dark` respectively. Require both base slots and both counterparts. Only an absent HC slot can fall back to its same-theme base, as in `ColorToken.value(for:)`. An explicit override equal to fallback is not drift. Reject ambiguous mappings and unknown slot spellings such as `darkHc`. A missing base slot is a parity finding: mark only the dependent measurements incomplete; never substitute light for dark. A missing referenced JSON token with a front-matter counterpart produces the missing counterpart and unknown reference diagnostics, with exit `2`. Opacities must be finite numbers, not booleans, in `[0, 1]`; invalid types or ranges are exit `2`. The following non-isomorphic mappings are the O2 set (lead default, Owner decisions below):

| DESIGN.md name | JSON counterpart |
|---|---|
| `strata-band-a` / `strata-band-a-dark` | `color.ground.light` / `.dark` (documented alias) |
| `logo-1` through `logo-8` | `logoRamp.stops[0]` through `[7]` (illustration, parity only) |
| `icon-ground-top`, `icon-ground-bottom`, `icon-ground-dark` | `appIcon.groundTop`, `.groundBottom`, `.darkVariantGround` (parity only) |
| `components.floating-bar.tintOpacity` | `floatingBar.tintOpacity` (numeric parity; input for D4) |
| Mapped band A and B base colors | `graph.bands.a/b.{light,dark}` literal mirrors |
| Effective `mark-light` / `mark-shadow` in top/bottom order | `gold.matte.{light,dark,lightHC,darkHC}` mirrors consumed by brand lint |
| Named primary, secondary and destructive buttons: rest, hover and pressed, plus primary disabled | `button.<kind>.<state>.{fill,text}` (resolve omitted hover/pressed labels explicitly through D3) |

Other missing shared entries on either side are findings. In particular, `color.island-hull` is present at the base but has no front-matter counterpart. Its value in prose does not satisfy front-matter parity. Do not silently exempt it or add its front-matter entries here. Front matter wins on conflict, but measurement uses JSON, the source of the generated runtime tokens. Report parity and measured findings independently whenever inputs remain evaluable.

Under the O2 scope, report `secondary.disabled`, `destructive.disabled` and `plain` color references as unmapped for parity because no named front-matter counterparts exist, not as passing checks. This does not waive contrast for a declared text fill. Disclose exclusions, including non-color families such as typography, spacing and motion. Test mirror-only drift without changing canonical colors. A mirror family is compared when either source has it (the logo ramp, icon grounds, band A and buttons) or, for the graph bands and matte stops whose front-matter names are shared palette colors, when the JSON section exists. A malformed mirror section exits `2`; an absent one with front-matter counterparts is a missing counterpart.

### D3. Contract coverage and calculation (D19; R39; DESIGN.md Do's and Don'ts)

Expand each ordinary `contrastTests` `fg` by `bg` group as a Cartesian product. The named bar-device decoder applies only to `bar_labels_4.5_device`: validate `fg` token references and accept only the singleton `bg` descriptor `bar-tint composited over white, black, #7d7f80 photo, video`, passing the decoded context to D4 rather than looking up the descriptor as a token. Reject a malformed descriptor with exit `2`, independently of O2 or O3. Use a reviewed mapping of group stems to role and appearance policy, separate from the `_4.5` or `_3` floor suffix; `text_3` is structurally readable but insufficient. Unknown shapes, empty arrays, duplicate entries within an array, unresolved references and unsupported alternatives are invalid input. Require ordinary `light`, `dark`, `lightHC` and `darkHC` runs. Fixed-dark notch and dial groups use effective `dark` or `darkHC` for both system themes (D4). Report real group/pass/fail counts; duplicate rules in separate declared groups may be reported separately.

Pin coverage independently of editable declarations. A key is `(role, foreground, background, appearance policy, minimum floor)`. Only a declaration matching the role, colors and policy and meeting or exceeding the floor can discharge the key. `text_3` cannot replace `text_4.5`; a band B outline cannot replace the `ink-3` label; a fixed-dark dial check cannot cover ordinary sidebar text. Alias only via D2, not by coincidentally equal values.

- General text, 4.5:1: `ink`, `ink-2`, `ink-3`, `gold-ink`, `success`, `warning`, `error`, `info` on `ground`, `surface`, `sunken`, `selection`.
- Restricted fills: pin both mandatory and permitted text sets. `gold-wash` and `sidebar-selection` allow exactly `ink` and `ink-2`; `control-pressed` adds `error`; `strata-band-b` adds `ink-3`. All three graphite fills require full `on-graphite`, and that foreground is allowed only on those fills. Enforce the policy against both declarations and resolved component uses. Adding `gold-ink` to both `gold-wash.allowedText` and its group still fails, even if the ratio passes. Changing policy requires an explicit design decision. `rule` is decorative and never a text fill.
- Meaningful non-text, 3:1: `border`, both matte stops and `graphite` on `ground`, `surface`, `sunken`; `border` and `ink-3` on band B; `on-error` on `error`; `graphite-pressed` on `ground` and `surface`. Keep the distinct fixed-dark hull and dial obligations from `contrastTests` (D4).

Compare the enumerated D2 fields and shared colors against a finite reviewed inventory keyed by token or component/field/resolved reference or literal. Every new shared color or new or changed color use, including fill-only or foreground-only components and state variants, needs a classification: text, meaningful non-text, decorative, illustration or device-only. Unclassified uses and unresolved pairings are coverage findings. For each measured use record its counterpart and appearance policy; semantic text cannot be classified away from text. Expand explicit `backgroundColor` with `textColor`, `secondaryTextColor`, `tertiaryTextColor` and `placeholderColor`. The named `floating-bar-mark-idle.textColor` stores a glyph color, not semantic text; this exception does not apply to labels. In the named split map, primary hover and pressed inherit `on-graphite`, secondary hover inherits `ink`, and Strata A/B use `ink`, `ink-2`, `ink-3`. Classify `chat-composer.backgroundColor` as text-bearing with the foregrounds `ink`, `ink-2` and `ink-3` (placeholder) against its fill (lead default, Owner decisions). Resolve `floating-bar-label.textColor` against `bar-tint`, and require `ink` and `ink-2` on both `floating-bar.backgroundColor` and `floating-bar-notice.backgroundColor`; `bar-tint` is a restricted fill whose `allowedText` is exactly those two. Do not infer runtime uses or claim app-wide coverage.

Decode 8-bit sRGB channels as `c = byte / 255`; linearize at `0.04045` with `c / 12.92` below or at the cutoff and `((c + 0.055) / 1.055)^2.4` above it. Relative luminance is `0.2126 R + 0.7152 G + 0.0722 B` for linear RGB; ratio is `(lighter + 0.05) / (darker + 0.05)`. Compare unrounded ratios to the floors, with equality passing and no large-text exemption. Also check the DESIGN.md color limits: gold-ink's light slots no lighter by relative luminance than `#815923` and dark slots no darker than `#cfb077`; neutral OKLCH chroma at most `0.010` (ground family, rule/border, inks, selection fills, pressed fill, graphite family, on-graphite, bar-tint, Strata bands and black hull); warning to gold-ink CIE76 distance at least `40` in the two base appearances. Check HC warning separation as advisory, not as a newly invented hard floor. Use the in-tree brand lint's OKLab transform as the mathematical reference, and CIELAB relative to D65 with the sRGB to XYZ matrix for CIE76. Illustrative colors are not normal text or neutral inputs; the existing brand lint still owns assets.

Check the declarations `goldTextBounds`, `neutralChromaMax`, `warningVsGoldInkMinDE76`, `appearances` and dial `minStep` against the approved contract, even if actual colors are unchanged. A well-formed changed threshold or missing required appearance is an exit-`1` finding; malformed declarations, unknown appearance names or impossible numeric ranges are exit `2`.

### D4. Static context models and device evidence (D19; R39)

- **Floating bar (O3 default adopted, O4 owner acceptance):** DESIGN.md Do's and Don'ts calls for every text token on bar-tint; Colors and JSON `bar_labels_4.5_device` limit bar labels to two. Enforce `ink` and `ink-2` on opaque `bar-tint` at 4.5:1 through the ordinary `text_on_bar_tint_4.5` group; report black, white and flat `#7d7f80` alpha-over ratios as advisory and list the device-only matrix. Blend encoded channels using source opacity, round half up to 8-bit, then linearize. The flat sample is not a photo. `FloatingBarView.plate` uses opaque tint or `.opacity(0.92)` literally in glass, not the JSON field. Source tint opacity is a design input, not proof of native binding. Route tint changes to the UI owner. Device QA records the actual glass and opaque paths and any fallback that ships, both themes, each Reduce Transparency / Increase Contrast combination, over a white document, black terminal, mid-gray photo and full-screen video. Record which path each cell used. Proxy results never prove rendered success or failure.
- **Notch:** in all system appearances use `dark` or effective `darkHC` for fixed-dark coverage. Require both declared opaque hull groups. Independently of parity, every effective hull slot must equal opaque `#000000`, including any HC override. Matched near-black is a contract failure. Do not describe over-black numbers as over a nonblack hull. The `1.25:1` dial hover step is a state-change floor, not a control-boundary or text exception. Keep the separate fixed-dark `ink` on `sidebar-selection` check.
- **Ribbon:** use `island.ghostOpacity`, `island.processingRibbonMarkLight` and `island.processingRibbonMarkShadow` for the specified endpoints in dark and effective darkHC, using quantized alpha-over black as in `IslandContrast.overBlack`. Label each result `token model, not renderer evidence`. Floors are `3:1` for ghost light and both processing endpoints, and `1.75:1` for ghost shadow only. JSON rendition ratios are historical measurements, not floors; do not gate unused stop/opacity cross-combinations. At the reviewed baseline `IslandHost` calls `IslandLayerTree.showLive`, whose processing swatch uses mark-light in dark Aqua, and `MeterRibbon` paints the ghost with mark-light on black. `GhostContrastTests` and `ProcessingRibbonContrastTests` in `IslandV1Tests.swift` measure arithmetic, including chamber-edge ratios, not pixels or HC rendering. Route the renderer/model discrepancy to the island owner (O5); no renderer change or signoff in this packet.

### D5. Repair the sources, then enforce in lint (synthesis §10 and R39)

Make a passing fixture from representative synthetic input. Inject one fault at a time in temporary files, not checkout sources. Triage each live finding against its source and repair it in this change, without baseline exemptions or lowered floors. Then add one call to `make lint` and run the fixture suite in CI as `make design-contrast-check`. Every push runs the live check on the real sources, which replaces the earlier standalone capture, readback and packet-boundary tooling (removed). Preserve R39 per-change design review: a change that adds a color use adds its classification and pairs in the same change.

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
| K1 | A permissive parser or mutable coverage list hides obligations (R39). | Validate the shape, require independent role/appearance/floor coverage and fail unclassified uses (D2, D3). |
| K2 | Treating notch colors as ordinary Limestone or historical measurements as floors misstates the specified model. | Use fixed-dark slots and declared opacities; test the one ghost exception separately (D4). |
| K3 | A proxy pass is mistaken for evidence of rendered glass or all component states (D19). | Report device-only coverage separately and keep app review and renderer checks in their owning changes (D3, D4). |
| K4 | Existing drift blocks a shared pipeline on day one, or a broad allowlist hides new drift (R39). | Repair the live findings in this change before the lint call lands, with no exemptions (D5). |
| K5 | Adding every color on every fill punishes deliberately restricted Touchstone uses (D19). | Check declared use pairs and explicit text fills, not an all-palette Cartesian product (D3). |

## Measurement gates

| Gate | Pass condition for implementation |
|---|---|
| Parity and input integrity | Matched fixture exits `0`; isolated value mismatch, missing counterpart and coverage loss exit `1`; duplicate, malformed or unreadable input exits `2`. Output identifies the source or missing pair and appearance where applicable. |
| Legibility and color rules | Complete declared matrix, including HC and fixed-dark routing. Synthetic pass and below-floor cases for `4.5`, `3`, `1.25` and `1.75`, both mark renditions, opacity composition, gold luminance, neutral chroma and warning separation. Exact threshold accepted; rounded-up failure remains failure. |
| Repeatability | Equal inputs give identical output and exit. Check complete before/after inventories and input bytes; run both single overrides and documented examples from another directory. |
| Baseline repair and enforcement | The live check exits `0` on the repaired sources; `make lint` passes clean and fails when `text_4.5` is renamed `text_3` (missing `4.5:1` coverage, not an unrelated failure). |

No runtime performance or G0 gate applies: this tooling is not shipped in the app and adds no background work (synthesis §7 and R29). The live run is recorded in tasks.md (4.2).

## Owner decisions (resolved with lead defaults)

The proposal left O1 to O5 and the composer pairing to owners. Wave 1 runs without asking (lead rule): each takes the recommended default or the most privacy-protective option, recorded here; the owner can override. Independent proposal review (2026-12-08, pin `7979ac7`): Halo Kanban `t_1ca993bb`.

| ID | Decision (2026-12-13) | Rationale |
|---|---|---|
| O1 | This change repairs the source findings and wires `make lint`; the integration lead reviews the PR. | The lead's goal for this unit; findings were parity and declaration gaps, not palette values. |
| O2 | The D2 mapping set as written: aliases, mirrors, named button states and tint opacity; typography, motion, spacing and general YAML parity are out. | The recommended default; it covers every color the two sources share. |
| O3 | Bar labels and notices are `ink` and `ink-2` on opaque `bar-tint` at 4.5:1 (hard); the glass proxy is advisory. | The recommended default; `FloatingBarView` uses only those two, and `ink-3` falls to 3.87:1 over the dark proxy on white. |
| O4 | Live glass sign-off stays with the floating-bar owner as owner acceptance (5.3). | Needs a device; never inferred from token arithmetic. |
| O5 | The island renderer and model discrepancy stays with the island owner as owner acceptance (5.3); the static model keeps its caveat. | Needs rendered evidence. |
| C1 | Composer foregrounds on `surface`: `ink` (text), `ink-2` (secondary) and `ink-3` (placeholder). | The same set as `input`, the closest shipped text field; no named design reviewer exists in wave 1, so 1.1 stays open for one. |
| R1 | Source repairs: `island-hull` and `island-hull-dark` (`#000000`) in the front matter; `bar-tint.allowedText` `[ink, ink-2]`; groups `text_on_bar_tint_4.5`, `graph_outline_nontext_3`, `idle_glyph_nontext_3`, `status_border_nontext_3`, `on_graphite_glyph_3`. | The live run on `23fbcae8` found two missing counterparts and seven undeclared component pairs; all 296 declared measurements passed. No value changed. |
| R2 | Remove `live_evidence.py` and the capture, readback and boundary modes. | Lint on every push supersedes a one-time evidence packet, and the boundary allowlist no longer fits a change that edits shared files. |
| R3 | `make lint` runs `check.py` with stdout discarded; `make design-contrast-check` runs the fixture suite in CI after `make g0-check`. | Lint stays quiet when clean; the suite takes about 20 s, so it runs once in CI rather than on every local lint. |

## Integration

- Files: the checker, fixtures and guide under `Scripts/design-contrast/`; the front-matter `island-hull` entries and a Decisions Log row in `DESIGN.md`; `bar-tint.allowedText` and five pair groups in `Design/System/tokens.json`; one `lint` line and the `design-contrast-check` target in `Makefile`; one step in `.github/workflows/ci.yml`; `README.md` and `CLAUDE.md`. No UI, so no snapshots or G0 run.
- `Scripts/gen-design.py`, `Packages/HaloUI/Sources/HaloUI/Generated/Tokens.swift`, the AccentColor asset and `website/src/styles/tokens.css` are unchanged (`make design` writes no difference). `ColorTokenTests`, `IslandTokenTests` and the island checks stay as they are.
- Other in-flight changes that edit `tokens.json` or the `DESIGN.md` front matter (a new color, a new component field) must add the classification in `check.py` and the pairs in `contrastTests`, or `make lint` fails after this merges. The lead resolves that at merge like any lint failure.
- **Migration identifiers:** none reserved, added, or renumbered. No database, app schema, XPC contract or generated token format changes. All repository references are from `develop` at `c67bcb47a8115270aa48be6826f3e820b796836f`; there is no dependency on unmerged work.
- Shared coordination only: provisional train `v6-meeting-capture`, `v7-notes-editor`, `v8-speech-timing`, `v9-time-views`, `v10-meeting-notes`, `v11-context-retrieval`, `v12-notes-vault`, `v13-model-browser`, then any Ask slice without reserving a hole. Final ordinals are bound by the single data owner at integration. The shared release G0 condition names are `brain-saturated`, `meeting-prefill`, `ask-generating` and `postpass-summary`, one per condition. This checker neither registers nor consumes them. Its offline execution is not a product preference: this change neither implements nor depends on the shared Offline policy or recovery gate. The recommended first implementers are `add-model-browser` for Offline and `add-notes-vault` for recovery, both subject to the respective owners' dispositions.
