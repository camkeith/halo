## ADDED Requirements

### Requirement: Offline feedback for the Settings model checklist

Whenever Settings > Models displays the speech and cleanup checklist's Download control, it SHALL reflect Halo's current Offline preference. While Offline, the control SHALL be disabled and the pane SHALL display the onboarding explanation directing the owner to Settings > Privacy. The checkboxes SHALL remain editable.

#### Scenario: Open Settings while Offline

- **GIVEN** a missing speech or cleanup model is checked and Halo is Offline
- **WHEN** the owner opens Settings > Models
- **THEN** that selection is checked, Download is disabled, and the Offline explanation appears alongside it.

#### Scenario: Change the selection while Offline

- **GIVEN** the checklist is open and a model is checked
- **WHEN** Halo enters Offline and the owner changes the checked models
- **THEN** the pane updates in place, reflects the new selection, and keeps Download disabled with the explanation visible.

#### Scenario: Return online with the checklist open

- **WHEN** the owner turns Offline off with the checklist open
- **THEN** the explanation disappears, the current checkmarks persist, and Download is enabled exactly when at least one model is checked
- **AND** the checklist starts a transfer only after an explicit Download action.
