# Isolate dictation journal writes

## Why

The signed Vault import workload hit two dictation begin waits after note publication had already acquired the library writer. SQLite serializes writers to one file, so giving dictation priority at admission still leaves an arbitrary key-down waiting for a transaction already in progress.

## What Changes

- Put durable dictation begin, append and finish on an independent encrypted writer. Keep the existing audio frame and durability rules.
- Publish completed dictations to the library exactly once. Reconcile protected pending sessions before startup recovery, retention or orphan cleanup can touch their files.
- Verify the real writer collision with a deterministic transaction barrier. Keep the existing Vault qualification gates and record the overlap on the signed candidate.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `dictation-history`: Durably journal and settle during library writes, and reconcile retained sessions without resurrecting deleted data. The baseline is in the active `add-dictation-history` change.
- `local-store`: Admit an additional private SQLCipher database under the existing recovery key hierarchy. The baseline is in the active `add-local-store` change.

## Impact

Touches `HaloData` admission, journal, recovery, retention and verified relocation, `DictationHistory` settlement and readback, and the primary schema migration ledger. Update D15 when the design lands. This change serves the open `add-notes-vault` §6.4 release qualification. Replay, Dictations, search, Ask, and Export Everything continue to use their existing presentation and query contracts.
