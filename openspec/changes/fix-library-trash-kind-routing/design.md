## Context

Trash combines independently keyed note and meeting tables. The existing library selection already encodes each row as `<kind>:<id>`.

## Goals

Use the same identity for drawing, hover, selection, confirmation and writes. Preserve mixed restore, journal ordering and window Undo.

## Decisions

Resolve IDs against the current Trash rows in display order. A row carries its kind and original store ID to the matching storage method. Permanent deletion acts only on the selected row after confirmation.

## Risks

A refreshed list can lose a row while its confirmation is open. Validate the captured identity when the action runs and check the stored trash timestamp in the purge transaction so a second owner can safely restore before confirmation.
