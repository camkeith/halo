## Context

The Library Trash view has a row action and a confirmation for permanent note deletion. The focused AppKit table can deliver backward Delete as the DEL character.

## Decisions

Route plain backward and forward Delete on key down when the focused Trash list has one selected note that is still displayed. Use the existing Delete Now confirmation. Leave modified keys, an active alert, other responders and unsupported selections with the existing handler.

Use the Trash-specific purge entry point once the owner confirms. Check current Trash membership inside the same database transaction as the purge. Refresh Library state after the operation so a restored note remains available and leaves the Trash list.

## Verification

An inactive mounted AppKit fixture reproduced the missing shortcut and covered both keys, key modifiers and selection guards. The hosted App suite exercised both Delete keys and the stale confirmation after another window restored the note.
