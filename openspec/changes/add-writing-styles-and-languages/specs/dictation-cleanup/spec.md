# Spec Delta: dictation-cleanup

## MODIFIED Requirements

### Requirement: Style on every route
The style of the dictation's kind of writing SHALL shape the output on every route that cleans: the model receives its preset in the control line, and Very casual output SHALL stay lowercase at sentence starts (except "I", its contractions, all-caps words and words with an inner capital or a digit) and SHALL lose its final period as the Final period requirement of `writing-styles` says, on the model route, the rules route and every fallback. Apps in Keep my wording in SHALL get no style.

#### Scenario: Very casual in an empty field
- **WHEN** the style is Very casual, the field is empty and the model returns "sounds good, see you then."
- **THEN** Halo inserts "sounds good, see you then"

#### Scenario: Very casual on the rules route
- **WHEN** the style is Very casual, Low Power Mode is on and the user says "Sounds good period"
- **THEN** the inserted text has no final period

#### Scenario: A code editor
- **WHEN** every kind is Very casual and the owner dictates "Open the file." into an app in Keep my wording in
- **THEN** Halo inserts "Open the file."
