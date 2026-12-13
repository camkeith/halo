## MODIFIED Requirements

### Requirement: Trash actions

The Trash view SHALL offer Restore, Delete Now and Empty Trash: Restore and Empty Trash in the toolbar (Empty Trash as a text button), and Delete Now in the row menu and on the Delete key, so no two trash glyphs sit side by side. Delete Now and Empty Trash SHALL ask for confirmation with a destructive button and SHALL state that they cannot be undone.

#### Scenario: Confirm deletion from the focused list

- **WHEN** the Trash list has keyboard focus and the owner presses plain backward or forward Delete with one selected note
- **THEN** Halo opens the Delete Now confirmation for that note and waits for confirmation.

#### Scenario: Preserve the active control

- **WHEN** the owner presses a modified Delete shortcut, has an editor focused, has an active alert, or has no single Trash note selected
- **THEN** the focused-list Delete handler leaves the keystroke to the existing responder and leaves Trash confirmation state alone.

#### Scenario: Restore while a confirmation is open

- **WHEN** another library window restores the note before the owner confirms Delete Now
- **THEN** confirmation leaves that note and its versions in the library and refreshes the Trash view.

#### Scenario: Empty Trash
- **WHEN** Empty Trash is confirmed with four notes in Trash
- **THEN** all four are purged, the purge scan finds none of their tokens, and Trash shows its empty state
