# Design

## Context

`LocalStore.vaultPublication` holds the library operation gate. Its preflight yields to dictation, then `admitVaultDatabaseWrite` closes that lane before the SQL transaction. The writer can remain busy through commit after the update closure returns. GRDB and SQLite serialize writes to `halo.db`, including writes from a second pool. Interrupting a query cannot guarantee that rollback or an in-flight device sync finishes by key-down.

`DictationHistory` serializes begin, audio, finish and settlement. Its committed-transcript and retry checks read an exact session after a FIFO barrier. The journal must remain readable there while publication is pending. Reporting that the session was enqueued or that an audio file exists would weaken the current checks.

## Goals

- Begin, append, finish and settle an actual dictation while a Vault note transaction holds the primary writer. Keep the `F_FULLFSYNC` begin and finish barrier and the existing audio sync cadence.
- Keep a single searchable dictation with the same metadata, replay, retention and deletion behavior through a failed promotion or process death.

## Decisions

### An independent encrypted journal

Use a small, privately opened SQLCipher database under the same store root with an independent serial writer. Derive its 256-bit key from the existing database key with a distinct domain. The existing recovery secret therefore unlocks both databases. Validate the file identity, cipher settings and private modes before use. Use SQLite DELETE rollback mode with `fullfsync` and `synchronous=EXTRA`. EXTRA includes a directory sync after SQLite removes the rollback journal, so journal retirement is durable before the primary publication receipt can be removed. Hold the existing root writer lease through both closes. An existing store with no journal database upgrades cleanly. Reserve a primary migration slot, and require downgrade or relocation paths to recognize pending-journal data before allowing any file sweep. Update D15 and package guidance at implementation.

Keep the same session and recording UUIDs and per-recording audio key. Reuse journal frame writing, end processing, formatting and decoding. Persist begin metadata, wrapped key and path as typed rows. Durably record text, timings, replacements and final audio state at finish. Store the insertion outcome and field grouping at settlement. Preserve untranscribed audio and omit secure-field or discarded sessions. Apply Until transcribed to this session without putting a general library retention sweep in the history FIFO. Keep the ordinary app error and not-saved notice paths on journal failure.

### Durable publication and retirement

Use the primary writer only for publishing an immutable terminal session. Copy its rows and write a durable session receipt in the same primary transaction, with the existing triggers for search and derived data. Give ownership to the primary transaction once its receipt commits. After that, erase the journal's copy with `secure_delete` and durably retire the rollback journal before retiring the receipt. Startup checks the receipt before replay, so death between the primary commit and journal retirement is retryable. A matching receipt authorizes cleanup only, even if the canonical row was already removed. A mismatched receipt fails closed. A death before insertion outcome still recovers finished text under the same rule as the current journal. Interrupted recordings follow the existing frame verification and torn-tail rules.

Journal begin and finish never acquire the primary operation gate. Promotion runs separately as the primary writer becomes available. Do not hold a journal lock, audio handle lock or the history FIFO while waiting for primary admission. Use an exact-ID read for committed transcript and retry audio in either ownership state. Publish the library change after rows can be observed and queried. Reconcile terminal rows at primary read and snapshot boundaries where the caller already expects prior writes, including Export Everything. Vault dictation export reads outside the library gate, so reconcile before taking its expiry, page and revision snapshot. Apply one ownership fence for side and primary lookups during promotion and never expose duplicated records. The one terminal controller event is unchanged.

### Destructive operations and storage boundaries

Every delete, retention sweep and key-shred boundary must account for pending and projected sessions. Serialize discard, same-session promotion and retirement so a committed delete cannot be replayed. Drain a finite set of eligible closed and stale sessions before a bulk delete or retention transaction. Keep live sessions outside bulk sweeps. Maintain the current immediate revocation and checkpoint-before-unlink order. Do not report a destructive operation as successful while a recoverable second copy of a deleted key remains. Keep the necessary receipts if secure deletion or the durability barrier fails. The audio sweep must inventory references from both databases and must not race with newly staged files. Restore and relocation must either transfer the full journal state alongside the primary database or first verify that all pending rows and retained keys have been reconciled. Legacy files with no journal database retain the existing open and recovery path.

The v27 app can open a database with a v28 migration receipt. Its GRDB migrator filters unknown identifiers and the old open path does not check `hasBeenSuperseded`. The new receipt alone therefore cannot protect pending audio from the old Audio and Staging sweep. Pending files live in a private `PendingDictationAudio` directory outside both legacy sweeps. Publish the recording row with that path, then retire the journal row, rename the file without replacement, sync both directories and durably update the path before clearing the receipt. An older build reads the pending path as stored or repairs the path if the rename already landed. Prove that the pending file survives an actual older open before enabling the journal in ordinary stores.

A backup can omit the whole protected audio folder while retaining the encrypted databases. Startup reuses the publication receipt to keep stored transcripts and clear wrapped keys for absent recordings. A present canonical recording is retained. A missing individual file inside a supplied folder remains an error. Replay drains the journal and receipts before recreating the directory, so interrupted replay sees the same backup layout.

## Risks and trade-offs

Ordinary library publication can wait for an admitted Vault write. The exact-session check still sees durable journal data, and browse, search, Ask and exports use canonical rows after publication. The second file makes process-death and deletion handling more complex. Validate the primary commit, journal retirement and receipt erasure boundaries in a child process before running the signed performance matrix. Keep the current writer-wait and real-overlap requirements in the live verifier.
