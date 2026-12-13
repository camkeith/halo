# Spec Delta: library-organization

## Purpose

Folders and nested tags for notes, written through the change journal with Undo, and the Trash view over the journal's Trash core.

## Requirements

### Requirement: Schema v4-library-views is append-only

The store SHALL register migration `v4-library-views` after `add-dictation-history`'s `v3`. The v1, v2 and v3 migration files SHALL remain unchanged and their digests SHALL stay pinned. The new file's SHA-256 SHALL be pinned in the store and in the migration tests.

#### Scenario: Identifiers
- **WHEN** a new store is opened
- **THEN** the migration identifiers are `v1`, `v2`, `v3`, `v4-library-views`

#### Scenario: Existing notes
- **WHEN** a store with notes from v2 is migrated
- **THEN** every note has no folder and no tags, and its body is unchanged

### Requirement: Nested folders

A note SHALL be in at most one folder. Folders SHALL nest. A folder name SHALL be trimmed, not empty, at most 120 characters, free of `/`, and unique among its siblings without regard to case. Deleting a folder SHALL move all its notes, trashed notes included, and its child folders to its parent, or to the top level, and SHALL NOT trash any note. Folder note counts SHALL exclude trashed notes.

#### Scenario: Duplicate sibling
- **WHEN** a folder "Work" exists and another "work" is created beside it
- **THEN** the store throws `invalidFolder` and nothing is written

#### Scenario: Delete keeps notes
- **WHEN** folder Clients inside Work holds two notes and Clients is deleted
- **THEN** both notes are in Work and neither is in Trash

#### Scenario: Delete moves trashed notes
- **WHEN** folder Clients inside Work holds a trashed note and Clients is deleted
- **THEN** the trashed note's folder is Work and it is still in Trash

#### Scenario: Child with the folder's own name
- **WHEN** folder Work at the top level holds a child folder named Work and the outer Work is deleted
- **THEN** the child Work is at the top level and nothing is refused

### Requirement: Nested tags

A tag SHALL be a path whose levels are separated by `/`, using letters, digits, `_` and `-`, with at least one non-digit character, unique without regard to case. A leading `#` SHALL be stripped. Parent tags SHALL exist implicitly in the tag tree when a descendant exists. Tagging and untagging SHALL apply to many notes in one change. Tag note counts SHALL exclude trashed notes. The tag table SHALL be an index whose write API is provisional until the notes editor stores tags in note text.

#### Scenario: Invalid tag
- **WHEN** a note is tagged `2026`
- **THEN** the store throws `invalidTag`

#### Scenario: Implied parent
- **WHEN** the only tag is `project/halo`
- **THEN** the tag tree shows `project` with the child `halo`

#### Scenario: Leading hash
- **WHEN** a note is tagged `#Project/Halo`
- **THEN** the stored path is `Project/Halo`

#### Scenario: Bulk tag
- **WHEN** 48 notes are tagged `review` at once
- **THEN** one change set records it and one Undo removes the tag from all 48

### Requirement: Tag rename

Renaming a tag SHALL rename its descendants. Renaming onto an existing tag, or so that a renamed descendant's new path is another tag's, SHALL be refused with "A tag named '<path>' already exists."

#### Scenario: Rename with descendants
- **WHEN** `project` is renamed to `work` while `project/halo` exists
- **THEN** the tags are `work` and `work/halo`, and the notes keep their tags

#### Scenario: Descendant collision
- **WHEN** the tags are `project`, `project/halo` and `work/halo`, and Rename Tag is given `work` for `project`
- **THEN** the sheet shows "A tag named 'work/halo' already exists." and Rename is disabled

### Requirement: Organization sheets

Move to Folder, Tags, New Folder, Rename Folder and Rename Tag SHALL be sheets with one field or list, an inline error line under the field, Cancel, and a default button that is disabled while the input is invalid. Input errors SHALL never be shown as alerts.

#### Scenario: Duplicate folder name
- **WHEN** New Folder is given "work" beside an existing "Work"
- **THEN** the sheet shows "A folder named 'work' already exists here." and Create is disabled

### Requirement: Refusals after a sheet closes

