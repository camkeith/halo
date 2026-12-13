## Why

The model checklist row is clickable across its full width in onboarding and Settings. The row gives no pointer feedback, so its label and empty space do not look actionable.

## What Changes

- Show the existing neutral hover fill anywhere over an enabled model checklist row.
- Keep the checkbox as the selection indicator and toggle it with one click. A separate Download control starts the download.

## Capabilities

### New Capabilities

### Modified Capabilities

- `model-store`: define interaction for selectable model rows.

## Impact

Onboarding, speech model Settings and the recommended language-model row share the change through ModelCheckRow.
