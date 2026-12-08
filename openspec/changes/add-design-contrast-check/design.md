# Design: add-design-contrast-check

## Context

[Synthesis §10](../../../docs/research/00-synthesis.md#10-ordered-openspec-changes-for-v1) asks for a token contrast test and a `DESIGN.md` to JSON comparison. D19 establishes Touchstone and §9 R39 calls out design drift as new surfaces land. [Report 14 §7 and §13](../../../docs/research/14-second-brain.md) supplies the Strata use case and the design review risk. [Report 13 §6.2](../../../docs/research/13-notch-island.md#62-palette-resolution-black-hull-stone-inlay-gold-signal) and merged `add-notch-island` D11 and §6.3 describe the fixed-dark notch and its hover affordance. [DESIGN.md](../../../DESIGN.md), Colors, Elevation & Depth, Do's and Don'ts, and its front matter specify the actual palette, render cases and thresholds. Synthesis §11 sets no owner gate for this checker.

## Decisions

### D1. A standalone read-only command (synthesis §10)

`/usr/bin/python3 -I Scripts/design-contrast/check.py` runs from the repo root with default inputs resolved relative to the script's repository, not the caller's working directory. `--design PATH` and `--tokens PATH` independently replace those defaults for fixtures. No writes, cache, subprocesses, imports from the app or generator, or network. Exit `0` for a clean static check, `1` for parity, coverage or measurement findings, and `2` for invalid arguments or unreadable or structurally invalid inputs. Invalid data is a diagnostic, not an empty passing matrix. Findings are stable and sorted by rule, token or pair, and appearance. Include the source/key and both expected and observed values for parity; for measurement include group, pair, system appearance, effective slots if different, observed ratio and floor. Print a summary of passes, failures and advisory or device-only checks. A value printed at two decimals must not imply a passing verdict if it failed before rounding; use extra precision near the floor.

Report both finding classes wherever evaluable and return `2` if invalid input is present. Account separately for expected, measured, passed, failed, incomplete, advisory and device-only checks; incomplete checks never count as passes. Exit `0` requires complete hard coverage.

### D2. Mapped color and tint parity, not full source parity (D19; R39)

Read only the initial `---`-delimited front matter; do not scrape prose, tables, historical measurements, or Markdown examples for values. Use a small reader for the repository's `colors` map and the `components` scalar fields used by D3 and D4. Accept the committed shape (space indentation, comments, quoted `#RRGGBB` and color references), compare hex case-insensitively, and reject duplicate keys, malformed hex, unsupported syntax in consumed fields, and a missing or empty consumed section. Use the standard JSON decoder with duplicate-key rejection and validate the shape of all consumed groups and fields, including finite opacity and thresholds. The reader is not a YAML implementation.

Map `color.<token>.{light,dark,lightHC,darkHC}` to front-matter `colors.<token>` with suffixes empty, `-dark`, `-hc`, `-hc-dark` respectively. Require both base slots and both counterparts. Only an absent HC slot can fall back to its same-theme base, as in `ColorToken.value(for:)`. An explicit override equal to fallback is not drift. Reject ambiguous mappings and unknown slot spellings such as `darkHc`. A missing base slot is a parity finding: mark only the dependent measurements incomplete; never substitute light for dark. A missing referenced token produces the missing counterpart and unknown reference diagnostics, with exit `2`. Opacities must be finite numbers, not booleans, in `[0, 1]`; invalid types or ranges are exit `2`. The finite non-isomorphic mappings are:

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

Report `secondary.disabled`, `destructive.disabled` and `plain` color references as unmapped for parity because no named front-matter counterparts exist, not as passing checks. This does not waive contrast for a declared text fill. Disclose exclusions, including non-color families such as typography, spacing and motion. Test mirror-only drift without changing canonical colors. O2 gates scope freeze and any claim that the full synthesis comparison is complete.

### D3. Contract coverage and calculation (D19; R39; DESIGN.md Do's and Don'ts)

Expand each supported `contrastTests` `fg` by `bg` group as a Cartesian product. Use a reviewed mapping of group stems to role and appearance policy, separate from the `_4.5` or `_3` floor suffix; `text_3` is structurally readable but insufficient. Unknown shapes, empty arrays, duplicate entries within an array, unresolved references and unsupported alternatives are invalid input. Require ordinary `light`, `dark`, `lightHC` and `darkHC` runs. Fixed-dark notch and dial groups use effective `dark` or `darkHC` for both system themes (D4). Report real group/pass/fail counts; duplicate rules in separate declared groups may be reported separately.

Pin coverage independently of editable declarations. A key is `(role, foreground, background, appearance policy, minimum floor)`. Only a declaration matching the role, colors and policy and meeting or exceeding the floor can discharge the key. `text_3` cannot replace `text_4.5`; a band B outline cannot replace the `ink-3` label; a fixed-dark dial check cannot cover ordinary sidebar text. Alias only via D2, not by coincidentally equal values.

- General text, 4.5:1: `ink`, `ink-2`, `ink-3`, `gold-ink`, `success`, `warning`, `error`, `info` on `ground`, `surface`, `sunken`, `selection`.
- Restricted fills: pin both mandatory and permitted text sets. `gold-wash` and `sidebar-selection` allow exactly `ink` and `ink-2`; `control-pressed` adds `error`; `strata-band-b` adds `ink-3`. All three graphite fills require full `on-graphite`, and that foreground is allowed only on those fills. Enforce the policy against both declarations and resolved component uses. Adding `gold-ink` to both `gold-wash.allowedText` and its group still fails, even if the ratio passes. Changing policy requires an explicit design decision. `rule` is decorative and never a text fill.
- Meaningful non-text, 3:1: `border`, both matte stops and `graphite` on `ground`, `surface`, `sunken`; `border` and `ink-3` on band B; `on-error` on `error`; `graphite-pressed` on `ground` and `surface`. Keep the distinct fixed-dark hull and dial obligations from `contrastTests` (D4).

Keep a finite reviewed classification inventory for all shared colors and component color fields, keyed by token or component/field/resolved reference or literal. Every new shared color or new or changed color use, including fill-only or foreground-only components and state variants, needs a classification: text, meaningful non-text, decorative, illustration or device-only. Unclassified uses and unresolved pairings are coverage findings. For each measured use record its counterpart and appearance policy; text fields cannot be classified away from text. Expand explicit `backgroundColor` with `textColor`, `secondaryTextColor`, `tertiaryTextColor` and `placeholderColor`. In the named split map, primary hover and pressed inherit `on-graphite`, secondary hover inherits `ink`, and Strata A/B use `ink`, `ink-2`, `ink-3`. Classify `chat-composer.backgroundColor` as text-bearing and name its foregrounds during preflight. Resolve `floating-bar-label.textColor` against `floating-bar.backgroundColor` and the approved label policy, map notice labels explicitly, and classify the idle mark separately as a glyph. Do not infer runtime uses or claim app-wide coverage.

Decode 8-bit sRGB channels as `c = byte / 255`; linearize at `0.04045` with `c / 12.92` below or at the cutoff and `((c + 0.055) / 1.055)^2.4` above it. Relative luminance is `0.2126 R + 0.7152 G + 0.0722 B` for linear RGB; ratio is `(lighter + 0.05) / (darker + 0.05)`. Compare unrounded ratios to the floors, with equality passing and no large-text exemption. Also check the DESIGN.md color limits: gold-ink's light slots no lighter by relative luminance than `#815923` and dark slots no darker than `#cfb077`; neutral OKLCH chroma at most `0.010` (ground family, rule/border, inks, selection fills, pressed fill, graphite family, on-graphite, bar-tint, Strata bands and black hull); warning to gold-ink CIE76 distance at least `40` in the two base appearances. Check HC warning separation as advisory, not as a newly invented hard floor. Use the in-tree brand lint's OKLab transform as the mathematical reference, and CIELAB relative to D65 with the sRGB to XYZ matrix for CIE76. Illustrative colors are not normal text or neutral inputs; the existing brand lint still owns assets.

Check the declarations `goldTextBounds`, `neutralChromaMax`, `warningVsGoldInkMinDE76`, `appearances` and dial `minStep` against the approved contract, even if actual colors are unchanged. A well-formed changed threshold or missing required appearance is an exit-`1` finding; malformed declarations, unknown appearance names or impossible numeric ranges are exit `2`.

### D4. Static context models and device evidence (D19; R39)

- **Floating bar (O3, O4 pending):** DESIGN.md Do's and Don'ts calls for every text token on bar-tint; Colors and JSON `bar_labels_4.5_device` limit bar labels to two. Recommended default: enforce `ink` and `ink-2` on opaque `bar-tint` at 4.5:1; report black, white and flat `#7d7f80` alpha-over as advisory. Blend encoded channels using source opacity, round half up to 8-bit, then linearize. The flat sample is not a photo. `FloatingBarView.plate` uses opaque tint or `.opacity(0.92)` literally in glass, not the JSON field. Source tint opacity is a design input, not proof of native binding. Route tint changes to the UI owner. Device QA records the actual glass and opaque paths and any fallback that ships, both themes, each Reduce Transparency / Increase Contrast combination, over a white document, black terminal, mid-gray photo and full-screen video. Record which path each cell used. Proxy results never prove rendered success or failure.
- **Notch:** in all system appearances use `dark` or effective `darkHC` for fixed-dark coverage. Require both declared opaque hull groups. Independently of parity, every effective hull slot must equal opaque `#000000`, including any HC override. Matched near-black is a contract failure. Do not describe over-black numbers as over a nonblack hull. The `1.25:1` dial hover step is a state-change floor, not a control-boundary or text exception. Keep the separate fixed-dark `ink` on `sidebar-selection` check.
- **Ribbon:** use `island.ghostOpacity`, `island.processingRibbonMarkLight` and `island.processingRibbonMarkShadow` for the specified endpoints in dark and effective darkHC, using quantized alpha-over black as in `IslandContrast.overBlack`. Label each result `token model, not renderer evidence`. Floors are `3:1` for ghost light and both processing endpoints, and `1.75:1` for ghost shadow only. JSON rendition ratios are historical measurements, not floors; do not gate unused stop/opacity cross-combinations. At the reviewed baseline `IslandHost` calls `IslandLayerTree.showLive`, whose processing swatch uses mark-light in dark Aqua, and `MeterRibbon` paints the ghost with mark-light on black. `GhostContrastTests` and `ProcessingRibbonContrastTests` in `IslandV1Tests.swift` measure arithmetic, including chamber-edge ratios, not pixels or HC rendering. Route the renderer/model discrepancy to the island owner (O5); no renderer change or signoff in this packet.

### D5. Separate the tool gate from palette repair (synthesis §10 and R39)

Make a passing fixture from representative synthetic input. Inject one fault at a time in temporary files, not checkout sources. Capture the actual live checker stdout, stderr and direct return code in a harness. Attach the full report with the input revision and verify the persisted copy against the recorded outcome, counts and findings. Accept exit `0` only with complete hard coverage. Triage each exit-`1` finding against its source. Handoff on exit `1` requires a fully accounted inventory, diagnosed source findings, an identified repair owner and tracked repair and CI work. An incomplete inventory (unaccounted required checks), exit `2`, an unexpected status or a traceback blocks handoff until resolved. Do not assign a committed-format parser fault as palette repair. Keep diagnosed findings visible without baseline exemptions or lowered floors.

The CI requirement remains open until a complete exit-`0` run on the repaired integrated tree, one additive shared lint hook, and evidence that `make lint` passes clean and propagates this checker's failure on an isolated integrated negative case. Preserve R39 per-change design review.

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
| K4 | Existing drift blocks a shared pipeline on day one, or a broad allowlist hides new drift (R39). | Run standalone, keep strict findings visible and sequence cleanup before required lint (D5). |
| K5 | Adding every color on every fill punishes deliberately restricted Touchstone uses (D19). | Check declared use pairs and explicit text fills, not an all-palette Cartesian product (D3). |

## Measurement gates

| Gate | Pass condition for implementation |
|---|---|
| Parity and input integrity | Matched fixture exits `0`; isolated value mismatch, missing counterpart and coverage loss exit `1`; duplicate, malformed or unreadable input exits `2`. Output identifies the source or missing pair and appearance where applicable. |
| Legibility and color rules | Complete declared matrix, including HC and fixed-dark routing. Synthetic pass and below-floor cases for `4.5`, `3`, `1.25` and `1.75`, both mark renditions, opacity composition, gold luminance, neutral chroma and warning separation. Exact threshold accepted; rounded-up failure remains failure. |
| Repeatability | Equal inputs give identical output and exit. Check complete before/after inventories and input bytes; run both single overrides and documented examples from another directory. |
| Baseline triage and future integration | Record and attach the live report per D5. Standalone handoff is not palette approval, enforcement or merge approval. Required lint stays open through the negative propagation receipt. |

No runtime performance or G0 gate applies: this tooling is not shipped in the app and adds no background work (synthesis §7 and R29). No contrast measurements or fixture results are claimed by this proposal.

## Owner decisions

All are pending; defaults are recommendations only. Independent proposal review (2026-12-08, pin `7979ac7`): Halo Kanban `t_1ca993bb`, attachment `add-design-contrast-check-review.md`. Shared handoffs: Halo Kanban `t_930f2ecf`, attachment `openspec-collision-review.md`. Record dated design/QA dispositions at apply time. Validation is not signoff.

| ID | Open decision | Recommended default | Waiting tasks |
|---|---|---|---|
| O1 | Who repairs source drift and when is strict lint enabled? | Design owner repairs separately, including `island-hull` parity without exception; integration lead owns the later hook after D5 prerequisites. | Repair assignment and handoff (4.2–4.3); lint activation (5.1). Live capture and diagnosis can precede disposition. |
| O2 | What is the first-pass parity boundary? | Mapped colors, aliases, mirrors, named button states and tint; explicitly defer typography, motion, spacing and general YAML parity. | Freeze scope and mappings (2.2). |
| O3 | Which bar labels are covered and is the proxy a hard engineering budget? | `ink` and `ink-2` on opaque tint, proxy advisory, separate device evidence. | Bar-specific coverage and verdict (3.1, 3.3), live acceptance (4.2). |
| O4 | Who signs off on live glass and handles native tint drift? | Floating-bar UI/QA owner owns the D4 matrix and handles divergence separately. | Device receipt (5.3), not static handoff. |
| O5 | Who dispositions the island renderer/model discrepancy? | Island owner evaluates the actual path and HC separately; retain the specified static model with an explicit caveat. | Renderer follow-up (5.3), not static model work. |

## Integration

- Proposal: writes only the four OpenSpec files under `openspec/changes/add-design-contrast-check/`. Apply: checker, fixtures and local documentation under `Scripts/design-contrast/`; no shared implementation files. The isolated packet may be handed off without a build or GUI run; record reviewer/integrator receipt, not merge approval. Before the feature PR merges into `develop`, the merge owner updates `README.md` and `CLAUDE.md` in that PR, verifies the final diff and `make lint`, `make build`, `make smoke`, `make test` and `make docs-check`, obtains independent PR review and names the post-merge archival owner. No new UI snapshots or G0 run for this tool.
- Read-only shared inputs: `DESIGN.md` and `Design/System/tokens.json`. Leave `Scripts/gen-design.py`, `Packages/HaloUI/Sources/HaloUI/Generated/Tokens.swift`, the generated AccentColor asset and `website/src/styles/tokens.css` unchanged. Keep `ColorTokenTests`, `IslandTokenTests` and the rendered/Swift island checks intact.
- Future integration seam: the lead chooses one additive call site in `Makefile` (`lint`) or `Scripts/lint-guards.sh` after palette repair; `.github/workflows/ci.yml` already invokes shared lint. Preserve that hosted entry point regardless of canary retirement. No workflow or shared lint edits here, and no new Make target. Token-writing changes supply classifications and pairs through the shared design-review and lint path.
- **Migration identifiers:** none reserved, added, or renumbered. No database, app schema, XPC contract or generated token format changes. All repository references are from `develop` at `c67bcb47a8115270aa48be6826f3e820b796836f`; there is no dependency on unmerged work.
- Shared coordination only: provisional train `v6-meeting-capture`, `v7-notes-editor`, `v8-speech-timing`, `v9-time-views`, `v10-meeting-notes`, `v11-context-retrieval`, `v12-notes-vault`, `v13-model-browser`, then any Ask slice without reserving a hole. Final ordinals are bound by the single data owner at integration. The shared release G0 condition names are `brain-saturated`, `meeting-prefill`, `ask-generating` and `postpass-summary`, one per condition. This checker neither registers nor consumes them. Its offline execution is not a product preference: this change does not implement or consume the shared Offline policy (first implemented by `add-model-browser`) or recovery gate (first implemented by `add-notes-vault`).
