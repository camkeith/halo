# Design: add-change-journal

## Context

See proposal.md for why this change exists. "Synthesis" means `docs/research/00-synthesis.md`. Report 14 is `docs/research/14-second-brain.md`.

| Decision input | Source |
|---|---|
| Journal core: change sets, templates, undo state and expiry, field changes, section manifests, ref counts, pins, `section_seen`, thinning, taint through three-way merge, Undo and Undo by `turn_id`, Trash, Delete now, retention-expiry exception, purge over pins, Remove from history, derived-data registry, As of, storage report and cap, and the named tests | synthesis section 10 row 9a |
| History retention: 24 h all, 30 days hourly, then daily; agent change sets pinned 12 months or until the object is purged; 2 GB cap on referenced blobs | synthesis section 11, row "History retention" |
| One journal implements versions, three-way-merge Undo, Undo turn, Trash, Remove from history, Redact, and As of. Git export is a later change | synthesis D27; report 14 section 4 |
| Taint labels `first-party` < `mixed` < `third-party`, stored as a UTF-16 run list per version, cleared only by owner-typed characters or "Mark as my own writing" | synthesis D31; report 14 section 4.1 and section 8.3 |
| Messages are a template key plus object references, rendered from live titles | report 14 section 4.1 |
| Non-text fields use compare-and-swap. Body undo reverts the change's hunks against the current text | report 14 section 4.1 |
| Bodies are heading sections, then about 4 KB content-defined pieces, LZFSE-compressed, reference-counted. A property-only change writes no body blob | report 14 section 4.2 |
| Purge, Remove from history, and the standing decrypted-page grep. `secure_delete`, then `wal_checkpoint(TRUNCATE)` with both frame counts at 0 | synthesis section 8 item 4; report 14 section 10 item 4; add-local-store design.md D7 |
| Schema v1 is frozen. Notes do not expire on the dictation clock. Retention expiry skips Trash because Trash did not exist yet | add-local-store design.md D6 and D9; `Migrations/v1.sql` SHA-256 `f06dcfa3ff974a43a170288d74ac5f830a48e25d14e04e37ad8cf3565da554f7` |
| Only `Halo.app` links `HaloData`. The database key never crosses XPC and is never logged. The interim root stays | add-local-store; this change's binding constraints |
| Redact of transcript spans, the editor, Ask, the graph, and git export are later rows | synthesis section 10 rows 15a, 17, 18, 19, 15b |

What exists on this branch: schema v1 (`dictation`, `meeting`, `note`, `recording`, and three FTS5 tables with `secure-delete`), `LocalStore` as an actor, `insertNote` writing `note.body` directly, `runRetention(at:)` deleting expired dictations and meeting audio, `MigrationTests` expecting identifiers `["v1"]`, and `WriteSearchTests` deleting a note row with raw SQL. `openspec/specs/` has no archived specs. No journal tables exist.

## Goals / Non-Goals

**Goals**

- Journal note creates and note edits, undo them, and purge them inside the existing encrypted database.
- Make the row 9a tests executable against temporary databases and `MemoryKeyStore`.
- Leave v1's file bytes, cipher settings, audio frames, and dictation retention in place.

**Non-Goals**

The proposal lists the owning change for each. In particular: no recovery-key screen, no notes UI, no meeting Delete now, no transcript Redact, no Ask, no graph, no closed-chunk search, no git export, and no new package dependency.

## Decisions

### D1. Migration `v2` only

Add `Packages/HaloData/Sources/HaloData/Migrations/v2.sql`. Register it after `v1` in the same `DatabaseMigrator`. Do not set `eraseDatabaseOnSchemaChange`. Do not edit `v1.sql`.

`MigrationTests` today expects `["v1"]`. Update it to `["v1", "v2"]` and keep the v1 digest assertion. After `v2.sql` is final, record its SHA-256 under "Dependency pins" and assert that digest the same way v1 is asserted.

`v2` adds nullable columns and new tables. It does not rebuild the FTS tables. `note_fts` stays the v1 external-content table, so the v1 triggers still maintain it.

