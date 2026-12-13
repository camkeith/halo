## Context

Home, Dictations, and search use one ledger row. The detail pane has its own toolbar and uses the Dictations model to copy the rendered text. The existing row and detail models already track a temporary copied state.

## Goals

- Put confirmation in the control that performed the copy and preserve the row's time and column alignment.
- Keep one two-second interval for both views. Repeated writes extend the latest interval, including repeated copies of the same dictation.
- Preserve VoiceOver actions, normal pasteboard representation, and Reduce Motion behavior.

## Decisions

Render the two SF Symbols in a fixed slot and reuse the same cross-fade. The detail button keeps its accessible title using the existing display state. Ledger rows keep the confirmation visible while its timer is active.

Confirm only after the pasteboard accepts a normal write. The detail writer gets a success-returning entry point for explicit Copy while the insertion path keeps its change-count API. The Library model reports the IDs whose non-empty texts were copied in the existing order.

Library rows read Copy availability alongside their bounded display preview. The flag, preview, and pasteboard reader use the same precedence as Dictations detail. A saved correction is authoritative. An undone AI edit or a blank legacy cleanup falls back to the raw transcript when there is no saved correction. Spaces, tabs and line endings alone count as empty. The chosen text retains its original spacing and line breaks. Home and Search omit Copy when no text is available and preserve row order when copying a mixed selection.
