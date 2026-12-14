## MODIFIED Requirements

### Requirement: Delete
Move to Trash SHALL move a dictation to Trash without asking, keeping its text and encrypted audio for 30 days (or until its Keep dictations window ends) with Undo. Delete Immediately… SHALL ask first, then crypto-shred the dictation: delete its row (with its previous transcript), its index entries and its wrapped audio key in one transaction, truncate the WAL checkpoint, and only then unlink the audio file. "Delete All Dictations…" in Settings › Privacy SHALL offer Move to Trash and Erase Immediately for every dictation.

#### Scenario: Delete one
- **WHEN** the user deletes a dictation with Delete Immediately and confirms
- **THEN** a full-text search for its words returns nothing, its audio file is gone, and a copy of that audio file taken before deletion cannot be decrypted with any key left in the library

#### Scenario: Move one to Trash
- **WHEN** the user moves a dictation to Trash
- **THEN** it leaves Dictations, Trash lists it, and its audio file is still on disk, encrypted

#### Scenario: Delete all
- **WHEN** the user chooses Delete All Dictations and Erase Immediately
- **THEN** the library holds no dictation and no dictation audio, and meetings and notes are unchanged

#### Scenario: A delete fails
- **WHEN** a Move to Trash or Delete Immediately of one dictation, or Delete All Dictations, fails in the library
- **THEN** the detail (or Settings › Privacy under Delete All Dictations) says the dictations are still on this Mac, and VoiceOver hears the same line for a single delete

### Requirement: Dictations keyboard
The Dictations list SHALL support ↑ and ↓ to move, Return to open the dictation's detail, ⌘C to copy, Space to play or pause, Delete and ⌘⌫ to move to Trash, ⌥⌘⌫ to delete immediately after confirmation and ⌘F to search, while the list has focus. In the detail, Space and Return SHALL press the focused control as macOS does, and neither SHALL act while the reading text has focus.

#### Scenario: Keyboard
- **WHEN** the list has focus and the user presses ↓ then ⌘C
- **THEN** the next dictation is selected and its shown text is on the clipboard

#### Scenario: Delete moves to Trash
- **WHEN** the list has focus and the user presses Delete
- **THEN** the selected dictation moves to Trash with no confirmation, and the window shows the Undo notice

### Requirement: Row context menu
Each Dictations row SHALL have a context menu with Copy, Play, Retry, Undo AI Edit when it applies, Move to Trash and Delete Immediately…, offering only actions that can act on that row.

#### Scenario: Row menu
- **WHEN** the user opens the context menu of a dictation whose audio has expired
- **THEN** it offers Copy, Move to Trash and Delete Immediately…, and no Play or Retry
