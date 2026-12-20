# Design: add-trash-everywhere

## Context

Owner rule TRASH FIRST (lead notes, 2026-12-07): every user-initiated delete of anything the owner made or recorded moves it to Trash for 30 days, with an Undo notice right after (⌘Z works too); audio stays in Trash with its item, still encrypted, and is crypto-shredded at purge, so Put Back restores audio too; immediate erase stays available but is never the default (Delete Immediately ⌥⌘⌫ with a confirmation naming what is lost, Empty Trash, Delete now); automatic retention expiry is not a user delete and skips Trash; Settings › Privacy › Delete All Dictations moves them to Trash unless the confirmation's Erase immediately is chosen; the Trash section shows whenever it holds anything; each row says the kind, when it was deleted and the days left; Put Back returns the item to its folder and project.

Sources: synthesis section 8 item 4 ("Delete moves a user-authored item to Trash for 30 days ... retention expiry (which skips Trash)"), D15 and D27 (one change journal for every user-editable object, Trash for 30 days, purge overrides every pin), section 5.5 (Move to Trash ⌘⌫); the brief `halo-notes/briefs/add-trash-everywhere.txt`; the library's Trash (`add-change-journal` D-Trash, `add-library-views` D13); dictation history's delete and retention (`add-dictation-history` D5, D6, D9).

What exists on `develop` (23fbcae8):

