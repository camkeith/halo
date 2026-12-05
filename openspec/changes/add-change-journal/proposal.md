# Proposal: add-change-journal

## Why

Halo's encrypted store can save a note, and it cannot yet undo one. Synthesis D15 says every user-editable object is written through one change journal. D27 and section 11's history-retention row fix the shape: content-addressed sections, thinning (24 hours all, 30 days hourly, then daily), agent change sets pinned for 12 months or until the object is purged, and a 2 GB cap on referenced blobs. Section 10 row 9a is this change. It depends on `add-local-store`, which is the branch this work starts from. The interim Application Support root stays. There is still no Team ID, and the recovery-key screen is still an open owner decision.

## What Changes

- **Journal core in `HaloData` only.** Change sets with an author, an optional `turn_id`, undo state, and a message template. Field changes for note title and body. Body changes point at note versions. Title changes store the before and after values for compare-and-swap. No dictation, meeting, snippet, or dictionary journaling in this change.
- **Note text as section manifests.** Bodies split at headings, then into content-defined pieces of about 4 KB inside a long section. Each piece is SHA-256 addressed, LZFSE-compressed, and reference-counted. `section_seen` records the first time those bytes appeared in that note. A title-only edit writes no body blob.
- **Versions, taint, and Undo.** Each version stores a taint run list (UTF-16 offsets). Owner edits and three-way-merge Undo carry those runs. Undo of one change set restores byte-identical text when nothing else changed, and keeps an owner edit made after an agent edit. Undo by `turn_id` replays that turn's change sets in reverse order on synthetic rows. No agent runtime.
- **Deletion.** Trash keeps a note for 30 days, then purge. Delete now purges immediately. Dictation expiry and meeting-audio expiry still skip Trash and still crypto-shred audio the way `add-local-store` does. A purge overrides every Undo pin, tombstones the change rows, and walks a derived-data registry. Remove from history drops non-current versions and leaves the current text. Later changes register their own derived kinds. This change registers the journal kinds.
- **Reads and the cap.** As of returns note text at an instant. A storage report counts referenced blob bytes against 2147483648 bytes (2 GiB). Over the cap, unpinned versions thin first. Pinned bytes are never dropped silently. Thinning must free the expected bytes and leave no unreferenced blob.
- **Schema v2.** New migration file only. `Migrations/v1.sql` is not edited. Its SHA-256 stays `f06dcfa3ff974a43a170288d74ac5f830a48e25d14e04e37ad8cf3565da554f7`.
- **Proof, offline.** The row 9a tests: byte-identical Undo, an owner edit surviving Undo, a purge scan of every `sqlite_master` table plus decrypted pages, thinning storage, and a recovery-secret restore of notes and versions. `make test` stays offline. No Halo launch for acceptance, no permission prompt, no `tccutil`.

## Capabilities

### New Capabilities

- `change-journal`: change sets, message templates, field changes, Undo, Undo by turn, Trash, Delete now, the retention-expiry exception, purge precedence over pins, Remove from history, and the derived-data registry.
- `note-history`: content-addressed section manifests, ref counts, pins, `section_seen`, taint run lists through a three-way merge, version thinning, As of reads of note text, and the storage report and cap.

### Modified Capabilities

None in `openspec/specs/` (that tree is still empty; `local-store` is not archived). This change does not rewrite the `add-local-store` delta. Design.md names the v1 behavior the new migration must keep: the v1 file bytes, dictation and meeting-audio retention, note search, and recovery unlock.

## Out of scope (deferred, with the change that owns each)

- The recovery-key screen, its wording, and when it is shown. Still an open owner decision. This change only re-proves unlock.
- Notes UI: the editor, the 2 second autosave, "Save version..." (⌥⌘S), the `NSUndoManager` bridge, taint display, and "Mark as my own writing" as a button (`add-notes-editor`). The journal accepts that operation from an owner caller so the rule exists before the button.
- Meetings, transcript Redact, and the meeting-audio exception on a meeting Delete now (`add-meeting-capture`, `add-meeting-notes`).
- Ask, the agent runner, write-class cards, and Undo turn in a chat footer (`add-agent`).
- The graph, closed-chunk history search, and embeddings (`add-context-retrieval`, `add-knowledge-graph`).
- The Trash view and the rest of the library (`add-library-views`).
- Git history export (`add-notes-vault`). No libgit2 and no `/usr/bin/git`.
- Dictionary, alias, and snippet edits (`add-personalization`).
- The app group container and the data protection keychain (`add-release-pipeline`).

## Dependencies

- `add-local-store` (this branch's parent): `HaloData`, SQLCipher 4.20.0, the GRDB fork, schema v1, FTS5 secure-delete, retention, crypto-shred, and `recovery.bin`.
- No new Swift package. Section compression uses the system Compression framework (LZFSE). No network in tests.

## Impact

- Modified: `Packages/HaloData` sources, tests, and `Packages/HaloData/CLAUDE.md`. Root `CLAUDE.md` and `README.md` gain this change only after the code ships, in the docs task. `Migrations/v1.sql` is not in the diff.
- Unchanged: `project.yml` linkage (only `Halo.app` links `HaloData`), XPC contracts, the interim store root, the login-keychain key, smoke check 15, and lint guard 9.
- Privacy: historical note text lives only as SQLCipher ciphertext. Change-set messages do not store titles. Logs stay on `HaloLog.store` with counts and case names. The database key is not logged and does not cross XPC.
- Disk: section blobs sit in `halo.db`. The cap is 2 GiB of referenced blob bytes. Audio files are unchanged.
