# Spec Delta: meeting-detection

## MODIFIED Requirements

### Requirement: Offer, never auto-record
For a candidate, while no meeting records and the Ask to record when a call starts setting is on, the app SHALL show a toast "<App> is using your mic." with Record and Not now for 20 s, and a status menu item and a dial control "Record <App> call" while the candidate lasts. Halo SHALL NOT start a meeting without an owner action. Not now SHALL suppress offers for that process until it stops running input.

#### Scenario: Record from the offer
- **WHEN** the owner clicks Record on the offer
- **THEN** a meeting starts with `source_app` set to the app's display name

#### Scenario: Offer ignored
- **WHEN** the offer times out after 20 s
- **THEN** no meeting row exists and no audio was written

#### Scenario: Setting off
- **WHEN** Ask to record when a call starts is off and a candidate appears
- **THEN** no offer is shown and no menu item appears

### Requirement: Offer timing and visibility
An offer that arrives during a dictation SHALL wait until the dictation settles, and an offer interrupted by a dictation SHALL show again with its full time. While Halo is hidden for 1 hour or until next launch, the offer SHALL wait with the other toasts. While hidden for presenting, no offer toast SHALL show. The status menu item SHALL appear in every case. The offer SHALL be withdrawn when the call ends or a meeting starts.

#### Scenario: Offer during a dictation
- **WHEN** a candidate appears while a dictation is active
- **THEN** the offer shows only after the dictation's `settled` signal

#### Scenario: Dictation during an offer
- **WHEN** the owner dictates while the offer shows
- **THEN** the offer leaves and shows again for 20 s after the dictation, if the call still runs

#### Scenario: Bar hidden for an hour
- **WHEN** Halo is hidden for 1 hour, on the bar or at the notch, and a candidate appears
- **THEN** no toast shows and the status menu has "Record <App> call"

#### Scenario: Presenting
- **WHEN** Halo is hidden for presenting and a candidate appears
- **THEN** no toast shows and the status menu has "Record <App> call"