A refusal the sheet or confirmation could not predict (the library changed after it opened, or a deleted folder's child has the name of a folder where it would move) SHALL be shown after it closes in a notice, "This change wasn't made", with the reason and OK, and SHALL never be dropped silently.

#### Scenario: Tag taken since the sheet opened
- **WHEN** Rename Tag is confirmed for a path another tag took after the window loaded
- **THEN** a notice reads "This change wasn't made" with "Another tag already has one of the new names." and no Undo is registered

### Requirement: Journaled organization with Undo

Every folder create, rename and delete, every filing of notes into a folder, and every tag, untag, rename and delete SHALL be written as one change set over all the objects it touches. Undo SHALL revert a field only when its current value equals the value that change wrote, and SHALL otherwise keep the later value and report it. Undoing a folder or tag deletion SHALL re-create it with the same id when its name or path is free.

#### Scenario: Undo a move
- **WHEN** three notes are moved to folder Clients and that change is undone
- **THEN** each note is back in its previous folder

#### Scenario: Later edit kept
- **WHEN** a note is moved to Clients, then moved to Archive, then the first move is undone
- **THEN** the note stays in Archive and the undo reports the kept field `folder`

#### Scenario: Undo folder deletion
- **WHEN** folder Clients is deleted and the deletion is undone
- **THEN** Clients exists again with its id, and the notes that moved up are back in it

#### Scenario: Undo a renamed folder's creation
- **WHEN** folder A is created inside Work, renamed to B, and the creation is undone
- **THEN** B stays inside Work and the undo reports the kept field `name`

#### Scenario: Undo and Redo through the window
- **WHEN** a note is moved to Clients and Edit › Undo, Edit › Redo and Edit › Undo are chosen
- **THEN** the note is back in its previous folder and Redo is available again

### Requirement: No-op organization writes

A filing, tagging or untagging that changes nothing SHALL record no change set and register no Undo. Through Edit › Undo, a kept field SHALL be reported in an alert ("Part of this change was kept").

#### Scenario: Nothing to change
- **WHEN** a note at the top level is moved to Top level, or notes that all have `review` are tagged `review`
- **THEN** no change set is recorded and Edit › Undo offers nothing new

### Requirement: Undo after a purge

When any note in a change set has been purged, Undo of that set SHALL report that it can no longer be undone and SHALL change nothing. Through Edit › Undo the window SHALL show that reason in an alert with OK, and SHALL leave no Redo for an Undo that recorded nothing.

#### Scenario: Member purged
- **WHEN** three notes are tagged `review` at once, one of them is deleted now, and the tagging is undone
- **THEN** the undo reports that the change can no longer be undone, and the other two notes keep `review`

#### Scenario: Member purged, through the window
- **WHEN** two notes are tagged `review` from the window, one is deleted now, and Edit › Undo is chosen
- **THEN** an alert reads "Nothing was undone" with "This change can't be undone because a note in it was erased.", the other note keeps `review`, and Edit › Redo is not offered

### Requirement: Organization messages and expiry

A change message SHALL render from live names and SHALL fall back to a sentence with no name when the object is gone. Thirty days after a folder or tag is deleted, whether by Delete or by undoing the change that created it, every name and path the journal holds for that folder or tag, in its create, rename, delete and undo change sets alike, SHALL be erased.

#### Scenario: Message
- **WHEN** three notes are moved to folder Clients
- **THEN** the change message is "Moved 3 notes to Clients"

#### Scenario: Name erased after 30 days
- **WHEN** a folder is created with a unique token as its name, renamed to a second unique token, deleted, and retention runs 30 days later
- **THEN** neither token is in any table or in the decrypted database pages

#### Scenario: Undone create erased after 30 days
- **WHEN** a folder named with a unique token is created and the creation is undone, or notes are tagged with a new unique tag and the tagging is undone, and retention runs 30 days later
- **THEN** the token is in no table and in no decrypted database page

### Requirement: Purge removes organization rows

Purging a note SHALL remove its tag memberships with it. The standing purge scan SHALL cover the new tables.

#### Scenario: Purge a tagged note
- **WHEN** a tagged note in a folder is deleted now
- **THEN** no `note_tag` row names it, and the purge scan finds none of its unique tokens

### Requirement: Trash view

The Trash view SHALL list trashed notes, newest trash first, with the title, the trash date and "Erased in N days" (or "Erased today" with less than 24 hours left), computed from the existing 30 day retention. When Trash is empty, the view SHALL show "Trash is empty" with "Notes you delete stay here for 30 days, then Halo erases them."

#### Scenario: Days left
- **WHEN** a note was trashed at 2026-11-20T12:00:00Z and the view is built at 2026-12-04T12:00:00Z
- **THEN** its row reads "Erased in 16 days"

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

### Requirement: Trash restore and undo

Restore SHALL return a note to its folder when that folder exists, otherwise to the top level. Move to Trash (Command-Delete) and Restore SHALL be undoable from Edit › Undo through the change journal.

#### Scenario: Restore to a deleted top-level folder
- **WHEN** a note trashed from top-level folder Clients is restored after Clients was deleted
- **THEN** the note is at the top level and not in Trash

#### Scenario: Restore to a deleted nested folder
- **WHEN** a note trashed from folder Clients inside Work is restored after Clients was deleted
- **THEN** the note is in Work and not in Trash

#### Scenario: Undo Move to Trash
- **WHEN** a note is moved to Trash with Command-Delete and Edit › Undo is chosen
- **THEN** the note is back in its section and not in Trash

#### Scenario: Undo Restore
- **WHEN** a note is restored from Trash and Edit › Undo is chosen
- **THEN** the note is in Trash again

### Requirement: Grouped Undo and Redo retain committed changes after a write failure

When a write throws while the Library reverts a grouped Undo or Redo, the Library SHALL stop the group, refresh its state and report the result in a dismissible alert. The reciprocal command SHALL include only the inverses that committed. If none committed, the Library SHALL remove the empty reciprocal command.

#### Scenario: A later write fails after a member commits

- **WHEN** one member of a grouped Undo or Redo commits and a later member's write throws
- **THEN** the Library shows the committed change, leaves the failed member and subsequent members untouched, and reports that the requested action stopped with the reciprocal command available
- **AND** the reciprocal command reverts only the completed member

#### Scenario: The first write fails

- **WHEN** the first write of a grouped Undo or Redo throws
- **THEN** the Library reports that the action stopped and added no reciprocal command

#### Scenario: A completed member keeps a newer value

- **WHEN** a member records an inverse while keeping a newer field value and a later member's write throws
- **THEN** the Library preserves the newer value and reports the reciprocal command's availability
