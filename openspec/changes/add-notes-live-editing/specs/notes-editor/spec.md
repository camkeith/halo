# Spec Delta: notes-editor

## MODIFIED Requirements

### Requirement: Styled source mode and Reading view
A note SHALL offer Source as an editing view and a read-only Reading view of one Markdown text and, once Live Preview qualifies, Live Preview as a second editing view of the same text. Source SHALL keep syntax visible and dimmed and style text by its role. In Source and Live Preview, links SHALL be in ink with an underline (dotted when unresolved), never in an accent or gold color. Once Live Preview qualifies, a note SHALL open in the view set by Settings › Notes "Open notes in" (default Live Preview); before that, in Source. ⇧⌘E SHALL switch between Reading and the note's last editing view, keeping the top block. No switch SHALL change the note's text or taint or add an Undo entry; pending text SHALL be committed at a switch as "Saving versions" requires, so a note without edits gets no new version.

#### Scenario: Switch modes
- **WHEN** the owner presses ⇧⌘E while reading the third heading of a note
- **THEN** the Reading view shows the same heading at the top and the stored body is unchanged

#### Scenario: Return to the last editing view
- **GIVEN** Live Preview has qualified and a note is open in Source because the owner picked Source in its toolbar
- **WHEN** the owner presses ⇧⌘E twice without editing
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
In an `-O` build on the M4 Max, typing on a 50,000-word note SHALL have p95 under 16 ms and p99 under 33 ms per keystroke in Source and in Live Preview (with accepted completion and, once images render, visible local images, against a matched Source arm), measured through viewport layout, styling and display. A Halo write to an open 50,000-word note SHALL hold the editor read-only under 200 ms at p95 in Source and in Live Preview. These tests SHALL run only with `HALO_PERF_TESTS=1`, never in CI.

#### Scenario: Opt-in run
- **WHEN** `HALO_PERF_TESTS=1 swift test -c release --package-path Packages/HaloUI --filter EditorTypingPerformanceTests` runs on an idle M4 Max
- **THEN** it prints p50, p95 and p99 for Source and Live Preview and their matched subsets, and passes only when every one is under 16 ms at p95 and 33 ms at p99

#### Scenario: Missing witness
- **WHEN** the Live Preview arm accepted no completion, showed no decoded image once images render, switched to TextKit 1, or skipped a test
- **THEN** the run fails as invalid

#### Scenario: Default run
- **WHEN** `swift test --package-path Packages/HaloUI` or `make test` runs without `HALO_PERF_TESTS`
- **THEN** `EditorTypingPerformanceTests` and `BusyWindowPerformanceTests` are skipped

### Requirement: Slash commands and the Format menu
The editor SHALL offer slash commands at a line start or after whitespace listing the whole component catalog followed by Insert Template…, and a Format menu with Bold ⌘B, Italic ⌘I, Strikethrough, Highlight, Inline Code, Body Text, Heading 1 to 3, the three lists, Indent, Outdent, Quote, Callout, Code Block, Link… ⌘K and Edit Link…, and, as their slices ship, the Table, Callout Options, Code Block Options and Image submenus. Inline items SHALL wrap or unwrap the selection; block items SHALL change the selected blocks' kind; each SHALL be one Undo, enabled only in an editable note. A slash command whose component needs a choice SHALL keep the typed `/query` until the choice is made, replace it with the component as one Undo, and leave the text exactly as it was, with no Undo entry, when the choice is cancelled.

#### Scenario: Slash command
- **WHEN** the owner types `/check` at the start of a line and presses Return
- **THEN** the line becomes `- [ ] ` with the caret after it

#### Scenario: Slash command with a chooser
- **WHEN** the owner types `/tab`, presses Return, then presses Escape in the size grid
- **THEN** the text still reads `/tab` with the caret after it and no Undo entry was added; choosing a size instead replaces `/tab` with the table as one Undo

#### Scenario: Bold
- **WHEN** the owner selects "word" in a note and presses ⌘B, then ⌘B again
- **THEN** the text reads `**word**` after the first press and `word` after the second, and each is one Undo

#### Scenario: Heading to list
- **WHEN** the caret is in `## Plans` and the owner chooses Format › Bulleted List
- **THEN** the line reads `- Plans`, nothing else in the note changes, and one Undo restores `## Plans`

### Requirement: Find, outline and task boxes
The editor SHALL offer the system find and replace bar from Edit › Find (Find… ⌘F, Find and Replace… ⌥⌘F, Find Next ⌘G, Find Previous ⇧⌘G, and Use Selection for Find without a chord, because ⌘E is Correct Dictation), an outline of headings, and task boxes that toggle as an undoable edit of one character on a click in Source, Live Preview and Reading, and on Space in Live Preview when the selection is exactly the box. In Live Preview, Find SHALL act on the stored text: a match in an emphasis, code span or tag SHALL reveal it, a match in a link's hidden target SHALL select the whole link, a match inside a block marker or a unit's syntax SHALL select that whole marker or unit, a match in a table cell SHALL open the cell editor with the match selected, and a match in a folded callout SHALL unfold it on screen.

#### Scenario: Find in a note
- **WHEN** the owner presses ⌘F with the caret in a note
- **THEN** the find bar opens above the note's text

#### Scenario: Toggle by keyboard
- **GIVEN** Live Preview shows `- [ ] Call Jon` as a checkbox
- **WHEN** the caret is at the start of "Call Jon" and the owner presses Shift-Left Arrow, then Space
- **THEN** the text reads `- [x] Call Jon`, only that character changed, and one Undo restores it

#### Scenario: Find in a table cell
- **GIVEN** Live Preview shows a table whose cell holds "Cameron"
- **WHEN** the owner finds "Cameron"
- **THEN** the cell editor opens on that cell with "Cameron" selected and the note's text is unchanged

### Requirement: Following links
In the Reading view a single click SHALL follow a link. In Source and Live Preview a click SHALL only place the caret, and ⌘-click, or ⌘⏎ with the caret inside a link, SHALL follow it. Following a note link SHALL push the target note onto the library's navigation stack, scrolled to its anchor when present, and ⌘[ or Back SHALL return to the source note at its previous scroll position.

