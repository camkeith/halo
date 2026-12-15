## ADDED Requirements

### Requirement: Trash actions preserve item identity

The regular Library SHALL distinguish notes and meetings by both kind and stored identifier throughout Trash display, selection, restore and permanent deletion.

#### Scenario: Shared identifier

- **WHEN** a note and a meeting have the same stored identifier
- **THEN** either row can be selected and restored or confirmed for deletion independently, and restoring both together can be undone through the window

#### Scenario: Stale row action

- **WHEN** a captured Trash row identity is malformed or the row has left Trash before confirmation
- **THEN** the action does not restore or delete an item with the same identifier
