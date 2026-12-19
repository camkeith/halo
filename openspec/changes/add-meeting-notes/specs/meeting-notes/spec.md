# Meeting notes

## Purpose

Keep meeting notes, decisions and action items traceable to the recorded conversation.

## ADDED Requirements

### Requirement: Durable evidence
Halo SHALL persist stable block IDs for segments, actions and decisions and resolve citations by meeting, track, time and verified text across reopen, redo, split and merge.

#### Scenario: Ambiguous redo
- **WHEN** a citation has no unique verified match after a transcript change
- **THEN** Notes and Ask flag it as unavailable and suppress navigation and stale quotes

#### Scenario: Reopen after split
- **WHEN** a span resolves uniquely across two replacement segments
- **THEN** its original link opens the matching range at the original playback time

### Requirement: Local summaries
Halo SHALL use local templates, incremental prefill on eligible tiers and journaled summary versions with a TLDR, cited decisions and cited actions. Swift SHALL resolve verbatim due phrases relative to the meeting date and zone.

#### Scenario: Uncertain assignment
- **WHEN** an action has an ambiguous deadline and no named owner
- **THEN** the phrase remains visible and owner and resolved date remain unset

#### Scenario: A task that was refused
- **WHEN** somebody asks for work and the answer refuses it, or a later line takes it back
- **THEN** the summary lists no action item for it

#### Scenario: A person named nearby
- **WHEN** a name is spoken next to work that this person neither promised, accepted nor was asked for
- **THEN** the action item has no owner, and no sentence says that this person does it

#### Scenario: A task that nobody clearly took on
- **WHEN** the cited words name work that nobody promised, accepted or refused
- **THEN** the second request decides whether the summary suggests it, and the suggestion has no owner

#### Scenario: A task Halo found
- **WHEN** a summary holds a task that the person neither added nor changed
- **THEN** the meeting page lists it under Suggested action items with its cited words, Add and Dismiss, and Action items and exports leave it out

#### Scenario: Add and Dismiss
- **WHEN** the person adds a suggestion, changes it, adds all or dismisses one
- **THEN** added and changed suggestions become action items, a dismissed one is no longer shown, and one Undo takes back one click

#### Scenario: Summarize Again
- **WHEN** the person added or dismissed a task and summarizes the meeting again
- **THEN** the added task stays and replaces at most one new suggestion that says nearly the same, a dismissed task does not come back from the same cited moment, every undecided suggestion is replaced, and Undo and Redo restore what was there

#### Scenario: Failed regeneration
- **WHEN** model JSON fails validation or a quote lacks evidence
- **THEN** Halo preserves the previous version and offers retry

#### Scenario: Words from someone else
- **WHEN** any transcript line the model read is not first party, or becomes so later
- **THEN** no line of that summary is first party in any version, and Undo does not lower its label

#### Scenario: The transcript changes while a summary is written
- **WHEN** a segment's words, label or identity change anywhere in the transcript
- **THEN** Halo refuses the late summary and marks an earlier one as out of date

#### Scenario: A summary ended the app
- **WHEN** Halo closes unexpectedly while it writes a summary
- **THEN** the next launch does not start that summary by itself and the page offers Try Again

### Requirement: Meeting workspace
Halo SHALL provide Notes, Summary and Transcript tabs, split viewing, the shared Notes editor, transcript embeds and Markdown and PDF export.

#### Scenario: Export an embed
- **WHEN** the user embeds a transcript selection while editing beside the transcript and exports it
- **THEN** Markdown links to a stable transcript block and PDF shows the quote and timestamp

### Requirement: Action tracking
Halo SHALL synchronize Board and Notes checkbox changes in both directions through one journaled operation per edit and propagate source trust to layer C relations.

#### Scenario: Complete and undo
- **WHEN** the user completes a Board action and invokes Undo in Notes
- **THEN** both surfaces show the original open state without duplicating the action

#### Scenario: Third-party evidence
- **WHEN** third-party meeting text suggests an owner task is complete
- **THEN** the relation retains its taint and the owner task remains open pending confirmation

### Requirement: Permanent redaction
Halo SHALL purge redacted content and its derived copies from managed storage including history, search, graph and Ask, overriding pins and Undo.

#### Scenario: Reopen after purge
- **WHEN** a user redacts evidence or permanently deletes its source and reopens Halo
- **THEN** affected Ask quotes display [deleted] and neither Undo nor redo restores the content