- Notes: `note.trashed_at` (v2), `ChangeJournal.trash` and `restore` (one owner set each, `trashed-note` and `restored-note`), the `note_journal_ad` trigger that tombstones a purged note's sets, `trashRows()`, `deleteTrashedNoteNow`, `emptyTrash()` and the 30-day purge in `retainNow`. The Trash view (`TrashView`, `TrashToolbar`, `TrashRowState`) is built and hidden, because `LibrarySectionRegistry.shipping` is Home and Dictations.
- Dictations: `LocalStore.deleteDictation(id:)` crypto-shreds at once (`deleteDictationNow`: rows and wrapped keys in one transaction, a full WAL truncate, then the files); `deleteAllDictations()` does the same for every settled dictation; `DictationsModel.delete` and `deleteAll` call them after a confirmation (`DictationsCopy.deleteTitle`, Privacy's `deleteAllConfirm`). Retention (`applyDictationRetention`, `retainNow`) deletes expired dictations and expired audio.

## Decisions

### D1. One column and one trigger (migration `v12-trash`)

`ALTER TABLE dictation ADD COLUMN trashed_at TEXT`, an index on it, and `dictation_journal_ad AFTER DELETE ON dictation`, which nulls `before_value` and `after_value` of every `change_field` naming the dictation and tombstones those sets, exactly as `note_journal_ad` does for notes. A trigger, not Swift code, because a dictation row is deleted in seven places (Delete Immediately, Delete Now, Empty Trash, the 30-day purge, retention expiry, Don't keep's discard and recovery's shred of an empty journal), and every one must leave no Undo that could resurrect nothing. The file is pinned by SHA-256 like the others.

Rationale: the smallest schema that gives dictations the notes' Trash semantics; meetings use the same column shape in `v6-meeting-capture`.

### D2. Dictation Trash goes through the change journal

Object kind `dictation`, field `trashed_at`, compare-and-swap on Undo like a note's `trashed_at`. `trashDictations(ids:at:)` writes one owner set `trashed-dictations` for every id that is settled (not `recording`) and not yet trashed, and returns its id with the count (nil when nothing changed, so no Undo is registered); `restoreDictations(ids:at:)` writes `restored-dictations`; `trashAllDictations(at:)` trashes every settled dictation in one set. `message_refs` holds a count and no object (no name, no text), and messages read "Moved 3 dictations to Trash" and "Put back 3 dictations". Undo and Redo are `undoChangeSet`, so the window's existing grouped Undo, its tombstone and kept-field alerts, and Redo all apply without new code paths.

Alternative rejected: an unjournaled flag with Undo closures in `DictationsModel`. It would duplicate the window's Undo machinery, could not tell a purged dictation from a live one, and would not follow synthesis D15 ("every user-editable object is written through one change journal").

### D3. What Trash hides and keeps

A trashed dictation is not in `dictationSummaries`, `dictationSummary(id:)`, `libraryRows(.dictation)`, `searchLibrary`, `search(.dictation, ...)` or `recoveredDictationIDs()` (launch recovery does not transcribe a dictation the owner trashed; Put Back brings it back untranscribed with Transcribe). Its text, replacement log and encrypted audio stay untouched, so Put Back restores everything. `dictation(id:)`, `dictationTexts` and previews still read it by id (the Trash title comes from the preview). The retention counts (`dictationCount`, `dictationAudioCount`) still count trashed rows, because a shorter window erases them too.

### D4. Retention, the 30-day purge and audio

- The 30-day purge (`runRetention`) erases a dictation whose `trashed_at` is at least 30 days old, text and audio together (crypto-shred: rows and wrapped keys, one transaction, full WAL truncate, then the files), counted in `retention dictations=`.
- Retention expiry is not a user delete and skips Trash: a trashed dictation whose Keep dictations window ends is erased then, and its audio window still erases its audio inside Trash. The earlier of the two dates is the one Trash shows ("Erased in N days", from `TrashRow.eraseAt` = min(trashed + 30 days, `expires_at`)), so the row never promises more time than the library will keep.
- Delete Now and Empty Trash crypto-shred at once. Put Back returns whatever the windows left.

### D5. Delete Immediately

Delete Immediately… (⌥⌘⌫, File menu, the Dictations row menu) asks once in the window's alert: "Delete this dictation immediately?" / "Delete 3 dictations immediately?" with "Its text, its audio and its search entries are erased from this Mac now. This can't be undone." and a destructive Delete Immediately button; for a note, "Delete 'Title' immediately?" with "The note and its history are erased from this Mac now. This can't be undone." It calls the existing immediate paths (`deleteDictation(id:)`, `deleteNoteNow(id:)`). Move to Trash never asks, because it can be undone (Finder's rule).

### D6. The Trash section shows when it has something

`LibrarySectionRegistry.shipping` gains `.trash`. `LibraryWindowState.showsTrash` draws the sidebar row when Trash is shipped and either Notes ship (then always, as before), or Trash holds anything, or Trash is the current destination (so Empty Trash shows the real "Trash is empty" state instead of yanking the owner elsewhere; leaving hides the row). Trash rows load whenever Trash is shipped. The empty copy names the kinds the build has ("Dictations you delete stay here for 30 days, then Halo erases them."; "Notes and dictations ..." with Notes).

### D7. The Undo notice

After a Move to Trash in the main window, a small card sits at the bottom center of the detail column: "Moved to Trash" (or "Moved 3 dictations to Trash"), and an Undo button. It stays 8 seconds, is replaced by the next notice, and Undo dismisses it. It uses the `raised` surface and a hairline, ink text, the secondary button style, no gold, no glow; it slides up 4 pt and fades in over `quick` and fades out (Reduce Motion: fade only); VoiceOver hears "Moved to Trash. Command-Z undoes it." The same registration backs Edit › Undo Move to Trash, so ⌘Z and the button do the same thing: the button removes the window's registration and reverts the change set directly, then registers Undo Put Back. Settings › Privacy has no main window, so Delete All Dictations reports in the pane ("Moved 12 dictations to Trash. Halo erases them in 30 days.") with its own Undo button.

Integration: `add-app-notification-toasts` (in flight) routes in-window notices through `ToastContentWindow`. This notice is one value (`LibraryUndoNotice`) on `LibraryWindowState` and one view (`UndoNoticeCard`); when that change lands, the lead swaps the overlay for a toast post with the same text and action, and nothing else changes.

### D8. Delete All Dictations

The confirmation offers Move to Trash (default, not destructive-styled, because it can be undone) and Erase Immediately (destructive), with Cancel: "Every dictation moves to the Trash with its audio, and Halo erases them in 30 days. Erase Immediately removes them from this Mac now and can't be undone. Meetings and notes stay." Erase Immediately calls the existing `deleteAllDictations()`, which also erases dictations already in Trash.

### D9. Names and menus

"Put Back" replaces "Restore" in Trash (Finder's word, and the owner rule's). The File menu now exists whenever Dictations or Notes ship and holds Move to Trash (⌘⌫) and Delete Immediately… (⌥⌘⌫); Open Quickly and New Folder stay Notes-only (add-library-views D14: no control that can never act). The commands act on the selected notes and dictations in the library collections, or on the Dictations list's selection or the shown dictation. In the Dictations list the Delete key and ⌘⌫ move to Trash; the detail's Delete… becomes Move to Trash. `LibraryShortcuts` binds `deleteImmediately` beside `moveToTrash`.

### D10. Dictionary and snippet bulk deletes stay journaled (deferred)

Superseded: migration `v9-dictionary-snippet-trash` (issue 169) built it. Clear Learned Words, Delete All Words and removing several snippets now go to Trash for 30 days. Removing words (`removeWords`) or one snippet still deletes at once, with Undo (`Packages/HaloData/CLAUDE.md`).

The owner rule lists "dictionary and snippet entries in bulk". They are already one change set each with Edit › Undo, and the removed rows stay in the journal's JSON. A Trash row for a change-set-backed delete needs its own purge rule for those payloads (which today have no expiry, Privacy Policy "Dictionary and snippets"), which is a separate privacy decision. Lead default: keep them as they are in this change and file the Trash row as a follow-up. Rationale: no data is lost today (Undo is available), and a half-built purge rule would be worse than none.

### D11. Learned words

The owner decision "learned words are removed when the owner deletes the dictations they were learned from" is not built on `develop`. When it is, it runs where a dictation is erased by the owner (Delete Now, Empty Trash, Delete Immediately and the Trash purge), never at Move to Trash and never at retention expiry. Recorded here so that change finds the seam.

### D12. Privacy

No new log line. Trash titles are previews and are never logged; the library's existing `library write failed reason=` and `history delete failed reason=` cover failures. The Privacy Policy states that a deleted dictation stays in Trash, encrypted, for 30 days or until its Keep dictations window ends, whichever is first, that Put Back restores it with its audio, and what Delete Immediately, Delete Now, Empty Trash and Erase Immediately do.

### D13. Choices made while building

- A dictation trashed before it was transcribed has no words; its Trash row says "Audio only", as the lists do, and Delete Now asks "Delete this dictation now?" instead of quoting a title.
- Show Trash stays in the Command-K palette in the shipping build: Trash ships, so the command can always act, even when Trash is empty and its sidebar row is hidden.
- Restore, Delete Now and Move to Trash take kind-prefixed row ids (`dictation:<id>`), the same shapes the meeting composite uses (see Integration).
- File › Move to Trash and Delete Immediately… act on the shown note or dictation, else the Dictations list's selection on its Timeline (`LibraryWindowModel.Host.dictationsSelection`), else the selected rows of the collection; nothing in Trash, where Put Back and Delete Now are the commands.
- Any write that moves, puts back or erases dictations from the main window, and any Undo or Redo there, tells dictation history (`Host.dictationsChanged`, a `reloaded` event), so the Dictations list reads its rows again. A reload that no longer lists the dictation being replayed stops the replay, so audio never keeps playing from memory after it left Dictations.
- The notice keeps its change sets even when the window has no undo manager, so its Undo always reverts.
- Settings' Undo after Delete All keeps its line when the revert brings nothing back, so it can be tried again; a failed Move to Trash shows the existing failure line.
- Edit › Undo and Redo after a Move to Trash in the Dictations section are the window's (the section lives in the main window), registered by `LibraryWindowModel.dictationsMovedToTrash`.

### D14. The migration takes its final identifier now (`v12-trash`), with a bridge from `v6-trash`

Review finding: the branch registered `v6-trash` and left the rename to the merge, but nothing enforced it, and a library that applied `v6-trash` would fail to open after a rename (`ALTER TABLE dictation ADD COLUMN trashed_at` runs again and hits a duplicate column). The lead's fixed order (v1 to `v5-personalization`, `v6-ask`, `v6-meeting-capture`, `v7-notes-editor`, `v8-speech-timing`, then wave 2's `v9-time-views`, `v10-dictation-field-groups`, `v11-dictation-start-precision`, all pinned in `private/release-owner-storage`) has no trash slot, and no one was asked (lead rule). Lead default taken: the first ordinal no planned chain uses, `v12-trash`, registered last, so no other change renames or reorders anything. The file is renamed to `Migrations/v12-trash.sql` with its bytes and SHA-256 unchanged (`bc96250b08407bd22fc92b113da77d7871019567d77443564ed9e179b366cc81`). It registers with GRDB's `merging: ["v6-trash"]`, as `v7-notes-editor` does for `v5-notes-editor`: a library that applied the branch's `v6-trash` skips the SQL only when `dictation.trashed_at` is a `TEXT` column and the `dictation_trashed_at` index and `dictation_journal_ad` trigger DDL hash to the pinned digest (`4f84e466...9991`); otherwise the open fails with `cipherMismatch` instead of trusting the receipt. GRDB replaces the old receipt with `v12-trash`. Because `migrationIdentifiers()` sorts by identifier, `v12-trash` reads back after `v1`; the order applied is the registration order. Rationale: a fixed identifier now removes the rename hazard, and the bridge protects any dev library opened by a Debug build of this branch.

