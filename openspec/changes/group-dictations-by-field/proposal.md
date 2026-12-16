# Group dictations by text box

## Why

Several dictations into one draft currently appear as separate history rows. Grouping them by the text box where they landed makes a draft easier to find and review. One app or one window can contain multiple text boxes.

## What Changes

- Group adjacent successful dictations in Dictations history when Halo can confirm they landed in the same text box.
- Keep every dictation available for individual playback, editing, copying and deletion.
- Keep older dictations and new dictations with an unknown destination as individual entries.

The magic moment: three dictations into one message read as one message in the Timeline, without naming, tagging or merging anything.

## Capabilities

### New Capabilities

- `dictation-field-groups` defines field identity, privacy and grouping in Dictations history.

## Impact

The change spans insertion, the encrypted history store and the Dictations timeline. The store migrations are `v10-dictation-field-groups` and `v11-dictation-start-precision`, registered after `v7-notes-editor`. Home's chronological rail (`improve-timeline`) stays item-based. The Privacy Policy names the stored random number.
