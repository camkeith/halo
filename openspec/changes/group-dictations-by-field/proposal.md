# Group dictations by text box

## Why

Several dictations into one draft currently appear as separate history rows. Grouping them by the text box where they landed makes a draft easier to find and review. One app or one window can contain multiple text boxes.

## What Changes

- Group adjacent successful dictations in Dictations history when Halo can confirm they landed in the same text box.
- Keep every dictation available for individual playback, editing, copying and deletion.
- Keep older dictations and new dictations with an unknown destination as individual entries.

## Capabilities

### New Capabilities

- `dictation-field-groups` defines field identity, privacy and grouping in Dictations history.

## Impact

The change spans insertion, the encrypted history store and the Dictations timeline. The store migration must take its assigned place in the migration order. Coordinate the timeline presentation with `add-time-views` so date filters and history navigation keep their existing meaning.
