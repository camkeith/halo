## Why

Capture PR #49 at `4cdfb5ec` lists notes and meetings in Trash. The two tables can contain the same identifier. Dropping the kind during restore or confirmation can act on the other row.

## What Changes

Keep the library's existing kind-prefixed row ID through selection, confirmation, restore and permanent deletion. Ignore row IDs that no longer identify an item in Trash.

## Capabilities

### Modified Capabilities

- `library-organization` tracks item kind throughout Trash interactions.

## Impact

The regular Library window, its Trash actions and tests change. A conditional store purge checks Trash membership in the write transaction. Existing direct store deletion keeps its behavior.
