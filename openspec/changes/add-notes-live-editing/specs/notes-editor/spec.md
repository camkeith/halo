# Spec Delta: notes-editor

## MODIFIED Requirements

### Requirement: Styled source mode and Reading view
A note SHALL offer Live Preview and Source as editing views of one Markdown text, and a read-only Reading view. Source SHALL keep syntax visible and dimmed, links in ink with an underline. Once Live Preview qualifies, a note SHALL open in the view set by Settings › Notes "Open notes in" (default Live Preview); before that, in Source. ⇧⌘E SHALL switch between Reading and the note's last editing view, keeping the top block. No switch SHALL change the note's text, taint, versions or Undo.

#### Scenario: Switch modes
- **WHEN** the owner presses ⇧⌘E while reading the third heading of a note
- **THEN** the Reading view shows the same heading at the top and the stored body is unchanged

#### Scenario: Return to the last editing view
- **GIVEN** Live Preview has qualified and a note is open in Source because the owner picked Source in its toolbar
- **WHEN** the owner presses ⇧⌘E twice
- **THEN** the note shows Reading, then Source again, and no version is written

#### Scenario: Default view setting
- **GIVEN** Live Preview has qualified
- **WHEN** the owner sets "Open notes in" to Source and opens another note, then uses Reset Settings and opens a third
- **THEN** the second note opens in Source and the third in Live Preview

#### Scenario: Unknown stored value
- **WHEN** the stored default view is missing or unknown
- **THEN** the note opens in Live Preview if it qualified, otherwise in Source

### Requirement: Text size
⌘+, ⌘− and ⌘0 SHALL scale the text of Live Preview, Source and Reading through one `ReadingStyle`, from SF Pro 12 to 20 with 14 as the default, and the chosen size SHALL persist across launches. Controls drawn inside a note (table grids, callout and code heads, images, file chips) SHALL follow the same size.

#### Scenario: Bigger text
- **WHEN** the owner presses ⌘+ twice in a note and then ⌘0
- **THEN** the body text grows from 14 to 17 points and returns to 14, and the stored body is unchanged

#### Scenario: Size carries across views
- **WHEN** the owner sets a size in Live Preview and switches to Source and Reading
- **THEN** both show the same size and the stored body is unchanged

### Requirement: Typing latency gate
In an `-O` build on the M4 Max, typing on a 50,000-word note SHALL have p95 under 16 ms and p99 under 33 ms per keystroke in Source and in Live Preview (with accepted completion and, once images render, visible local images, against a matched Source arm), measured through viewport layout, styling and display. A Halo write to an open 50,000-word note SHALL hold the editor read-only under 200 ms at p95. These tests SHALL run only with `HALO_PERF_TESTS=1`, never in CI.

#### Scenario: Opt-in run
- **WHEN** `HALO_PERF_TESTS=1 swift test -c release --package-path Packages/HaloUI --filter EditorTypingPerformanceTests` runs on an idle M4 Max
- **THEN** it prints p50, p95 and p99 for Source and Live Preview and their matched subsets, and passes only when every one is under 16 ms at p95 and 33 ms at p99

#### Scenario: Missing witness
- **WHEN** the Live Preview arm accepted no completion, showed no decoded image once images render, or switched to TextKit 1
- **THEN** the run fails as invalid

#### Scenario: Default run
- **WHEN** `swift test --package-path Packages/HaloUI` or `make test` runs without `HALO_PERF_TESTS`
- **THEN** `EditorTypingPerformanceTests` and `BusyWindowPerformanceTests` are skipped

### Requirement: Slash commands and the Format menu
The editor SHALL offer slash commands at a line start or after whitespace listing the whole component catalog, and a Format menu with Bold ⌘B, Italic ⌘I, Strikethrough, Highlight, Inline Code, Body Text, Heading 1 to 3, the three lists, Indent, Outdent, Quote, Callout, Code Block and Link ⌘K. Inline items SHALL wrap or unwrap the selection; block items SHALL change the selected blocks' kind; each SHALL be one Undo, enabled only in an editable note.

#### Scenario: Slash command
- **WHEN** the owner types `/check` at the start of a line and presses Return
- **THEN** the line becomes `- [ ] ` with the caret after it

#### Scenario: Bold
- **WHEN** the owner selects "word" in a note and presses ⌘B, then ⌘B again
- **THEN** the text reads `**word**` after the first press and `word` after the second, and each is one Undo

