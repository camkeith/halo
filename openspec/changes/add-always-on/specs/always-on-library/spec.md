## ADDED Requirements

### Requirement: Conversations have their own place
The sidebar SHALL show Always-on while it is on or any conversation is kept. Until Ask can look in conversations, they SHALL NOT be in Ask or search by meaning. Conversations SHALL NOT appear in Meetings, the Graph, People, Action Items, the Inbox, Calendar links or automatic summaries.

#### Scenario: Reading one
- **WHEN** the owner opens a conversation
- **THEN** they see its transcript and can play its audio while it is kept

#### Scenario: Search
- **WHEN** the owner searches a word that was heard
- **THEN** the conversation is found under Always-on, and `type:conversation` finds only those

### Requirement: Retention
Words SHALL be kept 90 days unless the owner chooses 30 days, 1 year or Forever, and audio 24 hours unless they choose 1 hour, 6 hours, 3 days or 7 days. Audio SHALL be erased at its time whether or not it was transcribed. A choice that erases something now SHALL say how much and ask first.

#### Scenario: Audio expires
- **WHEN** 24 hours have passed and Halo is open
- **THEN** the audio and its key are gone and the words stay

#### Scenario: Transcript written again after part of the audio expired
- **WHEN** a conversation's transcript is written again after the audio of its first part expired
- **THEN** only the words of the part that is still heard are replaced, and the others stay until their own limit

#### Scenario: Shorter choice
- **WHEN** the owner changes words from 90 to 30 days with 12 older conversations
- **THEN** Halo names the number and erases them only after they agree

### Requirement: Delete with Undo
Deleting a conversation SHALL move it to Trash with Undo for up to 30 days, never longer than its own words or audio are kept.

#### Scenario: Undo
- **WHEN** the owner deletes a conversation and chooses Undo
- **THEN** it is back with its words and its audio

#### Scenario: Erased for good
- **WHEN** a conversation is erased by Delete Now, Empty Trash, Erase Immediately or its time limit
- **THEN** its words, title, audio and keys are in no table, index, log or file of the library

#### Scenario: Delete All while recording
- **WHEN** the owner deletes all conversations while one is being recorded
- **THEN** that one ends first and is deleted with the others

### Requirement: Forget
Forget SHALL erase for good the words and audio Always-on kept in the last 5, 15 or 60 minutes after a confirmation that names the time range, and SHALL leave dictations and meetings alone.

#### Scenario: Part of a conversation
- **WHEN** a conversation began 20 minutes ago and the owner forgets the last 5 minutes
- **THEN** its first 15 minutes stay and the rest is in no transcript, search index, audio file or Trash

### Requirement: Ask knows what it is
When Ask uses a conversation, it SHALL name Always-on as the source, treat it as evidence that may hold other people's words, and never save it to memory by itself.

#### Scenario: An answer from a conversation
- **WHEN** an answer uses a conversation
- **THEN** its source reads "Always-on" with the time and shows mixed evidence
