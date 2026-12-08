# Spec Delta: design-contrast

## Purpose

Detect disagreement between the Touchstone color sources and regressions in the declared foreground and background pairs without building or launching Halo.

## ADDED Requirements

### Requirement: Standalone read-only check

The checker SHALL run offline using the system Python standard library. It SHALL resolve `DESIGN.md` and `Design/System/tokens.json` relative to its repository and support independent `--design` and `--tokens` overrides from any working directory. It SHALL NOT write files. The existing Makefile, shared lint and CI SHALL NOT invoke it as part of the standalone change.

#### Scenario: Matched fixture
- **WHEN** both inputs are valid, all required declarations are present and all hard checks pass
- **THEN** the checker exits `0` and reports the checks performed and any advisory or device-only cases separately

#### Scenario: Broken input
- **WHEN** an input is unreadable, initial front matter is missing, a consumed map is malformed or contains duplicate keys, an appearance slot is misspelled, an opacity is not a finite number in `[0, 1]`, an ordinary pair references an unknown token, or the bar device group has a malformed background descriptor
- **THEN** the checker exits `2`, identifies the input or key, and reports independently evaluable parity findings too if present, rather than claiming that zero pairs passed

#### Scenario: Committed bar device descriptor
- **WHEN** `bar_labels_4.5_device.bg` contains only `bar-tint composited over white, black, #7d7f80 photo, video`
- **THEN** the named bar-device decoder passes that context to the bar model instead of resolving the descriptor as a color token, independently of the bar acceptance policy

### Requirement: Source parity for shared color values

The checker SHALL report parity between the initial `DESIGN.md` front matter and JSON within the scope approved by dated owner decision O2. It SHALL identify unmapped families separately, require light and dark counterparts, apply same-theme fallback only for absent High Contrast slots and report missing or unequal values without relying on prose. If O2 changes the proposed mapping set below, this requirement, fixtures and exclusions SHALL be updated together before scope freeze.

#### Scenario: Explicit aliases and tint opacity
- **WHEN** the checker compares the source documents under the proposed O2 mapping set, if approved
- **THEN** it includes the band A alias, graph band and matte mirrors, named button-state fill/text references, illustration ramp, icon grounds and floating-bar tint opacity through their explicit mappings
- **AND WHEN** a mapped mirror alone drifts while the canonical colors remain unchanged
- **THEN** the checker reports the mismatch and exits `1`

#### Scenario: One side changes
- **WHEN** `DESIGN.md` and JSON specify different hex values for the corresponding `ink` slot
- **THEN** the checker exits `1` and reports the token, appearance and both values even if every contrast pair still passes

#### Scenario: High Contrast fallback and override
- **WHEN** one source explicitly repeats its regular dark value for dark High Contrast and the other falls back to the same value
- **THEN** parity passes for that appearance
- **AND WHEN** the override differs from the resolved counterpart
- **THEN** parity fails for `darkHC`

#### Scenario: Only prose mentions the color
- **WHEN** a JSON color has no mapped front-matter counterpart and is mentioned only in Markdown prose
- **THEN** the checker reports a missing counterpart and exits `1`

#### Scenario: Missing base slot versus missing referenced token
- **WHEN** a referenced color has no JSON dark slot
- **THEN** the checker reports a parity finding and exits `1` if the remaining input is valid; it marks the dependent measurements incomplete and never substitutes light
- **AND WHEN** the referenced JSON token is absent entirely and front matter still declares it
- **THEN** the checker reports both the missing counterpart and the invalid reference and exits `2`

### Requirement: Pair coverage and thresholds

The checker SHALL key required coverage independently of editable groups by role, foreground, background, appearance policy and floor. It SHALL apply WCAG sRGB contrast in light, dark and both High Contrast appearances with same-theme fallback. Floors SHALL be `4.5:1` for text and `3:1` for meaningful graphics and control boundaries. A weaker floor or different role or appearance policy SHALL NOT satisfy an obligation.

#### Scenario: Below threshold with matched sources
- **WHEN** a matching fixture contains a valid text pair whose unrounded ratio is below `4.5:1` in dark High Contrast
- **THEN** exit is `1` and the diagnostic identifies the declaration, foreground, background, `darkHC`, measured ratio and `4.5:1` floor

#### Scenario: No rounded pass
- **WHEN** a measured ratio is just below the floor but would round up to it
- **THEN** the checker records a failure and does not present the rounded ratio as a passing value

#### Scenario: Coverage is lost
- **WHEN** `text_4.5` is replaced by `text_3`, the band B text declaration is removed while its outline remains, or only a fixed-dark dial declaration remains for a required ordinary sidebar text pair
- **THEN** exit is `1` and the report identifies missing `4.5:1` coverage for the correct role and appearance policy, even if all remaining declared measurements pass

