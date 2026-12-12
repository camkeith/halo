# Design

## Context

Privacy writes the app-owned, observable `ModelEgressSettings.isOffline`. The Settings Models host builds its checklist from `ModelsPaneBuilder.state`. Onboarding uses `ModelDownloadCopy.offlineLine` to explain the same restriction.

## Decisions

Read `sources.network?.isOffline` while evaluating the Models host's SwiftUI body and pass the value through the existing builder into the HaloUI checklist state. The observable getter allows SwiftUI to refresh the mounted pane when the owner changes the preference. Fixtures without a network settings object retain their existing online default.

Keep the existing Download title and selection logic. When the control is present, place the shared explanation in its section and apply the disabled state to the button alone. This keeps speech and cleanup checkboxes available even with an empty selection.

## Risks

A preference change can arrive between rendering an enabled button and handling its action. The existing transfer-time admission check must still run. Returning online only recomputes the button state.
