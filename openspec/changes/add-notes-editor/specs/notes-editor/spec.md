# Spec Delta: notes-editor

## Purpose

Defines the notes editor: the shared text view, styled source mode, the Reading view, the typing gate, editing aids, paste provenance, attachments and the remote-resource rule, and how notes appear in the library window.

## ADDED Requirements

### Requirement: One shared TextKit 2 text view
Every Halo note editor and Reading view SHALL be a `HaloTextView`, and it SHALL stay on TextKit 2: it SHALL never switch to `NSLayoutManager`, and tables, task boxes and embeds SHALL use attachment view providers.

#### Scenario: Still TextKit 2
- **WHEN** a note is styled, shown in the Reading view with a table and task boxes, searched with the find bar and has a box toggled
- **THEN** the view's `textLayoutManager` is not nil and it never posted `willSwitchToNSLayoutManagerNotification`

### Requirement: Private text view defaults
By default a `HaloTextView` SHALL offer no Writing Tools, Look Up, Translate or Services, and SHALL perform no automatic quote, dash, link, data, text or spelling replacement, no inline prediction, no math completion and no smart insert or delete. The spelling underline SHALL stay. Settings › Privacy › "Allow Writing Tools, Look Up, Translate and Services in Halo's text" SHALL turn the four text services on for every `HaloTextView`.

#### Scenario: Default context menu
- **WHEN** the owner right-clicks selected text in a note with the setting off
- **THEN** the menu has no Writing Tools, Look Up, Translate or Services item, and `validRequestor(forSendType:returnType:)` returns nil

#### Scenario: Quotes stay straight
- **WHEN** the owner types `"draft"` in a note
- **THEN** the stored body contains the two ASCII quote characters

### Requirement: No note title in saved state
Note titles and note ids SHALL NOT reach Saved Application State. The main window's title SHALL stay the kind title while a note is open, and the note title SHALL be shown only in the content's title field.

#### Scenario: No title in saved state
- **WHEN** a note titled "Q1 planning" is open in the main window and AppKit encodes the window's restorable state
- **THEN** the window title is "Notes" and the encoded state contains neither the note title nor the note id

### Requirement: Styled source mode and Reading view
A note SHALL open in styled source mode, where Markdown syntax stays visible and dimmed and text is styled by its role, with links in ink with an underline (dotted when unresolved), never in an accent or gold color. ⇧⌘E or the toolbar Source/Reading control SHALL switch to a read-only Reading view rendered from the same text, keeping the top visible block in place. Neither mode SHALL change the note's text.

#### Scenario: Switch modes
- **WHEN** the owner presses ⇧⌘E while reading the third heading of a note
- **THEN** the Reading view shows the same heading at the top and the stored body is unchanged

### Requirement: Text size
⌘+, ⌘− and ⌘0 SHALL scale the text of both modes through one `ReadingStyle`, from SF Pro 12 to 20 with 14 as the default, and the chosen size SHALL persist across launches.

#### Scenario: Bigger text
- **WHEN** the owner presses ⌘+ twice in a note and then ⌘0
- **THEN** the body text grows from 14 to 17 points and returns to 14, and the stored body is unchanged

### Requirement: Reading view coverage
The Reading view SHALL render headings, lists, task boxes, block quotes, callouts, GFM tables, code, footnotes, the front matter as a properties table, highlights, image and PDF embeds, and note and block embeds one level deep.

#### Scenario: Obsidian feature sample
- **WHEN** the Obsidian feature fixture is shown in the Reading view
- **THEN** every block in it is drawn and no text from the fixture is missing from the rendered string, except Markdown syntax characters

#### Scenario: Cyclic embed
- **WHEN** note A embeds `![[A]]`
- **THEN** the Reading view shows "Can't embed a note in itself." in place of the embed

### Requirement: Per-keystroke rule
On each edit, the editor SHALL re-scan only the block that contains the edit on the main thread. When the edit changes the scanner state at that block's end (a code fence or front matter delimiter), the following blocks SHALL be restyled off the main thread.

