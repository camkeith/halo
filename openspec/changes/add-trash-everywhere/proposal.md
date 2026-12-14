# Change: add-trash-everywhere

## Why

The owner's rule TRASH FIRST (2026-12-07, "before things are being deleted, it should move things into the trash for a few days right?") says every user-initiated delete of something the owner made or recorded moves it to Trash for 30 days, with an Undo notice right after, and keeps its audio, still encrypted, until the purge. On `develop` (23fbcae8) that holds only for notes, whose Trash is built but hidden until Notes ships. Deleting a dictation erases it at once: `DictationsModel.delete` calls `LocalStore.deleteDictation`, which crypto-shreds the row and its audio, and Settings › Privacy › Delete All Dictations does the same for every dictation. One slip of the Delete key costs the owner a dictation and its only recording, with no way back. Synthesis section 8 item 4 already promised "Delete moves a user-authored item to Trash for 30 days"; dictations were the gap.

Magic moment: the owner deletes the wrong dictation, sees "Moved to Trash" with Undo at the bottom of the window, presses ⌘Z, and it is back with its audio, as if nothing happened. Forgiving, calm and honest: nothing is erased behind their back, and Trash says when each item will be erased.

## What Changes

- **Schema** (migration `v12-trash`, after every wave-1 and wave-2 slot, with a bridge from the branch's former `v6-trash`, D14): `dictation.trashed_at` with an index, and a `dictation_journal_ad` trigger that tombstones the change sets of a purged dictation, as `note_journal_ad` does for notes.
- **Store** (`HaloData`): dictation trash through the change journal (object kind `dictation`, field `trashed_at`): `trashDictations(ids:at:)`, `restoreDictations(ids:at:)` and `trashAllDictations(at:)`, each one change set with Undo and Redo through `undoChangeSet`. A trashed dictation leaves the Dictations list, Home, library rows, both search paths and launch-recovery transcription, and keeps its text and encrypted audio. `trashRows()` lists notes and dictations with their kind; `deleteTrashedItem(id:kind:)` (Delete Now), `emptyTrash()` and the 30-day purge in `runRetention` crypto-shred dictation audio. Retention expiry (Keep dictations and the audio windows) still applies inside Trash and skips it, as Settings says. `deleteDictation(id:)` and `deleteAllDictations()` stay as the immediate erase.
- **Dictations**: Delete, the Delete key and ⌘⌫ move the dictation to Trash at once, with no question, because it can be undone; the window shows an Undo notice ("Moved to Trash", Undo) and Edit › Undo Move to Trash works. Delete Immediately… (⌥⌘⌫, the row menu and the File menu) asks first, naming what is lost, and erases. The detail's Delete… becomes Move to Trash.
- **Trash view** for every kind the build has: each row says its kind, when it was trashed and the days left; Put Back (was Restore), Delete Now… and Empty Trash… act on notes and dictations alike. The Trash sidebar row shows whenever Trash holds anything (and with Notes, always), not only when Notes ships.
- **Settings › Privacy › Delete All Dictations…** asks with two choices: Move to Trash (the default) and Erase Immediately. After Move to Trash the pane says how many went to Trash, with Undo.
- **Menus and shortcuts**: the File menu exists whenever Dictations or Notes ship, with Move to Trash (⌘⌫) and Delete Immediately… (⌥⌘⌫); `LibraryShortcuts` binds both, and `ShortcutCollisionTests` checks them.
- **Legal and synthesis**: `docs/legal/privacy.md` and `terms.md` (and their app copies) describe Trash for dictations, Delete Immediately and Erase Immediately, and that audio stays encrypted in Trash until it is erased; synthesis section 8 item 4 is amended (audio stays with a trashed item and is crypto-shredded at purge; retention expiry skips Trash).
- **Snapshots** in light and dark: Trash with dictations and notes, Trash holding only dictations in the shipping build, the Dictations window with the Undo notice, the Delete Immediately confirmation, and Settings › Privacy after Delete All moved dictations to Trash.

## Out of scope

- Meetings, lectures, recordings and imports, projects and Ask threads: not on `develop`. `add-meeting-capture` (#49) already trashes meetings and keeps their audio; its `TrashRow.kind` and `deleteTrashedItem` shapes are the ones this change adds, so the two merge (design.md "Integration with in-flight changes").
- Dictionary and snippet bulk deletes (Delete All Words, Clear Learned Words, removing several snippets): they stay journaled change sets with Edit › Undo. A Trash row for a change-set-backed delete, and expiry of the removed rows kept in the journal, is a follow-up (design.md D10).
- The learned-word cascade on a user delete (owner retention decision of 2026-12-07) is not built on `develop`; when it is, it runs at the purge, never at Move to Trash (design.md D11).
- The app-wide toast system (`add-app-notification-toasts`, in flight): this change draws its own small in-window Undo notice and leaves one seam for that change to take over (design.md D7).
- Folder and tag deletes keep their journaled Undo; they never trash notes (unchanged).

## Impact

- Affected specs: `library-trash` (new), `library-organization` (MODIFIED "Trash view", "Trash actions", "Trash restore and undo"), `dictation-history` (MODIFIED "Delete", "Dictations keyboard", "Row context menu"; first added by `add-dictation-history`, not yet archived).
- Affected code: `Packages/HaloData` (migration, `ChangeSet.swift`, `LocalStore.swift`, `LocalStore+Dictations.swift`, `LibrarySearch.swift`), `Packages/HaloUI` (Library state, Trash view, notice, sidebar, Dictations views and copy, Privacy pane, `LibraryShortcuts`), `App/` (DictationsModel, LibraryWindowModel, LibraryOwnerViews, AppDelegate, MainMenu, HistorySettingsModel, Settings and snapshot fixtures).
- Docs: README.md, CLAUDE.md section 2 and the storage row, `Packages/HaloData/CLAUDE.md`, `Packages/HaloUI/CLAUDE.md`, `docs/legal/*.md` with `App/Resources/Legal/*.md`, `docs/research/00-synthesis.md`.
- No dependency, entitlement or XPC change. One schema migration.
