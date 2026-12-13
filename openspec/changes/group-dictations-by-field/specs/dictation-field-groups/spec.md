# Dictation field groups

## Purpose

Group consecutive dictations that landed in the same known text box while preserving each dictation as a separate history record.

## ADDED Requirements

### Requirement: Group successful insertions by field

The Dictations timeline SHALL group adjacent successful insertions when Halo confirms they landed in the same live, nonsecure editable field. Halo SHALL verify the identity of the field used for the write. An app, window or display name alone SHALL NOT determine a group.

#### Scenario: Two dictations into one draft

- **WHEN** two successive dictations land in the same confirmed editable field
- **THEN** the timeline displays them together, in order, and each can still be opened and acted on independently

#### Scenario: Two text boxes in one window

- **WHEN** two successive dictations land in different text boxes in the same window
- **THEN** they appear separately in the timeline

#### Scenario: Unknown destination

- **WHEN** Halo cannot confirm a field, handles a secure target, or saves a dictation without inserting it
- **THEN** the dictation has no field group

### Requirement: Store only an opaque group identifier

The encrypted library SHALL store an optional random group ID. Halo SHALL NOT persist raw accessibility identifiers, field contents read from other apps, window titles or URLs for grouping. Existing records without an identifier SHALL remain individually visible.

#### Scenario: Existing history and restart

- **WHEN** an owner upgrades and relaunches Halo
- **THEN** the timeline preserves existing records and completed groups. A new insertion joins a group only when Halo can prove a match in its current runtime

#### Scenario: Filter or delete one member

- **WHEN** a date filter hides a member of a group or the owner deletes one member
- **THEN** only remaining matching members are displayed, with their existing playback, edit, copy, search and deletion behavior
