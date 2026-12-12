# Spec Delta: build-system

## Purpose

Adds the clock-pattern lint guard and the Ask snapshot entries.

## ADDED Requirements

### Requirement: No hard-coded 24-hour clock patterns
`make lint` SHALL fail when a Swift string literal `"HH:mm"` or `"H:mm"` appears in `App/` or `Packages/HaloUI/Sources/`, so every time of day follows the Mac's clock setting.

#### Scenario: Probe
- **WHEN** a file under `App/` contains `let f = "HH:mm"`
- **THEN** `make lint` prints a `FAIL clockPatterns` line naming that file and exits non-zero

### Requirement: Ask screens are snapshotted
`make snapshots` SHALL render every Ask screen state registered in `App/WindowSnapshot.swift` as a whole window in light and dark, from Debug fixtures that need no model and no network, including the island and floating bar Ask states, Reduce Motion stills, and Increase Contrast and Reduce Transparency variants set through a per-entry appearance override.

#### Scenario: Snapshot run
- **WHEN** `make snapshots` runs on a Debug build
- **THEN** `build/snapshots/` contains a light and a dark PNG for every `ask-` and `quick-ask-` entry