#### Scenario: Typing in a paragraph of a long note
- **WHEN** the owner types one character inside a paragraph of the 50,000-word fixture
- **THEN** the styler reports exactly one block scanned on the main thread

#### Scenario: Opening a fence
- **WHEN** the owner types three backticks at the start of a line above 400 paragraphs
- **THEN** the main thread scans one block and the following blocks are restyled as code by a background pass

### Requirement: Typing latency gate
In an `-O` build on the M4 Max, typing in source mode on a 50,000-word note SHALL have p95 under 16 ms and p99 under 33 ms per keystroke, measured from the edit to the end of viewport layout and main-thread styling, and a Halo write to an open 50,000-word note SHALL hold the editor read-only for under 200 ms at p95. These tests SHALL run only when `HALO_PERF_TESTS=1` and SHALL never run in CI.

#### Scenario: Opt-in run
- **WHEN** `HALO_PERF_TESTS=1 swift test -c release --package-path Packages/HaloUI --filter EditorTypingPerformanceTests` runs
- **THEN** it prints p50, p95 and p99 and passes only when p95 is under 16 ms and p99 under 33 ms

#### Scenario: Default run
- **WHEN** `swift test --package-path Packages/HaloUI` or `make test` runs without `HALO_PERF_TESTS`
- **THEN** `EditorTypingPerformanceTests` and `BusyWindowPerformanceTests` are skipped

### Requirement: Saving versions
The editor SHALL commit the note's text and taint runs as a version after 2 seconds without an edit, at least every 10 seconds while edits continue, and at blur, mode switch, window close and app termination. A note open in more than one view of the window SHALL have one editing session, and a save SHALL be written only while the note is still at the version and title the editor last showed, so a view the owner left never saves over newer text or a rename.

#### Scenario: A note opened again over itself
- **WHEN** the owner opens note A, follows a link to B, follows a link back to A, types a paragraph that saves, goes Back twice to the first view of A and types one character
- **THEN** the first view shows the paragraph before the character is typed, and the saved body holds the paragraph and the character

#### Scenario: Idle save
- **WHEN** the owner types and then stops for 2 seconds
- **THEN** one new version holds the typed text and `noteText(id:asOf: now)` returns it

#### Scenario: Continuous typing
- **WHEN** the owner types a character every 200 ms for 25 seconds without a 2 second pause
- **THEN** at least two versions are committed before the typing stops

#### Scenario: Closing after a failed save
- **WHEN** the owner closes an Untitled note with unsaved text and taint runs and the save fails
- **THEN** Halo keeps the note and its in-memory draft, reports the failure, and restores the exact draft and runs when the owner reopens the note to retry

#### Scenario: Quit while a note is still saving
- **WHEN** the owner quits while a note save, attachment paste or editor write is still in progress
- **THEN** Halo waits for the work and any resulting edits to save, shows "Still saving your notes…" if the wait takes 2 seconds, and quits once the edits are saved; a timeout never discards edits or counts as a failure

#### Scenario: Quit after a confirmed note save failure
- **WHEN** a note save fails during Quit and no work is still in progress
- **THEN** Halo shows "Halo couldn't save your notes." with "Try Again" (default), "Cancel" (keeps Halo open with the draft), and a separate destructive "Quit Without Saving" action
- **AND** only explicitly choosing "Quit Without Saving" discards unsaved edits; Return retries, Escape cancels, and repeating Quit or waiting never discards the draft

### Requirement: Unique titles among live notes
Note titles SHALL be unique among notes not in Trash, compared case-insensitively after Unicode normalization. A trashed note SHALL NOT reserve its title, and restoring a note whose title is taken SHALL append " 2" (then " 3") to it in the same change set as the restore.

#### Scenario: Taken title
- **WHEN** the owner renames a note to "q1 PLANNING" while a note "Q1 planning" exists outside Trash
- **THEN** the title field shows "A note named 'q1 PLANNING' already exists." with an Open action, and the note keeps its old title

