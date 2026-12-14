# Tasks: add-trash-everywhere

Run every command from the repository root of the worktree. Decisions are in design.md (D1 to D12). No em dash in any file this change writes.

## 1. Proposal

- [x] 1.1 Write proposal.md, design.md, the three spec deltas and this list. Verify: `openspec validate --strict add-trash-everywhere` passes.

## 2. Store (HaloData)

- [x] 2.1 Migration `Migrations/v12-trash.sql` (D1, D14; first written as `v6-trash`): `dictation.trashed_at`, its index and the `dictation_journal_ad` trigger; register it last with its SHA-256 pinned in `LocalStore` and `MigrationTests`. Verify: `swift test --package-path Packages/HaloData --filter MigrationTests` passes and lists `v12-trash`.
- [x] 2.5 Bridge from the former `v6-trash` receipt (D14): `merging: ["v6-trash"]` skips the SQL only when the column, index and trigger match the pinned schema digest. Verify: `MigrationTests` `aFormerV6TrashReceiptBecomesTheTrashMigration` and `aFormerV6TrashReceiptWithoutItsSchemaFailsToOpen` pass.
- [x] 2.2 Journal (D2): object kind `dictation` with field `trashed_at`, `ChangeJournal.trashDictations` and `restoreDictations` (one set, count-only refs), the dictation reversal (compare-and-swap), and the messages `trashed-dictations` and `restored-dictations`. Verify: `DictationTrashTests` Undo, Redo and kept-field cases pass.
- [x] 2.3 `LocalStore`: `trashDictations(ids:at:)`, `restoreDictations(ids:at:)`, `trashAllDictations(at:)` returning `DictationTrashResult`; `TrashRow.kind` and `eraseAt` = min(purge, expiry); `trashRows()` with dictations; `deleteTrashedItem(id:kind:)`; `emptyTrash()` and the 30-day purge in `retainNow` crypto-shred dictation audio (D4). Verify: `DictationTrashTests` (trash, restore, Delete Now, Empty Trash, purge at 30 days on the store clock with the files unlinked and an old copy undecryptable, retention expiry inside Trash, audio window inside Trash, a recording dictation refused, purge tombstones the set) pass.
- [x] 2.4 Hide trashed dictations (D3) from `dictationSummaries`, `dictationSummary(id:)`, `libraryRows(.dictation)`, `searchLibrary`, `search(.dictation, ...)` and `recoveredDictationIDs()`. Verify: `DictationTrashTests` hiding cases, and `swift test --package-path Packages/HaloData` passes in full.

## 3. Library window (HaloUI and App)

- [x] 3.1 HaloUI state (D6, D9): `LibraryTrashItem.kind`, `TrashRowState.itemID` with a kind-prefixed `id` and the kind on the row and in its label, `selectedTrashIDs`, `trashCount`, `LibraryAlert.deleteNow(rowID:)` and `.deleteImmediately(rowIDs:)` with their copy, `showsTrash` for the sidebar, the empty copy naming the build's kinds, Put Back, and `.trash` in `LibrarySectionRegistry.shipping`. Verify: `swift test --package-path Packages/HaloUI` passes with the new and updated cases (`LibraryWindowStateTests`, `SectionRegistryTests`, `LibraryViewStateTests`).
- [x] 3.2 Undo notice (D7): `LibraryUndoNotice` on the state and `UndoNoticeCard` at the bottom of the detail column, 8 seconds, Reduce Motion fade, VoiceOver announcement, Undo through `LibraryActions.undoNotice`. Verify: HaloUI tests for the notice text and counts; snapshot entry in 5.1.
- [x] 3.3 `LibraryWindowModel`: trash rows of every kind the build has, Put Back and Delete Now by kind, Empty Trash, Move to Trash and Delete Immediately for selected notes and dictations, the notice and its Undo, and `host.dictationsChanged` after any write that moves a dictation. Verify: `LibraryWindowModelTests` trash cases pass in the hosted suite (CI).
- [x] 3.4 Menus and shortcuts (D9): the File menu with Move to Trash and Delete Immediately… whenever Dictations or Notes ship; `LibraryShortcuts.deleteImmediately`; `AppDelegate` actions and validation. Verify: `LibraryShortcutsTests` pass; `ShortcutCollisionTests` pass in the hosted suite (CI).
- [x] 3.5 Trash commands only in the key main window (D15): `AppDelegate.validateMenuItem` disables Move to Trash and Delete Immediately… unless the main window is key, and its fallback actions do nothing. Verify: hosted `LibraryFocusTests.trashCommandsAreOffWhileAnotherWindowIsKey` passes (CI).

## 4. Dictations and Settings

- [x] 4.1 Dictations (D5, D9): Delete and ⌘⌫ move to Trash with no confirmation; Move to Trash in the detail and the row menu; Delete Immediately… in the row menu routed to the window's confirmation; `DictationsModel.delete` trashes through the store and reports to the window, `erase` keeps the immediate path. Verify: HaloUI `DictationsViewStateTests` (menu items, key map) and `DictationsModelTests` (trash and erase with a temporary store) pass.
- [x] 4.2 Settings › Privacy (D8): Delete All Dictations… with Move to Trash and Erase Immediately, the moved line with Undo, the failure line kept. Verify: `PrivacySettingsViewStateTests` (HaloUI) and `SettingsInputsTests` (hosted, the `HistorySettingsModel` cases) pass.

## 5. Snapshots, legal and docs

- [x] 5.1 Snapshot entries: `library-trash-mixed` (notes and dictations), `library-trash-dictations` (shipping registry), `dictations-moved-to-trash` (the Undo notice), `library-delete-immediately` (the confirmation) and `settings-privacy-trashed` (the pane after Delete All). Verify: `halo-slot.sh gui make snapshots` renders them key=true and the light and dark PNGs are reviewed (no gold, no clipped text, no seams).
- [x] 5.2 Legal (D12): `docs/legal/privacy.md` and `terms.md` describe Trash for dictations, Put Back, Delete Immediately, Delete Now, Empty Trash and Erase Immediately; copy into `App/Resources/Legal/`. Verify: `cmp` of both pairs is silent; `grep -c 'not in this build' docs/legal/privacy.md` no longer matches Trash.
- [x] 5.3 Synthesis section 8 item 4 amended (audio stays with a trashed item and is crypto-shredded at purge; dated owner rule). Verify: `grep -n 'crypto-shreds its audio at once' docs/research/00-synthesis.md` prints nothing.
- [x] 5.4 README.md, CLAUDE.md (section 2 entry and the storage row), `Packages/HaloData/CLAUDE.md`, `Packages/HaloUI/CLAUDE.md`. Verify: `make docs-check` passes.

## 6. Checks

- [x] 6.1 `make lint`, `make docs-check`, `openspec validate --strict add-trash-everywhere`, `make test-core`, `swift test --package-path Packages/HaloData`, `swift test --package-path Packages/HaloUI`. Verify: each exits 0.
- [x] 6.2 `make build` and `make smoke` through the slot script. Verify: both exit 0.
- [x] 6.3 Hosted CI (`ci.yml` build-test) green on the pull request head. Verify: `gh pr checks` shows every check passing.
- [ ] 6.4 (owner acceptance) In the real app: delete a dictation with the Delete key, Undo from the notice and with ⌘Z, Put Back from Trash with audio playing, Delete Immediately with VoiceOver reading the confirmation, Delete All Dictations to Trash and Undo.
