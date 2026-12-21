# Voice recognition

## Purpose

Name people in later meetings by their voice, only with their agreement.

## ADDED Requirements

### Requirement: Consent before a voiceprint
Halo SHALL create a voiceprint only after a screen that says that one is made, what it is for and how long it is kept, and only when the owner confirms there that the person, or their parent or guardian, received this information and agreed. It SHALL store the date and how agreement was confirmed.

#### Scenario: Without confirmation
- **WHEN** the owner closes the screen or leaves the confirmation off
- **THEN** no voiceprint is made and no audio is read for one

#### Scenario: Telling the other person
- **WHEN** the owner presses Copy Text
- **THEN** the clipboard holds the same information with a line for the person to agree in writing

### Requirement: Recognize only with a clear match
Halo SHALL name a speaker from a voiceprint only when the voices are similar enough, clearly more similar than the next person, and the speaker spoke for at least 10 seconds.

#### Scenario: Known person in a later call
- **WHEN** Jon has a voiceprint and speaks in a later call
- **THEN** Jon's lines read Jon, and the sheet says "Recognized by voice"

#### Scenario: Two similar voices
- **WHEN** two voiceprints are about equally similar to a speaker
- **THEN** the speaker stays "Speaker N"

#### Scenario: A person without a voiceprint
- **WHEN** someone speaks who has no voiceprint, while others have one
- **THEN** the speaker stays "Speaker N"

#### Scenario: Wrong name
- **WHEN** the owner presses Not Jon
- **THEN** the name goes, Undo brings it back, and Redo Final Transcript does not set it again

### Requirement: Voiceprints stay on the Mac
Voiceprints SHALL be kept in their own encrypted files, each with its own key in the library, excluded from Time Machine, and SHALL never be exported, logged, or given to Ask, the agent or a connected tool.

#### Scenario: Export
- **WHEN** the owner exports a meeting or the vault
- **THEN** no voiceprint and no consent record is in it

### Requirement: Delete and expire
Halo SHALL delete a voiceprint, its key and its file when the owner deletes it, deletes or merges away the person, or 365 days after the later of the day it was made and the last recording in which Halo recognized the person. It SHALL check at every open and once a day, and never use one past its time.

#### Scenario: Delete one
- **WHEN** the owner presses Delete next to Jon in Settings
- **THEN** key and file are gone, and Jon's recordings, transcripts and names stay

#### Scenario: A year without Jon
- **WHEN** 365 days have passed since Halo last recognized Jon
- **THEN** the voiceprint is deleted at the next open and was not used after that day

### Requirement: The owner's own voice
Halo SHALL make a voiceprint of the owner only when they turn on Recognize my voice, and SHALL delete it when they turn it off.

#### Scenario: In a room
- **WHEN** Recognize my voice is on and the owner speaks in an in-person meeting
- **THEN** their lines read Me
