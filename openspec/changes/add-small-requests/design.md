# Design

The owner asked not to be questioned, so each choice below was made by the implementer and can be overridden.

## D1. What a calendar popover links to

A recording matches an event by the calendar series key saved with it, and by the occurrence date for a repeating event. Nothing is matched by time or title. Notes are those whose text contains `halo://meeting/<id>`, which the insert picker writes (D3). Items in Trash are left out.

Open Meeting opens the newest recording. From ten minutes before the start until the end, an event with a call link keeps Join as the main button and Return, and Open Meeting is a plain button beside it: someone who dropped out of a call Halo is recording wants back in. With both, the four buttons are wider than the popover, so Join and Close stand on a second row. After the end Join is gone and Open Meeting is the main button. Earlier recordings and notes are rows above the buttons. The popover reads them again each minute, so a recording that starts while it is open appears. Without a recording or a linked note, nothing is drawn.

The reads go through one optional closure on the calendar model (`CalendarModel.readEventLinks`, over `LocalStore.calendarLinks(seriesKey:occurrence:)`), so the calendar still works without a library.

## D2. Learned spellings follow their dictations

Migration v43 adds `learned_source`: which dictations taught a learned word, spelling or suggestion.

- A row learned before v43, or from a dictation history did not keep, has no source and stays. The caller says that history was off (`LearnedOrigin.notKept`, from what history kept when that dictation began). A missing row never means it.
- Auto-learn reads a field up to 10 minutes after the dictation, so the dictation can be gone by then. Learning publishes that dictation's journal in the same exclusive step and decides inside the write. One in Trash or deleted teaches nothing and leaves no suggestion. One still waiting in the journal is a source like any other. One that expired on its own keeps the spelling, with no source; the store remembers the expired ids in memory, because their rows look deleted.
- Moving every source to Trash moves the row to Trash. Undo and Put Back return both. The row gets no change set of its own.
- Erasing the dictation erases the row and its copies in the change journal.
- Undo of the change that added a row erases the row and its copies at once. A word the owner added, imported or calibrated names no dictation, so nothing could erase those copies later. No Redo needs them: an undone set writes nothing, Undo of a dictionary change records no inverse set, and the panes register none.
- A row taught by several dictations stays while one of them is kept. When a dictation comes back and its word was added again meanwhile, by Halo or by hand, the word in the dictionary takes over: a learned one gains the returning dictation as a source, and a spelling only that dictation taught moves to it.
- Adding, editing, starring, teaching, importing or putting back a row by hand drops its sources, so it stays for good. A star confirms the word and not the misspelling Halo heard. Asking for a word the dictionary already has counts too: adding it, renaming another word to it, importing a file that names it, or taking it through Teach Halo your words. Nothing is added then, but the word and the spellings the owner gave stay. So does Undo: bringing a removed word or spelling back is the owner asking for it, so it stays even when its dictation is in Trash by then. When Halo learned the word again meanwhile, the live word and the same spelling stay for good, and the old copies stay in Trash. A suggestion Undo brings back is still only Halo's guess, so it goes on following its dictations, also after Add and Undo. Correct… in Dictations is different: it teaches from that dictation, so the dictation is one more source.
- A dictation that reaches its own retention window confirms the row. The owner chose a window for dictations, not for vocabulary. A dictation already in Trash counts as deleted.
- A word the owner added keeps its place and loses only the spelling a deleted dictation taught it.

A dictation is one sighting of a suggestion, and one in Trash or deleted is none. The sighting and the promotion are one transaction, and the remaining sources move to the word when it is promoted. A suggestion that no dictation can take away makes a word that stays too. Dismissing a suggestion is an answer about the pair, not about the dictation, so it outlives the dictation. It keeps the folded heard words, the word they would become and the moment it was dismissed, which is the least that still blocks the pair. The link to the dictation, the count, the exact heard spelling and the times it was heard go. A later correction by hand still teaches the pair. The glossary is rebuilt when dictation history reports a removal, so the next dictation no longer uses a forgotten spelling.

## D3. The insert picker

The plus button sits first in the note's toolbar and Insert… is in the Edit menu. Both open one popover with a search field, a kind filter, the rows and Choose Image or PDF….

Before anything is typed, it lists up to five items that share words with the note's title, then recent ones. Typing searches the library's full text. Up, Down, Return and Escape work from the field. New rows select the first one, the best match, unless the arrow keys chose another since that search was typed. A Return pressed before the rows arrive waits for them and inserts that row; more typing takes it back, so no row of an earlier search is ever inserted. While an input method is composing, the keys belong to it. Focus stays in the field, so VoiceOver is told the row the arrow keys choose: its title, kind and time.

