# Spec Delta: note-history

## Purpose

Stores note text as shared content-addressed sections, thins older versions, carries taint through Undo, and reads a note as of a past instant within a fixed storage cap.

## ADDED Requirements

### Requirement: Sections are content-addressed and shared
A note body MUST be stored as an ordered manifest of content-addressed sections. Concatenating those sections MUST equal the body. Identical section bytes MUST share one stored blob, whether they appear in two notes or twice in one history.

#### Scenario: Round trip
- **WHEN** a body that contains a heading line and more than 8192 UTF-8 bytes after that heading is saved and read back
- **THEN** the text matches and the long part was stored as more than one section

#### Scenario: Repeated byte under the hard cut stays one section
- **WHEN** the body is the heading line `# a`, a newline, and 4097 bytes of value 0x01, and that body is saved and read back
- **THEN** the text matches and the body was stored as one section

#### Scenario: Dedup
- **WHEN** two notes are saved with the same body
- **THEN** each body reads back correctly and the section-blob byte count equals one copy of that body

### Requirement: Reference counts drop with the last user
A section blob MUST remain while at least one version references it, and MUST be deleted when the last reference is removed. The store MUST NOT keep a blob whose reference count is zero.

#### Scenario: Shared blob survives one purge
- **WHEN** two notes share a body and one note is purged
- **THEN** the other note's body still reads back and the shared blob remains

#### Scenario: Last reference deletes the blob
- **WHEN** the only note that used a section is purged
- **THEN** that section blob is gone

### Requirement: section_seen records the first write
The first time a section's bytes appear in a note, the store MUST record that time for that note and those bytes. Writing the same bytes in that note again MUST NOT change the time. The same bytes in another note MUST get that note's own time. Once no remaining version of the note contains those bytes, that first-written row MUST be deleted.

#### Scenario: Time stays put
- **WHEN** a section is saved, the note is edited so the section disappears, and the same section bytes are saved again
- **THEN** the recorded first-written time is the earlier time

#### Scenario: Another note is independent
- **WHEN** a second note gains the same section bytes at a later time
- **THEN** the second note's first-written time is the later time

#### Scenario: Removed bytes drop the row
- **WHEN** history removal or thinning drops the last version that contained a section
- **THEN** that note no longer has a first-written row for those bytes

### Requirement: Existing notes gain a baseline version
Migration MUST give each existing note that has no version exactly one version at the note's created time, without changing the stored body. Running that backfill again MUST NOT add a second version.

#### Scenario: Raw note row is backfilled
- **WHEN** a note row exists with a body and no version, and backfill runs
- **THEN** one version reads back as that body and the stored body bytes are unchanged

#### Scenario: Second backfill is a no-op
- **WHEN** backfill runs again for that note
- **THEN** the note still has one version

### Requirement: Taint runs stay on the version
Each note version MUST store a taint run list as UTF-16 code-unit offsets. An empty list MUST mean the whole body is first-party. A run MUST NOT extend outside the body. An invalid run list MUST fail the commit and MUST leave the previous body in place.

#### Scenario: Emoji uses two code units
- **WHEN** a version stores the body `A😀B` and a run covers only the emoji
- **THEN** that run starts at UTF-16 offset 1 and ends at offset 3

#### Scenario: Invalid run writes nothing
- **WHEN** a commit supplies a run whose end is past the body
- **THEN** the commit fails and the current body is unchanged

### Requirement: Commits cannot launder unchanged taint
An agent commit MUST fail, and MUST write nothing, if it labels an inserted or replaced character first-party or if it lowers the label of a character the diff did not change. An unchanged first-party character MUST NOT fail that commit. An owner commit MUST keep the previous label on unchanged characters. Characters the owner changed MUST default to first-party unless the owner supplies a higher label. A partly edited tainted run MUST split, and the untouched part MUST stay tainted.

#### Scenario: Agent empty list is rejected
- **WHEN** the current body is tainted and an agent commit submits the same body with an empty run list
- **THEN** the commit fails and the stored body and runs are unchanged

#### Scenario: Owner edit splits the run
- **WHEN** the owner replaces the middle of a third-party run and leaves both sides in place
- **THEN** the two sides are still third-party and the replacement characters are first-party

#### Scenario: Owner paste stays third-party
- **WHEN** the owner commits an insertion and labels that insertion third-party
- **THEN** the inserted characters are third-party and the previous characters keep their labels

