## Implementation

- [x] 1.1 Reproduce shared and stale row identities in regular Library tests.
- [x] 1.2 Preserve kind through the list, selection, alert and App action routing.
- [x] 1.3 Verify mixed restore and Undo, destructive confirmation, and focused regressions. Run formatting and strict spec checks.

The four focused App tests passed, including note and meeting cases restored by another store. The 20 Library window-state tests passed. The App runner prohibited activation and verified that it had no delegate or visible windows before and after the run.

The mounted context-menu regression exercised a note and a meeting with the same raw ID in the main window’s Trash table. With both selected, the menu offered Restore and omitted Delete Now. With only the sibling selected, Delete Now on the clicked row requested confirmation for its exact kind and ID. Both cases passed against signed Capture build `a946d086`, whose Library sources match `30ab065d`. Directing the window-local event to the sibling failed both confirmation assertions.

Signed foreground QA mounted the revised Trash list against the Capture store. One queued Delete key-down in the focused table opened the selected meeting’s confirmation. After confirmation, reopening the store found the same-ID note still in Trash and the meeting gone. Zero and multiple selections, Delete with modifiers, and Delete in the adjacent text field left the confirmation closed. Physical hover and a repeat in the full Library window remain open on #94.

The develop refresh on `62162369` retains grouped Undo and routes backward and forward Delete through one current, kind-prefixed Trash selection. The note-only store entry point delegates to the existing transactional mixed purge. A network-denied check of the exact key handler and selection rule passed 45 cases. The refreshed hosted App suite is pending.
