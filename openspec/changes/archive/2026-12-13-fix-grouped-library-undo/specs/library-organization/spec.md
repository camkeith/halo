## ADDED Requirements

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