### Requirement: Editor saves keep the editor's labels
An owner's save from the note editor MUST store the labels the editor sends for the text it shows. It MUST raise every character of a line the save left whole (lines compared whole, a line break aside) to at least that character's previous label. It MUST NOT fail because of a label. In place of the owner rules of "Commits cannot launder unchanged taint", inside a line the save changed the editor's labels MUST stand. Agent commits and every other owner commit MUST follow those rules.

#### Scenario: Editor save beside a deleted pasted line
- **WHEN** the owner deletes a pasted third-party list line beside a list line they typed that starts with the same characters, and the editor sends no labels
- **THEN** the save succeeds and the owner's line is first-party

#### Scenario: Editor save cannot clear a line it left whole
- **WHEN** an editor save sends no label for a tainted line it did not change
- **THEN** the save succeeds and that line keeps its label

#### Scenario: Blank lines do not stand in for a whole line
- **WHEN** an editor save that sends no label for a tainted line it did not change also adds, removes or moves blank lines around it
- **THEN** that line keeps its label

#### Scenario: Letters the owner retypes are the owner's
- **WHEN** the owner types different letters over part of a line Halo wrote and the editor sends Halo's label only on the letters it kept
- **THEN** the typed letters are first-party and the kept letters keep Halo's label

### Requirement: The raise pairs lines in order
The raise MUST pair lines in order. A line with text that the save left whole with the labels it had is a kept line and MUST pair first, and a line left over MUST NOT pair by its words alone across a kept line, so a labelled line the save moved past a kept line without its labels keeps the labels the editor sent. A blank line and a line the save edited are not kept lines and do not separate.

#### Scenario: A labelled line typed again elsewhere in one save
- **WHEN** in one editor save the owner deletes a labelled line and types its words on another line, with a line with text that the save kept between the two places
- **THEN** the save succeeds and the typed line is first-party

#### Scenario: A labelled line typed again where it stood
- **WHEN** in one editor save the owner deletes a labelled line and types its words in its place, between the same two kept lines
- **THEN** the save succeeds and the typed line keeps the label, as it cannot be told from letters typed over the line

#### Scenario: Only a blank or an edited line between the two places
- **WHEN** in one editor save the owner deletes a labelled line and types its words on another line, and every line between the two places is blank or was edited in that save
- **THEN** the save succeeds and the typed line keeps the label, as it does in its place

#### Scenario: A labelled line moved past a repeated line without its labels
- **WHEN** an editor save moves a labelled line past a repeated line with text and sends no label for the moved line
- **THEN** the save succeeds and the moved line is stored with the labels the editor sent

### Requirement: Editor saves return the labels they keep
An owner's editor save that the raise leaves equal to the note MUST succeed, write nothing and return the note's current version. Every editor save MUST return the labels it stored, and the editor MUST show them, so a label the raise kept is in the editor's next save.

#### Scenario: The same letters typed over a pasted line
- **WHEN** the owner selects a pasted line, types the same letters over it, and the editor saves with no other change
- **THEN** the save succeeds and writes nothing, and the editor shows the line as pasted again

#### Scenario: A kept label stays through the next edit
- **WHEN** an editor save sends no label for a pasted line it left whole, and the owner then types inside that line
- **THEN** the next save keeps the pasted label on the letters the owner did not type

### Requirement: Undo carries taint onto the merged text
Undo MUST assign taint on the merged body from the text that remains. Characters that stay from the current body MUST keep the current version's labels. Characters restored from the earlier version MUST take that earlier version's labels.

#### Scenario: Owner sentence stays first-party
- **WHEN** an agent inserts third-party text, the owner appends first-party text, and the agent change is undone
- **THEN** the agent text is gone and the owner text that remains is first-party

#### Scenario: Restored text keeps its old label
- **WHEN** Undo restores a span that was first-party before an agent replaced it with third-party text
- **THEN** the restored span is first-party

### Requirement: Only the owner can mark text as their own
An owner MUST be able to clear taint on a named UTF-16 span, including characters the owner did not just change. The surrounding tainted characters MUST stay tainted. An agent caller MUST be rejected, and that rejection MUST write nothing.

#### Scenario: Owner clears a span
- **WHEN** the owner marks a middle span of a tainted body as their own writing
- **THEN** that span is first-party and the characters outside the span stay tainted

#### Scenario: Agent cannot clear
- **WHEN** an agent caller requests the same clear
- **THEN** the call fails and the stored run list is unchanged

### Requirement: Thinning keeps a fixed horizon
The horizon pass MUST keep every version newer than 24 hours, the last version of each UTC hour through 30 days, the last version of each UTC day after that, and the current version. It MUST delete every other unpinned version, and it MUST expire undo for a change set that loses a version it needs. A version this horizon keeps MUST still be eligible for the storage-cap requirement when it is unpinned and is not the current version. Cutoffs MUST use 86400 seconds and 30 times 86400 seconds.