```sql
ALTER TABLE note ADD COLUMN trashed_at TEXT;
ALTER TABLE note ADD COLUMN current_version_id TEXT;
CREATE INDEX note_trashed_at ON note (trashed_at);

CREATE TABLE change_set (
  id TEXT PRIMARY KEY NOT NULL,
  seq INTEGER NOT NULL UNIQUE,
  created_at TEXT NOT NULL,
  author TEXT NOT NULL CHECK (author IN ('owner', 'agent')),
  turn_id TEXT,
  message_key TEXT NOT NULL,
  message_refs TEXT NOT NULL,
  undo_state TEXT NOT NULL CHECK (undo_state IN ('available', 'expired', 'tombstone', 'undone')),
  pin_until TEXT
);

CREATE TABLE change_field (
  id TEXT PRIMARY KEY NOT NULL,
  change_set_id TEXT NOT NULL REFERENCES change_set(id),
  object_kind TEXT NOT NULL,
  object_id TEXT NOT NULL,
  field_name TEXT NOT NULL,
  before_version_id TEXT,
  after_version_id TEXT,
  before_value TEXT,
  after_value TEXT
);

CREATE TABLE section_blob (
  hash TEXT PRIMARY KEY NOT NULL,
  compressed BLOB NOT NULL,
  stored_bytes INTEGER NOT NULL,
  ref_count INTEGER NOT NULL CHECK (ref_count > 0)
);

CREATE TABLE note_version (
  id TEXT PRIMARY KEY NOT NULL,
  note_id TEXT NOT NULL REFERENCES note(id) ON DELETE CASCADE,
  created_at TEXT NOT NULL,
  taint_runs TEXT NOT NULL
);

CREATE TABLE note_version_section (
  version_id TEXT NOT NULL REFERENCES note_version(id) ON DELETE CASCADE,
  note_id TEXT NOT NULL,
  ordinal INTEGER NOT NULL,
  section_hash TEXT NOT NULL,
  PRIMARY KEY (version_id, ordinal)
);

CREATE TABLE section_seen (
  note_id TEXT NOT NULL,
  section_hash TEXT NOT NULL,
  first_written_at TEXT NOT NULL,
  PRIMARY KEY (note_id, section_hash)
);

CREATE INDEX change_set_turn ON change_set (turn_id, seq);
CREATE INDEX change_field_set ON change_field (change_set_id);
CREATE INDEX change_field_object ON change_field (object_kind, object_id);
CREATE INDEX note_version_note ON note_version (note_id, created_at, id);
CREATE INDEX note_version_section_hash ON note_version_section (section_hash);
```

`seq` is `MAX(seq) + 1` inside the write transaction, starting at 1. The store actor already serializes writes. Timestamps stay on `StoreTime`: UTC `yyyy-MM-dd'T'HH:mm:ss'Z'`, which sort lexicographically. Ids stay lowercase UUID strings.

There is no `CHECK` on `object_kind`. Swift rejects anything other than `note`, so a later change can journal another kind without editing this file. `message_refs` is a JSON array of `{"kind":"note","id":"<uuid>"}` only. No title key is written.

`current_version_id` is not a foreign key. The version row points at the note. The column is a cache of which version is current.

Alternative rejected: store each version as a full body column. Report 14 section 4.2 rejects that because a 50k-word note autosaved as whole bodies costs 10 to 30 MB per writing hour. Sections stay under 1 MB. Also rejected: editing `v1.sql`. `MigrationTests` would fail, and a database already opened by `add-local-store` would not match the recorded digest.

### D2. Section split, address, and compression

`import Compression`. No new SwiftPM dependency. `Package.swift` does not gain a URL package. Link the system Compression framework only if `swift build` cannot resolve `import Compression` without it.

Split the body without adding or dropping characters:

1. A new section starts at each line whose first non-empty match is `^#{1,6}[ \t]+\S`, evaluated at line start. The heading line stays in the following section. Text before the first heading is its own section. A body with no heading is one section.
2. If a section's UTF-8 length is 4096 or less, it is one piece.
3. If it is longer, cut with this deterministic rule. Let `n` be the UTF-8 length. Scan an index `i` from 2048 inclusive to `min(n, 8192)` exclusive. Let `w` be the unsigned 16-bit value `(byte[i - 1] << 8) | byte[i]`. The preferred cut is the smallest `i` in that range where `w % 4096 == 0` and `i` is a UTF-8 boundary. A boundary is index 0 or a byte that is not a continuation byte (`0b10xxxxxx`). If the preferred `i` is not a boundary, move forward to the next boundary when that index is `<= 8192` and `<= n`; otherwise move backward to the previous boundary. If no `i` matches and `n > 8192`, cut at the greatest boundary `<= 8192`. If no `i` matches and `n <= 8192`, the section is one piece. Repeat on the remainder.
4. Do not emit an empty piece. An empty body has an empty manifest and no blob. Concatenation of the pieces must equal the original body bytes.

The content address is SHA-256 of the piece's uncompressed UTF-8 bytes, lowercase hex, 64 characters. Store `COMPRESSION_LZFSE` of those bytes. `stored_bytes` is the compressed length. Cap accounting uses `stored_bytes`, because the cap bounds disk (synthesis R32), not the uncompressed note.

