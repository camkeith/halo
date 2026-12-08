# Spec Delta: design-contrast

## Purpose

Detect disagreement between the Touchstone color sources and regressions in the declared foreground and background pairs without building or launching Halo.

## ADDED Requirements

### Requirement: Standalone read-only check

The checker SHALL run offline from `Scripts/design-contrast/` using the system Python standard library. It SHALL read `DESIGN.md` and `Design/System/tokens.json` by default, support explicit test input paths, and SHALL NOT modify either input or generated output. The existing Makefile, shared lint and CI SHALL NOT invoke it as part of this change.

#### Scenario: Matched fixture
- **WHEN** both inputs are valid, all required declarations are present and all hard checks pass
- **THEN** the checker exits `0` and reports the checks performed and any advisory or device-only cases separately

#### Scenario: Broken input
- **WHEN** an input is unreadable, a consumed map is malformed or contains duplicate keys, or a pair references an unknown token
- **THEN** the checker exits `2` and identifies the input or key, rather than claiming that zero pairs passed

### Requirement: Source parity for shared color values

The checker SHALL compare normalized shared color values between the initial `DESIGN.md` front matter and JSON. It SHALL require light and dark counterparts, apply same-theme High Contrast fallback, and report missing or unequal values without using prose as a fallback source.

#### Scenario: Explicit aliases and tint opacity
- **WHEN** the checker compares the source documents
- **THEN** it includes the documented band A alias, illustration ramp, icon grounds and floating-bar tint opacity through their explicit cross-source mappings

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

### Requirement: Pair coverage and thresholds

The checker SHALL enforce the minimum pair inventory and explicit component text-fill coverage. It SHALL measure declared pairs with WCAG sRGB relative luminance across light, dark and both High Contrast appearances, using same-theme fallback. The general floors SHALL be `4.5:1` for text and `3:1` for meaningful graphics and control boundaries.

#### Scenario: Below threshold with matched sources
- **WHEN** a matching fixture contains a valid text pair whose unrounded ratio is below `4.5:1` in dark High Contrast
- **THEN** exit is `1` and the diagnostic identifies the declaration, foreground, background, `darkHC`, measured ratio and `4.5:1` floor

#### Scenario: No rounded pass
- **WHEN** a measured ratio is just below the floor but would round up to it
- **THEN** the checker records a failure and does not present the rounded ratio as a passing value

#### Scenario: Coverage is lost
- **WHEN** a required pair is dropped or a component declares a new text-bearing fill without coverage
- **THEN** exit is `1` and the report names the missing pair or component, even if the remaining measured pairs pass

#### Scenario: Restricted fills
- **WHEN** `ink-3` is not declared for `sidebar-selection` or `gold-wash`
- **THEN** the checker does not invent that combination
- **AND WHEN** either fill is explicitly paired with a text color outside its `allowedText` set
- **THEN** the checker identifies the disallowed pair

### Requirement: Touchstone color limits

The checker SHALL enforce the documented gold luminance bounds, a neutral OKLCH chroma cap of `0.010`, and a base-appearance warning to gold-ink separation of at least `40` CIE76.

#### Scenario: Pair contrast passes but a palette limit fails
- **WHEN** a neutral violates the chroma cap even though its declared pairs meet their floors
- **THEN** the checker exits `1` and reports the color, appearance, measured chroma and cap

### Requirement: Render-context checks remain explicit

The checker SHALL evaluate the notch hull and dial with dark-family slots even in the light system appearance, and preserve the `1.25:1` dial hover step and the `1.75:1` ghost shadow floor. All displayed processing stops and the ghost light stop SHALL meet `3:1`. It SHALL check floating-bar labels against opaque tint and a deterministic alpha-over proxy, and SHALL identify actual system glass measurements as device-only. A passing static check SHALL NOT be reported as a rendered contrast pass.

#### Scenario: The notch is always dark
- **WHEN** hull pairs and ribbon stops are checked for a light system appearance with Increase Contrast
- **THEN** the checker uses `darkHC` or its `dark` fallback, not `lightHC` or `light`, and gates the displayed ribbon using the actual per-stop opacities

#### Scenario: A ghost stop crosses its own floor
- **WHEN** ghost shadow is between `1.75:1` inclusive and `3:1` exclusive
- **THEN** that context stop passes its specific floor without lowering the opaque hull or processing floors

#### Scenario: Glass proxy passes
- **WHEN** bar labels meet `4.5:1` on opaque tint and the declared proxy backdrops
- **THEN** the report still lists white document, black terminal, photo and video live glass checks as device-only

### Requirement: Standalone acceptance evidence

The implementation SHALL provide offline synthetic fixtures that distinguish parity, coverage, measurement and invalid input outcomes. The same inputs SHALL produce the same report and exit status on repeat runs. The live-source report SHALL be recorded separately from fixture results and SHALL NOT waive pre-existing findings.

#### Scenario: Existing baseline drift
- **WHEN** fixture checks pass but the live sources disagree
- **THEN** the live command still exits `1` and reports the drift, and no shared lint gate is enabled by this change