### D15. File › Move to Trash and Delete Immediately… act only in the key main window

Review finding: the app delegate answered both items when the main window was not in the responder chain, from `deletionTargets` (the shown item or the Dictations selection), which persist with the main window behind another window or closed. ⌘⌫ in Settings › Dictionary with a table row selected would have brought the main window forward and trashed the dictation it showed. Now `AppDelegate.validateMenuItem` disables both unless the main window is key (where `MainWindowController` answers them first), and the delegate's two actions do nothing. Every other Halo window is a regular window that becomes main, and the island panels never become key, so the main window's controller is in the chain only when it is the window the owner is using. Rationale: a destructive command acts only on what the owner selected in the window they are using.

## Integration with in-flight changes

- `add-meeting-capture` (#49, `codex/meeting-capture-resume`) adds `meeting.trashed_at`, `TrashRow.kind` (default `.note`), `deleteTrashedItem(id:kind:)`, `TrashRowState.itemID` with a kind-prefixed `id`, `LibraryTrashItem.kind`, `LibraryAlert.deleteNow(rowID:)` and `selectedTrashIDs`. This change adds the same names and shapes for dictations, so the merge keeps one copy of each and unions the `trashRows()` SQL. Its Restore becomes Put Back.
- `add-notes-editor` adds Notes, Folders and Tags to the shipping registry; with Notes, Trash shows always (D6).
- Migration order: wave 1 registers `v1` to `v5-personalization`, `v6-ask`, `v6-meeting-capture`, `v7-notes-editor`, `v8-speech-timing`. This change's migration is `v12-trash` (D14) and registers after every migration on develop at the merge; whoever merges ahead of it keeps it last in `LocalStore.migrate()`. `private/release-owner-storage` adds `v12-trash` (digest `bc96250b...cc81`) to its verified history when it rebases.
- `add-app-notification-toasts`: see D7.
- `update-legal-terms` (audio 7 days by default): both edit `docs/legal/privacy.md`; the paragraphs this change touches are "Deleting dictations" and the Trash bullets.

## Risks

- A trashed dictation still uses disk until the purge. Mitigation: retention expiry still applies; Empty Trash and Delete Now are one click away; Trash says when each item goes.
- Owners used to immediate delete may expect space back at once. Mitigation: the Privacy Policy and the Delete All confirmation say so; Erase Immediately exists.
- Undo notice and Edit › Undo racing. Mitigation: the notice's Undo removes the Edit › Undo registration before it reverts, and Edit › Undo clears the notice, so only one of them runs; a later revert of the same set keeps the newer value (compare-and-swap) and says so.
- `docs/research/14-second-brain.md` still says a deleted meeting's audio is shredded at once. The synthesis wins and is amended here; the research report is kept as written.
