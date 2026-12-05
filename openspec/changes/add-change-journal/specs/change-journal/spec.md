# Spec Delta: change-journal

## Purpose

Records every journaled note edit as a change set, undoes those edits, and purges note text so a deleted copy does not remain in the journal.

## ADDED Requirements

### Requirement: Schema v2 is append-only
The store MUST register migration `v2` after migration `v1`. The v1 migration file MUST remain byte-for-byte unchanged, and its SHA-256 MUST remain `f06dcfa3ff974a43a170288d74ac5f830a48e25d14e04e37ad8cf3565da554f7`.

#### Scenario: Open twice
- **WHEN** a new store is opened and then opened again
- **THEN** the migration identifiers are `v1` then `v2`, and the second open does not duplicate a dictation row

#### Scenario: v1 file is frozen
- **WHEN** the v1 migration file is hashed
- **THEN** the SHA-256 is `f06dcfa3ff974a43a170288d74ac5f830a48e25d14e04e37ad8cf3565da554f7`

### Requirement: Notes are journaled and other rows are not
A note create MUST write one change set and one note version whose text equals the inserted body. Inserting a dictation or a meeting MUST NOT write a change set.

#### Scenario: Note insert has a version
- **WHEN** a note is inserted with a body
- **THEN** the current body equals that text and an as-of read at the insert time returns the same text

#### Scenario: Dictation has no change set
- **WHEN** a dictation is inserted
- **THEN** the change-set table has no row for that insert

### Requirement: Message templates omit titles
A change set MUST store a message template key and object references. It MUST NOT store the note title in that message. Rendering MUST use the live title when the note still exists, and MUST NOT use a title from before a purge.

#### Scenario: Rename does not rewrite the template
- **WHEN** a note is edited and its title is then changed to a different value
- **THEN** the stored template key is unchanged and neither title appears in the stored message

#### Scenario: Live title is used
- **WHEN** the message for that edit is rendered while the note exists
- **THEN** the rendered text contains the current title

#### Scenario: Purged title is absent
- **WHEN** that note is purged and the same message is rendered
- **THEN** the rendered text does not contain the old title

### Requirement: Field changes point at versions
A body edit MUST record the before and after note-version ids and MUST NOT store the body text on the change row. A title-only edit MUST record the before and after title values and MUST NOT add section-blob bytes.

#### Scenario: Body token stays off the change row
- **WHEN** a note body is changed to include a new unique token
- **THEN** the change row references the before and after versions and that token is absent from the change row

#### Scenario: Title-only edit adds no blob
- **WHEN** only the title of a note is changed
- **THEN** the stored byte count of section blobs is unchanged

### Requirement: Undo restores text and keeps a later owner edit
Undo of a body change MUST revert that change against the current text. If the body was not edited again, the result MUST be byte-identical to the body from before the change, including the final newline. An owner edit that does not overlap the reverted lines MUST remain.

#### Scenario: Byte-identical undo
- **WHEN** the body is `alpha\n`, an agent change sets it to `alpha\nbeta\n`, and that change is undone before any other edit
- **THEN** the body is `alpha\n`

#### Scenario: Owner line survives
- **WHEN** an agent change sets `alpha\n` to `alpha\nbeta\n`, the owner then sets the body to `alpha\nbeta\ngamma\n`, and the agent change is undone
- **THEN** the body is `alpha\ngamma\n`

#### Scenario: Same line is kept
- **WHEN** an agent replaces a line and the owner then changes that same line before undo
- **THEN** the owner's line remains and the undo result names the body field as kept

### Requirement: Title undo is compare-and-swap
Undo MUST restore a title only when the current title still equals the value that change wrote. If the title changed again, Undo MUST leave the later title in place and MUST name the title field as kept. The journal MUST NOT store a new copy of the title in order to report that.

#### Scenario: Title restored
- **WHEN** a title change is undone while the title is still the value that change wrote
- **THEN** the title is the previous value

#### Scenario: Later title kept
- **WHEN** the title is changed again after that change and the earlier change is undone
- **THEN** the later title remains

#### Scenario: Mixed change set
- **WHEN** one change set updates the title and the body, the owner then changes only the title, and that change set is undone
- **THEN** the body reverts and the later title remains

### Requirement: Undo by turn id
Undo of a turn id MUST apply every available change set with that turn id, newest first, and MUST NOT apply a change set with a different turn id.

#### Scenario: Turn restores the earlier body
- **WHEN** one turn sets a body from `alpha\n` to `alpha\none\n` and then to `alpha\none\ntwo\n`, and that turn is undone
- **THEN** the body is `alpha\n`

#### Scenario: Other turn remains
- **WHEN** a second turn has edited a different note and the first turn is undone
- **THEN** the other note's body is unchanged