The 16-bit modulus is the whole content-defined rule. Report 14 says "about 4 KB" and does not name an algorithm. A Gear table would be another arbitrary constant; this modulus needs no table and averages one cut per 4096 bytes after the 2048-byte minimum. Pieces are at most 8192 bytes except when a single UTF-8 sequence forces the boundary backward, which cannot exceed one character.

A heading plus more than 8192 UTF-8 bytes after it has a section length greater than 8192, so the rule emits more than one piece. The body `# a`, a newline, and 4097 bytes of 0x01 is 4101 bytes. Every scanned window is 0x0101, and 257 modulo 4096 is not 0, so that body stays one piece. Length above 4096 is not by itself a cut.

Alternative rejected: one blob per whole body. That misses dedup of an unchanged heading. Alternative rejected: gzip. LZFSE is the system codec named by report 14 section 4.2, and it needs no vendored library.

### D3. Reference counts

Swift inserts blobs. The insert path, in the same transaction as the version:

- Count how many new `note_version_section` rows will use each hash.
- If the hash is absent, insert it with the compressed bytes and that count.
- If the hash exists, add the count to `ref_count`. Do not replace `compressed`. If a later encode of the same hash ever differs, fail with `invalidJournal` and write nothing. That is a programmer error, not a user conflict.
- Then insert the section rows.

Do not also increment in a trigger. A second increment would leak counts.

Deletes go through SQL so `WriteSearchTests`'s raw `DELETE FROM note` cannot leave a body behind. `note_id` is copied onto each section row so the delete trigger does not have to read `note_version` while a cascade is removing that parent.

```sql
CREATE TRIGGER note_version_section_ad
AFTER DELETE ON note_version_section
BEGIN
  UPDATE section_blob
  SET ref_count = ref_count - 1
  WHERE hash = old.section_hash AND ref_count > 1;
  DELETE FROM section_blob
  WHERE hash = old.section_hash
    AND NOT EXISTS (
      SELECT 1 FROM note_version_section WHERE section_hash = old.section_hash
    );
  DELETE FROM section_seen
  WHERE note_id = old.note_id
    AND section_hash = old.section_hash
    AND NOT EXISTS (
      SELECT 1 FROM note_version_section
      WHERE note_id = old.note_id AND section_hash = old.section_hash
    );
END;
```

The `UPDATE` runs only when another reference remains, so `ref_count` never becomes 0 under the check. The blob `DELETE` runs only when no section row still names the hash. Two pieces of one version that share a hash decrement once per deleted row. `section_seen` uses `old.note_id` from the section row, not a lookup of the parent version.

Swift deletes a version by deleting the `note_version` row. The cascade deletes section rows and the trigger maintains blobs and `section_seen`.

`section_seen` insert, on the write path:

```sql
INSERT INTO section_seen (note_id, section_hash, first_written_at)
VALUES (?, ?, ?)
ON CONFLICT (note_id, section_hash) DO NOTHING;
```

The time is the version's `created_at`. The same bytes in a different note are a different primary key.

Alternative rejected: a pin row that adds a fake reference. A purge would have to remember to drop the fake reference. Pins are a predicate on `change_set` (D8), and the version row is the real reference.

### D4. Change sets, templates, and field rows

Public writes go through `LocalStore`'s existing `exclusive` turn. New errors use `StoreError.invalidJournal`. The `reason` string is the case name. It carries no body, title, or key. A failed commit writes nothing.

`insertNote(title:body:createdAt:)` stays the create API `WriteSearchTests` calls. It commits an owner change set with a nil `turn_id`, an empty taint list, and message key `created-note`. The before body is an empty manifest version, so Undo has a base. The after version is the inserted body. `note.body` and `note.title` stay materialized so the v1 FTS triggers and `noteBody` keep working.

Edits use one commit function. Callers pass the note id, the new title, the new body, the author (`owner` or `agent`), an optional `turn_id`, the taint runs they claim, and the time. One change set may contain a title field and a body field.

Body field: `before_version_id` and `after_version_id` only. `before_value` and `after_value` are null. The body token must not appear in `change_field` or `change_set`.

Title field: `before_value` and `after_value` hold the titles, because compare-and-swap needs them and they are not a second copy of the body. A title-only commit does not insert a `note_version` and does not change `ref_count` or `stored_bytes`. `note.title` still updates, and the v1 update trigger maintains `note_fts`.

Message keys for this change: `created-note`, `edited-note`, `trashed-note`, `restored-note`, `deleted-note`, `removed-history`, `marked-own`, `undone`. Rendering is a pure function of the key, whether the note row exists, and the live `note.title`. If the note exists and the title is non-empty, the rendered sentence includes that title. If it does not, the sentence is the fixed fallback ("Edited a note", "Deleted a note", and the same pattern for the other keys). Rendering does not read `before_value`. It is not stored. It is not logged.

