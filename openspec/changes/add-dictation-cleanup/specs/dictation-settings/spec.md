# Spec Delta: dictation-settings

## Purpose

Adds the Cleanup section to Settings › Dictation: the controls that decide whether and how Halo cleans dictation, which apps keep the user's wording, and which profile does the work, with every state of that profile.

## ADDED Requirements

### Requirement: Cleanup settings
Settings › Dictation SHALL contain a Cleanup section with: Clean up dictation (on by default), Style as a radio group with a description per option (Standard by default, Casual, Very casual), Format lists (on by default), Match the text around the cursor (on by default), the "Keep my wording in" app list, and the profile line. Each value SHALL be stored in `UserDefaults` and read at the next dictation; every control SHALL change behavior.

#### Scenario: Turning cleanup off
- **WHEN** the user turns Clean up dictation off and dictates "um hello"
- **THEN** Halo inserts "um hello" and Style, Format lists and Match the text around the cursor are disabled

#### Scenario: Style reaches the model
- **WHEN** the user picks Very casual and dictates English into TextEdit
- **THEN** the control line the service receives contains `[Styling: casual]`

### Requirement: Controls without effect are disabled
A cleanup control that has no effect SHALL be shown disabled, not hidden: Style, Format lists, Match the text around the cursor and the "Keep my wording in" rows, Add App… and Restore Defaults while cleanup is off, Format lists while the dictation language is not English, and Restore Defaults while the app list is the default list. Style SHALL stay enabled in every language while cleanup is on, because it applies on the rules route too.

#### Scenario: Cleanup off disables controls
- **WHEN** Clean up dictation is off
- **THEN** Style, Format lists and Match the text around the cursor are disabled, the "Keep my wording in" rows are dimmed with their remove buttons, Add App… and Restore Defaults disabled, and the profile line of a ready model reads "Off. Turn on Clean up dictation to use it."

#### Scenario: German disables Format lists
- **WHEN** the dictation language is German
- **THEN** Format lists is disabled with the language line under it, and Style stays enabled

#### Scenario: Default app list
- **WHEN** the user has not added or removed an app
- **THEN** Restore Defaults is disabled

### Requirement: Reset restores cleanup
Reset Settings SHALL restore every cleanup value and the default app list.

#### Scenario: Reset Settings
- **WHEN** the user has changed the style and added an app, then chooses Reset Settings
- **THEN** every cleanup value is back to its default and the app list is the default list

### Requirement: Rules-only app list
The "Keep my wording in" list SHALL start with the terminals Halo knows and the common code editors, SHALL show each installed listed app with its icon and name, and SHALL let the user add an application from a file panel with an "Add App…" button, remove a listed app with its own labelled remove button, and restore the defaults. A later Halo version that adds a default SHALL reach users who changed the list, except for apps they removed.

#### Scenario: Adding an app
- **WHEN** the user adds Notes to the list
- **THEN** the next dictation into Notes takes the rules route with reason `rulesOnlyApp`

#### Scenario: Restoring defaults
- **WHEN** the user has removed Xcode and added Notes, then chooses Restore Defaults
- **THEN** the list is the default list again

### Requirement: Terminals are fixed rows
Installed terminals SHALL be shown in the list as fixed rows marked "Always" with no remove button.

#### Scenario: Terminal cannot be removed
- **WHEN** Terminal is installed
- **THEN** its row shows "Always" and has no remove button

### Requirement: Cleanup profile line
The Cleanup section SHALL name the model as "S1-mini by Superwhisper" and SHALL state its real readiness from the model store and the speech service: not downloaded, downloading with a percentage, checking the download, a download that failed its check, starting on this Mac, runs on this Mac, or could not start; while cleanup is off, a ready model's line says cleanup is off. When the model is not downloaded or its download failed, the line SHALL offer an in-place "Download S1-mini" action.

#### Scenario: Model not downloaded
- **WHEN** s1-mini is not installed
- **THEN** the profile line reads "Not downloaded. Cleanup uses rules until it is." and Download S1-mini starts its download