#### Scenario: Heading to list
- **WHEN** the caret is in `## Plans` and the owner chooses Format › Bulleted List
- **THEN** the line reads `- Plans`, nothing else in the note changes, and one Undo restores `## Plans`

### Requirement: Find, outline and task boxes
The editor SHALL offer the system find and replace bar from Edit › Find (⌘F, ⌥⌘F, ⌘G, ⇧⌘G), an outline of headings, and task boxes that toggle as an undoable edit of one character on a click in Source, Live Preview and Reading, and on Space in Live Preview when the selection is exactly the box.

#### Scenario: Find in a note
- **WHEN** the owner presses ⌘F with the caret in a note
- **THEN** the find bar opens above the note's text

#### Scenario: Toggle by keyboard
- **GIVEN** Live Preview shows `- [ ] Call Jon` as a checkbox
- **WHEN** the caret is just before the box and the owner presses Shift-Right Arrow, then Space
- **THEN** the text reads `- [x] Call Jon`, only that character changed, and one Undo restores it

### Requirement: Following links
In the Reading view a single click SHALL follow a link. In Source and Live Preview a click SHALL only place the caret, and ⌘-click, or ⌘⏎ with the caret inside a link, SHALL follow it. Following a note link SHALL push the target note onto the library's navigation stack, scrolled to its anchor when present, and ⌘[ or Back SHALL return to the source note at its previous scroll position.