`pin_until` is set only for `author = 'agent'`: the UTC calendar date of `created_at` plus 12 months, same clock time. `2026-01-15T12:00:00Z` pins until `2027-01-15T12:00:00Z`. The pin holds while `pin_until > instant`. Owner change sets store null. This is the testable form of section 11's "12 months". A 365-day constant would expire on `2027-01-14` for that input and would not match the row's words.

Undo states:

| State | Meaning |
|---|---|
| `available` | Before and after versions for every body field still exist, and the note is not purged |
| `undone` | Undo applied this set. It must not apply again |
| `expired` | Thinning removed a version this set needs. Undo does not change the body |
| `tombstone` | The note was purged or its history was removed. Undo reports a skip and does not recreate text |

Dictation and meeting inserts do not write `change_set`. `deleteDictation` and meeting-audio expiry do not write one either.

On `AFTER DELETE` of `note`:

```sql
CREATE TRIGGER note_journal_ad
AFTER DELETE ON note
BEGIN
  UPDATE change_field
  SET before_value = NULL, after_value = NULL
  WHERE object_kind = 'note' AND object_id = old.id;
  UPDATE change_set
  SET undo_state = 'tombstone'
  WHERE id IN (
    SELECT change_set_id FROM change_field
    WHERE object_kind = 'note' AND object_id = old.id
  );
END;
```

That covers Delete now, trash purge, and the raw delete in `WriteSearchTests`. Title tokens in `before_value` do not survive it. Tombstone rows remain, with a template and an id, and without the title or the body.

Backfill, called at the end of the v2 migration and available to tests: for each `note` with no `note_version`, write one version at `note.created_at` from the current title and body, set `current_version_id`, and do not change `note.body`. A second run inserts nothing. New notes created after migration go through `insertNote`, not through a second backfill. The migration transaction owns the first run, so a crash does not leave a half-migrated schema.

Note search adds `AND note.trashed_at IS NULL` to the existing note query only. Dictation and meeting search are unchanged. `noteBody` still returns a trashed note's body until purge, so restore and As of can read it.

### D5. Taint runs

A run is `start`, `end` (exclusive), and `label`, in UTF-16 code units of the Swift `String.utf16` view. Labels are `first-party`, `mixed`, and `third-party`, ranked 0, 1, and 2. Stored JSON is an array of those objects, sorted, non-overlapping, and in range. `first-party` runs are omitted, so an empty array means the whole string is first-party. `A😀B` is offsets 0, 1, 3, 4 because the emoji is a surrogate pair. A run that covers only the emoji is `start = 1`, `end = 3`.

On commit, build the stored list from the diff of the previous body to the new body, then check it:

- Unchanged UTF-16 units keep a label greater than or equal to their previous label. A lower label fails the commit.
- A non-empty caller list names only the spans it contains. Units the diff inserted or replaced take the caller's label when the caller named them. Inserted or replaced units that list does not name default to `first-party` for an owner and `third-party` for an agent.
- An empty caller list is not that default. It claims that every unit is `first-party`. On an unchanged tainted body that claim would lower the existing label, so the agent commit fails and writes nothing.
- An agent commit fails if any unit the diff inserted or replaced would be stored as `first-party`, or if any unchanged unit would be stored with a lower label than before. Unchanged text that is already `first-party` stays `first-party`, and that does not fail the commit. An agent insert that leaves that text in place commits when its new units are `third-party` or `mixed`.
- An owner commit may label a changed span `third-party` or `mixed` (a paste). Unchanged units still cannot drop.

Failure throws `invalidJournal` and does not update `note`, versions, or change sets.

