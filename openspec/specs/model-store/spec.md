# model-store Specification

## Purpose

Defines pointer feedback and selection behavior for downloadable model rows in onboarding and Settings.

## Requirements

### Requirement: Hover feedback for model selection

Enabled model checklist rows in onboarding and Settings SHALL show neutral hover feedback across the clickable width and clear it when the pointer leaves. Checked state SHALL use the existing checkmark.

#### Scenario: Choose a model with the pointer

- **WHEN** the pointer enters an enabled row and then clicks it once
- **THEN** the hover fill appears on entry and the click toggles that row once
- **AND** only the separate Download control starts a download

#### Scenario: Leave or disable a row

- **WHEN** the pointer leaves the row or the row is disabled
- **THEN** the hover fill clears and the checkmark continues to reflect the selection
- **AND** a disabled row cannot toggle