#### Scenario: Service could not start the model
- **WHEN** s1-mini is installed and verified but the speech service reports its load failed
- **THEN** the profile line says it could not start and that dictation uses rules, and the Dictation Status section shows a row with a Diagnostics action, and Diagnostics shows S1-mini as "Couldn't start" with "Dictation uses rules."

### Requirement: Profile line names what overrides the model
When s1-mini is ready but the next dictation will use rules, the profile line SHALL say why: Low Power Mode, or a dictation language other than English.

#### Scenario: Low Power Mode in the profile line
- **WHEN** s1-mini is ready and Low Power Mode is on
- **THEN** the profile line reads "Ready on this Mac. Low Power Mode uses rules for now."

#### Scenario: German with the model ready
- **WHEN** s1-mini is ready and the dictation language is German
- **THEN** the profile line reads "Ready on this Mac for English dictation."

### Requirement: Cleanup language line
When the dictation language is not English, the Cleanup section SHALL say what cleanup does in that language and that AI cleanup is English only.

#### Scenario: German dictation language
- **WHEN** the dictation language is German
- **THEN** the section says "Cleanup in German uses language rules. AI cleanup is English only."

#### Scenario: A language with generic rules
- **WHEN** the dictation language is Polish
- **THEN** the section says "Cleanup in Polish removes repeated words and fixes spacing. AI cleanup is English only."

### Requirement: Low Power Mode status
While Low Power Mode is on and cleanup is enabled, the Dictation Status section SHALL show "Low Power Mode is on, so cleanup uses rules only." and SHALL update when the power state changes.

#### Scenario: Low Power Mode turned on
- **WHEN** the user turns Low Power Mode on with Settings open
- **THEN** the Status row appears without reopening Settings

### Requirement: Cleanup settings snapshots
Every new Cleanup state SHALL be registered for whole-window snapshots, scrolled so the whole Cleanup section is in frame, and rendered in light and dark by `make snapshots`: defaults, cleanup off, model not downloaded, downloading, could not start, a non-English language, a customized app list and Low Power Mode; could not start and Low Power Mode SHALL also be rendered at the top of the pane, so their Status rows are in frame.

#### Scenario: Snapshot run
- **WHEN** `make snapshots` runs
- **THEN** `build/snapshots/` contains light and dark PNGs for `settings-dictation-cleanup`, `settings-dictation-cleanup-off`, `settings-dictation-cleanup-not-downloaded`, `settings-dictation-cleanup-downloading`, `settings-dictation-cleanup-failed`, `settings-dictation-cleanup-language`, `settings-dictation-cleanup-custom-list`, `settings-dictation-cleanup-low-power`, `settings-dictation-cleanup-failed-status` and `settings-dictation-cleanup-low-power-status`

### Requirement: Diagnostics shows a cleanup model that could not start
When s1-mini is verified on disk but the speech service could not load it, Diagnostics SHALL show S1-mini as "Couldn't start" with "Dictation uses rules.", and that state SHALL be registered for whole-window snapshots in light and dark.

#### Scenario: Diagnostics snapshot
- **WHEN** `make snapshots` runs
- **THEN** `build/snapshots/` contains `diagnostics-cleanup-failed-light.png` and `diagnostics-cleanup-failed-dark.png`, whose Models and speech section shows S1-mini as "Couldn't start"

### Requirement: Onboarding shows cleanup
Onboarding's Try it step SHALL show the cleaned text of the user's test dictation, with the words as spoken under it when cleanup changed them, and its hallmark SHALL name S1-mini when the model's output was used.

#### Scenario: Try it with fillers
- **WHEN** the user says "um this is uh a test" in Try it with s1-mini ready
- **THEN** the step shows the cleaned sentence, a line "You said: “um this is uh a test”" under it, and the hallmark reads "on this Mac · Parakeet Ultra · S1-mini · " followed by the measured seconds