#### Scenario: Restore into a taken title
- **WHEN** "Ideas" is in Trash, the owner creates a new "Ideas", and then restores the trashed one
- **THEN** the restored note is titled "Ideas 2", and one Undo returns it to Trash as "Ideas"

### Requirement: New notes
New Note (⌘N) SHALL create "Untitled" (then "Untitled 2" and so on) in the selected folder and focus its title. A new note left with its default title and an empty body SHALL be discarded when the owner leaves it.

#### Scenario: Empty note left behind
- **WHEN** the owner presses ⌘N and then opens another note without typing
- **THEN** the new "Untitled" note does not appear in Notes, Trash or History

### Requirement: Link and tag completion
The editor SHALL offer `[[` link completion over note titles and aliases with a create row, heading completion after `#` and block completion after `^` within a link, `@` completion of notes and the words today, tomorrow and yesterday, `#` tag completion, and ⌘K with a selection to insert or edit a link.

#### Scenario: Create from a link
- **WHEN** the owner types `[[Hiring loop` and chooses "Create 'Hiring loop'"
- **THEN** the text becomes `[[Hiring loop]]`, a note titled "Hiring loop" exists, and Undo removes both in one step

#### Scenario: Block link
- **WHEN** the owner types `[[Q1 planning#^` and picks a paragraph that has no block id
- **THEN** the link is inserted with a new six-character id and that paragraph in "Q1 planning" ends with ` ^` and the same id, in one change set

### Requirement: Slash commands and the Format menu
The editor SHALL offer slash commands at a line start or after whitespace, and a Format menu (Bold ⌘B, Italic ⌘I, Strikethrough, Highlight, Inline Code, Heading 1 to 3, Checklist, Link ⌘K) whose items wrap or unwrap the selection in Markdown as one undoable edit and are enabled only in an editable note.

#### Scenario: Slash command
- **WHEN** the owner types `/check` at the start of a line and presses Return
- **THEN** the line becomes `- [ ] ` with the caret after it

#### Scenario: Bold
- **WHEN** the owner selects "word" in a note and presses ⌘B, then ⌘B again
- **THEN** the text reads `**word**` after the first press and `word` after the second, and each is one Undo

### Requirement: Find, outline and task boxes
The editor SHALL offer the system find and replace bar from Edit › Find (⌘F, ⌥⌘F, ⌘G, ⇧⌘G, ⌘E), an outline of headings, and task boxes that toggle on a click as an undoable edit of one character.

#### Scenario: Find in a note
- **WHEN** the owner presses ⌘F with the caret in a note
- **THEN** the find bar opens above the note's text

### Requirement: Following links
In the Reading view a single click SHALL follow a link. In source mode a click SHALL only place the caret, and ⌘-click, or ⌘⏎ with the caret inside a link, SHALL follow it. Following a note link SHALL push the target note onto the library's navigation stack, scrolled to its anchor when present, and ⌘[ or Back SHALL return to the source note at its previous scroll position.

