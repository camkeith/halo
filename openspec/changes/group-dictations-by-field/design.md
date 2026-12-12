# Design

## Context

`DictationHistoryStart` and the encrypted `dictation` row hold the app observed at the start of a dictation. They lack a field identifier. At delivery, `InsertionTarget` already carries a live `FocusedElement.token` from the bounded accessibility cache. `DictationsViewState.group` currently buckets rows by day.

## Decisions

1. Use the final successful insertion target. Pass a nullable, random group identifier through the settled history write. Only reuse a group for an adjacent insertion with the same process and the same confirmed live element. Treat a forgotten or replaced element as new. A fallback that only confirms the window cannot establish field identity.
   For this first slice, a verified delivery proves the field only if the same explicitly editable text-role leaf reports a precise insertion at its previous caret. Missing caret data, selection replacement, terminal content, or a verification based only on length cannot establish this proof. The insertion route and its existing outcome remain authoritative for delivery. The proof uses existing read-back values and retains only the process and element token.
2. Extend the existing encrypted row with one optional identifier. Leave it absent for legacy records and unknown targets. Preserve all row IDs, transcript fields, audio and change journal behavior. Assign the migration number with the data integration owner.
   Preserve the UTC whole-second creation timestamp for date queries and retention. The dictation row carries the start time’s fraction separately. Page and sort by the whole second, fraction and session ID. Older rows retain their original ordering for ties.
3. Group only adjacent visible children in the existing Dictations timeline day bucket. Preserve each row as a navigation target and keep List and search results item-based. A date boundary, different target or record without a group breaks adjacency. Coordinate this behavior with the owner of `add-time-views`.

## Risks

- A browser can rebuild an editable element while keeping the draft on screen. Leave separate groups whenever identity continuity is uncertain.
- The runtime cannot match a new process or invalidate a previously stored group after relaunch. Saved grouping describes where those past inserts landed. New insertions begin a new group.
- A focus change during cleanup could give history the original field instead of the actual field. Derive grouping from the confirmed final write result, including the cancellation and unverified-output paths in the regression suite.
