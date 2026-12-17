# Tasks

## 1. Prove independent journal durability

- [x] 1.1 Add a deterministic test seam in real Vault note publication after primary write ownership. Hold it in the active transaction and separately after updates but before commit. Verify the unmodified store cannot durably finish begin, two frame appends, finish and outcome before release. Use bounded barriers and always release the writer on failure.
  The package regression paused both inside the admitted Vault update and in GRDB’s `databaseWillCommit`, when the update flag was clear. Both cases observed a queued begin, no committed row before release, and a real `databaseWrite` wait. After release, the transcript, insertion outcome, and two authenticated frames were readable. All 44 tests in the focused Vault and dictation journal run passed.
- [ ] 1.2 Implement the independent SQLCipher writer and route begin, append, finish, untranscribed, discard and settlement to it. Reuse the existing audio frame path while keeping meeting writes on the primary store. Verify committed dictation and recording rows from an independently keyed readback with actual Vault ownership still held. Assert `fullfsync`, `synchronous`, frame integrity, a finished transcript with metadata, and an empty writer-wait list. Run the journal, disk-full and secure-field test suites.

## 2. Publish and recover

- [ ] 2.1 Add the next primary migration and implement durable publish with a session receipt and secure journal retirement. Verify duplicate retry, stale receipt, and process death before and after primary commit and before and after journal retirement. Reopen twice and check exact session metadata, audio, replacements, outcome, a single FTS hit and the same session ID. Cover unwritten, torn and corrupt audio tails using the existing recovery fixtures.
- [ ] 2.2 Integrate exact-ID transcript and audio reads, observer publication and the export snapshot boundary. Move Until transcribed audio cleanup out of the global retention call in the history FIFO. Verify one terminal event, one visible Dictation, working replay, consistent search, Ask and JSONL, correct no-history and secure-field discard, and the same G0 committed-session check with Vault ownership held.
- [ ] 2.3 Reconcile both stores for close and reopen, Retention, Trash, Delete All and orphan sweep. Verify an unrelated Vault write cannot force a live journal to wait and a committed deletion or audio expiry cannot be undone by replay. Run race cases with promotion and forced termination. Inspect decrypted pages of both stores and any WAL or rollback journal after deletion for absent retired key and text markers. Verify live recordings and their audio survive bulk operations.
- [ ] 2.4 Integrate recovery-key restoration and the verified relocation boundary. Test an older library, wrong key and plaintext rejection, a pending session with only the recovery secret, and relocation with a pending journal. Verify no relocation or downgrade silently sweeps pending audio. Update D15 and the store documentation when the implementation lands.

## 3. Qualify the composed candidate

- [ ] 3.1 Run the focused storage and hosted History suites, `make g0-check`, `make docs-check`, and strict OpenSpec validation. Review capture handoff, file lifecycle, stale receipt and failure injection evidence before scheduling the long live runs.
- [ ] 3.2 Re-run `add-notes-vault` §6.4 on the signed composed candidate. Run all five 200-pair live workloads with their existing verifier, separate receipts, positive work and actual overlap. Require zero Vault-induced journal waits and preserve the original latency, retention and publication checks. Record the live result in the Vault checklist.
