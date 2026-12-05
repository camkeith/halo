# Spec Delta: build-system

## Purpose

Adds HaloPlatform's one third-party dependency, the `insbench` executable, the input safety lint guard, the listening menu bar image check and the Settings window tokens.

## ADDED Requirements

### Requirement: HaloPlatform's one third-party dependency
`Packages/HaloPlatform/Package.swift` SHALL depend on `HaloCore` and on `https://github.com/sindresorhus/KeyboardShortcuts` pinned `exact: "3.1.0"`, and on nothing else. The committed `Package.resolved` SHALL pin KeyboardShortcuts at revision `772133d9dbe800fdac0473226822994c5c162c58`. `project.yml` SHALL still declare no remote package. This replaces the earlier rule that HaloPlatform depends only on HaloCore.

#### Scenario: Pin
- **WHEN** `grep -A5 '"keyboardshortcuts"' Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved` runs
- **THEN** it shows version `3.1.0` and revision `772133d9dbe800fdac0473226822994c5c162c58`

#### Scenario: No remote package in the project
- **WHEN** `make lint` runs
- **THEN** guard 5 passes

### Requirement: KeyboardShortcuts stays inside HaloPlatform
Only Swift files under `Packages/HaloPlatform/Sources/HaloPlatform/` SHALL `import KeyboardShortcuts`, and no manifest other than `Packages/HaloPlatform/Package.swift`, nor `project.yml`, SHALL name it. `make lint` SHALL run guard 10 (`shortcutsConfinement`), which fails on any other import or manifest entry.

#### Scenario: Import in the app rejected
- **WHEN** a Swift file in `App` contains `import KeyboardShortcuts`
- **THEN** `make lint` fails naming guard 10 and the file

#### Scenario: Clean tree passes
- **WHEN** `make lint` runs on this change
- **THEN** it prints `ok shortcutsConfinement`

### Requirement: insbench target
`Packages/HaloPlatform` SHALL contain the executable target `insbench`, depending on `HaloPlatform` only, built with warnings as errors, runnable with `swift run --package-path Packages/HaloPlatform insbench <command>`, and SHALL NOT be linked by `Halo.app`.

#### Scenario: Build
- **WHEN** `swift build --package-path Packages/HaloPlatform --product insbench` runs
- **THEN** it exits 0 with no warning

#### Scenario: Not in the app
- **WHEN** `make build` finishes
- **THEN** the app bundle contains no `insbench` binary

### Requirement: Input safety guard
`make lint` SHALL run guard 9 (`inputSafety`), which fails when a Swift file under `App`, `Services` or `Packages/*/Sources` contains `.defaultTap`, `AXManualAccessibility`, `AXEnhancedUserInterface` or `tccutil`, or when a Swift file outside `Packages/HaloPlatform/Sources/insbench/` contains `.post(tap:` or `CGEventPost(`.

#### Scenario: Active tap rejected
- **WHEN** a Swift file in `App` contains `.defaultTap`
- **THEN** `make lint` fails naming guard 9 and the file

#### Scenario: Clean tree
- **WHEN** `make lint` runs on this change
- **THEN** it prints `ok inputSafety`

### Requirement: Listening menu bar image
`Halo.app` SHALL contain `halo-menubar-listening-18.png` and `halo-menubar-listening-18@2x.png`, and smoke check 10 SHALL fail unless they are byte-identical to the files in `Design/Brand/MenuBar/`.

#### Scenario: Smoke
- **WHEN** `make smoke` runs on a plain build
- **THEN** check 10 passes, and it fails when `halo-menubar-listening-18.png` is missing from the bundle

### Requirement: Settings window tokens
`Design/System/tokens.json` SHALL define `layout.settingsWindow` with `width` 600 and `height` 620, and `make design` SHALL emit them as `HaloTokens.Layout.settingsWindowWidth` and `settingsWindowHeight`. `onboarding.steps` SHALL list `anywhere` after `try`.

#### Scenario: Generated tokens
- **WHEN** `make design` runs
- **THEN** `Tokens.swift` defines both settings window constants and `gen-design.py --check` exits 0