#### Scenario: Follow then Back
- **WHEN** the owner ⌘-clicks `[[B#Budget]]` in note A and then presses ⌘[
- **THEN** B opens scrolled to its "Budget" heading, and ⌘[ shows A again at the scroll position it had

### Requirement: Remote images only on a click
Nothing rendered in a note SHALL fetch a remote resource without a click. In Reading a remote `https` image SHALL show "Load image" and "Leaves this Mac: <host>", and a note with two or more SHALL offer "Load All (n)"; in a third-party or mixed run, Load and Load All SHALL ask first. In Live Preview a remote `https` image SHALL show an inert placeholder naming its host with "Show in Reading View", which only switches views. An `http` image SHALL be shown as a browser link and never loaded.

#### Scenario: Remote image in an opened note
- **WHEN** a note containing `![](https://img.example/a.png)` is opened in the Reading view or Live Preview, scrolled, and switched between views, and no Load button is pressed
- **THEN** the image loader is never called

#### Scenario: Tainted remote image
- **WHEN** the owner presses Load on a remote image inside pasted text
- **THEN** a confirmation names the host before any request is made

#### Scenario: Load All in a mixed run
- **WHEN** the owner presses Load All in a note whose remote images sit in a mixed run of typed and pasted text
- **THEN** one confirmation names every host before any request is made

#### Scenario: Remote image redirects
- **WHEN** a requested remote image returns a redirect
- **THEN** Halo follows only an HTTPS destination and removes `Referer`, `Cookie` and `Authorization` from each followed request

#### Scenario: Plain-http image
- **WHEN** a note contains `![](http://img.example/a.png)`
- **THEN** the Reading view and Live Preview show a link that opens the browser and offer no Load control

## ADDED Requirements

### Requirement: One component catalog on every insert surface
The editor SHALL insert every component from one catalog: body text, Heading 1 to 3, bulleted, numbered and checklist lists, quote, callout, code block, table, divider, link, note link, image or PDF, date, today's date and the current time. The "/" menu, an Insert menu between Edit and Format, the block "+", the context menu's Insert submenu and the plus picker's Blocks section SHALL list it in the same order, followed only by named extras. No surface SHALL need typed Markdown.

#### Scenario: Same list everywhere
- **WHEN** the catalog's items are read from the "/" menu, the Insert menu, the block "+" menu, the context menu and the plus picker, with each surface's named extras removed
- **THEN** all five list the same components, compared by component id rather than title, in the same order, and no other row remains

#### Scenario: Block plus inserts after its block
- **GIVEN** the pointer is over the paragraph "Plans for Jon"
- **WHEN** the owner clicks its "+" and chooses Checklist
- **THEN** a blank line and a new line `- [ ] ` follow that paragraph with the caret after it, and the paragraph is unchanged

### Requirement: Block plus button placement
The block "+" SHALL be one button in a leading gutter left of the margin rule's column. It SHALL never cover the "Text you didn't write in Halo" rule and SHALL add no character to the note. The note's text SHALL stay aligned with its title in every view.

#### Scenario: Plus beside pasted text
- **GIVEN** the caret is in a pasted paragraph that shows the margin rule
- **WHEN** the pointer rests over that paragraph
- **THEN** the "+" shows beside it and the rule stays fully visible

### Requirement: Block plus follows the pointer
The block "+" SHALL sit beside the block at the pointer's height (gutter included) while the pointer is over the text view, keep its block while the pointer is over the button, and otherwise sit beside the caret's block. It SHALL hide on a keystroke until the pointer moves and SHALL be out of the accessibility tree while hidden.

#### Scenario: Reaching the plus
- **GIVEN** the pointer is over the paragraph "Plans for Jon" and the caret is in another block
- **WHEN** the owner moves the pointer left onto the "+"
- **THEN** the "+" stays beside "Plans for Jon"

### Requirement: Inline items from the block plus
An inline item chosen from the block "+" SHALL go at the caret only when the button is beside the caret's block and that block is not front matter or a code block; otherwise it SHALL go on a new line where a block component from the "+" goes, so nothing from the "+" is written inside front matter or a code block.

#### Scenario: Note link from the plus beside a code block
- **GIVEN** the caret is on a line inside a fenced code block in Source and the pointer is outside the text view, so the "+" sits beside that code block
- **WHEN** the owner chooses Note Link… from the "+" and links "Roadmap"
- **THEN** `[[Roadmap]]` is on a new body line after the closing fence, with a blank line between them, and the code block is unchanged

### Requirement: Components write Obsidian-compatible Halo Markdown
Each component SHALL write the Halo Markdown form Obsidian reads: `#` headings, `- `, `1. ` and `- [ ] ` items, `> ` quotes, `> [!type]` callouts, fences with the language as info string, GFM tables with outer pipes, `---` dividers, `[text](url)`, `[[Title]]` or `[[Title|text]]`, `![[name]]` and daily note links for dates. A block component SHALL sit on its own line, with a blank line beside every neighbor line that is not blank except an item of its own list, and SHALL parse back as itself.

#### Scenario: Divider under a paragraph
- **WHEN** the owner inserts a divider with the caret at the end of the paragraph "Done", the note's last line
- **THEN** the text reads "Done", a blank line, `---`, a blank line and an empty last line with the caret, and the paragraph does not become a heading

#### Scenario: Divider as the first line
- **WHEN** the owner inserts a divider in an empty note, types a paragraph after it, and inserts a second divider after that paragraph
- **THEN** the note starts with an empty line before the first `---`, and it parses as a rule, a paragraph and a rule with no front matter

#### Scenario: Code block with a language
- **WHEN** the owner chooses Insert › Code Block and picks Swift
- **THEN** the note gains a fence with the info string `swift`, an empty line with the caret on it, and a closing fence

#### Scenario: Table of a chosen size
- **WHEN** the owner chooses Table and picks 4 columns by 3 rows in the size grid
- **THEN** the note gains a GFM table with a header row, a delimiter row and three body rows of four cells, which parses as one table

#### Scenario: Table under a table
- **GIVEN** a note in Source ends with a table's last row and a line break, with the caret on the empty last line
- **WHEN** the owner chooses Insert › Table and picks 2 columns by 1 row
- **THEN** a blank line separates the two tables, and the note parses as two tables

### Requirement: Block components with a selection
With a selection, a block component from a caret surface SHALL go where a bare caret on the last line the selection touches puts it and SHALL keep the selected text. A non-empty selection that ends exactly at a line's start SHALL not touch that line.

#### Scenario: Table with a selection
- **GIVEN** "Plans" is selected in the paragraph "Plans for Q3"
- **WHEN** the owner chooses Insert › Table and picks 2 columns by 1 row
- **THEN** the paragraph still reads "Plans for Q3", a blank line and the table follow it, and the caret is in the table

### Requirement: Block components from a caret inside a line
A block component from a caret surface SHALL go at the first boundary after the line with a bare caret, wherever in it the caret sits: before a list item in column 0, before a line typed with Return that begins with a letter, before any other block not indented under a list item, or at the note's end. It SHALL take the caret's line when it is blank or only a marker, no front matter or code fence is open at it, and the next non-blank line is at a boundary.

#### Scenario: Table from the middle of a line
- **GIVEN** the caret is between "Plans" and " for Q3" in the paragraph "Plans for Q3"
- **WHEN** the owner chooses Insert › Table and picks 2 columns by 1 row
- **THEN** the paragraph still reads "Plans for Q3", a blank line and the table follow it, and the caret is in the table

### Requirement: Lines typed with Return that stay together
A line typed with Return that begins with a letter SHALL not be a boundary when it would read as a table's header row, when the line above it ends in `\`, when emphasis, a code span, or a link or note link runs across the line break, or when the paragraph carries a block ID.

#### Scenario: Table from a line inside bold text
- **GIVEN** the paragraph `**Q3`, `plans**`, joined by a soft break, with the caret in "Q3"
- **WHEN** the owner chooses Insert › Table and picks 2 columns by 1 row
- **THEN** a blank line and the table follow `plans**`, and "Q3 plans" is still bold

### Requirement: Block components from a slash command
A block component from "/" SHALL go where a block component from a caret at the query's start goes in the note with the `/query` characters removed, the note as it was when "/" was typed, so it matches Insert from the same caret. When the line is not taken, only the query's characters SHALL be removed and the line SHALL be kept.

#### Scenario: Slash command with text after it
- **GIVEN** the note's last line reads `Plans /divider for Q3` with the caret after `/divider`
- **WHEN** the owner presses Return
- **THEN** the line reads `Plans  for Q3`, followed by a blank line, `---`, a blank line and an empty line with the caret, and one Undo restores the line as typed

#### Scenario: Slash command on an empty line above a numbered item
- **GIVEN** the paragraph `Intro`, a blank line and the list item `2. Call Jon`, with `/table` typed on the blank line and the caret after it
- **WHEN** the owner presses Return and picks 2 columns by 1 row
- **THEN** the text reads `Intro`, a blank line, the table, a blank line and `2. Call Jon`, still a list item, as Insert › Table from that empty line gives

### Requirement: A list marker typed before a slash command
When removing a `/query` leaves a line holding only a list marker that reads as part of the paragraph line directly above it, the same edit SHALL add a blank line above the marker, and the place SHALL be decided on that text, so the marker stays a list item and the paragraph keeps its kind.

#### Scenario: Slash command after a marker under a paragraph
- **GIVEN** in Source the note ends with `Plans` and, on the next line, `- /table` with the caret after `/table`
- **WHEN** the owner presses Return and picks 2 columns by 1 row
- **THEN** the text reads `Plans`, a blank line, the table, a blank line and an empty last line, and `Plans` is still a paragraph

### Requirement: Block components keep the blocks around them
Because a block component from a caret surface, the block "+" and "/", measured against the note with the query removed, goes only at a boundary, no other line SHALL change its block kind, its list depth or the item it is nested under: a setext heading SHALL keep its underline, a list item its nested, indented and lazy lines, a quote or callout its body, and an emphasis, code span or link its text.

#### Scenario: Table from a list item with nested items
- **GIVEN** the list `- a`, `  - a1`, `- b` with the caret in "a"
- **WHEN** the owner chooses Insert › Table and picks 2 columns by 1 row
- **THEN** the text reads `- a`, `  - a1`, a blank line, the table, a blank line and `- b`, and `- a1` is still nested under "a"

#### Scenario: Table from a list item holding a quote
- **GIVEN** the list `- a`, `  > quoted`, `  - a1`, `- b` with the caret in "a"
- **WHEN** the owner chooses Insert › Table and picks 2 columns by 1 row
- **THEN** the table follows `  - a1` with a blank line on each side, the quote and `- a1` are still inside item "a", and `- b` is a top-level item

#### Scenario: Checklist item from a parent item
- **GIVEN** the list `- a`, `  - a1` with the caret in "a"
- **WHEN** the owner chooses Insert › Checklist
- **THEN** the text reads `- a`, `  - a1`, `- [ ] ` with the caret after the box, `- a1` is still nested under "a", and it parses as one list

#### Scenario: Table from a two-line heading
- **GIVEN** the lines `Plans`, `Next`, `===` with the caret in "Plans"
- **WHEN** the owner chooses Insert › Table and picks 2 columns by 1 row
- **THEN** a blank line and the table follow `===`, and "Plans Next" is still one level 1 heading

#### Scenario: Table from a callout's title
- **GIVEN** the callout `> [!tip] Before you ship`, `> Run the tests` with the caret in its title
- **WHEN** the owner chooses Insert › Table and picks 2 columns by 1 row
- **THEN** a blank line and the table follow `> Run the tests`, and the callout keeps its title and its body

#### Scenario: Body text between lines typed with Return
- **GIVEN** the paragraph `Plans`, `Next`, joined by a soft break, with the caret in "Plans"
- **WHEN** the owner chooses Insert › Body Text and types "Call Jon"
- **THEN** the text reads `Plans`, a blank line, `Call Jon`, a blank line and `Next`, and it parses as three paragraphs

#### Scenario: Table from a line above a numbered line
- **GIVEN** the paragraph `Plans`, `2. Call Jon`, joined by a soft break, with the caret in "Plans"
- **WHEN** the owner chooses Insert › Table and picks 2 columns by 1 row
- **THEN** a blank line and the table follow `2. Call Jon`, and `2. Call Jon` is still part of the paragraph, not a list

### Requirement: Inserted blocks come into view
Because a block component can land below the caret's line, the view SHALL scroll the component's caret into view after the insert, and VoiceOver SHALL hear which component was inserted, an image or a PDF by its type. A file stored after the person moved the caret elsewhere SHALL move neither the view nor the selection, and SHALL still be announced.

#### Scenario: Table inserted below the visible lines
- **GIVEN** the caret is in a top-level list item whose nested items reach below the visible lines
- **WHEN** the owner chooses Insert › Table and picks 2 columns by 1 row
- **THEN** the table goes after the item's last nested line, the view scrolls so the caret in the table is visible, and VoiceOver hears "Table inserted"

#### Scenario: Image stored after the caret moved
- **GIVEN** the owner chose Insert › Image or PDF… in "Plans", picked `chart.png`, and clicked in another paragraph
- **WHEN** the file is stored
- **THEN** the embed goes after "Plans", the view and the selection stay where they were, and VoiceOver hears "Image inserted"

### Requirement: Blocks inserted after a list item
A list or checklist item inserted after a list item of its own kind SHALL follow that item's last nested or continuation line as the list's next item, with no blank line. Any other block inserted after a list item SHALL get a blank line before it, and before a following item, so it never becomes the item's continuation.

#### Scenario: Table from the plus beside a list item
- **WHEN** the owner inserts a table from the "+" beside `- a` in the list `- a`, `- b`
- **THEN** the text reads `- a`, a blank line, the table, a blank line and `- b`, and it parses as a list, a table and a list

#### Scenario: Table on an empty item in the middle of a list
- **GIVEN** the list `- a`, `- `, `- b` with the caret on the empty item
- **WHEN** the owner chooses Insert › Table and picks 2 columns by 1 row
- **THEN** the empty item is replaced: the text reads `- a`, a blank line, the table, a blank line and `- b`

### Requirement: Blocks inserted at the end of a note
A code block, table, quote, callout, divider, image or file chip inserted at the end of a note SHALL be followed by a blank line and an empty last line, so text typed after it starts a paragraph. A divider, image or file chip inserted anywhere SHALL leave the caret on an empty line after it that starts a paragraph of its own, and no insertion SHALL make the note's start read as front matter where it did not, so a divider is never written as a note's first line or as the fence below one.

#### Scenario: Callout at the end of a note
- **WHEN** the owner inserts a callout with the caret on the note's last line
- **THEN** the callout is followed by a blank line and an empty last line, and text typed on that line is a paragraph outside the callout

#### Scenario: Divider at the end of a note
- **GIVEN** Live Preview shows a note whose last line is the paragraph "Done"
- **WHEN** the owner inserts a divider from the "+" beside "Done" and types "Next"
- **THEN** the text reads "Done", a blank line, `---`, a blank line and `Next`, and "Next" is a paragraph after the rule

#### Scenario: Divider below a divider that starts the note
- **GIVEN** a note whose text is `---`, a blank line and `Plans`, with no other `---` or `...` line
- **WHEN** the owner inserts a divider after "Plans"
- **THEN** the same edit adds an empty first line, the text reads an empty line, `---`, a blank line, `Plans`, a blank line, `---`, a blank line and an empty last line, it parses as a rule, a paragraph and a rule with no front matter, and one Undo restores the original text

### Requirement: Image or PDF from a menu
Outside front matter, code blocks and tables, Image or PDF… from the "/" menu, the Insert menu, the block "+", the context menu or the plus picker SHALL place the embed as a block where any block component from that surface goes, decided when the embed is written after the file is stored, with the blank lines and the empty line that units get.

#### Scenario: Image at the end of a paragraph
- **WHEN** the caret is at the end of "Done", the note's last line, and the owner chooses Insert › Image or PDF… and picks `chart.png`
- **THEN** the text reads "Done", a blank line, `![[chart.png]]`, a blank line and an empty last line with the caret, and one Undo restores "Done" alone

### Requirement: Image or PDF placement follows edits
The place an Image or PDF… embed goes SHALL follow every edit made from the moment the file panel opens until the embed is written, a Halo write included, and an empty line at its place that a block component would take, beside the "+" or at the caret, SHALL be reused for it. The caret SHALL move to the line after the embed only when the selection is still where the choice left it; otherwise the owner's selection SHALL stay where it is.

#### Scenario: Typing elsewhere while the file is stored
- **GIVEN** the owner chose Image or PDF… from the "+" beside "Plans" and picked a file
- **WHEN** the owner types "Call Jon" in another paragraph before the file is stored
- **THEN** the embed lands after "Plans" and the caret stays after "Call Jon"

#### Scenario: Halo write elsewhere while the file is stored
- **GIVEN** the owner chose Image or PDF… from the "+" beside "Plans" and picked a file
- **WHEN** a Halo write changes another paragraph before the file is stored
- **THEN** the embed lands after "Plans" in the written text, and one Undo removes only the embed and its added lines

### Requirement: Image or PDF placement when its place changed
When the embed is written, a place that has come to sit in front matter, a code block or a table's lines SHALL put the embed after that block, as the block "+" would. When an edit removed the place, the note SHALL be unchanged, the stored attachment SHALL be discarded, and a caption SHALL ask the owner to choose the file again.

#### Scenario: Halo write over the place
- **GIVEN** the owner chose Image or PDF… from the "+" beside "Plans" and picked a file
- **WHEN** a Halo write deletes the paragraph "Plans" and the blank line after it before the file is stored
- **THEN** the note reads as the write left it, no Undo is added, and the caption says "The note changed where the file was going, so Halo didn't add it. Choose it again."

### Requirement: Image or PDF placement after a block
For the block "+", the place SHALL be the end of its block, kept by edits to the block's words and by text added at that end.

#### Scenario: Halo write that keeps the place
- **GIVEN** the owner chose Image or PDF… from the "+" beside "Plans" and picked a file
- **WHEN** a Halo write replaces "Plans" with "Goals" before the file is stored
- **THEN** the embed lands after "Goals"

### Requirement: No component inside front matter, a code block or a table
A block component SHALL never be placed inside front matter, a code block or a table's lines. While the caret, or any line a selection touches, is in one of them, the Insert menu, the "/" menu, the context menu's Insert and the plus picker SHALL offer no block component, Image or PDF… and Template… included. The block "+" SHALL place a block after its block there too.

#### Scenario: Caret in a table row in Source
- **GIVEN** the caret is in a body row of a table in Source
- **WHEN** the owner opens the Insert menu, then types "/" in the row
- **THEN** in both, Table, Divider, Image or PDF…, Template… and every other block component are disabled or not listed, Today's Date is available, a disabled item's tooltip reads "Move out of the table to add this. The + beside the table adds it after the table." and its accessibility help "Move out of the table to add this.", and the table is unchanged apart from the typed `/`

#### Scenario: Template from inside a line
- **GIVEN** the caret is between `Plans` and ` for Q3` in a paragraph
- **WHEN** the owner chooses Insert › Template… and a template that starts with `## {{title}}`
- **THEN** the template goes after that paragraph with a blank line before it, `Plans for Q3` unchanged and still a paragraph, and one Undo "Insert Template" removes it

### Requirement: Disabled insert items say why
An insert item that is off because of where the caret is SHALL say why in its tooltip and, when the block "+" lists that item, that the "+" adds it after that block; its accessibility help SHALL say only why it is off.

#### Scenario: Help in front matter
- **GIVEN** the caret is in a note's front matter in Source
- **WHEN** the owner points at the disabled Insert › Table item, then VoiceOver reads it
- **THEN** the tooltip reads "Move out of the properties to add this. The + beside the properties adds it after the properties." and the accessibility help reads "Move out of the properties to add this."

#### Scenario: Help on Template…
- **GIVEN** the caret is in a body row of a table in Source
- **WHEN** the owner points at the disabled Insert › Template… item
- **THEN** its tooltip reads only "Move out of the table to add this.", because the "+" has no Template… item

### Requirement: Only plain text in front matter and code
In front matter and a code block, the insert surfaces SHALL also offer no item that writes link syntax (Link…, Note Link…, Date…, and the plus picker's Related, Recent and Results rows), only Today's Date and Current Time, and the "/" menu SHALL stay closed there, as it is today.

#### Scenario: Caret in a code block
- **GIVEN** the caret is on a line inside a fenced code block in Source
- **WHEN** the owner opens the Insert menu
- **THEN** Table, Divider, Link…, Note Link… and Date… are disabled with help that names the code block, Current Time is available, and the code block is unchanged

### Requirement: Inline items in a table row
In a table's lines the inline items and the plus picker's note rows SHALL stay available, and every `|` they write there SHALL be stored as `\|`, so the row keeps its cell count and a note link with display text reads as one link wherever the note is read: drawn, followed and opened in the link editor.

#### Scenario: Note link in a table row
- **GIVEN** the caret is in a body row of a table in Source, in its second column
- **WHEN** the owner inserts a note link to "Roadmap" with the text "the plan" from Insert › Note Link…
- **THEN** the cell holds `[[Roadmap\|the plan]]`, the row keeps its cell count, and the note reads one link to "Roadmap" showing "the plan"

#### Scenario: Follow and edit a note link in a table row
- **GIVEN** a body row of a table in Source holds `[[Roadmap\|the plan]]` and the caret is in that link
- **WHEN** the owner presses ⌘↩, goes Back, then presses ⌘K, changes Text to "our plan" and presses Done
- **THEN** ⌘↩ opened the note "Roadmap", the link editor showed Target "Roadmap" and Text "the plan", and the row holds `[[Roadmap\|our plan]]` with its cell count kept

### Requirement: Image or PDF as one Undo
The embed, its added lines and the removal of a `/query` SHALL be one Undo named "Insert Image or PDF". The embed SHALL keep its third-party run and the added lines SHALL be first-party. Cancelling the file panel SHALL change nothing and register no Undo. A `/query` SHALL be left as typed only when the embed is moved after front matter, a code block or a table, or when the query was changed before the embed was written; otherwise it SHALL be removed in the same edit.

#### Scenario: Image from a slash command
- **WHEN** the owner types `/image`, presses Return, picks a file and then presses ⌘Z
- **THEN** the embed replaced `/image`, and the Undo restores `/image` with nothing else changed

#### Scenario: Image from a slash command inside a line
- **GIVEN** the note ends with the paragraph `Plans /image for Q3`, `Call Jon`, joined by a soft break, with the caret after `/image`
- **WHEN** the owner presses Return, picks `chart.png` and then presses ⌘Z
- **THEN** before the Undo the text read `Plans  for Q3`, a blank line, `![[chart.png]]`, a blank line, an empty line with the caret, a blank line and `Call Jon`, and the Undo restores `Plans /image for Q3` with nothing else changed

### Requirement: Choosers ask only what a component needs
A component that needs a choice SHALL ask for it in a small chooser: a size grid for tables, a type menu for callouts (Note, Tip, Warning, Danger, Quote), a language list with Other… for code blocks, the link editor for links and note links, the file panel for images and PDFs, and the shared date picker for dates. Choosers SHALL take key, commit on Return, close on Escape or ⌘W, and return focus to the note at its caret. Cancelling a chooser SHALL insert nothing and register no Undo.

#### Scenario: Cancel inserts nothing
- **WHEN** the owner chooses Insert › Callout and presses Escape in the type menu
- **THEN** the note's text is unchanged, no Undo is registered and typing continues in the note at the caret

#### Scenario: Custom code language
- **WHEN** the owner types "c++" in Other… for a code block
- **THEN** the info string is `c++`, and a name with a space or a backtick is refused with a line saying which characters are allowed

### Requirement: Link editor
The editor SHALL insert and edit links and note links through a link editor with a labelled Text field and a labelled Target field that searches notes or takes a URL. It SHALL open from Insert, Format, the context menu, and ⌘K with a selection or the caret in a link; otherwise ⌘K SHALL stay the library palette. Done SHALL rewrite only the link's span as one Undo, Remove Link SHALL keep the text, and the editor SHALL never fetch a URL or page title.

#### Scenario: Insert a note link with other words
- **WHEN** the owner selects "the plan", presses ⌘K, chooses the note "Roadmap" and presses Done
- **THEN** the text reads `[[Roadmap|the plan]]` and one Undo restores "the plan"

#### Scenario: Change a link's target
- **GIVEN** the caret is inside `[notes](https://example.com/a)`
- **WHEN** the owner presses ⌘K, changes Target to `https://example.com/b` and presses Done
- **THEN** only the URL changed, and no network request was made

### Requirement: Date links
For a link to a daily note, the link editor SHALL offer the shared date picker, so the date can be chosen again, and a new date SHALL rewrite only the link's target as one Undo.

#### Scenario: Change a date link
- **GIVEN** a link to the daily note of 18 December 2026 that Date… inserted
- **WHEN** the owner presses ⌘K with the caret in it, picks 19 December in the date picker and presses Done
- **THEN** only the link's target changed, to the daily note of 19 December 2026

### Requirement: Link editor escaping
The link editor SHALL escape what the owner types so the result parses back as one link: brackets and backslashes in the text, a URL with spaces or unbalanced parentheses in the `<...>` form, and a note link whose title or text cannot be a wikilink as a `halo:` link. Open on a web URL SHALL say it opens the browser.

#### Scenario: Brackets in the link text
- **WHEN** the owner sets the Text of a web link to "plan [draft]"
- **THEN** the note reads `[plan \[draft\]](url)` and it parses as one link with the text "plan [draft]"

### Requirement: Block kinds without Markdown
The Format menu and a Turn Into submenu of the context menu SHALL change the selected blocks between body text, Heading 1 to 3, bulleted list, numbered list, checklist, quote, callout and code block as one Undo, keeping the content's characters. Quote and callout over several paragraphs SHALL stay one block.

#### Scenario: Quote to body text
- **WHEN** three quoted lines are selected and the owner chooses Turn Into › Body Text
- **THEN** the `> ` prefixes are removed, the words are byte-identical, and one Undo restores the quote

#### Scenario: Three paragraphs into one callout
- **WHEN** three paragraphs separated by blank lines are selected and the owner chooses Turn Into › Callout
- **THEN** the result parses as one callout holding three paragraphs

#### Scenario: Code block with a blank line
- **GIVEN** a fenced code block whose code holds a blank line
- **WHEN** the caret is on its second half and the owner chooses Format › Body Text
- **THEN** both fences are removed, every code line is kept byte for byte, and no fence is left open

#### Scenario: Raw HTML stays as written
- **WHEN** the caret is in a raw HTML block, at the top level or inside a quote, callout or list, and the owner opens Format
- **THEN** the block kind items and Turn Into are disabled, and their help reads "Halo keeps HTML as you wrote it, so it doesn't change this block."

### Requirement: Block kinds on an empty line
On an empty line outside every block, a block kind in Turn Into and Format SHALL write the kind's empty block where Insert puts it, with the caret in it. A quote line with no words SHALL become the kind as a line with words does, and a callout with no words SHALL become the kind's empty block. No kind SHALL be on and do nothing there, except Body Text on an empty line that stands apart already.

#### Scenario: Heading on an empty line
- **WHEN** the caret is on the last, empty line of `Intro`, a blank line and an empty line, and the owner chooses Format › Heading 1
- **THEN** the text reads `Intro`, a blank line and `# ` with the caret after it, and one Undo restores the empty line

#### Scenario: Checklist under a list
- **WHEN** the caret is on the empty line right under `- a` and the owner chooses Format › Checklist
- **THEN** the text reads `- a` and `- [ ] `, one list, with the caret in the new item

#### Scenario: An empty callout to a heading
- **WHEN** the caret is on the head line of `> [!note]`, `> ` and the owner chooses Turn Into › Heading 1
- **THEN** the text reads `# ` with the caret after it

### Requirement: Kind changes keep the words
A heading made from a paragraph of several lines SHALL join its lines with spaces, dropping any hard line break markup at their ends, and a heading that becomes body text SHALL be a paragraph of its own.

#### Scenario: Lines into one heading
- **WHEN** the paragraph `Plans for` (with two trailing spaces) and `Jon` is selected and the owner chooses Turn Into › Heading 2
- **THEN** the text reads `## Plans for Jon`

### Requirement: Kind changes on a callout
Body Text on a callout with a title SHALL keep the title as its first paragraph. Turn Into another kind on a callout SHALL first do the same, dropping a head line without a title, and then apply the chosen kind, so a list inside becomes items of that kind; Quote SHALL keep the callout's lines quoted as they are.

#### Scenario: Callout with a title to body text
- **WHEN** the caret is in the callout `> [!tip] Before you ship`, `> Run the tests` and the owner chooses Turn Into › Body Text
- **THEN** the text reads `Before you ship`, a blank line and `Run the tests`, which parse as two paragraphs

#### Scenario: Callout to quote
- **WHEN** the caret is in the callout `> [!tip] Before you ship`, `> Run the tests` and the owner chooses Turn Into › Quote
- **THEN** the text reads `> Before you ship`, `>` and `> Run the tests`, which parse as one quote holding two paragraphs

#### Scenario: Callout with a list to checklist
- **WHEN** the caret is on the head line of the callout `> [!note]`, `> - a`, `> - b` and the owner chooses Turn Into › Checklist
- **THEN** the text reads `- [ ] a` and `- [ ] b`, and Turn Into › Quote there gives the quote `> - a`, `> - b` instead

### Requirement: Nested code and HTML stay as written
Turn Into and Format's block items SHALL be off, with their reason in their help, wherever the change would rewrite a line of raw HTML at any depth, a line of code inside a quote, callout or list, or a line of indented code at the top level, or would make raw HTML or such code outside the changed lines read differently.

#### Scenario: Code in a callout stays as written
- **GIVEN** the callout `> [!tip]` holding a fenced code block
- **WHEN** the caret is on its head line and the owner opens Format
- **THEN** the block kind items and Turn Into are disabled, their help reads "Halo keeps code in a quote, callout or list as you wrote it, so it doesn't change this block.", and Heading 1 changes nothing

#### Scenario: A fence that only its item closes
- **GIVEN** the item `- a` with an opening fence and `x` under it, never closed, then a blank line and `After`
- **WHEN** the caret is on `- a` and the owner opens Format
- **THEN** the block kind items and Turn Into are disabled with the code's reason, because out of the item the fence would take in `After`

### Requirement: Lines Halo cannot move evenly stay as written
Turn Into and Format's block items SHALL be off, with their reason in their help, wherever the change would move a line whose whitespace before its content holds a tab, because a tab's width is its distance to the next tab stop, and on a list item with lines nested in it that shares its line with the quote, callout or item around it, because Halo reads a line's first marker alone.

#### Scenario: A tab under an item stays as written
- **GIVEN** the item `- a` with a fenced code block under it indented with two spaces and a tab
- **WHEN** the caret is on `- a` and the owner opens Format
- **THEN** the block kind items and Turn Into are disabled and their help names the code, or the tab when no code or HTML is there: "Halo keeps lines indented with a tab as you wrote them, so it doesn't change this block."

#### Scenario: A list item in a quote with lines under it
- **GIVEN** the quote `> - item`, `>` and `>       code`
- **WHEN** the caret is on `> - item` and the owner opens Format
- **THEN** the block kind items and Turn Into are disabled, their help reads "Halo keeps the lines under an item in a quote or list as you wrote them, so it doesn't change this block.", and Heading 1 changes nothing

#### Scenario: Checklist over lines indented with a tab
- **WHEN** the caret is on `- a` above a nested item, or above code, indented with tabs and the owner chooses Format › Checklist
- **THEN** the line reads `- [ ] a` and the lines under it are unchanged, because the box moves no line

### Requirement: Lines below keep their reading
A block kind in Turn Into and Format SHALL be off, with its reason in its help, wherever it would make a line below the changed lines read as code or as part of another block, or, but for Code Block, a changed line read as code, and SHALL leave the kinds that would not on. A heading, quote, callout or code block is written at the line's start and ends the list around it, so it meets this most.

#### Scenario: Heading on a deeply nested item
- **GIVEN** the list `- a`, `    - b`, `    - c`, its nested items indented four spaces or a tab
- **WHEN** the caret is on "b" and the owner opens Format
- **THEN** Heading 1 to 3, Quote, Callout and Code Block are disabled, their help reads "The lines below would read differently after this change. Outdent them first.", and Body Text and the list kinds still act

#### Scenario: Body Text on an item nested with a tab in a quote
- **GIVEN** the quote `> - a`, `> ` with a tab and `- b`
- **WHEN** the caret is on "b" and the owner opens Format
- **THEN** Body Text and Quote are disabled with their reason, because without the `> ` the tab would make "- b" code

#### Scenario: Heading on an item nested two spaces
- **WHEN** the caret is on "b" of `- a`, `  - b`, `  - c` and the owner chooses Heading 1
- **THEN** the text reads `- a`, `# b`, `  - c`, and "c" is still a list item

### Requirement: Block changes keep their parse
Every change of a line's marker (Turn Into, Format, Backspace, forward Delete, Return on an empty item or quote line) SHALL rewrite only line markers, fences, the blank lines that stop a neighbor from absorbing the edited lines or being changed by them, the indent of an item's nested lines (one level out when it leaves its list, else by the width its new marker adds or takes), and, where a requirement here says so, the line breaks it joins, so the result parses as the intended blocks.

#### Scenario: Middle item to body text
- **WHEN** the caret is in `- b` of the list `- a`, `- b`, `- c` and the owner chooses Turn Into › Body Text
- **THEN** the text reads `- a`, a blank line, `b`, a blank line and `- c`, and it parses as a list, a paragraph and a list

#### Scenario: Middle item with a child to body text
- **WHEN** the caret is in `- b` of the list `- a`, `- b`, `  - b1`, `- c` and the owner chooses Turn Into › Body Text
- **THEN** the text reads `- a`, a blank line, `b`, a blank line, `- b1` and `- c`, and it parses as a list, a paragraph and a list of two items

#### Scenario: Numbered List on an item with a child
- **WHEN** the caret is in `- a` of `- a`, `  - b` and the owner chooses Turn Into › Numbered List
- **THEN** the text reads `1. a` and `   - b`, which parse as one numbered item holding a bulleted list, and over both lines it reads `1. a` and `   1. b`, which parse as one numbered item holding a numbered list, because a list kind numbers each depth from one of its own so the nested item still interrupts the line above it

#### Scenario: A nested item to body text
- **WHEN** the caret is in `  - b` of `- a`, `  - b`, `    - b1`, `  - c` and the owner chooses Turn Into › Body Text
- **THEN** the text reads `- a`, a blank line, `  b`, a blank line, `  - b1` and `  - c`, and `b`, `b1` and `c` are still inside item "a"

#### Scenario: Words that would turn into code
- **WHEN** the caret is in `- a` of `- a`, `      more`, which is one paragraph, and the owner chooses Turn Into › Heading 2
- **THEN** the text reads `## a more`, because `more` left under a heading at that indent would read as code

#### Scenario: Two-line heading to a code block
- **WHEN** the caret is in the heading `Plans`, `===` directly above the line `Next` and the owner chooses Turn Into › Code Block with no language
- **THEN** the text reads an opening fence, `Plans`, a closing fence alone on its line and `Next`, which parse as a code block and a paragraph

#### Scenario: Heading under a paragraph to body text
- **WHEN** the caret is in `## Plans` directly under the line `Intro` and the owner chooses Turn Into › Body Text
- **THEN** the text reads `Intro`, a blank line and `Plans`, which parse as two paragraphs

### Requirement: Lists without markers
In a list item, Return SHALL start the next item with the same marker, the next number or an empty checkbox; Return on an empty item SHALL outdent a nested item, and otherwise end the list, or split it when the item is in its middle; and Tab and Shift-Tab SHALL indent and outdent the item by its parent's content offset, each as one Undo. These keys SHALL not act in code blocks, front matter, while marked text is composing, or while the completion popover is open.

#### Scenario: Continue and end a list
- **WHEN** the owner types `- [ ] Call Jon`, presses Return, types "Email Cameron", presses Return twice
- **THEN** the text reads `- [ ] Call Jon`, `- [ ] Email Cameron`, a blank line and an empty line with the caret and no marker, each Return is one Undo, and text typed there is a paragraph after the list

#### Scenario: Not in code
- **WHEN** the caret is at the end of `- item` inside a fenced code block and the owner presses Return
- **THEN** a plain line break is inserted and no marker is added

### Requirement: List keys in lists indented with tabs
Tab, Shift-Tab, and Return and Backspace on an empty item SHALL act in a list indented with tabs as in one indented with spaces, writing the new indent as spaces where a tab left in it would run to another stop. Where that would change code or raw HTML under the item, the key SHALL beep and change nothing, the list's numbers included, except Backspace on an empty item, which SHALL delete one character.

#### Scenario: Shift-Tab on a tab-indented item
- **WHEN** the caret is in "b" of `1. a`, a tab and `1. b`, a tab and `2. c`, `2. d` and the owner presses Shift-Tab
- **THEN** the text reads `1. a`, `2. b`, a tab and `1. c`, `3. d`, and "c" is nested in "b"

#### Scenario: Return on an empty tab-indented item
- **WHEN** the caret is on an empty item indented with a tab under `- a` and the owner presses Return twice
- **THEN** the first Return outdents the empty item to `- ` and the second ends the list

### Requirement: An empty item lets its nested lines out
Return or Backspace that ends an empty item SHALL move the lines nested in it out one level in the same edit, so they read as they did, outside the item. In a quote or callout Return SHALL do the same.

#### Scenario: Return on an empty item with a nested item
- **WHEN** the caret is on the empty item of `- a`, `- `, `  - b`, `- c` and the owner presses Return
- **THEN** the text reads `- a`, a blank line, the caret's empty line, a blank line, `- b` and `- c`, and "b" is no longer inside "a"

### Requirement: Tab with nowhere to indent
Tab on a list item with no earlier sibling to nest under, and Shift-Tab on a top-level item, SHALL change nothing and register no Undo. An item above another block at the same indent, such as a heading or a quote, SHALL NOT count as an earlier sibling. An item of another list kind SHALL count.

#### Scenario: Tab on the first item
- **WHEN** the caret is in the first item of `- a`, `- b` and the owner presses Tab
- **THEN** the note's text is unchanged and no Undo is registered

#### Scenario: Tab on an item under a heading
- **WHEN** the caret is in "b" of `- a`, `# Plans`, `- b` and the owner presses Tab
- **THEN** the note's text is unchanged and no Undo is registered

### Requirement: Numbered lists renumber
When a list key adds, removes, indents or outdents an item of a numbered list that counted up by one, the later items of that list SHALL be renumbered within the same edit. A list split around body text SHALL keep its later numbers, and two halves joined again SHALL be renumbered so the second continues the first when it counted up by one. Paragraphs, pictures and other blocks that an item holds SHALL NOT end its list, whether or not a blank line follows them.

#### Scenario: Return after an item with a picture
- **WHEN** the caret is at the end of "b" of `1. a`, a blank line, `   ![[Photo.png]]`, `2. b`, `3. c` and the owner presses Return, types "x", presses Return and types "y"
- **THEN** the numbered lines read `1. a`, `2. b`, `3. x`, `4. y`, `5. c`

#### Scenario: Numbers follow
- **WHEN** the caret is at the end of the first item of `1. a`, `2. b`, `3. c` and the owner presses Return and types "x"
- **THEN** the list reads `1. a`, `2. x`, `3. b`, `4. c`, nothing outside the list changed, and one Undo for the Return restores the numbers

#### Scenario: Backspace on a middle numbered item
- **GIVEN** Live Preview shows the list `1. a`, `2. b`, `3. c` with the caret before "b"
- **WHEN** the owner presses Backspace
- **THEN** the text reads `1. a`, a blank line, `b`, a blank line and `3. c`, and "b" parses as a paragraph

### Requirement: Items join the list that is there
Where the item above already holds nested items, Tab SHALL put the item at the end of their list, at its column. A numbered item that joins a list by Tab, Shift-Tab or Numbered List SHALL go on from the item before it there, whatever lines that item holds, and a list that repeats one number SHALL go on repeating it.

#### Scenario: Tab into a list whose last item has nested items
- **WHEN** the caret is in "d" of `1. a`, `   1. b`, `      1. c`, `2. d` and the owner presses Tab, then Return
- **THEN** "d" reads `   2. d` and the new item reads `   3. `

#### Scenario: Tab twice in a list indented with tabs
- **WHEN** the caret is in "c" of `- a`, a tab and `- b`, `- c` and the owner presses Tab twice
- **THEN** the first Tab puts "c" beside "b" and the second nests it in "b"

### Requirement: Two numbered lists that become one
Where Tab, Shift-Tab, Return, Backspace or Numbered List leaves two numbered lists with the same delimiter as one, the second SHALL go on from the first if it counted up by one or repeated one number.

#### Scenario: Shift-Tab above another numbered list
- **WHEN** the caret is in "Venue" of `- Trip`, `  1. Venue`, `  2. Food`, `3. Music` and the owner presses Shift-Tab
- **THEN** the text reads `- Trip`, `1. Venue`, `   1. Food`, `2. Music`

#### Scenario: A numbered list made one item at a time
- **WHEN** the owner chooses Numbered List on "c", then "b", then "a" of `- a`, `- b`, `- c`
- **THEN** the text reads `1. a`, `2. b`, `3. c`

### Requirement: Paragraphs and raw HTML beside a moved item
A paragraph of the parent that follows an item moved out by Shift-Tab SHALL nest in that item. Where Tab or Shift-Tab puts an item right under raw HTML of the same item, the edit SHALL add a blank line between them, so the item stays one.

#### Scenario: Shift-Tab above a paragraph of the parent
- **WHEN** the caret is in "May" of `1. Venue`, `   1. May`, a blank line, `    Words`, `2. Food` and the owner presses Shift-Tab
- **THEN** the text reads `1. Venue`, `2. May`, a blank line, `    Words`, `3. Food`, and "Words" is a paragraph of "May"

#### Scenario: Tab under an HTML picture
- **WHEN** the caret is in "b" of `1. a`, a blank line, `   <img src="a.png">`, `2. b` and the owner presses Tab
- **THEN** a blank line follows the picture and "b" reads `   1. b`, an item nested in "a"

### Requirement: Numbers under a moved item
The later items of a nested numbered list that come to nest in an item moved out by Shift-Tab, or by Return or Backspace on an empty item, SHALL count from 1, or on from that item's own nested items, and SHALL stay nested in it, beside those items and not inside the last of them. An item whose number grows a digit SHALL keep its nested lines.

#### Scenario: Shift-Tab on a middle nested item
- **WHEN** the caret is in "c" of `1. a`, `   1. b`, `   2. c`, `   3. d` and the owner presses Shift-Tab
- **THEN** the text reads `1. a`, `   1. b`, `2. c`, `   1. d`, and "d" is an item nested in "c"

#### Scenario: Shift-Tab on an item with nested items in a list indented by four
- **WHEN** the caret is in "b" of `- a`, `    - b`, `      - c`, `    - d` and the owner presses Shift-Tab
- **THEN** the text reads `- a`, `- b`, `  - c`, `  - d`, and "c" and "d" are both nested in "b"

#### Scenario: Nine becomes ten
- **WHEN** the caret is at the end of `8. a` above `9. b` and its nested `   - x`, and the owner presses Return
- **THEN** the last lines read `10. b` and `    - x`, and "x" is still nested in "b"

### Requirement: Removing a numbered list's first item
An item that leaves a numbered list at its start SHALL be a removal: the later items SHALL be renumbered from its number when they counted up by one, and a blank line SHALL separate the new paragraph from the list.

#### Scenario: First numbered item to body text
- **WHEN** the caret is in `1. a` of the list `1. a`, `2. b`, `3. c` and the owner chooses Turn Into › Body Text
- **THEN** the text reads `a`, a blank line, `1. b` and `2. c`, which parse as a paragraph and a list of two items

### Requirement: Rejoining a split list
In Source and Live Preview, Backspace on an empty line with exactly one blank line on each side, between two parts of the same list or of quotes at the same depth, SHALL remove it and those blank lines as one Undo, joining the parts.

#### Scenario: Rejoin a split numbered list
- **GIVEN** in Source or Live Preview, Return on the empty middle item of `1. a`, `2. `, `3. c` left `1. a`, a blank line, an empty line with the caret, a blank line and `3. c`
- **WHEN** the owner presses Backspace on the still-empty line
- **THEN** the text reads `1. a`, `2. c` and one Undo restores the split

### Requirement: Quotes and callouts without markers
In a quote or callout body line, Return SHALL start a new line with the same `> ` prefix, and Return on an empty body line SHALL end the block with a blank line before the caret's line (splitting the block when the line is in its middle), each as one Undo, in Source and Live Preview.

#### Scenario: Continue and end a quote
- **WHEN** the caret is at the end of the quote line `> Ship it` and the owner presses Return, types "Friday", then presses Return twice
- **THEN** the text reads `> Ship it`, `> Friday`, a blank line and an empty line with the caret, and text typed there is a paragraph after the quote

### Requirement: Backspace at a block's start
In Live Preview, Backspace at a line's content start SHALL, as one Undo, outdent a nested list or checklist item; turn a top-level item, a heading or a quote's first line into body text; join a later quote or callout body line to the line before; and select a unit just before the caret. In Source it SHALL do so only on an empty list or checklist item, and otherwise delete one character.

#### Scenario: Backspace ends a heading
- **GIVEN** Live Preview shows `## Plans` as a heading with the caret before "Plans"
- **WHEN** the owner presses Backspace
- **THEN** the line reads `Plans` as body text and one Undo restores `## Plans`

#### Scenario: Backspace joins a quote line
- **GIVEN** Live Preview shows the quote `> Ship it` and `> Friday` with the caret before "Friday"
- **WHEN** the owner presses Backspace
- **THEN** the text reads `> Ship itFriday` as one quote line and one Undo restores both lines

### Requirement: Backspace in a callout
In Live Preview, once callout heads are drawn, Backspace at the start of a callout's title or of its first body line SHALL select the head, so the body never joins the title, and a second Backspace SHALL turn the callout into body text. Forward Delete at the end of the title SHALL change nothing. Until callout heads are drawn, a callout SHALL be edited as literal text, as in Source.

#### Scenario: Backspace at the first body line
- **GIVEN** Live Preview draws the callout `> [!tip] Before you ship`, `> Run the tests` with its head, and the caret is before "Run"
- **WHEN** the owner presses Backspace
- **THEN** the head is selected and the note's text is unchanged

#### Scenario: Forward Delete at the end of a title
- **GIVEN** Live Preview draws the callout `> [!tip] Before you ship`, `> Run the tests` with its head, and the caret is after "ship"
- **WHEN** the owner presses forward Delete
- **THEN** the note's text is unchanged and no Undo is registered

### Requirement: Return in a heading
In Live Preview, Return at a heading's content start with text after the caret SHALL insert the line break before the heading's marker, adding a blank line above when the line before would absorb the new line, and keep the caret at the heading's content start. Return elsewhere in a heading SHALL make the text after the caret body text. Each SHALL be one Undo.

#### Scenario: Return before a title
- **GIVEN** Live Preview shows a note whose first line is `# Title`, with the caret before "Title"
- **WHEN** the owner presses Return
- **THEN** the text starts with an empty line and then `# Title`, the heading is still a heading, and the caret is before "Title"

### Requirement: Forward Delete beside hidden markers
In Live Preview, forward Delete at the end of a line whose next line starts with a hidden block marker SHALL delete the line break and that marker together as one Undo, keeping the first line's kind, and SHALL select a unit that follows instead of deleting into it. On an empty line before such a line, forward Delete SHALL remove the empty line and keep the next line's marker and kind.

#### Scenario: Forward Delete into a heading
- **GIVEN** Live Preview shows `Intro` above `## Plans`, with the caret at the end of "Intro"
- **WHEN** the owner presses forward Delete
- **THEN** the line reads `IntroPlans` as body text and one Undo restores both lines

#### Scenario: Forward Delete into a list item
- **GIVEN** Live Preview shows the list `- a`, `- b`, with the caret at the end of "a"
- **WHEN** the owner presses forward Delete
- **THEN** the list reads `- ab`

#### Scenario: Forward Delete on an empty line
- **GIVEN** Live Preview shows `Intro`, a blank line, an empty line with the caret, and `## Plans`
- **WHEN** the owner presses forward Delete
- **THEN** the text reads `Intro`, a blank line and `## Plans`, and "Plans" is still a heading

### Requirement: Component shortcuts in the shortcut table
The editor SHALL bind Body Text ⌃⌥⌘0, Heading 1 to 3 ⌃⌥⌘1 to ⌃⌥⌘3, Bulleted List ⇧⌘7, Numbered List ⇧⌘9, Checklist ⇧⌘L, Quote ⌘', Code Block ⌥⌘C and Table… ⌥⌘T while Notes ship, list them and the in-editor keys (Return, Tab, Shift-Tab, Space, Escape, Backspace) in the shortcut table, and show them in the menus and the Keyboard Shortcuts sheet. No chord SHALL appear twice in the table or collide with a built menu item.

#### Scenario: Collision check
- **WHEN** `ShortcutCollisionTests` and `LibraryShortcutsTests` run against the built menus with Notes shipping, with and without Calendar
- **THEN** every new chord is present once, owned by `add-notes-live-editing`, and no chord appears twice

### Requirement: Shortcuts under VoiceOver
While VoiceOver runs, the Keyboard Shortcuts sheet SHALL mark every menu chord it lists that holds both ⌃ and ⌥ as taken by VoiceOver and point to the menu, which SHALL still reach every such item. On the Control and Option dictation key, ⌃ and ⌥ pressed while ⌘ or ⇧ is down SHALL NOT start a dictation; when ⌃ and ⌥ go down first, a session may start, and ⌘ or ⇧ joining within the minimum hold SHALL discard it, so nothing is inserted or journaled and no hands-free lock follows.

#### Scenario: VoiceOver running
- **WHEN** the Keyboard Shortcuts sheet opens while VoiceOver runs
- **THEN** Body Text ⌃⌥⌘0 and Heading 1 to 3 ⌃⌥⌘1 to ⌃⌥⌘3 say VoiceOver uses them and to use the menu instead

#### Scenario: Heading chord with Control and Option as the dictation key
- **WHEN** the dictation key is Control and Option and the owner presses ⌃⌥⌘1 in a note, ⌘ first or ⌃ and ⌥ first
- **THEN** the line becomes Heading 1; with voice commands off and ⌘ first no dictation starts, and with ⌃ and ⌥ first the session that may start is discarded as ⌘ joins within the minimum hold: nothing is inserted or journaled and no lock follows

#### Scenario: Heading chord with voice commands on
- **GIVEN** voice commands are on, whose key with ⌃ and ⌥ is ⌘
- **WHEN** the dictation key is Control and Option and the owner presses ⌃⌥⌘1 in a note
- **THEN** the line becomes Heading 1, the digit ends the command that may have started, and nothing is inserted or journaled

#### Scenario: Shift tap during a Control and Option dictation
- **WHEN** the owner holds ⌃⌥ to dictate and taps ⇧ three seconds in
- **THEN** the dictation goes on and its words are inserted at the release

### Requirement: Live Preview qualification
Halo SHALL show Live Preview only after a TextKit 2 spike on the real editor and the integrated slice pass the typing gate, keep bytes and caret positions right with CRLF, emoji, combining marks, CJK and right-to-left text, keep IME composition working (including a real input method run on a signed build), stay on TextKit 2, keep the stored text unchanged by display, and let VoiceOver reach and press a control inside the text.

#### Scenario: Spike passes
- **WHEN** the spike, the slice 2 typing gate and the real input method run pass and are recorded in design.md
- **THEN** the view control shows Live Preview, Source and Reading, and a note opens in Live Preview by default

### Requirement: Withheld Live Preview
When Live Preview does not qualify, it SHALL not appear and notes SHALL open in Source. The table, callout, code, image and link menu commands SHALL still edit the block at the caret in Source, and the in-text grid, heads and image views SHALL not be built until a reviewed design amendment plans them. When Live Preview qualifies but the spike's table point does not, tables SHALL stay literal in Live Preview and Format › Table SHALL still edit them.

#### Scenario: Spike fails
- **WHEN** the recorded spike disposition is not "qualify"
- **THEN** the view control shows Source and Reading only, Settings › Notes has no "Open notes in" row, and Format › Table › Add Row Below with the caret in a table in Source adds one row as one Undo

### Requirement: Live Preview shows rendered text over the same Markdown
Live Preview SHALL draw the note's own Markdown with syntax hidden: heading markers, emphasis, strike, highlight and code delimiters, link syntax (showing the text), quote prefixes, list markers as bullets, checkboxes as boxes, dividers as rules. Emphasis, strike, highlight, code spans and tags SHALL show their syntax, as a cut, only while the caret or a selection end touches them. Front matter, HTML, footnotes, escapes and malformed syntax SHALL stay literal.

#### Scenario: Reveal at the caret
- **GIVEN** a heading `## Budget` and a paragraph with `**due Friday**`
- **WHEN** the caret is placed in the heading and then moved into the bold text
- **THEN** the heading draws without `## ` throughout, the bold text shows its `**` only once the caret is in it, and no edit, save or Undo entry is created

#### Scenario: Nothing reveals while dragging
- **WHEN** the owner drags a selection across a paragraph with `**due Friday**`
- **THEN** no `**` is drawn until the mouse button is released, and none is drawn while the note's window is not key

### Requirement: Links in Live Preview
In Live Preview, links and note links SHALL never show their syntax, and their target SHALL change only in the link editor. Hidden link syntax SHALL not be a caret or selection-end position, and typing at a link's first or last character SHALL go outside it.

#### Scenario: Typing after a link
- **GIVEN** Live Preview shows `[notes](https://example.com/a)` as "notes"
- **WHEN** the caret is after "notes" and the owner types "!"
- **THEN** the text reads `[notes](https://example.com/a)!` and the URL was never shown

### Requirement: Editing a link's text keeps one link
In Live Preview, every edit of a link's shown text SHALL leave one valid link, as one Undo. Text entering the shown text, typed, pasted or dictated, SHALL be escaped so the link stays one link, and a line break SHALL go after the link. Backspace and forward Delete at a link's edges SHALL delete a shown character. Removing all of the shown text SHALL remove the whole link. The first edit in a note link without display text, or in an autolink, SHALL add display text and keep the target.

#### Scenario: Fix a typo in a note link
- **GIVEN** Live Preview shows `[[Roadmap]]` as "Roadmap"
- **WHEN** the owner deletes the "d"
- **THEN** the text reads `[[Roadmap|Roamap]]` and the link still goes to the note "Roadmap"

#### Scenario: Brackets and Return in link text
- **GIVEN** Live Preview shows `[notes](https://example.com/a)` as "notes"
- **WHEN** the owner types "]" between "no" and "tes", then presses Return with the caret before "tes"
- **THEN** the text first reads `[no\]tes](https://example.com/a)`, which shows "no]tes" as one link, and the Return puts a line break after the whole link

#### Scenario: Backspace after a link
- **GIVEN** Live Preview shows `[notes](https://example.com/a)` as "notes" with the caret after it
- **WHEN** the owner presses Backspace
- **THEN** the text reads `[note](https://example.com/a)`

#### Scenario: Delete all of a link's text
- **WHEN** the owner selects all of a link's shown text "notes" and presses Delete
- **THEN** the whole `[notes](https://example.com/a)` is gone, no hidden syntax is left behind, and one Undo restores it

#### Scenario: Edit an autolink's text
- **GIVEN** Live Preview shows `<https://example.com/a>` as "https://example.com/a"
- **WHEN** the owner deletes the final "a"
- **THEN** the text reads `[https://example.com/](https://example.com/a)` and the link still goes to `https://example.com/a`

### Requirement: Selections across a link's edge
In Live Preview, a deletion or replacement whose range crosses a link's edge SHALL remove only the selected shown characters on the link's side, keep the link's syntax unless all of its shown text is selected, and put replacement text outside the link, as one Undo.

#### Scenario: Delete across a link's edge
- **GIVEN** Live Preview shows `See [notes](https://example.com/a) today` as "See notes today"
- **WHEN** the owner selects from between "no" and "tes" to the end of "today" and presses Delete
- **THEN** the text reads `See [no](https://example.com/a)` and one Undo restores it

### Requirement: Tab in body text
In Live Preview, Tab at the content start of a body paragraph SHALL insert nothing, so a paragraph never turns into an indented code block; Tab after the first character SHALL type a tab.

#### Scenario: Tab at a paragraph's start
- **GIVEN** Live Preview shows the paragraph "Plans" with the caret before it
- **WHEN** the owner presses Tab
- **THEN** the note's text is unchanged

### Requirement: Block markers stay drawn
In Live Preview, heading markers, list and checkbox markers, quote and callout prefixes, callout heads and code fences SHALL stay drawn or hidden while the caret or selection is in their block, and SHALL not be caret positions. A selection end exactly at a line start SHALL be kept, so deleting whole lines takes their markers. Nested list items SHALL draw their depth as an indent.

#### Scenario: Caret skips a marker
- **GIVEN** Live Preview shows the list item `- Call Jon` as a bullet
- **WHEN** the caret is before "Call" and the owner presses Left Arrow
- **THEN** the caret moves to the end of the line before, never between `-` and "Call"

#### Scenario: Select all and delete
- **GIVEN** a note in Live Preview whose text starts with `# Title`
- **WHEN** the owner presses ⌘A, then Delete
- **THEN** the note's text is empty

### Requirement: Rendered units
In Live Preview, checkboxes, dividers, tables, callout heads (the type and fold marker), code heads, collapsed closing fences, images and file chips SHALL be units: never revealed as Markdown, stepped over as one position by arrow keys (Up and Down Arrow enter a table grid instead), selected as a whole, and deleted as a whole in one Undo. A deletion or selection that would take part of a unit SHALL take all of it.

#### Scenario: Delete a divider whole
- **WHEN** the caret is just after a divider and the owner presses Backspace twice
- **THEN** the first press selects the divider and the second removes its `---` line as one Undo

### Requirement: Whole-line units
In Live Preview, a line that is wholly a unit (a divider, a code head, a collapsed closing fence, an image or file chip alone on its line) SHALL have no caret position of its own, apart from a unit still being typed, and a click on it SHALL select the unit. Typing with a divider, or an image or file chip alone on its line, selected SHALL replace it with body text as one Undo; typing with a table, callout head or code head selected SHALL change nothing.

#### Scenario: Typing beside a divider
- **GIVEN** Live Preview shows `Intro`, a blank line, a divider and `Next`, with the caret at the end of "Intro"
- **WHEN** the owner presses Down Arrow twice and types "x"
- **THEN** the caret passed over the divider line without stopping on it, the last line reads `xNext`, and the `---` line is unchanged

### Requirement: A unit being typed
In Live Preview, when an edit at the caret makes the caret's line part of a whole-line unit or a table, that unit SHALL draw as its Markdown text, its characters caret positions, until the selection leaves its lines or an Undo or Redo is made. This rule SHALL write nothing; the separator and front matter rules still apply. A checkbox or callout head finished by typing SHALL draw at once.

#### Scenario: Typing a divider
- **GIVEN** Live Preview shows `Plans`, a blank line and an empty last line with the caret
- **WHEN** the owner types `---`, presses Return and types "Next"
- **THEN** right after `---` the line shows `---` with the caret after it, and then the text reads `Plans`, a blank line, `---` and `Next`, the `---` line draws as a rule and "Next" is a paragraph

#### Scenario: Bold italic at a line's start
- **GIVEN** Live Preview shows an empty line with the caret
- **WHEN** the owner types `***both***`
- **THEN** the text reads `***both***` and "both" draws bold and italic

#### Scenario: Typing a task
- **GIVEN** Live Preview shows an empty line with the caret
- **WHEN** the owner types `- [ ] Buy milk`
- **THEN** the box draws as soon as the space after `]` is typed, with the caret after it, and the line reads as a task "Buy milk"

### Requirement: A note with no caret position
In Live Preview, whenever a note has no caret position left, after it opens or after an edit, an Undo, a Redo or a Halo write, its first unit SHALL be selected.

#### Scenario: Only a divider left
- **GIVEN** Live Preview shows `Intro`, a blank line and a divider
- **WHEN** the owner selects `Intro` and the blank line and presses Delete
- **THEN** the text reads `---` and the divider is selected

### Requirement: Text never joins a divider or a table
In Live Preview, no edit SHALL make a join that changes a divider or a table beside it: a paragraph line directly above a dash divider as `BlockScanner` reads one, or, where tables draw as grids, a nonblank line directly above a table's header or below its last row. An insertion that would make such a join, typed, pasted, dictated, inserted or set by an assistive app, SHALL also insert a blank line at that boundary in the same Undo, and typed text SHALL stay one Undo step with it.

#### Scenario: Type on the line above a divider
- **GIVEN** Live Preview shows `Done`, a blank line, an empty line with the caret, and a divider on the line directly below it
- **WHEN** the owner types "Next"
- **THEN** the text reads `Done`, a blank line, `Next`, a blank line and `---`, "Next" is a paragraph, the divider is still a rule, and one Undo restores the empty line

#### Scenario: Typing below a table
- **GIVEN** Live Preview draws a two-column table as a grid, followed by a blank line and `Notes`, and the owner pressed Escape in one of its cells
- **WHEN** the owner types "Next"
- **THEN** the text reads the table, a blank line, `Next` and `Notes`, the grid keeps its rows, `Next` and `Notes` are one paragraph as Markdown reads them, and one Undo removes "Next" and the added blank line

### Requirement: Only new joins are guarded
The blank lines of "Text never joins a divider or a table" and "Deleting beside a divider or a table" SHALL be added or kept only when the edit would change how a divider or a table beside it reads. An edit that leaves every divider and table reading as before SHALL change only its own characters; an edit that changes the kind of a line beside one SHALL be guarded.

#### Scenario: Typing in a heading above a divider
- **GIVEN** Live Preview shows an imported note whose text is `# Title` directly above `---`
- **WHEN** the owner types "s" at the end of "Title"
- **THEN** only that character is added and no blank line is inserted

#### Scenario: Deleting into a heading above a divider
- **GIVEN** Live Preview shows `Para`, a blank line, the heading "Title" and a divider directly below it
- **WHEN** the owner selects from the end of "Para" to the start of "Title" and presses Delete
- **THEN** the text reads `ParaTitle`, a blank line and `---`, "ParaTitle" is a paragraph, and the divider is still a rule

### Requirement: Deleting beside a divider or a table
In Live Preview, a deletion SHALL keep the blank line that the requirement "Text never joins a divider or a table" keeps. Backspace just after a unit and forward Delete just before one SHALL select the unit first. Otherwise, when removing that line is all a Backspace or forward Delete would do, the text SHALL be unchanged and no Undo registered, and Backspace SHALL move the caret to the end of the line before.

#### Scenario: Backspace above a divider
- **GIVEN** Live Preview shows `Done`, a blank line and a divider, with the caret on the blank line
- **WHEN** the owner presses Backspace
- **THEN** the note's text is unchanged, no Undo is registered, the caret is at the end of "Done", and the divider is still a rule

### Requirement: No front matter from an edit
In Live Preview, an edit that would make the note's start read as front matter where it did not, by leaving a divider as the note's first line while a later `---` or `...` line exists or by adding that later line below a first-line divider, SHALL keep or add one empty first line in the same Undo, so no front matter opens. Without such a later line a first-line divider SHALL be left as it is.

#### Scenario: Deleting everything above a divider
- **GIVEN** Live Preview shows `Intro`, a blank line, `---`, a blank line, `Plans`, a blank line and `---`
- **WHEN** the owner selects `Intro` and the blank line after it and presses Delete
- **THEN** the text reads an empty line, `---`, a blank line, `Plans`, a blank line and `---`, it parses as a rule, a paragraph and a rule with no front matter, and the caret is on the empty first line

#### Scenario: Typing a second divider
- **GIVEN** Live Preview shows `---`, a blank line, `Plans`, a blank line and an empty last line with the caret, with no other `---` or `...` line
- **WHEN** the owner types `---` on the last line
- **THEN** the text reads an empty line, `---`, a blank line, `Plans`, a blank line and `---`, it parses as a rule, a paragraph and a rule with no front matter, the empty first line is added with the third `-`, the caret stays after the typed `---`, which draws as text until the caret leaves its line, and one Undo removes that `-` and the empty first line together

### Requirement: Return on a selected unit
In Live Preview, Return SHALL never replace a unit. With a divider, image or file chip selected it SHALL open an empty line after the unit as one Undo, with a code head selected it SHALL go to the first code line, adding one empty code line as one Undo when the block has none, and with a callout head selected to the start of the title.

#### Scenario: Return on a selected divider
- **GIVEN** Live Preview shows `Intro`, a blank line, a divider, a blank line and `Next`, with the divider selected
- **WHEN** the owner presses Return and types "x"
- **THEN** the text reads `Intro`, a blank line, `---`, a blank line, `x`, a blank line and `Next`, and the divider is unchanged

### Requirement: Leaving a block at the end of a note
In Live Preview, when a code block, table, callout, divider, or an image or file chip alone on its line ends the note, Down Arrow on the last caret line in or before it, Escape from a table cell and a click below the last block SHALL add a blank line and an empty last line after it as one Undo and place the caret there.

#### Scenario: Out of a code block at the end
- **GIVEN** a note that ends with a fenced code block shown in Live Preview, with the caret on its last code line
- **WHEN** the owner presses Down Arrow and types "Done"
- **THEN** the text ends with the closing fence, a blank line and `Done` as a paragraph, and one Undo of the added line restores the note's end

#### Scenario: Past a divider at the end
- **GIVEN** Live Preview shows a note that ends with `Done`, a blank line and `---`, with the caret on that blank line
- **WHEN** the owner presses Down Arrow and types "Next"
- **THEN** the text ends with `---`, a blank line and `Next` as a paragraph, and one Undo of the added line restores the note's end

### Requirement: A note that already ends with a line
The edits of "Leaving a block at the end of a note" SHALL be made only when no caret position follows the block. A note whose text ends with a line break after the block already has an empty last line to type on and SHALL gain nothing.

#### Scenario: Divider with a final line break
- **GIVEN** Live Preview shows a note whose text is `Done`, a blank line, `---` and a line break, with the caret at the end of "Done"
- **WHEN** the owner presses Down Arrow twice
- **THEN** the caret is on the empty last line and the note's text is unchanged

### Requirement: Opening a line before a block that starts a note
In Live Preview, when a note's first line is a divider, an image or file chip alone on its line, a table row, a code head or a callout head, Up Arrow on the note's first caret line and a click above the first line SHALL add an empty first line and a blank line before that block as one Undo and place the caret on the empty line.

#### Scenario: Above a divider that starts the note
- **GIVEN** Live Preview shows a note whose text is `---`, a blank line and `Plans`, with the caret on the blank line after the divider
- **WHEN** the owner presses Up Arrow and types "Intro"
- **THEN** the text reads `Intro`, a blank line, `---`, a blank line and `Plans`, and "Intro" is a paragraph above the rule

### Requirement: Provenance on rendered components
Text that is not first-party SHALL keep its 2 pt ink-3 margin rule and its "Text from outside Halo" rotor stop in Live Preview, including inside table rows, callout and code heads, images and file chips, whose views SHALL draw the rule beside the rows or units that hold such text.

#### Scenario: Pasted table row
- **GIVEN** a table row pasted from another app
- **WHEN** the note is shown in Live Preview
- **THEN** the grid draws the margin rule beside that row and the rotor stops on its cells

### Requirement: Presentation never changes the note
Drawing, revealing, view switches, folding, selection and scrolling SHALL NOT change the note's characters, taint runs or Undo history, except the navigation edits of "Leaving a block at the end of a note" and "Opening a line before a block that starts a note", and SHALL write no version without edits. Copy SHALL give Markdown with taint runs as in Source, and Find, completion, outline, dictation, paste and Halo writes SHALL act on the same canonical text and offsets in every editing view.

#### Scenario: Open and close without a version
- **WHEN** a note written before this change is opened in Live Preview, every block is visited by clicking in it (not below the last block or above the first), and the note is closed
- **THEN** the stored bytes are identical and no version was written

#### Scenario: Halo write while open
- **WHEN** Ask or a Today append writes to a note open in Live Preview
- **THEN** the editor reloads the new text, redraws its controls from it and keeps the caret at the nearest content position

### Requirement: Rendered edits are one Markdown edit each
Every action on a rendered component (insert, Turn Into, list keys, a checkbox toggle, a table edit, a callout type or fold marker, a code language, a link edit, alt text) SHALL be one replacement of the note's Markdown through the editor's edit path, with one named Undo, saved like typing into the note's version history. Bytes outside the replaced range SHALL be unchanged, existing text SHALL keep its taint, and new text SHALL be first-party except as "Image or PDF as one Undo" says.

#### Scenario: Undo restores bytes and taint
- **GIVEN** a note with third-party pasted text next to a table
- **WHEN** the owner adds a column to the table and presses ⌘Z
- **THEN** the note's bytes and taint runs equal those before the edit

### Requirement: Table edits from the menu
Format › Table and the context menu SHALL add rows above and below, add columns before and after, delete a row or column, set a column's alignment and delete the table at the caret, in Source and Live Preview, each as one Undo that writes only the lines it touches. Delete Row SHALL be off on the header row and Delete Column on the only column.

#### Scenario: Center a column
- **WHEN** the caret is in the second column of a table and the owner chooses Format › Table › Align › Center
- **THEN** only the delimiter row changes, its second cell to `:---:`, as one Undo

### Requirement: Tables edited as tables
In Live Preview a GFM table SHALL draw as a grid whose cells are edited in place. The cell editor SHALL hold the cell's own Markdown, showing `\|` as `|` and treating it as one caret position. Tab and Shift-Tab SHALL move between cells, Tab in the last cell and Return in the last row SHALL add a row, and Escape SHALL leave the table. Buttons and a column menu SHALL edit rows, columns and alignment. Tables in quotes or lists and tables over 1,000 cells SHALL stay literal.

#### Scenario: Fill a table with the keyboard
- **WHEN** the owner clicks the first header cell of a two-column table and types "Name", Tab, "Owner", Tab, "Halo", Tab, "Cameron"
- **THEN** the table reads with header `Name` and `Owner` and a row `Halo` and `Cameron`, and the lines outside the table are unchanged

#### Scenario: Write during cell editing
- **WHEN** an Ask write or a rename reloads the note while a cell is being typed in
- **THEN** no typed character is lost and the cell editor shows the cell's current text, or closes when the table is gone

### Requirement: Moving between rows of a table
In Live Preview, Up and Down Arrow in a cell SHALL move between its wrapped lines, and from its first or last line to the cell above or below in the same column.

#### Scenario: Down a column
- **GIVEN** the cell editor is in the second column of a table's first body row
- **WHEN** the owner presses Down Arrow
- **THEN** the cell editor is in the second column of the next row and the note's text is unchanged

### Requirement: Entering a table
In Live Preview, Down Arrow on the line above a table and Up Arrow on the line below SHALL enter the cell under the caret, Return with the table selected as a unit SHALL enter its first cell, and a cell's accessibility press SHALL open the cell editor on it. With the table selected as a unit, Format › Table's row and column items SHALL be off.

#### Scenario: Enter an existing table by keyboard
- **GIVEN** a reopened note whose two-column table follows an empty line, with the caret on that empty line
- **WHEN** the owner presses Down Arrow, types "Lead" and presses Escape
- **THEN** the first header cell starts with "Lead", the caret is on the line after the table, and the lines outside the table are unchanged

### Requirement: Table edits touch only their rows
Each table change SHALL write only the lines it touches, keeping other spacing, alignment markers and line endings. Cells SHALL split on every unescaped `|`, as GFM does, also inside a code span. A typed or pasted `|` SHALL be stored as `\|` and a pasted line break SHALL become a space. Each key in a cell SHALL be the smallest replacement of what changed, so the cell's other characters keep their bytes and taint, and SHALL be in the note's text before the next save.

#### Scenario: A pipe in a cell
- **WHEN** the owner types `a|b` in a cell
- **THEN** the row holds `a\|b`, the cell shows `a|b`, the table keeps its column count, and the other rows are byte-identical

#### Scenario: Pasted run in a cell
- **GIVEN** a cell holding "Q3 numbers" pasted from another app
- **WHEN** the owner types " for Jon" at the end of that cell
- **THEN** "Q3 numbers" keeps its third-party run and " for Jon" is first-party

### Requirement: Undo while editing a cell
Typing during one stay in a cell SHALL be one Undo. A paste, a dictation or a format command in a cell SHALL be its own Undo. ⌘Z in a cell SHALL end the stay and undo it, and the cell SHALL then show the note's restored text.

#### Scenario: Undo a stay
- **WHEN** the owner types "Jon" in a cell, presses ⌘Z while still in it, then ⇧⌘Z
- **THEN** the cell is back to its text before "Jon", then shows "Jon" again, and the row's other cells are byte-identical

### Requirement: Callouts with a type and fold
Format › Callout Options SHALL change a callout's type (Note, Tip, Warning, Danger, Quote, keeping an existing other type as a checked choice) rewriting only the type word and keeping the title, SHALL set, change or remove its title with Edit Title…, and SHALL write or remove Obsidian's `-` or `+` fold marker with Collapsed by Default, Expanded by Default and No Default Fold, each as one Undo, in Source and Live Preview. No Format item SHALL share its title with another item of the Format menu.

#### Scenario: Change a callout type
- **WHEN** the caret is in the callout `> [!note] Before you ship` and the owner chooses Format › Callout Options › Type › Warning
- **THEN** that line reads `> [!warning] Before you ship` and the body is unchanged

#### Scenario: Edit a callout title from the menu
- **WHEN** the caret is in the callout `> [!tip]` and the owner chooses Format › Callout Options › Edit Title…, types "Before you ship" and presses Return
- **THEN** that line reads `> [!tip] Before you ship` and one Undo restores `> [!tip]`

### Requirement: Callout heads in Live Preview
In Live Preview a callout SHALL draw a head with its type's symbol, the type menu and a fold chevron that folds the body on screen without changing text, and a callout with `-` SHALL start folded. The rest of the head line SHALL be its title, edited in place as text, with the type's name as a placeholder that is not text when it is empty. Return in the title SHALL start the first body line, and a pasted line break in the title SHALL become a space.

#### Scenario: Fold on screen only
- **WHEN** the owner clicks the fold chevron of a callout
- **THEN** the body hides, the note's bytes are unchanged and no Undo is registered

#### Scenario: Edit a title in place
- **GIVEN** Live Preview shows the callout `> [!tip] Before you ship` with its head and title
- **WHEN** the owner clicks after "ship" and types " [v2] | Friday"
- **THEN** the line reads `> [!tip] Before you ship [v2] | Friday`, the type and body are unchanged, and the title shows the typed words

#### Scenario: Empty title placeholder
- **WHEN** Live Preview shows the callout `> [!warning]` with no title
- **THEN** the head shows "Warning" as a placeholder, the placeholder is not in the note's text, and typing there writes the title after `> [!warning] `

### Requirement: Callout title bytes
In Live Preview, typing into an empty callout title SHALL write a space and the text after the head, and deleting a title's last character SHALL also remove that space, so the head line matches what Edit Title… writes. VoiceOver SHALL hear "No title" on the head while the title is empty.

#### Scenario: Delete a title in place
- **GIVEN** Live Preview shows the callout `> [!faq]- Why` with its head
- **WHEN** the owner deletes the three characters of "Why"
- **THEN** the line reads `> [!faq]-` with no trailing space

### Requirement: Folded callout bodies
In Live Preview, a folded callout body SHALL not be a caret position: arrows SHALL pass from the title to the line after the callout and back, a selection that reaches it SHALL take it whole, and an edit, Find, Undo or Halo write that would land in it SHALL unfold the callout first.

#### Scenario: Arrow past a folded body
- **GIVEN** Live Preview shows the folded callout `> [!faq]- Why`, `> Because`, then a blank line and `Next`, with the caret at the end of "Why"
- **WHEN** the owner presses Down Arrow twice
- **THEN** the caret is on `Next`, the callout stayed folded, and the note's text is unchanged

### Requirement: Code blocks with a language and Copy
Format › Code Block Options SHALL change a code block's language, rewriting only the info string's first word as one Undo and showing the current language checked (as "Other: name" when it is not in the list), and Copy Code SHALL put the code's text on the pasteboard without its fences, in Source and Live Preview. In Live Preview a fenced code block SHALL draw a head with a language pop-up and Copy, its fences SHALL never be shown or be caret positions, and the code SHALL stay editable text.

#### Scenario: Change the language
- **WHEN** the owner picks Python in the head of a block fenced with `swift`
- **THEN** only the info string changes to `python`

#### Scenario: Words after the language
- **WHEN** the owner picks Swift for a block fenced with `python title="x"`
- **THEN** the info string reads `swift title="x"`

### Requirement: Inline images and attachments
Edit Alt Text… SHALL write an image's alt text (`![alt](path)`, or `![[name|alt]]` keeping a numeric width part) as one Undo, in Source and Live Preview. In Live Preview a local image embed that resolves to a note attachment SHALL draw inline at its natural width capped to the measure, decoded in memory only after `NotesWorkGate` opens. A PDF or other attachment SHALL draw as a file chip with Open. A purged or closed note's image SHALL never draw from a stale decode or cache.

#### Scenario: Alt text
- **WHEN** the owner sets the alt text of `![[chart.png]]` to "Sales by month"
- **THEN** the embed reads `![[chart.png|Sales by month]]` and VoiceOver reads "Sales by month" for the image

#### Scenario: Width kept
- **WHEN** the owner edits the alt text of `![[chart.png|320]]`
- **THEN** the embed keeps `320` as its last part

### Requirement: File chips open from the keyboard
In Live Preview, a selected file chip SHALL open with Format › Image › Open Attachment and with ⌘⏎, as its Open button does.

#### Scenario: Open a PDF chip
- **GIVEN** Live Preview shows a PDF embed as a file chip, selected
- **WHEN** the owner presses ⌘⏎
- **THEN** the PDF opens in Halo's PDF sheet and the note's text is unchanged

### Requirement: Components are reachable by keyboard and VoiceOver
Every control drawn in a note and every chooser SHALL be an accessibility element with a name, a value where it has one, and its actions, and every action SHALL also be available from the menu bar, so the keyboard alone reaches all of them. VoiceOver SHALL read the size grid's choice as columns by rows.

#### Scenario: Keyboard only
- **WHEN** the owner adds a table, fills two cells, adds a column, changes a callout's type and sets a code language using only the keyboard, then reopens the note and changes a cell of the existing table
- **THEN** each succeeds through chords, arrow keys, Tab and the Insert and Format menus

### Requirement: VoiceOver in Live Preview
In Live Preview, VoiceOver SHALL read checkboxes with their state, dividers as separators named "Divider", images by alt text, callout and code heads by type and language, and table cells by row and header, and a cell's press action SHALL open the cell editor on it.

#### Scenario: Divider for VoiceOver
- **GIVEN** VoiceOver is on and Live Preview shows `Intro`, a blank line, a divider and `Next`
- **WHEN** the VoiceOver cursor moves from "Intro" to the next element
- **THEN** VoiceOver reads "Divider" as a separator, not the `---` characters, and the note's text is unchanged

#### Scenario: VoiceOver edits an existing cell
- **GIVEN** VoiceOver is on and its cursor is on a cell of a table in a reopened note
- **WHEN** the owner presses VO-Space and types "Jon"
- **THEN** the cell editor opens on that cell, and "Jon" is in that cell's text in the note

### Requirement: Live editing never slows dictation
Live Preview, table editing and component controls SHALL add no work on the dictation path. Background image decoding SHALL wait while `NotesWorkGate` is held, and before the rendered image slice merges a supplementary `make g0` run with a real `notes-live` load SHALL pass the shared gate on at least 200 ABBA pairs; this run SHALL NOT replace a release G0 condition.

#### Scenario: Dictation while images load
- **WHEN** the owner holds the dictation key while a Live Preview note has undecoded images on screen
- **THEN** no new decode starts until the gate opens, and the decodes resume after it

### Requirement: Obsidian-compatible round trip
An automated test SHALL build notes only through the editor's controls (menus, choosers, the link editor and, once Live Preview ships, its rendered controls), never typed Markdown, export them as an Obsidian vault, check the Obsidian syntax forms, import the export into a second library and find zero broken links, zero property type changes and identical bodies after the import's link rewrite. A manual open of the export in Obsidian SHALL be optional and SHALL NOT block a merge.

#### Scenario: Export and import
- **WHEN** `LiveEditingInteropTests` runs in `make test`
- **THEN** every component made through controls is present in the exported Markdown in its Obsidian form, and the re-imported library matches the original