### Requirement: Undo state expires or becomes a tombstone
If thinning has removed the versions a change set needs, its undo state MUST be expired, and Undo MUST leave the current body unchanged. If the note was purged, the change set MUST be a tombstone, Undo MUST report that the change was skipped, and Undo MUST NOT recreate the note.

#### Scenario: Expired undo changes nothing
- **WHEN** thinning has dropped the versions an owner change set needs and Undo runs
- **THEN** the current body is unchanged and the result says the undo expired

#### Scenario: Purged undo is skipped
- **WHEN** the note has been purged and Undo of its change set runs
- **THEN** no note with that text exists and the result says the change was skipped

### Requirement: Trash lasts 30 days
Moving a note to Trash MUST keep its body readable and MUST hide it from note search until it is restored or purged. Retention at the trash time plus 30 days MUST purge it. Retention one second earlier MUST keep it. Restoring before purge MUST return it to note search.

#### Scenario: Hidden while trashed
- **WHEN** a note whose body contains a unique token is moved to Trash
- **THEN** note search does not return that note and the body can still be read

#### Scenario: Purge on the 30 day mark
- **WHEN** the note was trashed at `2026-01-01T00:00:00Z` and retention runs at `2026-01-31T00:00:00Z`
- **THEN** the note cannot be read and the token is not in the current body

#### Scenario: Still recoverable one second earlier
- **WHEN** retention runs at `2026-01-30T23:59:59Z` for that same note
- **THEN** the body can still be read

#### Scenario: Restore returns to search
- **WHEN** a trashed note is restored before that purge
- **THEN** note search returns it again

### Requirement: Delete now purges immediately
Delete now MUST remove the note and its text without waiting 30 days, and MUST NOT leave the note recoverable from Trash.

#### Scenario: No trash wait
- **WHEN** Delete now is applied to a note that is not in Trash
- **THEN** the body cannot be read and restoring it does not bring the text back

### Requirement: Retention expiry skips Trash
Dictation expiry and meeting-audio expiry MUST delete those records directly and MUST NOT create a trashed note. A note that was not trashed MUST NOT be deleted by the 30 day dictation clock. Meeting text MUST still be kept when its audio expires.

#### Scenario: Dictation expiry creates no trash
- **WHEN** retention runs at a dictation's expiry time
- **THEN** the dictation is gone and the change-set table has no trash row for it

#### Scenario: An untrashed note stays
- **WHEN** a note was created at `2026-01-01T00:00:00Z`, it was not trashed, and retention runs at `2026-01-31T00:00:00Z`
- **THEN** the note body can still be read

### Requirement: Purge overrides undo pins
A purge of a note MUST delete versions that an agent pin still protects. Undo of those change sets MUST report a skip. The purged text MUST NOT remain in a section blob.

#### Scenario: Pinned text is still purged
- **WHEN** an agent change is inside its pin window and Delete now runs on that note
- **THEN** Undo reports a skip and the agent body token is absent from section blobs

### Requirement: Remove from history keeps the current text
Remove from history MUST delete every non-current version of the note and the section blobs used only by those versions. The current body MUST stay readable. Undo MUST NOT restore a removed version's text.

#### Scenario: Older token is gone
- **WHEN** a note's older body contains a token that the current body does not, and history is removed
- **THEN** the current body is readable and that older token is absent from every remaining version

#### Scenario: Undo cannot bring it back
- **WHEN** Undo runs for a change set whose versions were removed that way
- **THEN** the current body is unchanged and the result says the change was skipped

### Requirement: Derived data is walked
Purge, Delete now, and Remove from history MUST invoke every derived-data handler registered for notes, including a handler registered by a later caller. This change MUST register the journal's own handler. A handler failure MUST abort the write and leave the note text in place.

#### Scenario: Extra handler runs
- **WHEN** a handler is registered and the note is purged
- **THEN** that handler was called with the note id and the note's unique token is absent from the journal tables

#### Scenario: Handler failure rolls back
- **WHEN** a registered handler fails during Delete now
- **THEN** the note body can still be read

### Requirement: Purge leaves no readable copy
After a note purge is committed and a truncate checkpoint reports both WAL frame counts as zero, a unique token from that note MUST be absent from every application table listed in `sqlite_master` and from every decrypted database page, including freelist pages.

#### Scenario: Tables and pages are clear
- **WHEN** a note whose body is a unique token is purged and the checkpoint reports both frame counts as zero
- **THEN** the token is absent from every application table and from every decrypted page

### Requirement: The key stays in the app
Journal code MUST live in the store package that only `Halo.app` links. It MUST NOT add the database key to an XPC contract and MUST NOT log the key, a note body, or a note title.

#### Scenario: Services still do not import the store
- **WHEN** lint guard 9 runs on this tree
- **THEN** it reports `ok storeConfinement`

#### Scenario: A journal failure does not echo text
- **WHEN** an undo or a commit fails
- **THEN** the error identifies a case name and does not contain the note body
