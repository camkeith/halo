# Spec Delta: dictation-session

## MODIFIED Requirements

### Requirement: Stored dictation language
The main dictation language SHALL be stored in defaults as `dictation.language`, default `en`. Each session SHALL use the language remembered for the app in front at its start, or the main language when none is remembered, and SHALL keep it until it ends. Halo SHALL NOT detect the language.

#### Scenario: Default
- **WHEN** no language is stored
- **THEN** sessions use `en`

#### Scenario: A remembered app
- **WHEN** the main language is English and Spanish is remembered for the app in front
- **THEN** the session uses `es`, also when the focus moves to another app before it ends
