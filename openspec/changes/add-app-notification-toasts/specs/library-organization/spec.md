## MODIFIED Requirements

### Requirement: Refusals after a sheet closes

A refusal the sheet or confirmation could not predict (the library changed after it opened, or a deleted folder's child has the name of a folder where it would move) SHALL be shown after it closes in a dismissible toast, "This change wasn't made", with the reason, and SHALL never be dropped silently.

#### Scenario: Tag taken since the sheet opened
- **WHEN** Rename Tag is confirmed for a path another tag took after the window loaded
- **THEN** a toast reads "This change wasn't made" with "Another tag already has one of the new names." and no Undo is registered

### Requirement: No-op organization writes

A filing, tagging or untagging that changes nothing SHALL record no change set and register no Undo. Through Edit › Undo, a kept field SHALL be reported in a dismissible toast ("Part of this change was kept").

#### Scenario: Nothing to change
- **WHEN** a note at the top level is moved to Top level, or notes that all have `review` are tagged `review`
- **THEN** no change set is recorded and Edit › Undo offers nothing new

### Requirement: Undo after a purge

When any note in a change set has been purged, Undo of that set SHALL report that it can no longer be undone and SHALL change nothing. Through Edit › Undo the window SHALL show that reason in a dismissible toast, and SHALL leave no Redo for an Undo that recorded nothing.

#### Scenario: Member purged
- **WHEN** three notes are tagged `review` at once, one of them is deleted now, and the tagging is undone
- **THEN** the undo reports that the change can no longer be undone, and the other two notes keep `review`

#### Scenario: Member purged, through the window
- **WHEN** two notes are tagged `review` from the window, one is deleted now, and Edit › Undo is chosen
- **THEN** a toast reads "Nothing was undone" with "This change can't be undone because a note in it was erased.", the other note keeps `review`, and Edit › Redo is not offered

### Requirement: Grouped Undo and Redo retain committed changes after a write failure

When a write throws while the Library reverts a grouped Undo or Redo, the Library SHALL stop the group, refresh its state, and show one dismissible toast titled "Undo stopped" or "Redo stopped". The reciprocal command SHALL include only the inverses that committed. If none committed, the Library SHALL remove the empty reciprocal command.

#### Scenario: A later write fails after a member commits

- **WHEN** one member of a grouped Undo or Redo commits and a later member's write throws
- **THEN** the Library shows the committed change, leaves the failed member and subsequent members untouched, and shows the stopped toast with "Redo is available for the steps Halo completed." or "Undo is available for the steps Halo completed." as appropriate
- **AND** the reciprocal command reverts only the completed member

#### Scenario: The first write fails

- **WHEN** the first write of a grouped Undo or Redo throws
- **THEN** the toast reports "This attempt added no Redo command." or "This attempt added no Undo command." as appropriate

#### Scenario: A completed member keeps a newer value

- **WHEN** a member records an inverse while keeping a newer field value and a later member's write throws
- **THEN** the Library preserves the newer value and the toast reports the reciprocal command's availability
