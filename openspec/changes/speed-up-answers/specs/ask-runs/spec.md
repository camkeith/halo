# Spec Delta: ask-runs

## ADDED Requirements

### Requirement: Ask loads its model when a draft starts
When a draft in Ask or Quick Ask goes from empty to not empty, Halo SHALL ask the language model service to load the model the next reply would use. It SHALL not do so when no model is ready or while a meeting is recording. The early load SHALL not wait for memory, and it SHALL not start when the model fits only without another one: it loads at once or fails. (Another app can take memory between that check and the load; then the search model may go, as it may for a question.) A failure SHALL not be shown. This SHALL not change an existing selection; when the service has none yet, the model it loads becomes the selected one, as the question itself would make it.

#### Scenario: First question of the day
- **WHEN** Cameron types the first character in Ask and the model is not in memory
- **THEN** the model starts loading before the question is sent

#### Scenario: A meeting is recording
- **WHEN** Cameron types in Ask while a meeting records
- **THEN** nothing is loaded until the question is sent

#### Scenario: Not enough memory
- **WHEN** the early load is refused for memory
- **THEN** it fails at once, no message appears, and a question sent next does not wait for it

#### Scenario: The search model is in memory
- **WHEN** the model would fit only without the search model
- **THEN** the early load does not start, and the question does what it does today

#### Scenario: Dictation into the composer
- **WHEN** the dictation key is held while the early load runs
- **THEN** the load waits as any other load does
