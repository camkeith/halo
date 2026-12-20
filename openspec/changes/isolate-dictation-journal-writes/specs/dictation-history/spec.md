# Dictation history delta

## ADDED Requirements

### Requirement: Dictation can journal during an admitted Vault write

Begin, frame appends, finish and settlement SHALL proceed during an admitted Vault library write. Halo SHALL keep the durable begin and finish barriers and publish each retained session exactly once. A committed transcript and retryable audio SHALL be readable by session before publication completes. A discarded session SHALL leave no journal rows, library rows, or recoverable audio key.

#### Scenario: A Vault note is publishing

- **WHEN** a Vault transaction holds the primary database writer and an ordinary dictation begins, captures two frames, finishes and settles before that writer is released
- **THEN** the independent encrypted journal commits the dictation and recording rows at begin and finish, keeps the outcome, and the committed-session check reads the finished words without waiting for the Vault write
- **AND** after the writer is released the library contains one searchable dictation and one playable recording with the same IDs and metadata

#### Scenario: Halo quits during publication

- **WHEN** the process stops before the primary commit or after commit but before the independent journal is cleared
- **THEN** opening the library repeatedly yields a single retained session with its authenticated audio, transcript, and recorded outcome
- **AND** a previously committed deletion does not reappear

#### Scenario: Pending audio must be shredded

- **WHEN** a dictation is discarded for a secure field or when expired audio is shredded from a journaled session
- **THEN** cleanup removes the recoverable wrapped key from every owning store before it reports success, and reopening does not restore the removed data
