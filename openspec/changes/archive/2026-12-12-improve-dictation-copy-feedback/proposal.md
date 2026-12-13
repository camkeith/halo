## Why

Dictation rows confirm a copy by hiding their timestamp, while the detail control changes its text. The same copy icon should show a checkmark briefly so people can recognize the action and its result across the library.

## What Changes

- Use one copy icon and checkmark treatment in Home Timeline and List, the Dictations ledger, search results, and dictation detail.
- Keep the checkmark visible for two seconds after a successful copy. Copying again restarts the interval.
- Report success only after the pasteboard accepts the write. Keep the accessible Copy action and success announcement.

## Capabilities

### Modified Capabilities

- `library-navigation` updates dictation copy feedback on rows and in detail.

## Impact

The shared ledger row and detail toolbar use the same glyphs. Library and Dictations copy handlers preserve existing text selection and ordering. AppKit menu commands still provide their existing accessible names.
