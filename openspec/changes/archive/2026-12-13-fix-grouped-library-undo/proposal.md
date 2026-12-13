## Why

The Library reverts a grouped Undo or Redo one change set at a time. A later store error currently discards the reciprocal command even when earlier changes committed, and the Library gives no explanation.

## What Changes

- Stop at the first thrown write and retain the reciprocal command for the members that committed.
- Refresh the Library and report whether the stopped Undo or Redo added a reciprocal command.
- Remove an empty reciprocal command and preserve the existing feedback for unavailable changes and newer fields kept by the store.

## Capabilities

- Extend `library-organization` with error handling for grouped Undo and Redo.

## Impact

Library Undo and Redo, their existing alert surface, and focused App tests with a temporary SQLite store.
