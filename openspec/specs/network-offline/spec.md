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