The owner's save from the note editor (`LocalStore.saveNote` with runs, `TaintRuns.editorStored`; chore/editor-save-empty-runs) does not take this diff. The diff pairs characters, not lines: when the owner deleted a pasted list line beside a line they typed that starts the same way ("- " or "- [ ] ", a shared first word), it paired the deleted line's first characters with the owner's, the editor's empty list then looked like lowering an unchanged label, and the save failed (the draft stayed unsaved); with a non-empty list it put the paste's or Halo's label on letters the owner typed. The editor's runs follow each character through typing, cut and paste in its text storage, so the save stores them as sent, then raises every character of a line the save left whole (a line diff over the lines that have characters, a line break aside, so blank lines, all equal, never stand in for a labelled line; lines end at LF, CR, CRLF, U+0085, U+2028 and U+2029, the line ends `NSString` counts) to at least its previous label, and never fails for a label. Trade-off: inside a line the save changed, the editor's map wins, so an editor that lost a label there would lower it; on lines it did not change the floor holds, and Mark as My Writing stays the only way to clear an untouched line. Identical lines are ambiguous to the line diff: lines the save left whole with the labels they had pair first, so of two lines with the same words (Halo's copy beside the owner's) the one the editor sends with the owner's labels is the owner's and the other was deleted, and only the lines left then pair by their words alone, inside one gap between two consecutive pairs of that first pass and never across one; a save that keeps both copies and drops a label still raises one (the safe direction). The word-only pass cannot follow a move past a line with text the save kept, because it never pairs across one (code audit round 6): words the owner types on the other side of such a line, in the save that deletes Halo's line, keep the owner's label, and Undo leaves them. Only such a line separates: blank lines are not compared, because they are all equal, and a line the save edited is no pair of the first pass. A line of Halo's the owner deletes and types again in its place, or with only blank or edited lines between the two places, is therefore still raised, and Undo takes it out, because the save cannot tell it from letters typed over the line where it stands (pinned in `AskLineDeletionSaveTests.deleteAndRetypeInOneSave` in place and `retypedAcrossABlankOrEditedLineOnly`). The cost, pinned in `EditorSaveTaintTests.aMoveWithoutLabelsPastARepeatedLineLosesTheFloor`: a labelled line moved past a repeated line with text (a rule, a code fence) without its labels loses the floor and is stored as the editor sent it. The live editor keeps labels through a cut and paste and the value setter cannot lower them, so only an editor that lost a label reaches that, while pairing across a kept line costs words the owner really typed. The stricter alternative, carrying the diff's labels instead of throwing, keeps the save from failing but still puts labels on the owner's typed letters, so it was not taken. Agent commits, `commitNote` and a `saveNote` without runs keep the diff and its checks above. Two consequences of the raise (audit round 1): a save the raise leaves equal to the note (the owner typed the same letters over a labelled line and changed nothing else) is a successful no-op that returns the current base and writes no change set, never `invalidJournal`, so the editor never holds an unsaved draft it cannot save; and `saveNote` returns the stored runs (`SavedNote`), which `NoteSession` puts back into its saved runs and the editor, so a raised label is in the next save and the floor is not one save deep. The editor's own labels have one more way in: an assistive app that sets the text view's whole value changes only the units that differ (common prefix and suffix), and those are third-party, as an outside paste (add-notes-editor D8), so the value setter cannot make labelled text first-party.

"Mark as my own writing" is a separate owner commit, message key `marked-own`. It sets one caller-supplied span to `first-party` even when the characters are unchanged, and it writes a new version whose manifest reuses the same section hashes (ref counts increase, no new blob if the bytes match). An agent author is rejected and writes nothing. There is no button in this change. The editor in `add-notes-editor` will call this function. The agent tool that must not exist is enforced here by the author check, and again by `add-agent`'s tool floor.

A partial owner edit splits a run because unchanged units on either side keep `third-party` and the replaced units become `first-party`.

### D6. Three-way undo and undo by turn

Undo of one available change set, at a caller-supplied time:

1. Title fields: if `note.title` equals `after_value`, set it to `before_value`. If not, leave it and record that the title field was kept. Do not write the title into the undo result's stored journal row. The result names the field `title`.
2. Body fields: line diff, not a character diff. Split on `\n` and keep the newline at the end of each line that had one. Do not invent a trailing newline. Diff the before body to the after body with Myers on those lines. Each hunk that inserts or replaces lines is reverted by finding that after-sequence contiguously in the current line array, scanning forward, and replacing it with the before-sequence. A sequence that is not found is skipped, and the result names the field `body`. Owner lines that are not part of the after-sequence stay. The merge is byte-identical to the before body when the current body equals the after body.
3. Taint on the merged body: a unit copied from the current body keeps the current version's label. A unit copied from the before body takes the before version's label. Skipped hunks leave the current units, and their labels, alone.
4. Write the merged title and body through the same version path, as a new owner change set with message key `undone`, `turn_id` null, and `pin_until` null. Set the original set's `undo_state` to `undone`.
5. If the state is `expired` or `tombstone`, or the set is already `undone`, write nothing and return that state. Expired means the current body is unchanged. Tombstone means the note is not recreated.

The byte-identical fixture is normative. Where a spec or task writes a backslash followed by n inside a fixture, that pair stands for one newline byte. The letters alpha and a newline, after an agent sets alpha, a newline, beta, and a newline, undo back to alpha and a newline. That agent edit commits: the inserted lines are `third-party` and the unchanged owner line stays `first-party`. The surviving-owner fixture: that agent edit, then the owner sets `alpha\nbeta\ngamma\n`, undo returns `alpha\ngamma\n`. The same-line fixture: the agent replaces one line and the owner changes that same line; undo leaves the owner's line and names `body`. The taint undo fixture is the same kind of insert: the agent adds `third-party` text, the owner appends `first-party` text, and undo leaves the owner text `first-party`.

