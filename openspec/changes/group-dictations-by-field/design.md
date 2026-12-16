# Design

## Context

`DictationHistoryStart` and the encrypted `dictation` row hold the app observed at the start of a dictation. They lack a field identifier. At delivery, `InsertionTarget` already carries a live `FocusedElement.token` from the bounded accessibility cache. `DictationsViewState.group` currently buckets rows by day.

## Decisions

1. Use the final successful insertion target. Pass a nullable, random group identifier through the settled history write. Only reuse a group for an adjacent insertion with the same process and the same confirmed live element. Treat a forgotten or replaced element as new. A fallback that only confirms the window cannot establish field identity.
   For this first slice, a verified delivery proves the field only if the same explicitly editable text-role leaf reports a precise insertion at its previous caret. Missing caret data, selection replacement, terminal content, or a verification based only on length cannot establish this proof. The insertion route and its existing outcome remain authoritative for delivery. The proof uses existing read-back values and retains only the process and element token.
2. Extend the existing encrypted row with one optional identifier. Leave it absent for legacy records and unknown targets. Preserve all row IDs, transcript fields, audio and change journal behavior. The migration identifiers are assigned in decision 4.
   Preserve the UTC whole-second creation timestamp for date queries and retention. The dictation row carries the start time’s fraction separately. Page and sort by the whole second, fraction and session ID. Older rows retain their original ordering for ties.
3. Group only adjacent visible children in the existing Dictations timeline day bucket. Preserve each row as a navigation target and keep List and search results item-based. A date boundary, different target or record without a group breaks adjacency. Home's rail (`improve-timeline`) and its calendar keep showing individual items.
4. On current develop, `v10-dictation-field-groups` and `v11-dictation-start-precision` register after `v7-notes-editor`, which follows `v6-retry-previous`, `v6-ask` and `v6-meeting-capture`. The identifiers, the SQL bytes and the digests are the ones development builds already applied. GRDB tracks identifiers, so a library that applied v10 and v11 before v6 existed gains v6, Ask, meetings and the notes editor on its next open and keeps its groups. v6 adds `previous_*` columns and one table, and v10 and v11 only add columns, so the orders give the same dictation schema.
5. Restore Previous Transcript and Retry leave the group alone. Since v6, Restore also puts back the correction the retry replaced, and the group test now expects that.
6. The library's own list (Home, the List mode) reads the start fraction and sorts by it, so two dictations in one second have the same order everywhere.
7. Halo's own windows insert on the main actor without an accessibility token (add-dictation D20), so their dictations have no group. Minting a token only for grouping would add a second identity for the same field.
8. A session that ends without an insert (an accidental press, silence, Esc, or a password field refused by `fix-secure-field-history`) ends the run, although it may leave no row between the two dictations. Two separate groups are the safe answer when Halo did not watch the whole sequence.
9. The Privacy Policy says that a random number is stored and what it does not say. Deleting or expiring a dictation deletes its number with the row.

## Risks

- A browser can rebuild an editable element while keeping the draft on screen. Leave separate groups whenever identity continuity is uncertain.
- The runtime cannot match a new process or invalidate a previously stored group after relaunch. Saved grouping describes where those past inserts landed. New insertions begin a new group.
- A focus change during cleanup could give history the original field instead of the actual field. Derive grouping from the confirmed final write result, including the cancellation and unverified-output paths in the regression suite.
