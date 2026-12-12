# Proposal

## Why

Settings > Models enables Download when a speech or cleanup model is checked while Halo is Offline. Clicking it does nothing because Halo rejects the transfer. Onboarding already explains how to resume downloading.

## What Changes

- Disable the checklist's Download button while Offline and display the same instructions as onboarding.
- Keep the checkboxes editable. When Offline is turned off, restore the button for the current selection and wait for an explicit download request.

## Capabilities

### New Capabilities

### Modified Capabilities

- `network-offline` gains a requirement for the speech and cleanup checklist in Settings > Models.

## Impact

This affects the Models settings host, its checklist view state, and the section containing the Download button.