Undo by `turn_id` loads change sets with that exact `turn_id` and `undo_state = 'available'`, ordered by `seq` descending, and undoes each. A different turn's note is untouched. An unknown turn undoes nothing and returns an empty result. Tests build the sets by calling the commit function. There is no agent process.

Compare-and-swap and the merge both apply inside one set. If the owner changed the title after a set that edited both fields, undo reverts the body and keeps the later title.

Alternative rejected: replace the whole body with the before version. That drops the owner's later typing, which is the case report 14 section 4.1 exists to prevent. Alternative rejected: a character diff. The normative fixtures are line edits, and a line Myers diff is deterministic without a new dependency. A same-line conflict is a skip, which matches the compare-and-swap wording ("Kept your later edit") without storing the title.

### D7. Trash, Delete now, retention, and purge precedence

Trash sets `note.trashed_at` and writes `trashed-note`. It does not delete versions. Search hides the row. `restoreNote` clears `trashed_at` and writes `restored-note`. Both are owner change sets.

`runRetention(at:)` keeps the dictation and meeting-audio deletes from add-local-store D9. It also deletes each note with `trashed_at` not null and `trashed_at <= instant - 30 * 86400`, using the purge path below. It does not trash a note, a dictation, or a meeting. A note created at `2026-01-01T00:00:00Z` and never trashed is still readable at `2026-01-31T00:00:00Z`. A note trashed at `2026-01-01T00:00:00Z` is purged at `2026-01-31T00:00:00Z` and readable at `2026-01-30T23:59:59Z`. Those instants match the dictation boundary already in `RetentionTests`.

Delete now purges immediately. It does not set `trashed_at` and then wait. Restore after Delete now does not recreate the body.

Purge, inside one transaction:

1. Ignore `pin_until`. An agent version inside its 12 month window is deleted with the rest.
2. Call every registered derived-data handler with event `purge` (D9). The journal handler deletes `note_version` rows for the note (cascade drops sections, blobs, and `section_seen`).
3. Delete the `note` row. The v1 FTS delete trigger removes the `note_fts` row. `note_journal_ad` nulls field values and tombstones the change sets.
4. After the transaction commits, `wal_checkpoint(TRUNCATE)`. Both frame counts must be 0 or the function throws `checkpointIncomplete` and leaves the file on disk, same as audio shred. The page-walk test runs only after that zero result.

The standing test inserts a body whose only text is `halopurge` plus 16 hex digits, purges it, checkpoints, lists `sqlite_master` tables whose names do not start with `sqlite_`, reads every text column of those tables, and walks decrypted pages through `sqlite_dbpage` the way `SecureDeleteTests` does, including freelist pages. The token is absent. Tombstone rows may remain. They must not contain the token.

Remove from history is event `removeHistory`. It deletes every `note_version` of that note except `current_version_id`, tombstones change sets whose body fields pointed at a deleted version, and does not delete the note row or the current FTS entry. The current body stays. A following truncate checkpoint makes a token that existed only in the old body absent from decrypted pages. Undo of a tombstoned set does not change the current body.

Meeting audio is not part of note purge. This change does not delete meetings. The crypto-shred exception for a meeting Delete now stays in `add-meeting-capture`.

Open already calls `runRetention(at: Date())`. That now also purges Trash that is due. It does not by itself apply the history horizon; D8's `thinHistory` does, and open calls that too. Both run on the store actor, off the main thread, as open already does. There is no capture scheduler in this change. A later change that adds background work must not call `thinHistory` during capture (report 14 section 9, priority P6). This change does not add that scheduler and does not run `make g0`.

### D8. Thinning and the storage cap

`thinHistory(at:capBytes:)` applies the horizon, then the cap, then returns the storage report. `capBytes == nil` means `2_147_483_648` (2 GiB, `2 << 30`). Tests pass a small cap. `storageReport()` uses the same nil default.

A version is protected from horizon deletion when any of these hold:

- It is `note.current_version_id`.
- Its `created_at` is strictly greater than `instant - 86400`.
- It is not yet 30 days old (`created_at > instant - 30 * 86400`) and it is the last version of its note in that UTC hour. The last is the greatest `(created_at, id)` in the bucket `yyyy-MM-dd'T'HH`.
- It is 30 days old or older and it is the last version of its note on that UTC day (`yyyy-MM-dd`).
- It is pinned: some `change_set` with `undo_state != 'tombstone'` and `pin_until > instant` references it as `before_version_id` or `after_version_id`.

Everything else is deleted. Deletion uses the version-delete path, so refs fall. Each change set that was `available` and that lost a referenced version becomes `expired` in the same transaction.

