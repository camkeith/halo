## 1. Calendar links (D1)

- [x] 1.1 Read an occurrence's recordings and the notes that link to them (`CalendarLinksTests`).
- [x] 1.2 Show Open Meeting, earlier recordings and notes, and open them in the library (`CalendarPopoverActionTests`, `CalendarRouterTests`, `EventPopoverContentTests`).
- [x] 1.3 Review `calendar-popover-recorded` and `calendar-popover-recording-now` in light and dark.

## 2. Learned spellings (D2)

- [x] 2.1 Add migration v43 and follow Trash, Undo, Put Back, erasing and retention (`LearnedSourcesTests`).
- [x] 2.2 Pass the dictation's id from corrections and from the next dictation's field read.
- [x] 2.3 Rebuild the glossary after a removal (`PersonalizationStoreModelTests`).
- [x] 2.4 Describe the rule in the Privacy Policy.
- [x] 2.5 Decide the source inside the learning write: nothing from a deleted dictation, a pending one is a source, history off is explicit, and a deleted sighting does not count (`LearnedSourcesTests`, `PersonalizationStoreModelTests`).

## 3. Insert picker (D3)

- [x] 3.1 Offer related, recent and searched notes, meetings and dictations, and insert the chosen one as one Undo (`InsertPickerTests`, `NoteInsertTests`).
- [x] 3.2 Open `halo://` links inside Halo without a question (`RemotePolicyTests`, `CalendarLinksTests`).
- [x] 3.3 Insert a link that leads back to the note for any title, with the note's label (`NoteInsertTests`, `InsertPickerTests`).
- [x] 3.4 Review `notes-insert-picker`, `-search` and `-empty` in light and dark.

## 4. Export one note (D4)

- [x] 4.1 Export the note as Markdown, or as a new folder with its attachments, then select it in Finder (`NoteExportTests`).
- [x] 4.2 Say in the save panel that the copy is not encrypted.
- [x] 4.3 Offer it in the note's More menu, its context menu and the File menu (`NoteMenuTests`, `ShortcutCollisionTests`).
- [x] 4.4 Export one note inside the sandboxed edition (`make store-probe`).
- [x] 4.5 Review `notes-more-menu` in light and dark.

## 5. Floating bar (D5)

- [x] 5.1 Put the mark in a 40 by 28 capsule and widen each dictation and meeting state by 12 pt (`FloatingBarTests`, `NotchPresentingTests`).
- [x] 5.2 Add `bar-tint-hover` with its contrast pairs, and correct DESIGN.md's well color (`make design-contrast-check`).
- [x] 5.3 Lift the bar under the pointer and draw the figure-eight once while Paused, with Reduce Motion and the one second rest (`FloatingBarHoverTests`).
- [x] 5.4 Review the `floating-bar-*` entries in light and dark, with push-to-talk and the hovered paused bar.
- [ ] 5.5 Watch the hover motion on the real bar over another app (owner check).

## 6. Small UX problems (sweep.md)

- [x] 6.1 Check all 22 entries against the code and record each result in `sweep.md`.
- [x] 6.2 Fix the ones still broken outside other changes' files (`LedgerSelectionCornersTests`, `HallmarkFitTests`, `ModelsSettingsViewStateTests`, `DictationSettingsViewStateTests`, `DiagnosticsReportTests`, `SettingsInputsTests`).
- [x] 6.3 Review the library list, palette, Settings, Diagnostics and Welcome entries in light and dark.
- [x] 6.4 Show 40 words of a search excerpt with the match in view, the whole excerpt as help, and a notice that names only the ignored operators typed (`LibrarySearchTests`, `SearchQueryTests`, `LibraryViewStateTests`; `library-shipping-search-*` in light and dark, `-narrow` at 720 pt).
- [x] 6.5 Keep the toolbar query readable when the appearance changes (`SearchFieldAppearanceTests`, `library-shipping-search-*`).

## 7. Review round 1

- [x] 7.1 Keep a word and its given spellings when the owner adds, renames to, imports or calibrates one Halo had only learned (`DictionaryPaneTests`, `WordCalibrationSessionTests`, `VocabularyImportTests`).
- [x] 7.2 Return in the insert picker waits for the typed search's rows, and leaves composing to the input method (`InsertPickerKeyTests`, `InsertPickerTests`).
- [x] 7.3 Keep a dismissal after its dictation is deleted, with only the pair it blocks, and say so in the Privacy Policy (`DictionaryPaneTests`, `LearnedSourcesTests`).
- [x] 7.4 A dictation put back supports the word another dictation taught meanwhile (`LearnedSourcesTests`).
- [x] 7.5 Undo of a removal keeps the word for good, and a suggestion it returns follows its dictations (`DictionaryPaneTests`, `LearnedSourcesTests`).
- [x] 7.6 Keep an inserted link a link beside `!`, a backslash, `[` or `(` (`NoteInsertTests`).
- [x] 7.7 Ask only for a place when the copy is a folder, number a taken name, and select the folder in Finder (`NoteExportTests`, `make store-probe`).
- [x] 7.8 Say the row the arrow keys choose in the insert picker (`InsertPickerKeyTests`).
- [x] 7.9 Keep Join as the main button until the event ends, then Open Meeting (`EventPopoverContentTests`, `CalendarPopoverActionTests`; `calendar-popover-recorded` and `-recording-now` in light and dark).
- [x] 7.10 Say when a `halo:` link can't be opened (`NoteInsertTests`, `RemotePolicyTests`).

## 8. Review round 2

- [x] 8.1 Undo of Add on a suggestion brings back its dictations (`LearnedSourcesTests`).
- [x] 8.2 Undo of Clear Learned Words confirms a word learned again meanwhile and leaves the old copies in Trash (`LearnedSourcesTests`).
- [x] 8.3 Timeline paging does not give up while the main thread is busy (`RailPositionTests`).
- [x] 8.4 Undo of an added word erases its copies in the change journal (`PurgeScanTests` scans every text column and decrypted page for each learned-word path).

## 9. Before the merge

- [x] 9.1 An erase that stops partway says so instead of "This change wasn't made" (`AskTrashFlowTests`).
- [x] 9.2 After the merge with People and graph (v37): Forget reports the erasure through `onErase` too, and the purge scans cover found names, Inbox answers, dismissals, graph passages and a learned word that is also a person's name. Verify: `GraphReviewTests`, `PurgeScanTests`.
