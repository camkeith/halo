## Implementation

- [x] 1.1 Reproduce shared and stale row identities in regular Library tests.
- [x] 1.2 Preserve kind through the list, selection, alert and App action routing.
- [x] 1.3 Verify mixed restore and Undo, destructive confirmation, and focused regressions. Run formatting and strict spec checks.

The four focused App tests passed, including note and meeting cases restored by another store. The 20 Library window-state tests passed. The App runner prohibited activation and verified that it had no delegate or visible windows before and after the run.
