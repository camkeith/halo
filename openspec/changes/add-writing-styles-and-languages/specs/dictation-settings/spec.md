# Spec Delta: dictation-settings

## MODIFIED Requirements

### Requirement: Cleanup settings
Settings › Dictation SHALL contain a Cleanup section with: Clean up dictation (on by default), Format lists (on by default), Match the text around the cursor (on by default), the "Keep my wording in" app list, and the profile line; and a Writing style section with one row per kind of writing. Each value SHALL be stored in `UserDefaults` and read at the next dictation; every control SHALL change behavior.

#### Scenario: Turning cleanup off
- **WHEN** the user turns Clean up dictation off and dictates "um hello"
- **THEN** Halo inserts "um hello" and the Writing style rows, Format lists and Match the text around the cursor are disabled

#### Scenario: Style reaches the model
- **WHEN** the user sets Everywhere else to Very casual and dictates English into TextEdit
- **THEN** the control line the service receives contains `[Styling: casual]`

### Requirement: Controls without effect are disabled
A cleanup control that has no effect SHALL be shown disabled, not hidden: the Writing style rows, Format lists, Match the text around the cursor and the "Keep my wording in" rows, Add App… and Restore Defaults while cleanup is off, Format lists while English is none of the dictation languages, and Restore Defaults while the app list is the default list. The Writing style rows SHALL stay enabled in every language while cleanup is on, because styles apply on the rules route too.

#### Scenario: Cleanup off disables controls
- **WHEN** Clean up dictation is off
- **THEN** the Writing style rows, Format lists and Match the text around the cursor are disabled, the "Keep my wording in" rows are dimmed with their remove buttons, Add App… and Restore Defaults disabled, and the profile line of a ready model reads "Off. Turn on Clean up dictation to use it."

#### Scenario: German disables Format lists
- **WHEN** German is the only dictation language
- **THEN** Format lists is disabled with the language line under it, and the Writing style rows stay enabled

#### Scenario: Default app list
- **WHEN** the user has not added or removed an app
- **THEN** Restore Defaults is disabled
