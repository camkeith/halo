## ADDED Requirements

### Requirement: Deleting a dictation moves it to Trash

Every owner-initiated delete of a dictation (the Delete key, ⌘⌫, Move to Trash in a menu or the detail) SHALL move it to Trash without asking: it SHALL leave the Dictations list, Home, the library rows and search, keep its text and its encrypted audio, and be journaled as one change set that Edit › Undo reverts. A dictation that is still recording SHALL never be trashed.

#### Scenario: Move to Trash and Undo
- **WHEN** the owner selects a dictation in Dictations and presses Delete, then chooses Edit › Undo Move to Trash
- **THEN** the dictation leaves the list at once with no confirmation, and after Undo it is back in the list with the same text and its audio plays

#### Scenario: Trashed dictations are not found
- **WHEN** a dictation containing the word "quarterly" is in Trash
- **THEN** a library search for "quarterly" returns no dictation, and Home does not list it

#### Scenario: Recording is never trashed
- **WHEN** Move to Trash runs for a dictation still recording
- **THEN** nothing changes and no change set is written

### Requirement: Undo notice after Move to Trash

After a Move to Trash in the main window, Halo SHALL show an in-window notice at the bottom of the detail column that says what moved ("Moved to Trash", or "Moved 3 dictations to Trash") with an Undo button, for 8 seconds, and VoiceOver SHALL hear it. The notice's Undo SHALL do what Edit › Undo does. The notice SHALL use no gold and no glow, and Reduce Motion SHALL make its motion a fade.

#### Scenario: Undo from the notice
- **WHEN** a dictation is moved to Trash and the owner clicks Undo in the notice
- **THEN** the dictation is back in Dictations, the notice is gone, and Edit offers Undo Put Back

#### Scenario: Notice times out
- **WHEN** 8 seconds pass after the notice appears
- **THEN** the notice is gone and Edit › Undo Move to Trash still works

### Requirement: Delete Immediately

Delete Immediately… (⌥⌘⌫, in the File menu and the Dictations row menu) SHALL ask once, naming what is lost ("Its text, its audio and its search entries are erased from this Mac now. This can't be undone."), with a destructive Delete Immediately button, and on confirmation SHALL crypto-shred the dictation (rows and wrapped audio key in one transaction, a full WAL truncate, then the audio file). Cancel SHALL change nothing.

#### Scenario: Delete Immediately
- **WHEN** the owner presses ⌥⌘⌫ with a dictation selected and confirms
- **THEN** a search for its words returns nothing, it is not in Trash, and its audio file is gone

### Requirement: Trash commands act only in the main window

File › Move to Trash (⌘⌫) and Delete Immediately… (⌥⌘⌫) SHALL be enabled only while the main window is the key window. With the main window closed or another window key, they SHALL be disabled and SHALL neither bring the main window forward nor change any item.

#### Scenario: Another window is key
- **WHEN** the main window shows a dictation and the owner presses ⌘⌫ in Settings › Dictionary with a table row selected
- **THEN** File › Move to Trash is disabled, the dictation stays where it was, and Settings stays key

### Requirement: Trash keeps audio until the purge

A trashed dictation's audio SHALL stay encrypted in the library until the dictation is erased. Delete Now, Empty Trash and the 30-day purge SHALL crypto-shred it with its text. Put Back SHALL return the audio with the text.

#### Scenario: Put Back restores audio
- **WHEN** a dictation with audio is trashed and put back the next day
- **THEN** its audio plays in Dictations

#### Scenario: Purge after 30 days
- **WHEN** retention runs 30 days after a dictation was trashed
- **THEN** the dictation, its search entries and its wrapped audio key are gone, its audio file is unlinked, a copy of that file taken before the purge cannot be decrypted with any key left in the library, and Undo of its Move to Trash reports that the change can't be undone

### Requirement: Retention expiry skips Trash

Keep dictations and the audio windows SHALL apply to trashed dictations in place: a trashed dictation whose window ends SHALL be erased then, and its audio window SHALL erase its audio inside Trash. Trash SHALL show the earlier of the purge date and the dictation's own expiry.

#### Scenario: Window ends in Trash
- **WHEN** Keep dictations is 30 days and a 29-day-old dictation is moved to Trash
- **THEN** its Trash row reads "Erased in 1 day", and the sweep after its 30th day erases it

### Requirement: Trash shows when it holds something

The Trash sidebar row SHALL appear whenever Trash holds any item, in every build, and always when Notes ship. While Trash is shown it SHALL stay in the sidebar after it is emptied, with its empty state, until another destination is chosen.

#### Scenario: First trashed dictation
- **WHEN** Notes have not shipped and the owner moves a dictation to Trash
- **THEN** the sidebar shows Trash with a count of 1, and the Trash view lists the dictation

#### Scenario: Empty Trash keeps the empty state
- **WHEN** the owner empties Trash while viewing it
- **THEN** Trash says "Trash is empty" and its row disappears when the owner selects another section

### Requirement: Delete All Dictations moves to Trash

Settings › Privacy › Delete All Dictations… SHALL ask with Move to Trash (the default) and Erase Immediately. Move to Trash SHALL trash every settled dictation in one change set and the pane SHALL say how many moved, with Undo. Erase Immediately SHALL erase every dictation, those in Trash included, and say it can't be undone before it runs. Meetings and notes SHALL stay.

#### Scenario: Delete All to Trash and Undo
- **WHEN** the owner chooses Delete All Dictations… then Move to Trash with 12 dictations
- **THEN** Dictations is empty, Trash lists 12 dictations, the pane reads "Moved 12 dictations to Trash. Halo erases them in 30 days.", and Undo returns all 12

#### Scenario: Erase Immediately
- **WHEN** the owner chooses Erase Immediately with 12 dictations and 2 more in Trash
- **THEN** the library holds no dictation and no dictation audio

### Requirement: Trash is honest in the policy

The Privacy Policy and the Terms bundled in Halo and published from `docs/legal/` SHALL state that a deleted dictation stays in Trash, encrypted with its audio, for 30 days or until its Keep dictations window ends, whichever is first, that Put Back restores it, and what Delete Immediately, Delete Now, Empty Trash and Erase Immediately do.

#### Scenario: Policy matches the build
- **WHEN** the change is merged
- **THEN** `docs/legal/privacy.md` and `docs/legal/terms.md` are byte-identical to `App/Resources/Legal/` and the Privacy Policy no longer says Trash is not in this build
