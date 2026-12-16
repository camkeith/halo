# Spec Delta: design-system

## Purpose

Defines how the Touchstone design system in `Design/` (tokens, fonts, brand assets) reaches the native app, and how the build keeps the Swift side identical to `Design/System/tokens.json` and the brand files.

## ADDED Requirements

### Requirement: Tokens have one source
The color, spacing, radius, layout and typography-style values the app uses SHALL be generated from `Design/System/tokens.json`, and the generated files SHALL be committed.

#### Scenario: Regenerate after a token change
- **WHEN** a developer changes a value in `tokens.json` and runs `make design`
- **THEN** each generated file that contains that token is rewritten with the new value, and no other file changes

#### Scenario: Drift fails lint
- **WHEN** `tokens.json` or a generated token file is edited so that the committed generated files no longer match what the generator would produce
- **THEN** `make lint` exits non-zero and names each out-of-date generated file

### Requirement: No literal styling values
Hand-written app and UI code SHALL take every color, size, inset, spacing and type style that a token defines from the generated tokens, never from a literal. Only the one resolver that turns token values into platform colors MAY build a color from components, and tests are exempt. `make lint` SHALL fail on a literal color in hand-written app or UI code.

#### Scenario: Literal color fails lint
- **WHEN** a hand-written app or UI source file, outside the tests and the token resolver, builds a color from literal components (such as `NSColor(red:green:blue:alpha:)`, `Color(red:green:blue:)`, `#colorLiteral` or a `0xRRGGBB` literal)
- **THEN** `make lint` exits non-zero and names that file

#### Scenario: Literal color in a test
- **WHEN** the same construction appears only in a test source file
- **THEN** `make lint` does not report it

### Requirement: Colors resolve per appearance
Each color token SHALL resolve to its `light` value in light appearance and its `dark` value in dark appearance. Under Increase Contrast it SHALL resolve to `lightHC` or `darkHC` when the token defines them, and to `light` or `dark` otherwise.

#### Scenario: Ground in light and dark
- **WHEN** the ground color is resolved in light appearance and then in dark appearance
- **THEN** it yields #e9edeb and then #101412

#### Scenario: High-contrast value
- **WHEN** the gold-ink color is resolved in the high-contrast light appearance
- **THEN** it yields #5f390d (its `lightHC` value), not #815923

#### Scenario: Token without high-contrast values
- **WHEN** the ink color, which defines no high-contrast values, is resolved in the high-contrast dark appearance
- **THEN** it yields its `dark` value #e6ebe8

### Requirement: Type styles resolve per face
Each Touchstone type style SHALL resolve to its face at the style's size: Archivo and Martian Mono from the bundled files with the style's width and weight axes, SF Pro from the system font and New York from the system serif design at the style's weight. Text set in a type style SHALL also apply the style's tracking and line height.

#### Scenario: Bundled face style
- **WHEN** the `title-empty` type style is resolved to a font
- **THEN** it is Archivo at 24 pt carrying the variation values width 112 and weight 560

#### Scenario: System face style
- **WHEN** the `body` type style is resolved to a font
- **THEN** it is the system UI font at 13 pt and regular weight

### Requirement: Graphite accent
The app's accent color SHALL be the graphite token (#3b413e light, #6a706d dark). Gold SHALL NOT be used as the accent or for any control, selection or focus ring.

#### Scenario: Accent color asset
- **WHEN** the built app's asset catalog is inspected
- **THEN** its global accent color is named `AccentColor` and holds #3b413e for light and #6a706d for dark

### Requirement: Bundled brand fonts with licenses
The app SHALL bundle the unmodified Google Fonts variable files `Archivo[wdth,wght].ttf` and `MartianMono[wdth,wght].ttf`, register them for its own process at launch, and ship each font's SIL OFL 1.1 license text beside it. System faces (SF Pro, New York, SF Mono) SHALL NOT be bundled.

#### Scenario: Fonts available after launch
- **WHEN** Halo has launched
- **THEN** the font families "Archivo" and "Martian Mono" are available to the app process

#### Scenario: Licenses ship with the fonts
- **WHEN** the built app bundle is inspected
- **THEN** it contains both `.ttf` files with the pinned SHA-256 checksums, an OFL text for each whose first line is the font's copyright notice, and no other font files

### Requirement: Brand assets come from Design/Brand
The app icon SHALL be compiled from `Design/Brand/AppIcon/Halo.icon`, and the menu bar item image SHALL come from `Design/Brand`, referenced in place, never as a hand-edited copy.

#### Scenario: App icon source
- **WHEN** the built app is inspected
- **THEN** its `CFBundleIconName` is `Halo` and its compiled asset catalog contains the icon rendered from `Halo.icon`

#### Scenario: Menu bar image source
- **WHEN** the repository and the project definition are inspected
- **THEN** the menu bar image is referenced from its file under `Design/Brand` and no copy of that image exists elsewhere in the repository

### Requirement: Brand color lint runs with lint
`make lint` SHALL run the brand color lint (`Design/Brand/source/lint_colors.py`), so a brand SVG or `Halo.icon` color that is not in the one gold set fails the same command that checks code.

#### Scenario: Off-palette brand color
- **WHEN** an SVG under `Design/Brand` contains a color that is neither a token, a logo-ramp stop nor on the logo ramp
- **THEN** `make lint` exits non-zero and names that file
