## MODIFIED Requirements

### Requirement: Trash view

The Trash view SHALL list every trashed item the build has (notes and dictations), newest trash first, each row with its title, its kind, the trash date and "Erased in N days" ("Erased today" under 24 hours), from the 30 day retention or a dictation's earlier Keep dictations window. When Trash is empty, the view SHALL show "Trash is empty" with a sentence naming the kinds the build has.

#### Scenario: Days left
- **WHEN** a note was trashed at 2026-11-20T12:00:00Z and the view is built at 2026-12-04T12:00:00Z
- **THEN** its row reads "Erased in 16 days"

#### Scenario: Empty Trash copy
- **WHEN** the build has Dictations and no Notes, and Trash is empty
- **THEN** the view reads "Trash is empty" with "Dictations you delete stay here for 30 days, then Halo erases them."

#### Scenario: Kind on the row
- **WHEN** Trash holds a note and a dictation
- **THEN** each row names its kind ("Note", "Dictation"), the toolbar count reads "2 items", and VoiceOver reads the kind with the title

### Requirement: Trash actions

The Trash view SHALL offer Put Back, Delete Now and Empty Trash for every kind it lists: Put Back and Empty Trash in the toolbar (Empty Trash as a text button), and Delete Now in the row menu and on the Delete key, so no two trash glyphs sit side by side. Delete Now and Empty Trash SHALL ask for confirmation with a destructive button and SHALL state that they cannot be undone. Delete Now and Empty Trash SHALL crypto-shred a dictation's audio with its text.

#### Scenario: Confirm deletion from the focused list

- **WHEN** the Trash list has keyboard focus and the owner presses plain backward or forward Delete with one selected item
- **THEN** Halo opens the Delete Now confirmation for that item and waits for confirmation.

#### Scenario: Preserve the active control

- **WHEN** the owner presses a modified Delete shortcut, has an editor focused, has an active alert, or has no single Trash item selected
- **THEN** the focused-list Delete handler leaves the keystroke to the existing responder and leaves Trash confirmation state alone.

#### Scenario: Restore while a confirmation is open

- **WHEN** another library window puts the item back before the owner confirms Delete Now
- **THEN** confirmation leaves that item in the library and refreshes the Trash view.

#### Scenario: Empty Trash
- **WHEN** Empty Trash is confirmed with four notes and two dictations in Trash
- **THEN** all six are purged, the purge scan finds none of their tokens, the dictations' audio files are gone, and Trash shows its empty state

### Requirement: Trash restore and undo

Put Back SHALL return a note to its folder when that folder exists, otherwise to the top level, and a dictation to Dictations with its text and whatever audio its windows kept. Move to Trash (Command-Delete) and Put Back SHALL be undoable from Edit › Undo through the change journal.

#### Scenario: Restore to a deleted top-level folder
- **WHEN** a note trashed from top-level folder Clients is put back after Clients was deleted
- **THEN** the note is at the top level and not in Trash

#### Scenario: Restore to a deleted nested folder
- **WHEN** a note trashed from folder Clients inside Work is put back after Clients was deleted
- **THEN** the note is in Work and not in Trash

#### Scenario: Undo Move to Trash
- **WHEN** a note is moved to Trash with Command-Delete and Edit › Undo is chosen
- **THEN** the note is back in its section and not in Trash

#### Scenario: Undo Restore
- **WHEN** a note or a dictation is put back from Trash and Edit › Undo is chosen
- **THEN** it is in Trash again