A note inserts `[[Title]]` when that reads back as one link to exactly that title. Titles are unrestricted, and an imported note keeps its file's name, so a title with brackets, `|`, `#` or a `.md` ending, an empty one, or one another note also holds inserts `[Title](halo://note/<id>)` with the title escaped. That link opens the right note and survives a rename, and it is not listed as a backlink. A meeting inserts `[Title](halo://meeting/<id>)`. What stands beside the caret can change a link: `!` before it makes an embed, a backslash makes plain text and `(` after a wikilink starts another link. The insert is checked by parsing the note as it would become, and one space goes between them when that is what keeps the link a link. A dictation inserts its words. A file becomes the same encrypted attachment a paste makes. Each insert is one Undo. A meeting's title can come from an invitation, so it keeps the mark for text from outside Halo.

A note's link carries the note's label, read when it is inserted: from outside Halo when the note was imported, when its current version holds text from outside, or when the label cannot be read. Dictated words carry no mark, as when Halo dictates into a note or the owner pastes Copy Last Transcript (add-notes-editor D8). Cleanup and recovery do not change that: the words are the owner's speech.

A `halo://` link opens inside Halo without a question. One that names no note or meeting says that Halo can't open it; asking to open it outside would end in silence, because no other app takes the scheme. Imported notes keep their rule that links do not act.

In the code: `NoteInsertSource` (`App/Notes/`) feeds `InsertPicker` (`HaloUI`), `LocalStore.noteLinkTarget` picks the form of a note's link, and `LinkPolicy` opens `halo://` links.

## D4. One note as a file

Notes live in the encrypted library, so there is no file to show. The More menu offers Export and Show in Finder…. The panel says the copy is not encrypted before anything is written, and Finder then selects what was written.

The note is written as its exact Markdown, one `.md` file. A note with images or PDFs becomes one new folder that holds the `.md` and its files, because the sandboxed edition may write only where the panel points. A save panel would offer to replace a folder, which Halo never does, so that note asks only for a place, and a name already there gets the next number. Finder selects the new folder and not the Markdown file inside it: the folder is the copy, and moving only the file would lose the images. A plain note uses the save panel, whose Replace is carried out. The Edit, File and context menus use the same action. The menu also carries Save Version…, Open As Of… and Move to Trash, which were only in other menus.

In the code: `NoteExport` (`App/Notes/`).

## D5. The floating bar's pill and its hover

The well under the mark becomes a 40 by 28 pt capsule. The 18 pt mark keeps 11 pt beside it and 5 pt above and below. The fill stays `surface`, which shows on `bar-tint` in both appearances, so it needs no outline. DESIGN.md said `sunken`, which equals `bar-tint` in dark; it now matches the code. Every dictation and meeting width grows by 12 pt, so the words keep their room.

Hovering lifts the bar one neutral tone (`bar-tint-hover`) and deepens its shadow in `hoverIn`, and leaving reverses it in `hoverOut`. Pause and Hide fade in after the lift. While paused, the hourglass also traces its figure-eight once in ink over 420 ms. Listening and Writing already move, so they only take the tone. The trace plays again only after the pointer has been away for one second. Reduce Motion keeps the tone and drops the trace. Nothing turns gold, glows or repeats.

With Increase Contrast on, the bar gains a 1 pt `border` edge on every material.

## D6. The small-bug sweep

See `sweep.md` for each entry of the December 7 list, what it is now and why.

**The toolbar query's color.** SwiftUI gives the unfocused search field a string with a fixed color, so a query set by Halo (a search from the command palette) turned unreadable when the Mac changed appearance. The main window now resolves that color again on the change. A new window and a focused field were never affected.

## D7. An erase that stops partway

Empty Trash, Delete Now, Delete Immediately and Forget purge first and then empty the write-ahead log and remove files. When a later step failed, the toast said "This change wasn't made" although items were already erased for good. The store now reports each committed purge through `onErase`, as dictation deletes do with `onCommit`. A failure before any commit keeps the old words, which are true there. After one, the toast reads "Erasure incomplete" and says what may be erased, where the rest is, and that Halo will finish cleaning up, which the next retention does. The toast has no Try Again: what is left is still in Trash, with its own Empty Trash button. Forget keeps its own words and now uses the same report, because a full disk fails the cleanup with an error the window took for a refusal. A chat's Delete Now is unchanged, because its cleanup is deferred and never reported as a refusal.