#### Scenario: Follow then Back
- **WHEN** the owner ⌘-clicks `[[B#Budget]]` in note A and then presses ⌘[
- **THEN** B opens scrolled to its "Budget" heading, and ⌘[ shows A again at the scroll position it had

### Requirement: Remote images only on a click
Nothing rendered in a note SHALL fetch a remote resource without a click. In Reading a remote `https` image SHALL show "Load image" and "Leaves this Mac: <host>", two or more SHALL offer "Load All (n)", and in a third-party or mixed run Load SHALL ask first. In Live Preview it SHALL show an inert placeholder naming its host with "Show in Reading View", which only switches views. An `http` image SHALL be a browser link, never loaded.

#### Scenario: Remote image in an opened note
- **WHEN** a note containing `![](https://img.example/a.png)` is opened in the Reading view or Live Preview, scrolled, and switched between views, and no Load button is pressed
- **THEN** the image loader is never called

#### Scenario: Tainted remote image
- **WHEN** the owner presses Load on a remote image inside pasted text
- **THEN** a confirmation names the host before any request is made

#### Scenario: Remote image redirects
- **WHEN** a requested remote image returns a redirect
- **THEN** Halo follows only an HTTPS destination and removes `Referer`, `Cookie` and `Authorization` from each followed request

#### Scenario: Plain-http image
- **WHEN** a note contains `![](http://img.example/a.png)`
- **THEN** the Reading view and Live Preview show a link that opens the browser and offer no Load control

## ADDED Requirements

### Requirement: One component catalog on every insert surface
The editor SHALL insert every component from one catalog: body text, Heading 1 to 3, bulleted, numbered and checklist lists, quote, callout, code block, table, divider, link, note link, image or file, date, today's date and the current time. The "/" menu, an Insert menu, a block "+" button beside the caret's or pointer's block, the context menu's Insert submenu and the toolbar plus picker's Blocks section SHALL offer the same list. No surface SHALL require typing Markdown.

#### Scenario: Same list everywhere
- **WHEN** the catalog's items are read from the "/" menu, the Insert menu, the block "+" menu, the context menu and the plus picker
- **THEN** all five list the same components in the same order

#### Scenario: Block plus inserts after its block
- **GIVEN** the pointer is over the paragraph "Plans for Jon"
- **WHEN** the owner clicks its "+" and chooses Checklist
- **THEN** a new line `- [ ] ` follows that paragraph with the caret after it, and the paragraph is unchanged

### Requirement: Components write Obsidian-compatible Halo Markdown
Each component SHALL write the Halo Markdown form Obsidian reads: `#` headings, `- `, `1. ` and `- [ ] ` items, `> ` quotes, `> [!type]` callouts, fences with the language as info string, GFM tables with outer pipes, `---` dividers, `[text](url)`, `[[Title]]` or `[[Title|text]]`, `![[name]]` and daily note links for dates. A block component SHALL sit on its own line, with blank lines where a neighbor would change its parse, and SHALL parse back as itself.

#### Scenario: Divider under a paragraph
- **WHEN** the owner inserts a divider with the caret at the end of the paragraph "Done"
- **THEN** the text reads "Done", a blank line and `---`, and the paragraph does not become a heading

#### Scenario: Code block with a language
- **WHEN** the owner chooses Insert › Code Block and picks Swift
- **THEN** the note gains a fence with the info string `swift`, an empty line with the caret on it, and a closing fence

#### Scenario: Table of a chosen size
- **WHEN** the owner chooses Table and picks 4 columns by 3 rows in the size grid
- **THEN** the note gains a GFM table with a header row, a delimiter row and three body rows of four cells, which parses as one table

### Requirement: Choosers ask only what a component needs
A component that needs a choice SHALL ask for it in a small chooser: a size grid for tables, a type menu for callouts (Note, Tip, Warning, Danger, Quote), a language list with Other… for code blocks, the link editor for links and note links, the file panel for images and files, and the shared date picker for dates. Cancelling a chooser SHALL insert nothing.

#### Scenario: Cancel inserts nothing
- **WHEN** the owner chooses Insert › Callout and presses Escape in the type menu
- **THEN** the note's text is unchanged and no Undo is registered

#### Scenario: Custom code language
- **WHEN** the owner types "c++" in Other… for a code block
- **THEN** the info string is `c++`, and a name with a space or a backtick is refused with a line saying which characters are allowed

### Requirement: Link editor
The editor SHALL insert and edit links and note links through a link editor with a Text field and a Target field that searches notes or takes a URL. It SHALL open from Insert, Format, the context menu, and ⌘K with a selection or the caret in a link; otherwise ⌘K SHALL stay the library palette. Done SHALL rewrite only the link's span as one Undo, Remove Link SHALL keep the text, and the editor SHALL never fetch a URL or page title.

#### Scenario: Insert a note link with other words
- **WHEN** the owner selects "the plan", presses ⌘K, chooses the note "Roadmap" and presses Done
- **THEN** the text reads `[[Roadmap|the plan]]` and one Undo restores "the plan"

#### Scenario: Change a link's target
- **GIVEN** the caret is inside `[notes](https://example.com/a)`
- **WHEN** the owner presses ⌘K, changes Target to `https://example.com/b` and presses Done
- **THEN** only the URL changed, and no network request was made

### Requirement: Block kinds without Markdown
The Format menu and a Turn Into submenu of the context menu SHALL change the selected blocks between body text, Heading 1 to 3, bulleted list, numbered list, checklist, quote, callout and code block, rewriting only line markers and fences as one Undo and keeping the content bytes.

#### Scenario: Quote to body text
- **WHEN** three quoted lines are selected and the owner chooses Turn Into › Body Text
- **THEN** the `> ` prefixes are removed, the words are byte-identical, and one Undo restores the quote

### Requirement: Lists without markers
In a list item, Return SHALL start the next item with the same marker, the next number or an empty checkbox; Return on an empty item SHALL end the list; and Tab and Shift-Tab SHALL indent and outdent the item, each as one Undo. These keys SHALL not act in code blocks, front matter, while marked text is composing, or while the completion popover is open, and SHALL never renumber later items.

#### Scenario: Continue and end a list
- **WHEN** the owner types `- [ ] Call Jon`, presses Return, types "Email Cameron", presses Return twice
- **THEN** the text reads `- [ ] Call Jon`, `- [ ] Email Cameron` and an empty line with no marker, and each Return is one Undo

#### Scenario: Not in code
- **WHEN** the caret is at the end of `- item` inside a fenced code block and the owner presses Return
- **THEN** a plain line break is inserted and no marker is added

### Requirement: Component shortcuts in the shortcut table
The editor SHALL bind Body Text ⌃⌥⌘0, Heading 1 to 3 ⌃⌥⌘1 to ⌃⌥⌘3, Numbered List ⇧⌘7, Bulleted List ⇧⌘8, Checklist ⇧⌘9, Quote ⌘', Code Block ⌥⌘C and Table… ⌥⌘T while Notes ship, list them and the in-editor keys (Return, Tab, Shift-Tab, Space, Escape) in the shortcut table, and show them in the menus and the Keyboard Shortcuts sheet. No chord SHALL appear twice in the table or collide with a built menu item.

#### Scenario: Collision check
- **WHEN** `ShortcutCollisionTests` and `LibraryShortcutsTests` run against the built menus with Notes shipping, with and without Calendar
- **THEN** every new chord is present once, owned by `add-notes-live-editing`, and no chord appears twice

### Requirement: Live Preview qualification
Halo SHALL show Live Preview only after a TextKit 2 spike on the real editor and the integrated slice pass the typing gate, keep bytes and caret positions right with CRLF, emoji, combining marks, CJK and right-to-left text, keep IME composition working, and stay on TextKit 2. Otherwise Live Preview SHALL not appear, notes SHALL open in Source, and the table, callout, code, link and image controls SHALL be offered in Reading, editing the same Markdown.

#### Scenario: Spike fails
- **WHEN** the recorded spike disposition is not "qualify"
- **THEN** the view control shows Source and Reading only, Settings › Notes has no "Open notes in" row, and a table in the Reading view still offers its cell editing

#### Scenario: Spike passes
- **WHEN** the spike and the slice 2 typing gate pass and are recorded in design.md
- **THEN** the view control shows Live Preview, Source and Reading, and a note opens in Live Preview by default

### Requirement: Live Preview shows rendered text over the same Markdown
Live Preview SHALL draw the note's own Markdown with syntax hidden: heading markers, emphasis, strike, highlight and code delimiters, link syntax (showing the text), quote prefixes, list markers as bullets, checkboxes as boxes, dividers as rules. Blocks holding the caret or selection SHALL show their markers and an inline element SHALL show its syntax while the caret touches it, never without focus or during a drag. Front matter, HTML, footnotes and malformed syntax SHALL stay literal.

#### Scenario: Reveal at the caret
- **GIVEN** a heading `## Budget` and a paragraph with `**due Friday**`
- **WHEN** the caret moves from the heading into the bold text
- **THEN** the heading draws without `## ` and the bold text shows its `**`, and no edit, save or Undo entry is created

### Requirement: Rendered units
In Live Preview, checkboxes, dividers, tables, images and file chips SHALL be units: never revealed as Markdown, selected as a whole, and deleted as a whole in one Undo. A deletion or selection that would take part of a unit SHALL take all of it.

#### Scenario: Delete a divider whole
- **WHEN** the caret is just after a divider and the owner presses Backspace twice
- **THEN** the first press selects the divider and the second removes its `---` line as one Undo

### Requirement: Presentation never changes the note
Drawing, revealing, view switches, folding, selection and scrolling SHALL NOT change the note's characters, taint runs, dirty state, versions or Undo history. Copy SHALL give Markdown with taint runs as in Source, and Find, completion, outline, dictation, paste and Halo writes SHALL act on the same canonical text and offsets in every editing view.

#### Scenario: Open and close without a version
- **WHEN** a note written before this change is opened in Live Preview, every block is visited with the caret, and the note is closed
- **THEN** the stored bytes are identical and no version was written

#### Scenario: Halo write while open
- **WHEN** Ask or a Today append writes to a note open in Live Preview
- **THEN** the editor reloads the new text, redraws its controls from it and keeps the caret at the nearest valid position

### Requirement: Rendered edits are one Markdown edit each
Every action on a rendered component (insert, Turn Into, list keys, a checkbox toggle, a table edit, a callout type or fold marker, a code language, a link edit, alt text) SHALL be one replacement of the note's Markdown through the editor's edit path, with one named Undo, saved like typing into the note's version history. Bytes outside the replaced range SHALL be unchanged, existing text SHALL keep its taint, and new text SHALL be first-party.

#### Scenario: Undo restores bytes and taint
- **GIVEN** a note with third-party pasted text next to a table
- **WHEN** the owner adds a column to the table and presses ⌘Z
- **THEN** the note's bytes and taint runs equal those before the edit

### Requirement: Tables edited as tables
In Live Preview a GFM table SHALL draw as a grid whose cells are edited in place. Tab and Shift-Tab SHALL move between cells, Tab in the last cell and Return in the last row SHALL add a row, and Escape SHALL leave the table. Buttons, a column menu, the context menu and Format › Table SHALL add and delete rows and columns, set a column's alignment and delete the table. Tables in quotes or lists and tables over 1,000 cells SHALL stay literal.

#### Scenario: Fill a table with the keyboard
- **WHEN** the owner clicks the first header cell of a two-column table and types "Name", Tab, "Owner", Tab, "Halo", Tab, "Cameron"
- **THEN** the table reads with header `Name` and `Owner` and a row `Halo` and `Cameron`, and the lines outside the table are unchanged

#### Scenario: Center a column
- **WHEN** the owner chooses Align Center in the second column's menu
- **THEN** only the delimiter row changes, its second cell to `:---:`, as one Undo

#### Scenario: Write during cell editing
- **WHEN** an Ask write or a rename reloads the note while a cell is being typed in
- **THEN** no typed character is lost and the cell editor shows the cell's current text, or closes when the table is gone

### Requirement: Table edits touch only their rows
Each table change SHALL write only the lines it touches, keeping other spacing, alignment markers and line endings. A typed `|` SHALL be stored as `\|` and a pasted line break SHALL become a space. Typing during one stay in a cell SHALL be one Undo, and every key SHALL be in the note's text before the next save.

#### Scenario: A pipe in a cell
- **WHEN** the owner types `a|b` in a cell
- **THEN** the row holds `a\|b`, the table keeps its column count, and the other rows are byte-identical

### Requirement: Callouts with a type and fold
In Live Preview a callout SHALL draw a head with its type's symbol and a type menu offering Note, Tip, Warning, Danger and Quote, keeping an existing other type as a checked choice. Choosing a type SHALL rewrite only the type word. A fold chevron SHALL fold the body on screen without changing text, and Collapsed by Default, Expanded by Default and None SHALL write or remove Obsidian's `-` or `+` fold marker, each as one Undo; a callout with `-` SHALL start folded in Live Preview and Reading.

#### Scenario: Change a callout type
- **WHEN** the owner picks Warning in the head of `> [!note]`
- **THEN** that line reads `> [!warning]` and the body is unchanged

#### Scenario: Fold on screen only
- **WHEN** the owner clicks the fold chevron of a callout
- **THEN** the body hides, the note's bytes are unchanged and no Undo is registered

### Requirement: Code blocks with a language and Copy
In Live Preview a fenced code block SHALL draw a head with a language pop-up and Copy while the caret is outside it. Choosing a language SHALL rewrite only the info string as one Undo. Copy SHALL put the code's text on the pasteboard without its fences. The code SHALL stay editable text, and placing the caret on a fence SHALL show both fences.

#### Scenario: Change the language
- **WHEN** the owner picks Python in the head of a block fenced with `swift`
- **THEN** only the info string changes to `python`

### Requirement: Inline images and attachments
In Live Preview a local image embed that resolves to a note attachment SHALL draw inline at its natural width capped to the measure, decoded in memory only after `NotesWorkGate` opens. Edit Alt Text… SHALL write the alt text (`![alt](path)`, or `![[name|alt]]` keeping a numeric width part) as one Undo. Another attachment SHALL draw as a file chip with Open. A purged or closed note's image SHALL never draw from a stale decode or cache.

#### Scenario: Alt text
- **WHEN** the owner sets the alt text of `![[chart.png]]` to "Sales by month"
- **THEN** the embed reads `![[chart.png|Sales by month]]` and VoiceOver reads "Sales by month" for the image

#### Scenario: Width kept
- **WHEN** the owner edits the alt text of `![[chart.png|320]]`
- **THEN** the embed keeps `320` as its last part

### Requirement: Components are reachable by keyboard and VoiceOver
Every control drawn in a note SHALL be an accessibility element with a name, value where it has one, and its actions, and every action SHALL also be available from the menu bar, so the keyboard alone reaches all of them. VoiceOver SHALL read table cells by row and header, checkboxes with their state, images by alt text, and callout and code heads by type and language.

#### Scenario: Keyboard only
- **WHEN** the owner adds a table, fills two cells, adds a column, changes a callout's type and sets a code language using only the keyboard
- **THEN** each succeeds through chords, Tab and the Insert and Format menus

### Requirement: Live editing never slows dictation
Live Preview, table editing and component controls SHALL add no work on the dictation path. Background image decoding SHALL wait while `NotesWorkGate` is held, and before slice 4 merges a supplementary `make g0` run with a real `notes-live` load SHALL pass the shared gate on at least 200 ABBA pairs; this run SHALL NOT replace a release G0 condition.

#### Scenario: Dictation while images load
- **WHEN** the owner holds the dictation key while a Live Preview note has undecoded images on screen
- **THEN** no new decode starts until the gate opens, and the decodes resume after it

### Requirement: Obsidian-compatible round trip
An automated test SHALL build notes only through the rendered controls, export them as an Obsidian vault, check the Obsidian syntax forms, import the export into a second library and find zero broken links, zero property type changes and byte-identical bodies. A manual open of the export in Obsidian SHALL be optional and SHALL NOT block a merge.

#### Scenario: Export and import
- **WHEN** `LiveEditingInteropTests` runs in `make test`
- **THEN** every component made through controls is present in the exported Markdown in its Obsidian form, and the re-imported library matches the original