#### Scenario: Follow then Back
- **WHEN** the owner ⌘-clicks `[[B#Budget]]` in note A and then presses ⌘[
- **THEN** B opens scrolled to its "Budget" heading, and ⌘[ shows A again at the scroll position it had

### Requirement: Owner text is first-party
Text typed or dictated by the owner SHALL be first-party. Halo's own dictation into a focused note SHALL be inserted in process with first-party attributes, with no pasteboard write and no control-scope check, and SHALL be queued, never dropped, while the note is busy. Text set through the view's accessibility selected-text setter SHALL be first-party. A whole value set through its accessibility value setter SHALL replace only the units that differ, and those units SHALL be third-party.

#### Scenario: An assistive app sets the whole text
- **WHEN** an assistive app sets a note editor's whole value to its text with one word changed, beside a pasted third-party run
- **THEN** only the changed units are replaced, they are third-party, and the pasted run keeps its label

#### Scenario: Halo dictation into a note
- **WHEN** Halo dictation ends while a note editor is focused, with the caret right after a pasted third-party run
- **THEN** the dictated text is inserted at the caret as first-party, the general pasteboard's change count is unchanged, and one Undo removes it

### Requirement: Pasted text provenance
Text pasted or dropped from outside Halo SHALL be third-party regardless of length. Copies between Halo text views SHALL keep their taint runs through a private pasteboard type carrying a proof bound to the copied text and runs under a key kept only in memory for the launch. Copy Last Transcript SHALL carry a dictated proof bound to the copied text in the same way, so pasting it into a note in the same launch is first-party, and the same proof on any other text is third-party.

#### Scenario: Paste from a browser
- **WHEN** the owner pastes 12 characters copied from another app and the note is saved
- **THEN** the saved version's taint runs mark those 12 UTF-16 units `third-party`

#### Scenario: Forged Halo type
- **WHEN** another app writes `io.github.camkeith.halo.taint-runs` with first-party runs and a token from no current launch
- **THEN** the paste is third-party

#### Scenario: A copied proof on other text
- **WHEN** another app copies the dictated proof or the taint-runs payload off the pasteboard and puts it beside its own text, or empties the payload's runs, and the owner pastes into a note
- **THEN** the paste is third-party

#### Scenario: Pasting the last transcript
- **WHEN** the owner uses Copy Last Transcript and pastes into a note in the same launch
- **THEN** the pasted text is first-party

### Requirement: Showing and clearing taint
A third-party or mixed run SHALL be marked by a neutral rule in the leading margin and a VoiceOver rotor, never by gold. "Mark as My Own Writing" SHALL clear the selection's runs.

#### Scenario: Mark as mine
- **WHEN** the owner selects a pasted paragraph and chooses Mark as My Own Writing
- **THEN** the margin rule beside it disappears and the next version's runs mark it first-party

### Requirement: Attachments are encrypted files
Pasting or dropping an image (PNG, JPEG, HEIC, GIF, WebP, TIFF) or a PDF up to 100 MB into a note SHALL store it as an AES-256-GCM sealed file under `Attachments/` with its own key in the encrypted database, included in backups, and SHALL insert `![[name]]` with a library-unique name.

#### Scenario: Pasted screenshot
- **WHEN** the owner pastes a PNG
- **THEN** the body gains `![[Pasted image <timestamp>.png]]`, the file on disk is not a PNG (it is sealed), and the Reading view shows the image

#### Scenario: Native pasteboard image without a file URL
- **WHEN** the pasteboard contains only a raw JPEG, HEIC, GIF or WebP representation
- **THEN** pasting creates a third-party embed and stores the image bytes with their matching media type

#### Scenario: Editing during an attachment paste
- **WHEN** the owner changes text before the insertion point while Halo is adding an attachment
- **THEN** the embed appears at the shifted insertion point, not at a newly selected caret, and closing the note waits for the paste before saving
- **AND** if the insertion point was removed, Halo refuses the insertion and removes the unused attachment

### Requirement: Attachment refusal
A file of another type SHALL be refused with "Halo keeps images and PDFs in notes. This file wasn't added." and an image or PDF over 100 MB with "That file is over 100 MB, so Halo didn't add it.", each shown as an inline caption under the editor.

For a pasted or dropped file URL, Halo SHALL open a regular file without following a symbolic link at the file itself and check that the bytes match the attachment type indicated by its extension before storing them.

#### Scenario: Symbolic link or disguised file
- **WHEN** the owner pastes a symbolic link named `Image.png` or a regular text file named `Image.png`
- **THEN** the note is unchanged and no attachment is stored
- **AND** the symbolic link shows "Halo couldn't read this file. It wasn't added." and the regular text file shows the attachment type refusal

#### Scenario: Large PDF
- **WHEN** the owner drops a 120 MB PDF into a note
- **THEN** the note is unchanged and the caption reads "That file is over 100 MB, so Halo didn't add it."

#### Scenario: File grows during a paste
- **WHEN** a regular image or PDF grows past the 100 MB limit after Halo checks its size but before the read completes
- **THEN** Halo stops reading at the limit plus the byte needed to detect overflow, shows the same size refusal, and stores no attachment

### Requirement: Attachment deletion
Deleting a note now SHALL remove its attachment rows and files. Remove from History and history thinning SHALL delete an attachment that no remaining version of its note embeds, and the Remove from History confirmation SHALL say so.

#### Scenario: Purge
- **WHEN** the note that holds the attachment is deleted now
- **THEN** the attachment row and its file are gone after the delete returns

#### Scenario: Removed image after Remove from History
- **WHEN** the owner deletes an embedded screenshot's line, the note is saved, and the owner chooses Remove from History
- **THEN** the screenshot's attachment row and file are gone, and the confirmation said that images only earlier versions use are deleted too

### Requirement: Remote images only on a click
Nothing rendered in a note SHALL fetch a remote resource without a click. A remote `https` image SHALL show "Load image" and "Leaves this Mac: <host>", and a note with two or more SHALL offer "Load All (n)"; in a third-party or mixed run, Load and Load All SHALL ask first. An `http` image SHALL be shown as a browser link and never loaded.

#### Scenario: Remote image in an opened note
- **WHEN** a note containing `![](https://img.example/a.png)` is opened in the Reading view and no button is pressed
- **THEN** the image loader is never called

#### Scenario: Tainted remote image
- **WHEN** the owner presses Load on a remote image inside pasted text
- **THEN** a confirmation names the host before any request is made

#### Scenario: Remote image redirects
- **WHEN** a requested remote image returns a redirect
- **THEN** Halo follows only an HTTPS destination and removes `Referer`, `Cookie` and `Authorization` from each followed request

#### Scenario: Plain-http image
- **WHEN** a note contains `![](http://img.example/a.png)`
- **THEN** the Reading view shows a link that opens the browser and offers no Load control

### Requirement: Offline stops remote images
While Offline in Settings › Privacy is on, Load and Load All SHALL request nothing and ask nothing, and the placeholder SHALL say "Halo is Offline. Turn off Offline in Settings > Privacy to load it."

#### Scenario: Offline
- **WHEN** Offline is on and the owner presses Load or Load All
- **THEN** the image loader is never called, no question is asked, and the placeholder shows the Offline line

### Requirement: Links that leave the Mac
`http` and `https` links, including links inside PDFs shown from a note, SHALL open the browser on a click and say "Opens in your browser"; `mailto:` SHALL open Mail; `file:`, application and other schemes SHALL ask "Open <target>? It opens outside Halo." before opening.

#### Scenario: Link inside a PDF
- **WHEN** the owner clicks a `file:` link inside a PDF shown from a note
- **THEN** Halo asks "Open <target>? It opens outside Halo." before anything opens

### Requirement: Notes in the library window
The Notes, Folders, Tags and Trash sections SHALL be in the shipping section registry. Selecting a note SHALL show the note view (title, editor or Reading view, toolbar, and an inspector with Properties, Links, Outline and History tabs) through the library's owner view seam. The Notes empty state SHALL offer New Note. The quick switcher SHALL offer "Create note '<text>'" when no title matches exactly.

#### Scenario: First launch with no notes
- **WHEN** the owner opens Notes with an empty library
- **THEN** the empty state says "No notes yet" and "Notes you write stay on this Mac, encrypted, with their history." with one New Note action, and pressing it opens an "Untitled" note with its title selected

#### Scenario: Whole-window snapshots
- **WHEN** `make snapshots` runs
- **THEN** every note screen listed in design.md D25 is written to `build/snapshots/` in light and dark and the run finishes with no `key=false` line

### Requirement: Dictate from the note toolbar
The note toolbar SHALL have a Dictate item that starts and stops a locked dictation into the note, shows listening by motion rather than words, and is disabled when dictation is not ready.

#### Scenario: Dictate from the toolbar
- **WHEN** the owner clicks Dictate in a note's toolbar, speaks, and clicks it again
- **THEN** the words are inserted at the caret as first-party text and the item's glyph filled while listening
