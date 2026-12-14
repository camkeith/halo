# Spec Delta: build-system

## Purpose

Adds the Ask snapshot entries.

## ADDED Requirements

### Requirement: Ask screens are snapshotted
`make snapshots` SHALL render every Ask screen state registered in `App/WindowSnapshot.swift` as a whole window in light and dark, from Debug fixtures that need no model and no network, including the notch Ask states and Ask's toasts, Reduce Motion stills, and Increase Contrast and Reduce Transparency variants set through a per-entry appearance override.

#### Scenario: Snapshot run
- **WHEN** `make snapshots` runs on a Debug build
- **THEN** `build/snapshots/` contains a light and a dark PNG for every `ask-` and `quick-ask-` entry
