# Spec Delta: dictation-history

## Purpose

Applies the owner's retention decision of 2026-12-07: dictation audio is kept for 7 days by default, while dictation text keeps its own 30-day default, and Reset Settings asks before the shorter audio default deletes audio.

## MODIFIED Requirements

### Requirement: Retention choices
Settings › Privacy SHALL offer "Keep dictations" (24 hours, 7 days, 30 days, Forever, Don't keep; default 30 days) and "Keep dictation audio" (Until transcribed, 24 hours, 7 days, 30 days, Same as dictations; default 7 days), each ordered shortest to longest, where the audio picker shows only the choices shorter than the dictation window plus Until transcribed and Same as dictations. Audio SHALL never be kept longer than its dictation. Reset Settings SHALL restore the defaults.

#### Scenario: Default audio window
- **WHEN** the settings are the defaults and a transcribed dictation is eight days old
- **THEN** its text stays and its audio is deleted

#### Scenario: Audio shorter than text
- **WHEN** "Keep dictation audio" is 24 hours and a dictation is two days old
- **THEN** its text stays and its audio is deleted

#### Scenario: No dead option
- **WHEN** "Keep dictations" is 24 hours
- **THEN** "Keep dictation audio" offers only Until transcribed and Same as dictations

#### Scenario: A shorter window keeps the audio choice
- **WHEN** "Keep dictation audio" is 7 days and "Keep dictations" changes to 7 days or 24 hours, then later to 30 days or Forever
- **THEN** while the window is shorter the picker shows Same as dictations and audio is kept for the window, the stored audio choice stays 7 days, and after the longer window audio is again kept for 7 days, never longer

#### Scenario: Until transcribed
- **WHEN** "Keep dictation audio" is "Until transcribed" and a dictation finishes with text, live, by Transcribe or by recovery
- **THEN** its audio is deleted as the text is stored, while an untranscribed dictation keeps its audio

#### Scenario: Don't keep
- **WHEN** "Keep dictations" is "Don't keep" and a dictation is inserted
- **THEN** the dictation and its audio are deleted when the session settles, and the journal still protected the audio while recording

#### Scenario: Don't keep and a failed transcription
- **WHEN** "Keep dictations" is "Don't keep" and a dictation's words could not be transcribed, or it was recovered after a crash
- **THEN** it keeps its audio for 24 hours, as the Privacy Policy says, so that it can be transcribed

#### Scenario: Forever
- **WHEN** "Keep dictations" is Forever
- **THEN** no sweep deletes a dictation, whatever its age

### Requirement: Shortening retention asks first
A settings change, or Reset Settings, that would delete existing dictations or audio SHALL first state how many and ask, and Cancel SHALL restore the previous choice and delete nothing.

#### Scenario: Shortening asks first
- **WHEN** the user changes "Keep dictations" from 30 days to 7 days while 12 dictations are older than 7 days
- **THEN** Halo asks "Delete 12 dictations older than 7 days now?", and Cancel restores 30 days and deletes nothing

#### Scenario: Shortening audio asks first
- **WHEN** the user changes "Keep dictation audio" to 24 hours while 12 dictations older than 24 hours have audio
- **THEN** Halo asks "Delete the audio of 12 dictations older than 24 hours now? The text stays."

#### Scenario: Reset Settings from Forever
- **WHEN** "Keep dictations" is Forever, "Keep dictation audio" is 7 days, 4 dictations are older than 30 days, and the user chooses Reset Settings
- **THEN** Settings › Privacy asks "Delete 4 dictations older than 30 days now?", and Cancel keeps Forever and deletes nothing

#### Scenario: Reset Settings from a longer audio window
- **WHEN** "Keep dictation audio" is Same as dictations with "Keep dictations" at 30 days, 5 dictations older than 7 days have audio, and the user chooses Reset Settings
- **THEN** Settings › Privacy asks "Delete the audio of 5 dictations older than 7 days now? The text stays.", and Cancel keeps Same as dictations and deletes nothing

#### Scenario: Reset Settings that deletes both
- **WHEN** "Keep dictations" is Forever with Same as dictations, 3 dictations are older than 30 days, 5 more dictations older than 7 days have audio, and the user chooses Reset Settings
- **THEN** Settings › Privacy asks "Delete 3 dictations older than 30 days, and the audio of 5 more older than 7 days, now? The text of those 5 stays."