#### Scenario: Restricted fills
- **WHEN** `gold-ink` is added both to `gold-wash.allowedText` and its `4.5` text group
- **THEN** the checker exits `1` and reports a policy finding even if contrast passes, since the approved mandatory and permitted sets are independent of those declarations
- **AND WHEN** text on a graphite state uses another foreground or `on-graphite` is used as text on a non-graphite fill
- **THEN** the checker exits `1` and identifies the forbidden use

### Requirement: Classify color uses

The checker SHALL enumerate component fields containing color references or literals before consulting the reviewed inventory, including fields with unknown names. It SHALL require classification of new shared colors and new or changed component color uses, including split and inherited states, as text, meaningful non-text, decorative, illustration or device-only. Unclassified uses and unresolved text fills SHALL be coverage findings.

#### Scenario: Split and new component color uses
- **WHEN** a new shared color is present in both sources but used as an unclassified fill, or a text-bearing composer fill is changed without coverage
- **THEN** exit is `1` and the report identifies the unclassified token or component use
- **AND WHEN** a previously unknown component field uses an existing palette color and has no reviewed classification
- **THEN** exit is `1` and the report identifies the component field path
- **AND WHEN** the split floating-bar label is changed to a color outside the approved label policy
- **THEN** exit is `1` and the report identifies that actual label and bar fill even if the required opaque pairs still pass

### Requirement: Touchstone color limits

The checker SHALL enforce the documented gold luminance bounds, a neutral OKLCH chroma cap of `0.010`, and a base-appearance warning to gold-ink separation of at least `40` CIE76. It SHALL validate the corresponding declarations, the appearance membership and dial `minStep` against the approved contract. Invalid type or range SHALL exit `2`; well-formed contract drift SHALL exit `1`.

#### Scenario: Pair contrast passes but a palette limit fails
- **WHEN** a neutral violates the chroma cap even though its declared pairs meet their floors
- **THEN** the checker exits `1` and reports the color, appearance, measured chroma and cap

#### Scenario: Declaration only changes
- **WHEN** `minStep` is changed from `1.25` to `1.0` without changing colors
- **THEN** the checker reports the weakened contract and exits `1`, even if all measured ratios meet the approved floor

### Requirement: Render-context checks remain explicit

The checker SHALL require opaque `#000000` in all effective hull slots and evaluate the notch hull, dial and ribbon models with dark-family slots in both system themes. It SHALL preserve the `1.25:1` dial hover step and specified ribbon floors of `3:1` for ghost light and both processing endpoints and `1.75:1` for ghost shadow. It SHALL label ribbon results `token model, not renderer evidence`.

#### Scenario: The notch is always dark
- **WHEN** hull pairs and ribbon stops are checked for a light system appearance with Increase Contrast
- **THEN** the checker uses `darkHC` or its `dark` fallback, not `lightHC` or `light`, and measures the specified ribbon endpoints using the declared per-stop opacities

#### Scenario: Matching sources specify a nonblack hull
- **WHEN** both inputs specify the same near-black hull, including if only an HC override is nonblack
- **THEN** the checker exits `1` with a hull contract finding and does not report over-black results as having been measured against that hull

#### Scenario: A ghost stop crosses its own floor
- **WHEN** ghost shadow is between `1.75:1` inclusive and `3:1` exclusive
- **THEN** that context stop passes its specific floor without lowering the opaque hull or processing floors

### Requirement: Floating-bar proxy is separate from device evidence

The checker SHALL check opaque floating-bar tint and report the deterministic alpha-over proxy under the owner-approved bar inventory and proxy policy. Actual glass measurements SHALL remain device-only; no static result SHALL be reported as evidence of rendered contrast.

#### Scenario: Glass proxy passes
- **WHEN** bar labels meet the approved static floor on opaque tint and the proxy also meets that floor on its modeled backdrops
- **THEN** the report still lists device-only checks over a white document, black terminal, photo and video, across both themes and all Reduce Transparency / Increase Contrast combinations, with opaque and glass paths distinguished

### Requirement: Standalone acceptance evidence

The implementation SHALL provide offline synthetic fixtures that distinguish parity, coverage, policy, measurement and invalid input outcomes. The same inputs SHALL produce the same report and exit status on repeat runs. The live-source evidence SHALL separately capture stdout, stderr, direct exit status and input revision and SHALL NOT waive pre-existing findings. Exit `0` SHALL require complete hard coverage.

#### Scenario: Existing baseline drift
- **WHEN** fixture checks pass but the live sources disagree
- **THEN** the live command exits `1` and reports the drift; standalone handoff requires a fully accounted report and diagnosed source findings with tracked repair and integration ownership

#### Scenario: Broken or incomplete live run
- **WHEN** the live run produces exit `2`, a traceback, an unexpected status or an incomplete inventory
- **THEN** it blocks standalone handoff until resolved; it is not a passing result or an automatic palette repair

#### Scenario: Required lint integration
- **WHEN** the repaired integrated tree has a clean standalone run with complete coverage and required lint is wired separately
- **THEN** the CI requirement remains open until `make lint` passes clean and propagates the checker failure on an isolated integrated negative case