#### Scenario: A young pair is kept
- **WHEN** two owner versions are less than 24 hours old and thinning runs
- **THEN** both versions remain

#### Scenario: One hour keeps its last version
- **WHEN** owner versions exist at `2026-03-01T10:00:00Z`, `2026-03-01T10:20:00Z`, and `2026-03-01T10:40:00Z`, and thinning runs at `2026-03-02T10:40:01Z`
- **THEN** only the `2026-03-01T10:40:00Z` version remains among those three

#### Scenario: One day keeps its last version
- **WHEN** unpinned owner versions exist at `2026-01-15T10:00:00Z` and `2026-01-15T18:00:00Z`, the later one is current, and thinning runs at `2026-02-15T00:00:00Z`
- **THEN** the `10:00:00Z` version is gone and the `18:00:00Z` version remains

### Requirement: Agent pins last 12 months
An agent change set MUST pin the versions it references until 12 calendar months after its time, at the same UTC clock time, or until that note is purged, whichever comes first. The pin holds while `pin_until` is greater than the thinning instant. Thinning MUST NOT delete those versions while the pin holds. When `pin_until` is not greater than the instant, the ordinary horizon MUST apply. A pin MUST NOT keep a purged note.

#### Scenario: A non-final agent version survives the day horizon
- **WHEN** an agent version at `2026-01-15T12:00:00Z` shares its UTC day with a later current owner version, and thinning runs at `2026-02-24T00:00:00Z`
- **THEN** the agent version remains and Undo of that agent change can restore its text

#### Scenario: The pin ends at 12 months
- **WHEN** that same pair is thinned at `2027-01-15T12:00:00Z`
- **THEN** the agent version is gone and Undo of that agent change is expired

### Requirement: The storage cap drops unpinned versions first
The storage report MUST count the stored bytes of referenced section blobs. The production cap MUST be 2147483648 bytes. The same rule MUST apply when thinning is given a smaller cap. While the count is over the cap, unpinned non-current versions MUST be deleted, oldest first, before any pinned version or the current version is deleted. If the count is still over the cap, the remaining versions MUST stay and the report MUST say the store is over cap.

#### Scenario: Production cap
- **WHEN** a storage report is read with no override
- **THEN** the cap is 2147483648 bytes

#### Scenario: Unpinned version yields
- **WHEN** the cap in effect is smaller than the unpinned blobs plus the pinned blobs, and it is at least the pinned blobs
- **THEN** the unpinned non-current versions are gone and the pinned version remains

#### Scenario: Pinned overage is visible
- **WHEN** the pinned blobs alone exceed the cap in effect
- **THEN** the pinned version remains and the report says the store is over cap

### Requirement: Thinning frees unreferenced bytes
Thinning MUST reduce the referenced byte count by the stored size of each blob whose last reference it removed. After thinning, every remaining blob MUST have a reference count greater than zero and MUST be named by a remaining manifest.

#### Scenario: Dropped blob bytes are released
- **WHEN** thinning deletes a version whose sections no other version uses
- **THEN** the referenced byte count falls by those blobs' stored sizes and no zero-reference blob remains

### Requirement: As of reads note text
An as-of read MUST return the body of the latest version at or before that instant. It MUST NOT return a later version's text. An instant before the note existed, or a note that has been purged, MUST return no text. A note that is in Trash and not yet purged MUST still return its text.

#### Scenario: Between two versions
- **WHEN** a note is edited and read as of a time after the first version and before the second
- **THEN** the result is the earlier body and not the current body

#### Scenario: Before the note existed
- **WHEN** the instant is before the note's first version
- **THEN** the read returns no text

#### Scenario: Trash still reads
- **WHEN** the note is in Trash and has not been purged
- **THEN** an as-of read at the latest version's time returns the current body

#### Scenario: Purge reads nothing
- **WHEN** the note has been purged
- **THEN** an as-of read returns no text

### Requirement: Recovery unlocks note versions
After the key copies are removed, unlocking with the recovery secret that sealed the store MUST open the same database. The current note body and an as-of read of an earlier version MUST match the text written before the keys were removed. A wrong secret MUST NOT replace the keys or the note text.

#### Scenario: Unlock reads both versions
- **WHEN** a note has two versions, the key copies are removed, and the correct recovery secret unlocks the store
- **THEN** the current body and an as-of read of the earlier version match those two texts

#### Scenario: Wrong secret leaves the file
- **WHEN** a wrong recovery secret is supplied
- **THEN** the unlock fails and the database file bytes are unchanged