Normative horizon fixtures:

| Versions | Instant | Remains |
|---|---|---|
| Two owner versions, both with `created_at > instant - 86400` | that instant | both |
| Owner versions at `2026-03-01T10:00:00Z`, `10:20:00Z`, and `10:40:00Z` | `2026-03-02T10:40:01Z` | only `10:40:00Z` |
| Unpinned owner versions at `2026-01-15T10:00:00Z` and `2026-01-15T18:00:00Z`, the later one current | `2026-02-15T00:00:00Z` | `18:00:00Z` |
| Agent version at `2026-01-15T12:00:00Z` and current owner version at `2026-01-15T18:00:00Z` | `2026-02-24T00:00:00Z` | both, and the agent undo still restores text |
| That same pair | `2027-01-15T12:00:00Z` | only `18:00:00Z`, and the agent undo is expired |

`2026-02-24` is 40 days after 15 January, inside the hourly-to-daily handoff and inside the pin. `2027-01-15T12:00:00Z` is `pin_until` for a change created at `2026-01-15T12:00:00Z`. The pin holds while `pin_until` is greater than the instant, so the pin does not hold at that instant. The February instant is not itself a pin boundary.

After the horizon pass, while `SUM(stored_bytes)` of `section_blob` is greater than the cap, delete the oldest unpinned non-current version (smallest `created_at`, then `id`) and expire its change set. Repeat. Never delete a pinned version in this loop. Never delete the current version. If the sum is still over the cap, stop. The report's `overCap` is true. That is the visible overage. Pinned data is not dropped to hide it.

The report fields are `referencedBlobBytes`, `capBytes`, `overCap`, `pinnedBlobBytes`, and `unpinnedBlobBytes`. Pinned bytes are the stored bytes of blobs referenced by at least one pinned version. A blob referenced by both kinds counts as pinned. Unpinned bytes are the rest.

Thinning must leave `ref_count > 0` on every blob, every section hash present in a blob, and no blob hash absent from `note_version_section`. The byte count must fall by the `stored_bytes` of each blob whose last reference was removed.

`runRetention` does not call `thinHistory`, so the existing retention tests do not depend on version windows. `open` calls `thinHistory(at: Date(), capBytes: nil)` after retention.

Alternative rejected: dropping the current version to satisfy the cap. The note would have no text. The report shows the overage instead. Alternative rejected: counting uncompressed bytes. The section 11 row is a storage bound.

### D9. Derived-data registry

The protocol lives in `HaloData`, not in `HaloCore`. Services must not see it, and it takes a GRDB `Database`.

```swift
public enum DerivedDataEvent: Sendable {
    case purge
    case removeHistory
}

public protocol DerivedDataHandler: Sendable {
    var kind: String { get }
    func apply(event: DerivedDataEvent, noteID: String, db: Database) throws
}
```

`LocalStore.registerDerivedData` appends a handler. The journal handler is registered when the store opens. Its `purge` deletes every version of the note. Its `removeHistory` deletes every version except the current one. Both run inside the caller's transaction. Handlers must not open another database connection.

The walker calls handlers in registration order. If one throws, the transaction rolls back and the note body is unchanged. A test registers a second handler that records the note id and the event, and a handler that throws. Later changes register chunks, vectors, edges, and the other copies named in report 14 section 10 item 4. They do that by calling `registerDerivedData` from the app process. This change does not create those tables. Forget and Redact are not events yet. Adding an event is a later migration of this enum, in the change that implements that operation (`add-meeting-notes` for transcript Redact).

The `sqlite_master` scan is the backstop for tables this change already has. A handler that forgets a column still fails that scan. A table a later change adds will fail the scan until that change registers a handler and extends the test. That is the intended pressure.

### D10. As of, recovery, and logs

`noteText(id:asOf:)` reads the latest `note_version` with `note_id` and `created_at <= instant`, ordered by `created_at` then `id`, and concatenates its sections. It does not read `note.body`, so a later edit cannot leak into an earlier instant. No version at or before the instant returns nil. A missing or purged note returns nil. A trashed note still has versions, so As of returns them until purge.

The current materialized body must equal the current version's concatenation after every successful commit. Tests check both.

Recovery: `JournalRecoveryTests` writes two versions, removes the keys from `MemoryKeyStore`, unlocks with the secret, and reads the current body and an as-of of the earlier version. A wrong secret still throws `wrongRecoverySecret`, writes no key, and leaves the file bytes unchanged. This is the same unlock as `RecoveryTests`. It does not show a recovery screen, and no SwiftUI or AppKit file in this change may contain that screen. Do not log the secret.

