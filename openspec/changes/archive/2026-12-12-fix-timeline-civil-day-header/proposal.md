## Why

The Calendar API can return a start of day after midnight when daylight saving time skips midnight. Subtracting a day from that time can make Timeline label the preceding day by its weekday instead of Yesterday.

## What Changes

- Identify Yesterday from the end of the preceding local calendar day.
- Verify Today, Yesterday, and an earlier weekday across a skipped midnight.

## Capabilities

### Modified Capabilities

- `library-navigation`: Define the Yesterday label across skipped local midnights.

## Impact

The shared HaloUI day-header formatter serves the Home Timeline and Dictations ledger.
