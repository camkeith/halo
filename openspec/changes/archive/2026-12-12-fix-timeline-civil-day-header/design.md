## Decision

Check whether the entry day’s calendar interval ends at the start of Today. The existing shared formatter retains the selected calendar, timezone, and weekday format.

## Verification

Run the skipped-midnight Timeline regression against the previous formatter, then run HaloUI with the corrected formatter. The regression includes an earlier weekday to catch accidental relabeling.