Logs stay on `HaloLog.store` at `.notice` with `privacy: .public`. A thinning line may include counts (`dropped`, `pinned`, `overCap`) and no note id, title, body, or token. Failures log `reason=invalidJournal` or another existing case name. The open line is unchanged.

`Packages/HaloData/Sources` still must not call `usePassphrase`, must not log the key, and must not call `containerURL(forSecurityApplicationGroupIdentifier:)`. Guard 9 and the existing source greps stay in force.

### D11. What `open` and the existing tests must still do

`open` order gains two steps after the current retention pass: backfill is not called again (it ran in the migration), then `thinHistory`. A brand-new database has nothing to thin.

`WriteSearchTests` must pass without editing its assertions. The raw note delete must leave `note_fts` empty for that token, and the new cascade must also leave `section_blob` without that token. Add that assertion in the new suite rather than rewriting the old test's shape.

`RetentionTests` must pass. Dictation expiry, meeting text kept after audio expiry, and an untrashed note kept are unchanged. The new trash boundary is a new test, not a change to those instants.

`OpenTests`, `SecureDeleteTests`, `AudioFrameTests`, `CryptoShredTests`, `KeyStoreTests`, `StoreLocationTests`, and `IsolationTests` must pass without new network, keychain, or permission use.

The test host still must not open the real store. This change does not add a launch argument and does not add an `open` of `Halo.app`.

## Risks / Trade-offs

| # | Risk | Mitigation |
|---|---|---|
| K1 | The section-delete trigger decrements a shared hash to zero while another row still uses it, or the check constraint aborts a cascade | D3 deletes the blob only when no section row remains, and updates `ref_count` only when it is greater than 1. `SectionManifestTests` shares a hash across two notes and across two ordinals |
| K2 | `WriteSearchTests` raw-deletes a note and a new foreign key makes that delete fail, or it leaves the body in `section_blob` | D1 cascades from `note` to versions. D3's trigger and D4's tombstone trigger run on that path. The new suite asserts the token is gone from `section_blob` |
| K3 | A title stored on `change_field` survives Delete now | D4 nulls `before_value` and `after_value` on note delete. The purge scan reads every text column |
| K4 | Three-way merge drops an owner edit on the same line, or fails the byte-identical case by adding a newline | D6 specifies the newline rule and three fixtures. A missed after-sequence is a skip, not a best-effort splice |
| K5 | An agent commit clears taint by sending an empty run list | D5 rejects the commit and writes nothing. Owner paste can still be labeled third-party. Only the owner operation clears an unchanged span |
| K6 | Horizon math uses local time or an inclusive 24 hour boundary and the fixtures flap | D8 uses `StoreTime` UTC instants and strict `>` for the 24 hour and 30 day windows. The fixtures are absolute timestamps |
| K7 | The 2 GiB cap cannot be filled in a unit test, so the cap path never runs | D8 accepts an explicit cap. One test asserts the nil cap is 2147483648. The small-cap tests cover both the unpinned drop and the pinned overage |
| K8 | Thinning on `open` stalls launch on a large history | The work is SQL on the store actor, not a model load. Report 14 puts thinning at P6 during capture. This change has no capture. The task that adds capture must not call `thinHistory` on the hot path |
| K9 | A later table copies note text and the purge scan does not know about it | The scan lists `sqlite_master` rather than a hard-coded table list. The new table fails the test until that change registers a handler and clears the column |
| K10 | Tombstone rows keep the note id | Ids are not the title or the body. The purge token is the body text. Message templates have no title. This matches report 14 section 4.1 |
| K11 | LZFSE output size makes a hard-coded cap test wrong | Tests read `stored_bytes` and choose the cap from that measurement |

## Migration Plan

Databases already opened by `add-local-store` are at `v1`. The next open applies `v2` and backfills one version per existing note. `note.body` is not rewritten. Rollback of a development database is to delete that `HaloData.noindex` directory. Do not delete a directory under the real Application Support path as part of a test. Tests use a temporary root.

No model-store move, no app-group move, and no keychain change.

## Open Questions

None. Transcript Redact, the editor button, and git export are assigned to later changes in the proposal. They are not undecided mechanics of this change.

## Dependency pins

No new Swift package. Checked against the tree this change starts from:

| Item | Pin |
|---|---|
| SQLCipher, GRDB, v1 SQL | Unchanged from add-local-store. v1 SHA-256 `f06dcfa3ff974a43a170288d74ac5f830a48e25d14e04e37ad8cf3565da554f7` |
| Compression | System LZFSE. Not a package |
| v2 SQL | SHA-256 `9457a8e945f6aecdc1bbce63439b3e8f74905b96d312eeb06ab6b43b87ddfe90`, asserted in `MigrationTests` |

## Review notes

Implementation has not started. This document is the contract for that work.
