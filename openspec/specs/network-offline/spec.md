# network-offline Specification

## Purpose

The Offline preference gives owners control over Halo's managed model transfers and preserves interrupted download work for explicit resumption.

## Requirements

### Requirement: One saved Offline preference

Halo SHALL load the saved Offline preference before automatic model download producers can run. Privacy settings and the existing onboarding, Settings, diagnostics, and launch producers SHALL share the app-owned admission policy.

#### Scenario: Startup while Offline

- **GIVEN** Offline was enabled when Halo last quit
- **WHEN** Halo launches with saved onboarding consent or a paused model queue
- **THEN** the model download client receives zero requests and the paused entries remain paused.

### Requirement: Admission throughout a transfer

Managed model download attempts SHALL use one admission grant across dispatch, redirects, retries, and staging promotion. Entering Offline SHALL revoke the grant, cancel in-flight work, and preserve staged bytes and paused queue state.

#### Scenario: Offline changes during a response

- **WHEN** a model response, redirect, or staging promotion is pending as Offline is enabled
- **THEN** the revoked attempt cannot continue or promote files, the queue item is paused, and staged bytes remain available.

#### Scenario: Explicit resume after returning online

- **WHEN** the owner turns Offline off
- **THEN** revoked work stays paused and a later explicit Resume can use the staged bytes under a fresh grant.

### Requirement: Local actions and explicit Re-download

Halo SHALL keep verification, selection, and removal of installed models available in Offline mode. Re-download SHALL require current online admission before starting its removal or transfer. A revocation during removal SHALL prevent the replacement transfer from starting.

#### Scenario: Re-download refused or cancelled before removal

- **WHEN** Re-download is requested while Offline or its grant is revoked before removal starts
- **THEN** Halo keeps the installed copy and makes zero replacement requests.

#### Scenario: Re-download while online

- **WHEN** the owner chooses Re-download and its grant remains valid
- **THEN** Halo replaces the installed copy using the existing online download flow.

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
