# Spec Delta: build-system

## Purpose

Adds the `HaloPlatform` package and its confinement guard, the microphone entitlement and usage description with their smoke check, generated onboarding and motion tokens, and the guard that keeps brand image copies identical.

## ADDED Requirements

### Requirement: HaloPlatform package
`Packages/HaloPlatform` SHALL be a local Swift package (swift-tools 6.2, macOS 26.0, warnings as errors) with product `HaloPlatform` and test target `HaloPlatformTests`, depending only on `HaloCore`. The Halo scheme SHALL run `HaloPlatformTests`, and `swift test --package-path Packages/HaloPlatform` SHALL pass without a network or a permission prompt. It SHALL have its own `CLAUDE.md`.

#### Scenario: Package tests
- **WHEN** `swift test --package-path Packages/HaloPlatform` runs on a Mac with no grants for the test runner
- **THEN** it exits 0 and no permission alert appears

### Requirement: HaloPlatform confinement
Only the `Halo` app target SHALL link `HaloPlatform`; the services SHALL NOT, and `HaloAppTests` SHALL import it (and `HaloModels`) without linking it. Lint guard 8 (`platformConfinement`) SHALL fail on `import HaloPlatform` in any Swift file under `Services/` and on any `HaloPlatform` mention in a `Packages/*/Package.swift` other than its own.

#### Scenario: Services stay clean
- **WHEN** `make build` finishes
- **THEN** `HaloSpeech.xpc` and `HaloLLM.xpc` contain no `HaloPlatform` symbol and the app's code does

#### Scenario: A service imports HaloPlatform
- **WHEN** a Swift file under `Services/` contains `import HaloPlatform`
- **THEN** `make lint` prints a line starting `FAIL platformConfinement` and exits 1

### Requirement: Microphone entitlement and usage description
Both app entitlements files SHALL grant `com.apple.security.device.audio-input`, and the app's Info.plist SHALL contain `NSMicrophoneUsageDescription`. Smoke check 14 (`microphone`) SHALL fail when the built app's signed entitlements lack the key or its Info.plist lacks the description.

#### Scenario: Smoke check
- **WHEN** `make smoke` runs on a fresh `make build`
- **THEN** its output contains `ok 14 microphone`

#### Scenario: Missing usage description
- **WHEN** the smoke check runs on a copy of the app whose Info.plist lacks `NSMicrophoneUsageDescription`
- **THEN** its output contains `FAIL 14 microphone`

### Requirement: Generated onboarding and motion tokens
`Scripts/gen-design.py` SHALL emit `HaloTokens.Onboarding` (`windowWidth`, `windowHeight`, `plateWidth`) and `HaloTokens.Motion` (durations in seconds, live attack and release) from `Design/System/tokens.json`, and `make lint` SHALL fail when the generated file is out of date.

#### Scenario: Token change without regeneration
- **WHEN** `tokens.json` `onboarding.window` changes and `make design` is not run
- **THEN** `make lint` fails on the token check

### Requirement: Brand image copies stay identical
Lint guard 7 (`brandCopies`) SHALL fail when any SVG in `Packages/HaloUI/Sources/HaloUI/Resources/Brand/` differs byte for byte from the file of the same name in `Design/Brand/logo/`, or has no such source.

#### Scenario: Edited copy
- **WHEN** one byte of `Packages/HaloUI/Sources/HaloUI/Resources/Brand/halo-mark.svg` changes
- **THEN** `make lint` prints a line starting `FAIL brandCopies` and exits 1
