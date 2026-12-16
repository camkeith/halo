# Spec Delta: notes-history

## Purpose

Defines per-note version history in the editor: the version list, diffs, restore, named versions, As of, and the bridge between the editor's Undo and the change journal.

## ADDED Requirements

### Requirement: Version list with diffs
The inspector's History tab SHALL list a note's versions newest first with time, author ("You" or "Halo agent"), the change message rendered from live titles, and the name of named versions, and SHALL end with a footer stating the thinning policy. Selecting a version SHALL show a line diff against the previous version with unchanged runs folded, using neutral fills only, and diff lines SHALL be announced to VoiceOver as "Added" or "Removed".

#### Scenario: Two saves
- **WHEN** the owner writes "alpha", waits 2 seconds, adds a line "beta" and waits 2 seconds
- **THEN** History lists two versions after creation and the newest shows "beta" as an added line

#### Scenario: An edit changes only Unicode normalization
- **WHEN** the owner saves a note body that differs from the previous version only in its Unicode normalization
- **THEN** History shows a new version and a changed line, and Restore, Undo and Redo preserve the exact UTF-8 bytes of the resulting version

### Requirement: Diff banner
The diff SHALL replace the editor only under a banner "Comparing <time> with the version before" with Restore This Version and Done, and Done or Esc SHALL return the editor at its previous selection and scroll.

#### Scenario: Leaving the diff
- **WHEN** the owner selects a version, reads its diff and presses Esc
- **THEN** the banner and diff close and the editor shows the note's current text with the caret where it was

### Requirement: Restore a version
Restore This Version SHALL write the selected version's text and taint runs as a new version in one change set that one Undo reverts.

#### Scenario: Restore and undo
- **WHEN** the owner restores the version holding only "alpha" and then presses ⌘Z
- **THEN** the note reads "alpha" after the restore and "alpha" then "beta" after the Undo

### Requirement: Named versions are kept
Save Version… (⌥⌘S) SHALL save pending text and record the current version under a name. History thinning SHALL never remove a named version; deleting the note now SHALL remove it and its name.

#### Scenario: Thinning keeps the name
- **WHEN** a version named "Before review" is 90 days old and `thinHistory` runs
- **THEN** that version and its name remain

#### Scenario: Purge removes the name
- **WHEN** the note is deleted now
- **THEN** no `change_field` row holds the text "Before review"

### Requirement: Open As Of
Open As Of… SHALL show the note's text at a chosen date and time read-only, with a banner naming the instant, Restore This Version and Done. An instant before the note existed SHALL show "This note didn't exist yet."

#### Scenario: Before creation
- **WHEN** the owner opens a note created on 5 December as of 1 December
- **THEN** the view says "This note didn't exist yet." with Done

### Requirement: Undo bridge to the journal
Typing SHALL undo in the text view. A Halo write to an open note (a Today append, a rename rewrite, a Link from Unlinked mentions, a restore, a tag action, a template insert by command) SHALL save the editor's pending text first and SHALL register one undo group whose Undo reverts that change set through the journal, keeping the owner's later typing, and whose Redo re-applies it.

#### Scenario: Undo a Today append after typing
- **WHEN** a dictation is appended to the open Today note, the owner then types "ok" at the top, and presses ⌘Z twice
- **THEN** the first ⌘Z removes "ok", the second removes the appended line, and the note never loses other text

#### Scenario: Input arrives during the save before a write
- **WHEN** a Today append starts while the editor has unsaved changes and the owner types while the pending save is running
- **THEN** Halo holds the editor before the save starts, queues the new input while saving, and replays it once after reloading the append; Undo of the append leaves the typing intact
- **AND** if the pending save fails, Halo abandons the append and keeps the draft rather than reloading the old stored body

#### Scenario: Redo
- **WHEN** the owner undoes a rename and chooses Redo
- **THEN** the new title and every rewritten link return
