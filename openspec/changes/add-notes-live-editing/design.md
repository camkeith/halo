# Design: add-notes-live-editing

## Context

Base: `develop` at `acc9f4320`, where `add-notes-editor` (15a) is merged but not archived. Nothing was built, run or measured to write this plan. Statements about TextKit 2 behavior are for the spike (D6) to prove.

Sources: [synthesis](../../../docs/research/00-synthesis.md) D1 (TextKit 2, no web view), D15 (one encrypted store, everything user-editable journaled), D21 and D30 (dictation first, `make g0`), D26 (Halo Markdown, Obsidian links, remote resources only on a click), section 5.5 (shortcuts), section 7 (typing p95 under 16 ms), section 8 items 10 and 12 (remote resources, text services), R26 (live preview is large and easy to get wrong) and row 15c. [Report 14](../../../docs/research/14-second-brain.md) section 3.3 (editor, the spike's 50k-word gate and the Obsidian round trip) and 3.4 (Halo Markdown, the remote-resource rule). `add-notes-editor` design D5 (one `HaloTextView`, styled Source, Reading, the per-keystroke rule, the typing gate), D8 (taint as an editor attribute), D11 (completion, "/", Format, task boxes), D12 (attachments, embeds, remote images) and D15 (a note open in more than one view).

What exists in the code at the base:

- `HaloTextView` (`Packages/HaloUI/Sources/HaloUI/Notes/HaloTextView.swift`) holds the note's Markdown in one `NSTextStorage` on TextKit 2. `SourceStyler` restyles the edited block on the main thread and later blocks off it; a note over `SourceStyler.synchronousLoadLimit` (64,000 UTF-16 units) is styled by a background pass, viewport first. `NoteLayoutFragment` draws block fills and the 2 pt margin rule for text from outside Halo (`ruleOffset` 10 pt left of the text, `ruleWidth` 2 pt), and `HaloTextView` offers the "Text from outside Halo" rotor.
- `NoteEditing.swift`: `replace(_:selecting:actionName:)`, the one edit primitive (one `shouldChangeText`, one storage edit, one `didChangeText`, one named Undo), the Format commands, completion (`applyCompletion`), task toggling and link following. A Halo write (`insert(_:)` over the whole text) clears the view's Undo (15a D15).
- `SlashCommand.swift`: 15 commands that replace `/query` with Markdown; Insert Template… removes `/query` and then opens the template sheet. `InsertPicker.swift` and `App/Notes/NoteInsertSource.swift`: the toolbar's plus button (notes, meetings, dictations, Choose Image or PDF…), with the segments All, Notes, Meetings and Dictations.
- `NoteEditorScrollView` (`NoteEditorView.swift`) owns a source view and a separate read-only Reading view rendered from a `ReadingPlan`. Both views and the title (`App/Notes/NoteItemView.swift`) use a 20 pt leading inset (`HaloTokens.Layout.contentInset`).
- `NoteSession` saves `view.string` and `view.taintRuns` after 2 s idle, at most every 10 s while typing, and on blur, mode switch, close and quit. Each save is a version in the change journal.
- `App/MainMenu.swift` builds Halo, File, Edit, Format, View, Ask, Controls, Window, Help. Edit holds Insert… and Insert Template… while Notes ship.
- `HaloNotes`: `BlockScanner` (line-based blocks and inline tokens, callout types, table headers), `LineTable` (UTF-8 to UTF-16 offsets), `SmallEdits` (block ids, Today append, mention links), `TextChange`, and the vault exporter and importer.

**The rule for the whole change: the string in the text storage is the note.** Live Preview is another way to draw it, and every control writes Markdown through `replace(_:selecting:actionName:)` (or, for a table cell, the one note-view function of D9, which ends in the same storage edit). Then saving, Undo, versions, taint, find, export, links, dictation and Ask writes need no second path.

## Decisions

### D1. Scope, slices and what was kept (owner request; synthesis 15c, D26, R26)

The owner's request has two halves: add components without Markdown, and edit them rendered. The first needs no new rendering, so it ships first and alone (slice 1). The second needs the risky part (slice 2), then the components that need their own views (slices 3 and 4). Slices 3 and 4 each have a half that needs no spike: a pure edit model in `HaloNotes` and menu commands that edit the block at the caret in Source. Their in-text views need Live Preview.

| Slice | Delivers | Needs | Size |
|---|---|---|---|
| 1 | Component catalog, Insert menu, block "+" in a new leading gutter, context menu, toolbar Blocks, Format and Turn Into, choosers, link editor, list and quote keys with Backspace, isolation and renumbering, chords. Works in Source. | 15a only | M |
| 2 | TextKit 2 spike, then Live Preview of inline syntax, headings, lists, checkboxes, dividers and quotes; three-view picker; Live Preview default; Settings row | spike | L |
| 3 | `MarkdownTable` and Format › Table in Source (3a); tables as grids with cell editing (3b) | 3a: slice 1; 3b: slice 2 qualified | L |
| 4 | `EmbedEdits` and the Callout, Code and Image submenus and Edit Link… in Source (4a); callout and code heads, links edited in place, inline images, file chips, remote placeholders, supplementary G0 (4b) | 4a: slice 1; 4b: slice 2 qualified | M |

Slices 3 and 4 can be built in either order.

Kept from `add-notes-live-preview`: TextKit 2 only on the real `HaloTextView`, the spike before production wiring with a stop rule, the matched typing gate with completion and inline images, the dictation G0 gate for added background work, no remote fetch on render, accessibility as a stop condition, and byte round trips through views, Undo and save. Dropped: the eight open owner decisions (settled below), Source as the default, line-level reveal (replaced by inline-only reveal, D7), the remote-image owner choice (settled in D12), and the Obsidian receipt as a blocker (D14).

Kept from the next-base draft `add-notes-live-edit` (`b20791ab4`): same-length display paragraphs through `NSTextContentStorageDelegate` (D7), `MarkdownTable` edits that touch only changed rows (D9), a cell editor that writes into the note at once (D9), and list continuation (D4). Not kept: the Reading fallback as a planned outcome (replaced by D6's amendment rule after review), and image width and crop, which go to a follow-up (`add-notes-image-editing`), because the owner's current request is components and rendered editing, and crop adds attachment lifecycle and Privacy Policy work this change otherwise avoids.

### D2. One component catalog, every surface (owner request; 15a D11)

A new `NoteComponent` (`HaloUI/Notes/NoteComponent.swift`) lists each component once: title, SF Symbol, kind (block or inline), the chooser it needs, its chord if any, and a pure edit builder in `HaloNotes` (`BlockEdits`). Every surface reads this one list, so they cannot drift. Surfaces may add rows after the catalog, which `NoteComponent.surfaceExtras` names per surface; `everySurfaceListsTheCatalog` compares only the catalog rows (extras removed by that list) and fails on any row that is neither.

- **"/" menu.** `SlashCommand` becomes a view over the catalog plus one extra row, Insert Template…, last. Filtering and Return work as today, and each row shows its symbol and chord. A component without a chooser replaces `/query` in one edit, as today. A component with a chooser (Table, Callout, Code Block, Link…, Note Link…, Image or PDF…, Date…) leaves `/query` in place and opens the chooser; on commit, one `replace(...)` swaps `/query` for the component (one Undo, named for the component); on Escape nothing changed, no Undo is registered and the caret returns after `/query`. A Halo write to the note while a chooser is open cancels it. Insert Template… keeps today's behavior.
- **Insert menu.** A new top-level menu between Edit and Format (Halo, File, Edit, Insert, Format, View, …), present only when Notes ship, as Format is. It holds the catalog in groups, then after a separator the extras "Note, Meeting or Dictation…" and "Template…", which are Edit › Insert… and Edit › Insert Template… moved here with their selectors unchanged. Pages, Numbers and Keynote order their menus Edit, Insert, Format the same way.
- **Block "+".** One button, a 16 pt `plus` glyph in a 20 pt target, drawn in a new 24 pt leading gutter (D16), left of the margin rule's column, so it never covers the "Text you didn't write in Halo" rule. Its block is the one at the pointer's height over the whole text view row, gutter included, so moving left onto the button never changes its block, and while the pointer is over the button itself it keeps its block. With the pointer outside the text view it sits beside the caret's block. It hides on the first keystroke and shows again when the pointer moves; while hidden it is out of the accessibility tree. It opens the catalog as a menu. A block component goes on a new line after that block, or replaces the block when it is empty. An inline item (Link…, Note Link…, Date…, Today's Date, Current Time) goes at the caret when the "+" is beside the caret's block, and otherwise on a new body line after its block, isolated as D3 says. It is a view placed with `firstRect(forCharacterRange:)`, never a character or an attachment, so it changes no text. VoiceOver names it "Insert block". Keyboard users reach the same items through "/" and the Insert menu.
- **Context menu.** `HaloTextView.menu(for:)` gains Insert (the catalog), Turn Into (D3) and, in later slices, the component's own items (Table, Callout, Code, Link, Image).
- **Toolbar plus.** `InsertPicker` gains a Blocks section above Related, Recent and Results, shown only in the All segment and filtered by the same search field. Its rows insert at the caret like the other surfaces. Blocks rows are disabled in Reading and while a table cell is being edited (D9).

**Choosers take key.** Unlike completion and "/" popovers, which never take key, the choosers and the link editor are popovers that take key: the size grid answers arrow keys and Return, and Other… and the link editor have text fields. Return commits, Escape and ⌘W close without a change, and either way focus returns to the note at its caret.

Components and the Markdown they write (Obsidian-compatible; the form each surface writes is the same):

| Component | Chooser | Markdown |
|---|---|---|
| Body text | none | removes the block's marker |
| Heading 1, 2, 3 | none | `# `, `## `, `### ` |
| Bulleted, numbered, checklist | none | `- `, `1. `, `- [ ] ` |
| Quote | none | `> ` |
| Callout | type menu: Note, Tip, Warning, Danger, Quote (the five Reading draws) | `> [!tip]` then `> ` |
| Code block | language list (Plain Text, Swift, Python, JavaScript, TypeScript, JSON, Shell, HTML, CSS, SQL, Markdown, YAML) and Other… | a fence of three backticks with the info string, an empty line, a closing fence |
| Table | size grid, up to 8 columns by 10 body rows, default 3 by 2 | GFM with outer pipes, header cells "Column 1" to "Column n", `---` delimiters |
| Divider | none | `---` |
| Link… | link editor (D5) | `[text](url)` |
| Note Link… | link editor, note mode | `[[Title]]` or `[[Title\|text]]` |
| Image or PDF… | file panel (the existing `chooseAttachment`, images and PDFs only, as 15a D12) | `![[name]]` through the existing encrypted attachment path |
| Date… | shared date picker (`add-date-picker`) | a link to that day's daily note, as `@` writes it |
| Today's Date, Current Time | none | plain text, as today |

A block component always lands where it parses as itself: on its own line, with a blank line before and after when the neighbor is a paragraph (so `---` never turns the line above into a setext heading and a table never joins a paragraph), and none added next to a blank line or between list items; D3's isolation rule is the general form for every marker change. A code block, table, quote or callout inserted where nothing follows it (the end of the note) is also followed by a blank line and an empty last line, so there is always a line after it to type on that does not join it; the caret lands inside the component. `BlockEdits` returns the edit and the caret, and its tests parse each result with `HaloMarkdown` to prove the intended block came out. A custom code language accepts letters, digits, `+`, `#`, `-` and `.` only, so the fence stays valid.

What changes for "/" against today's `SlashCommandTests`: `/table` opens the size grid and writes the D2 table (today a fixed 2 by 1); `/callout` opens the type menu (today `> [!note]`); `/code` opens the language list (today a bare fence); `/divider` follows the blank-line rule (today `---\n` with no blank line after a paragraph line); "Link to Note" becomes "Note Link…" and opens the link editor (today it types `[[`; typing `[[` still opens completion); Body Text, Link…, Image or PDF… and Date… are new rows. Headings, lists, checklist, quote, Today's Date, Current Time and Insert Template… keep today's Markdown. Date… carries the help "Links to that day's daily note" and Today's Date "Types today's date as text" wherever a surface shows help (the "/" rows, the Insert menu's tooltips, the "+" menu), so the two are not confused.

### D3. Changing a block's kind (Format menu, Turn Into)

Format gains Body Text, Bulleted List, Numbered List, Quote, Callout and Code Block beside its Heading 1 to 3 and Checklist, plus Indent and Outdent. The context menu's Turn Into holds the same block kinds. Each item rewrites the marker of every line in the selected blocks, and adds only the blank lines that isolation (below) needs, as one edit: a heading becomes a list item by swapping `## ` for `- `, a paragraph becomes a callout by adding `> [!note]` and `> ` prefixes, a callout or quote becomes body text by removing them. Over several paragraphs, Quote and Callout also prefix the blank lines between them with `>`, so the result stays one block, and Body Text removes those prefixes again. Code Block wraps the selected lines in fences and Body Text on a code block removes its fences, leaving the content byte-exact. A heading is one line in Markdown, so Heading 1 to 3 over a paragraph that spans several lines joins its lines with one space each (the words stay, the line breaks go), and over several paragraphs makes one heading per paragraph. Turn Into is off in front matter and tables.

**Isolation (one rule for every marker change).** In CommonMark an unmarked line right after a list item, a quote line or a paragraph line continues that block (a lazy continuation), and a `---` or `===` line under a paragraph makes it a setext heading. So any edit that removes or changes a line's marker (Turn Into, Format, Backspace, Return on an empty item or quote line) also adds the blank lines that keep the result parsing as intended: one before the edited lines when the line above would absorb them, and one after when the line below would be absorbed by them or would change them. No blank line is added next to an existing blank line or at the note's start. Concretely:

- Body Text on, or Backspace at the content start of, an item in the middle of a list splits the list around a body paragraph: `- a`, `- b`, `- c` becomes `- a`, blank, `b`, blank, `- c`. A numbered list split this way keeps its later numbers (`1. a`, blank, `b`, blank, `3. c`), which CommonMark draws as written, so nothing outside the edited line and its new blank lines changes.
- Body Text on lines in the middle of a quote or callout splits it with blank lines; the tail becomes a plain quote, because a callout's type lives on its head line.
- A heading that becomes body text directly under a paragraph line, or over a `---` or `===` line, gets a blank line on that side.
- Return on an empty list item, quote line or callout body line (D4) never leaves an empty line directly under the block: at the block's end the result is the block, a blank line and an empty line with the caret; in the middle the block splits the same way, with the caret on the empty line between the halves. Until something is typed on that line, the halves still parse as one loose list or one quote; the first character typed makes them two blocks. Backspace on that line while it is still empty removes it and the blank lines on each side, joining the halves again, one Undo.

`BlockEdits` tests parse every result with `HaloMarkdown` and check the edited lines' kind and each neighbor's kind (task 1.1). `BlockScanner` already models lazy continuation (`continueLazily`), so Source styling, Reading and the parser agree once the bytes are right.

### D4. Lists without markers (draft D4)

Return at the end of a list item starts the next item with the same marker, the next number, or an empty checkbox, keeping the indent and any `> ` prefix. Return on an empty item removes its marker and ends the list, with D3's isolation (a nested empty item outdents one level first); in the middle of a list it splits the list. Return in the middle of an item moves the rest into the new item. Tab and Shift-Tab in a list item indent and outdent it by the parent item's content offset (the width of the parent's marker plus its spaces, so `10. ` gives four), else two spaces under a top-level `-` item.

**Quotes and callouts.** Return in a quote or callout body line starts a new line with the same `> ` prefix (the rest of the line moves with it when the caret is mid-line). Return on an empty body line (only its `> `) ends the block with D3's isolation: at the block's end the caret goes to an empty line after a blank line, and in the middle the block splits. One Undo each, as for lists. These keys write the same bytes in Source and Live Preview.

**Backspace.** In Live Preview, Backspace at the content start of a line:

- in a nested list or checklist item outdents it one level;
- in a top-level list or checklist item, or a heading, removes the whole marker and makes the line body text, with D3's isolation;
- in the first line of a quote removes its `> ` and makes the line body text, with D3's isolation;
- in any later quote or callout body line joins it to the line before (the line break and that line's `> ` go, as deleting a line break does in any editor), so the block stays one block;
- in a callout's first body line, once slice 4b draws callout heads, selects the head unit, and a second Backspace turns the callout into body text (D10);
- just after a unit selects the unit first (D7).

In Source, the rule applies only to an empty list or checklist item (the line is its marker and the caret is at its end), which becomes an empty line with D3's isolation, so Return then Backspace never leaves `- [ ]` behind and what is typed next starts a paragraph; elsewhere Backspace in Source deletes one character, as today.

**Numbers.** When a list key adds, removes, indents or outdents a numbered item, the later items of the same list at the same depth are renumbered in the same edit, but only if they counted up by one before the edit (a list written as all `1.` is left alone). Splitting a list (D3) is not a removal: the items after the split keep their numbers. Those lines belong to the list being edited, so the edit stays one Undo and its tests check that nothing outside the list changed.

**Tab in body text.** In Live Preview, Tab at the content start of a body paragraph does nothing (the system beep), because a leading tab would turn the paragraph into an indented code block; Tab after the first character types a tab, as today. Source keeps today's Tab, since its syntax is visible.

None of this runs in code blocks, front matter or while marked text is composing, or while the completion popover is open (it keeps Return and Tab). Each key is one Undo. It applies in Source and Live Preview except where a rule names one view.

### D5. The link editor (owner request; 15a D11, D12)

`LinkEditor` (`HaloUI/Notes/LinkEditor.swift`) is a popover with two fields: Text and Target. Text takes key first when it is empty, else Target. Target is a search field over notes (the `[[` completion source and `TitleMatcher`), which also accepts a URL; a target that is a note writes `[[Title]]`, or `[[Title|text]]` when the text differs, and a URL writes `[text](url)`. Anchors (`#heading`, `#^block`) come from the same completion as today. Buttons: Remove Link (keeps the text), Open (follows it with the existing `LinkPolicy`; for a web URL it carries the arrow glyph and the help "Opens in your browser"), Done.

Escaping, so a typed value can never break the link or the paragraph: a line break in Text becomes a space; `[`, `]` and `\` in Text are written with a backslash in `[text](url)`; a URL with a space, `<`, `>` or an unbalanced parenthesis is written in the `<...>` destination form; a note link whose title or text holds `|`, `]]` or a line break falls back to `InsertItem.link(title:url:)` with the note's `halo:` URL, as the plus picker does today. Each case is a `LinkEditorTests` case that parses the result back.

It opens from Insert › Link…, Insert › Note Link…, Format › Link… and ⌘K with a selection (as today), and Format › Edit Link… or ⌘K with the caret inside a link. ⌘K with an empty selection outside a link stays the library palette (synthesis 5.5). Format › Edit Link… ships with the link editor in slice 1; slice 4b only adds the context menu item and the ⌥ hover in Live Preview (D10). When the link's target is a daily note (a title in the daily note format that Date… and `@` write), the link editor shows the shared date picker in place of the note search, so a date can be picked again; a new date rewrites only the target. The editor never fetches a URL or a page title.

### D6. A spike decides Live Preview, with a stop rule (synthesis D1, R26; report 14 section 3.3)

Before any slice 2 code, a spike on a scratch branch proves D7 on the real `HaloTextView` with synthetic notes only. It passes only if all hold:

1. Typing on `NoteFixture.large(words: 50_000, seed: 15)` in Live Preview, with completion results accepted and at least three decoded local images visible, stays under 16 ms at p95 and 33 ms at p99, and so does a matched Source arm on the same edit indices (D13).
2. Caret, click, drag selection, arrow keys, word selection and Find land on the right characters in paragraphs with hidden syntax, also with CRLF, emoji, combining marks, CJK and right-to-left text; the caret skips block markers and steps over a unit as one position; a drag that ends partly in a unit selects all of it.
3. Composing Japanese text with marked text works in a paragraph with hidden syntax and in a heading.
4. The view stays on TextKit 2 (`didSwitchToTextKit1` false, `textLayoutManager` non-nil).
5. The custom paragraph has the same UTF-16 length as its source range, and `textStorage.string` never changes.
6. VoiceOver can reach and press an attachment's control (a checkbox) inside the text. Whether VoiceOver speaks hidden syntax characters is recorded (D11); that part is not a stop condition.
7. A multi-line table can be one view with its other lines skipped or collapsed, and a text view placed over it keeps first responder while those lines change (slice 3b's need).

The spike records its numbers and observations in this file under "Spike result" and sets the one status line below. A missing, inconclusive or failed spike on any of points 1 to 6 withholds Live Preview: no picker item, no setting, no claim, and notes keep opening in Source. Slice 1 ships either way, and slices 3a and 4a ship in Source either way (their edit models and menu commands need no Live Preview). Slices 3b and 4b stop: they are designed for Live Preview, and no task builds them on Reading until a reviewed amendment to this design re-plans them. Known needs for such a Reading plan, recorded so an amendment starts from them: `ReadingTable.Cell` carries only display text and runs, no source range (`ReadingPlan.cell(_:)`), so Reading cells and callout and code heads need source ranges; Reading is a separate read-only view planned off the main thread, so a cell editor over it needs a placement rule and a re-plan rule that runs under `NotesWorkGate`; callout heads, fold and start-folded need `ReadingRenderer` and `ReadingAttachments` changes. Point 7 has its own status line. It passes when either skipped lines or collapsed zero-height lines keep the overlay first responder, and the spike records which. If neither does, the line reads `Table disposition: literal`: slice 3b stops as it does under `withhold`, tables stay literal and dimmed in Live Preview, and slice 3a's Format › Table menus still edit them. Under `withhold` the table line reads `literal` too.

Spike disposition: pending
Table disposition: pending

### D7. Live Preview drawing (synthesis D1, D26; draft D2, D3)

`SourceStyler` already finds every piece of syntax to dim it. It also marks those ranges with a new attribute, `.haloSyntax` (`NoteSyntax`: `hidden`, `marker`, `bullet`, `taskBox`, `rule`, later `tableRow`, `fence`, `calloutHead`, `image`, `file`), at no extra scan cost. A new `LivePreviewDisplay` (`HaloUI/Notes/LivePreviewDisplay.swift`) is the `NSTextContentStorageDelegate`. For a paragraph with `.haloSyntax` it returns an `NSTextParagraph` of exactly the same UTF-16 length (Apple's header requires it): hidden ranges get a near-zero font and clear color, a bullet marker draws as a bullet, a checkbox, a rule and later an image, a table header or a callout head draw as one attachment through `NSTextAttachmentViewProvider` with the rest of their syntax hidden. All other attributes are copied, so fills, taint rules and styles still draw on paragraphs; D18 covers lines that a view draws instead. Attachments are kept by start offset and moved with each edit, as `SourceStyler` moves its entries, so a focused control survives typing elsewhere.

**Block markers never reveal.** Heading `#`s, list markers and their indent, checkbox markers, quote and callout `> ` prefixes, callout heads and code fences stay drawn (or hidden) while the caret or selection is in their block, so the heading, list item or quote being typed in looks like every other one. A list item's indent is hidden but its depth is not: each level draws with a paragraph head indent and a hanging indent for wrapped lines, as Reading's lists do, so nested items never render flush left. Markers are not caret positions: Left Arrow at a line's content start goes to the end of the line before, a click on a marker places the caret at the content start, and a collapsed caret at a marker's start or inside it moves to the content start. A selection end strictly inside a marker moves to the content start, while a selection end exactly at a line start is kept, so ⌘A then Delete on a note that starts with `# Title`, or deleting a triple-clicked list item, takes the markers with the text. A block's kind changes through Format, Turn Into, the chords and Backspace (D4); Source, one click away, shows the syntax.

**Inline syntax reveals at the caret.** An emphasis, strike, highlight, code span or tag shows its syntax while the caret or a selection end touches it, and only that element (decision R-P3 under "Review decisions"). Links and note links never reveal: their brackets, destination and a note link's `Title|` part stay hidden, the shown text is edited in place, and the target changes only through the link editor (D5, decision C-P5). Their edges are resolved instead: typing at the end of a link's shown text goes after the link and typing at its start goes before it, as in Pages and Google Docs, so a link never grows by accident. In a note link without display text the shown text is the title, so typing in it changes the target, as in Obsidian. Nothing reveals without focus, so a note opens fully rendered, and during a mouse drag nothing changes until mouse up.

**Units.** Checkboxes, dividers and, in later slices, tables, callout and code heads, collapsed closing fences, images and file chips are units. They never reveal and are edited through their controls. Left and Right Arrow step over a unit as one position, and so do Up and Down except into a table grid, which they enter (D9); Shift-arrow selects a unit whole, and a deletion or selection that would take part of a unit takes all of it (Backspace after a divider first selects it, a second Backspace deletes it, one Undo). A Halo write or an Undo that leaves the caret inside a marker or a unit moves it to the nearest content position.

**Leaving a block at the end of a note.** A code block, table or callout that ends the note would leave no line below it to type on in Live Preview, because its closing fence and row lines are not caret positions (a quote's way out is Return on an empty line, D4). D2 adds a blank line and an empty last line when such a block is inserted. For a note that already ends in one, Down Arrow on its last line (the last code line, a cell in the last row, the last body line), Escape from a table cell and a click below the last block add a blank line and an empty last line after it as one Undo ("New Paragraph") and put the caret there. This is the only edit that navigation makes; every other caret move, click and selection changes nothing.

**Redraw.** A caret move redraws only the paragraphs whose inline elements entered or left the revealed set, with `edited(.editedAttributes, …)`, which sends no text-change notification, so nothing is saved and no Undo is registered. While an edit is pending (`pendingEdit`), the revealed set waits until `didChangeText`, because block positions are old until then. Revealing and folding are cuts, never animated, so Reduce Motion needs no rule.

**Large notes.** A note over `synchronousLoadLimit` gets its `.haloSyntax` marks from the same background pass that styles it, viewport first. Until a block's marks land it draws as Source does (dimmed syntax), and each block changes at most once. The text never changes, and a test opens `NoteFixture.large(words: 50_000, seed: 15)` in Live Preview and checks that, after `waitUntilIdle()`, the viewport's blocks draw rendered.

| Markdown | Live Preview |
|---|---|
| `#` to `######`, `> ` | hidden (headings keep their size; quotes keep their fill) |
| `**`, `*`, `_`, `~~`, `==`, backticks of a code span, ` ^id` | hidden away from the caret |
| `[[Note]]`, `[[Note\|text]]`, `[text](url)`, `<url>` | the shown text in ink with an underline (dotted when unresolved), never in an accent or gold color, as in Source; syntax never revealed, the target edited in the link editor |
| `-`, `*`, `+` list markers | a bullet; depth drawn as a head indent per level |
| `1.`, `1)` | the number as written, not a caret position |
| `- [ ]`, `- [x]` | a checkbox (D8) |
| `---`, `***`, `___` | a rule |
| tables, callouts, fenced code, images, files | literal and dimmed until slices 3b and 4b draw them |
| front matter, raw HTML, footnotes, escapes, unresolved or malformed syntax | literal, as in Source |

**Typed text that is Markdown renders as Markdown.** Live Preview draws whatever the text means in Markdown, so `2*3*4` shows the 3 in italics between hidden asterisks, a line typed as `2. Then` becomes a numbered item, and four leading spaces make a code block. That is the cost of the note staying Markdown, recorded as a known limitation here and in DESIGN.md: the asterisks show at the caret and Source shows everything. A follow-up may add a "Keep as Typed" command that escapes a selection; this change does not.

Copy gives Markdown with taint runs, as today. A plain click places the caret; ⌘-click and ⌘⏎ follow a link, as in Source (15a D5).

**Find.** Find and Replace act on the stored text, as in Source. A match in an emphasis, code span or tag reveals it (the caret touches it). A match in a link's hidden destination or `Title|` part selects the whole link, which Format › Edit Link… then edits. A match inside a block marker or a unit's syntax selects that whole marker or unit and draws it selected; in a table cell it opens the cell editor with the match selected (slice 3b); in a folded callout it unfolds that callout on screen (slice 4b). Replace changes only the exact match. The incremental highlight draws on the shown text, and a match inside hidden syntax shows on its marker or unit.

### D8. Checkboxes and dividers (15a D11)

A checkbox is a unit covering `[ ]` or `[x]`, with its `- ` and trailing space hidden. A click toggles it through `toggleTask(markerAt:)`: one character, one Undo, as in Reading. Shift-Left Arrow at the item's content start selects the box; with the selection exactly on a box, Space toggles it instead of typing. VoiceOver exposes it as a checkbox with its state and press action. A divider is a rule, selectable as one unit and deleted whole.

### D9. Tables (draft D6, D7; report 14 section 3.3)

**Edit model (slice 3a).** `MarkdownTable` (new, `HaloNotes`) reads the table at an offset (header, delimiter with alignments, rows, cells with trimmed ranges) and returns edits: replace a range inside a cell, insert and delete a row or column, set a column's alignment (`---`, `:---`, `:---:`, `---:`), delete the table. Rules: only touched lines change; spacing, alignment markers and line endings elsewhere stay as written; a typed or pasted `|` is stored as `\|` and a pasted line break becomes a space; a cell ending in an odd number of backslashes gets one space before the next pipe; an empty cell's text starts one space after its pipe, adding that space when the row has none; a row that would stop being a row gets outer pipes; a table whose header and delimiter split into different cell counts stays text. Cells split on every unescaped `|`, inside a code span too, which is what GFM and cmark-gfm under `HaloMarkdown` do; `ReadingPlan.cells(in:)` today keeps a `|` inside backticks in one cell, so it moves into `MarkdownTable` with the GFM rule and both views agree with the parser (a byte-neutral display change for such rows). `HaloInline.wikilink` learns that `\|` inside a table is the display separator (`[[Note\|text]]`, Obsidian's form), so such links stop reading as target `Note\`.

Format › Table (Add Row Above, Add Row Below, Add Column Before, Add Column After, Delete Row, Delete Column, Align ▸ Left, Center, Right, Delete Table) and the same items in the context menu act on the table at the caret in Source and Live Preview through these edits, one Undo each. Delete Row is off on the header; Delete Column is off on the only column.

**Grid and cell editor (slice 3b).** In Live Preview the header line draws one `NoteTableView` (an `NSView` grid with the Reading table's lines and fonts), and the other lines are skipped. One cell editor, a `HaloTextView` with the note's paste provider, text services policy and reading style and `allowsUndo` off, sits over the active cell as a subview of the note view.

- **What the cell editor holds.** Its storage is the cell's exact source text (its trimmed range in the note) with that range's taint runs, and it draws through `LivePreviewDisplay`, which hides the `\` of each `\|` and an inline element's syntax away from the caret. Because the two strings are equal, a cell offset is the note offset minus the cell's start; there is no second text model and no escape map. `\|` is one caret position: arrows move over the pair as over one character and a deletion takes both. A `\` is hidden only when it escapes the `|` after it, that is, when an even number of backslashes (zero included) precede it, so `\\\|` shows a literal backslash and a pipe. The editor's range is the cell's trimmed range at entry, moved by its own edits and not re-trimmed on each key, so a typed leading or trailing space keeps the constant offset; the next entry trims again.
- **How a key reaches the note.** Each change in the cell editor (range and replacement, with the replacement's own attributes: first-party for typing and dictation, the paste provider's runs for a paste) becomes the minimal `MarkdownTable` edit of that sub-range, written at once through one new note-view function (`willInteract`, `shouldChangeText`, replace, `didChangeText`). A typed `|` is inserted as `\|` and a pasted line break as a space, in the cell editor and the note alike. The cell's other characters and their runs are never rewritten, so a pasted run already in the cell keeps its taint. The function calls the note view's `willInteract` first, so a note view that is a mirror (15a D15) becomes the editing view before the write instead of refusing it.
- **Undo.** The note's per-key Undo is off during a stay: the first change records that row line's bytes and runs, and when the stay ends (Tab, Shift-Tab, Return, Escape, a click elsewhere, focus loss, or ⌘Z) the note view registers one "Edit Cell" Undo that restores them, with its Redo. A paste, a dictation or a format command in a cell ends the stay and is its own step through the same mechanism. ⌘Z in a cell ends the stay, then undoes it, and the cell editor re-reads its cell from the note after any Undo or Redo. A Halo write ends the stay, keeps its keys in the note and clears the view's Undo, as for any typing before a Halo write (15a D15); the cell editor then re-reads its cell, or closes when the table is gone.
- Adding or deleting a row or column and changing alignment are one Undo each.

**Entering a table.** Down Arrow on the line above a table enters the header cell under the caret's horizontal position, and Up Arrow on the line below enters the last row's cell under it (the first or last cell when the caret is past the grid's edge). With the table selected as a unit (Shift-arrow, or Find on a delimiter), Return enters the first header cell. A click in a cell, Find in a cell (D7) and a new table (task 3.8) enter it too. A cell's accessibility press (VO-Space) opens the cell editor on that cell. With the table selected as a unit, Format › Table's row and column items are off and Delete Table is on, because no row or column is active.

Keys: Tab and Shift-Tab move between cells; Tab in the last cell adds a row. Return moves down and adds a row at the end. Up and Down leave the cell at its first and last line: Up from the header goes to the end of the line before the table, Down from the last row to the start of the line after it. Escape puts the caret at the start of the line after the table. When the table ends the note, Down from the last row and Escape first add that line (D7, "Leaving a block at the end of a note"). Controls: "Add row" and "Add column" buttons at the table's edges on hover and while a cell is active, and a column header menu (Align Left, Center, Right; Add Column Before, After; Delete Column), beside Format › Table and the context menu.

In a cell: Dictate and Insert write into the cell with line breaks and pipes made safe; a pasted or chosen image becomes an embed in that cell; block components, Turn Into, Insert Template, the plus picker's Blocks rows and Organize Words (`notes-ai`) are off; a voice command's plain result goes into the cell and a result with blocks goes after the table (the rule `add-voice-commands` already states). Tables inside quotes or lists, and tables over 1,000 cells, stay literal in Live Preview; Reading draws them, and Format › Table still edits them.

### D10. Callouts, code blocks, links and images (slice 4; 15a D12)

Slice 4a, in Source and Live Preview, from the caret's block: Format › Callout (Type ▸ Note, Tip, Warning, Danger, Quote and "Other: name" when present; Collapsed by Default, Expanded by Default, No Default Fold), Format › Code (Language ▸ the D2 list and Other…; Copy Code), and Format › Image (Edit Alt Text…), through `EmbedEdits` (Format › Edit Link… is slice 1's, D5). Slice 4b draws them in Live Preview:

- **Callouts.** The `> [!type]` line draws a head view, always: the type's symbol and title, a type menu (an existing other type shows checked as "Other: name" so it is never lost) and a fold chevron. Choosing a type rewrites only the type word (one Undo). The chevron folds the callout's body on screen only; it changes no text and is forgotten when the note closes; Format › Callout › Fold or Unfold does the same from the keyboard. "Collapsed by Default" writes Obsidian's `-` fold marker after `]`, "Expanded by Default" writes `+` and "No Default Fold" removes it, one Undo each, and Live Preview starts folded when `-` is present. Reading drawing does not change in this change (a follow-up or D6's amendment may fold it there too). The head is a unit; deleting it turns the callout into body text (Turn Into › Body Text), one Undo. The body stays editable text on the quote fill, with its `> ` prefixes hidden.
- **Code blocks.** The opening fence draws a head view, always, with a language pop-up (the D2 list plus Other…) and Copy; the closing fence collapses into a unit that is never a caret position (D7). Neither fence reveals; the head is a unit, and deleting it turns the block into body text with its content byte-exact. The pop-up rewrites only the info string (one Undo). Copy puts the code's text on the pasteboard, plain text plus Halo's taint runs, and says "Copied". The content stays editable in Martian Mono on the sunken fill; Return and Tab inside it type as in Source (no list keys). No syntax highlighting.
- **Links.** A rendered link or note link shows its text (D7). Besides Format › Edit Link… and ⌘K with the caret in it (slice 1), the context menu and a pause of the pointer over it with ⌥ held open the link editor (D5) on that link; Done rewrites only that link's span (one Undo).
- **Images.** A local image (`![[name.png]]` or `![alt](name.png)` that resolves to a note attachment) draws inline at its natural width capped to the 680 pt measure, from bytes decrypted in memory by the existing attachment read, decoded with ImageIO off the main thread at no more than the measure's pixel width, into an in-memory cache of at most 64 MB, never to disk. Reads wait for `NotesWorkGate.waitUntilOpen()` (injected into HaloUI as a closure, since the gate lives in the App), so a note with pictures never competes with a dictation. The cache clears on note close and library lock, and a result for a closed note, an older content generation or a purged attachment is dropped. An image is a unit: a click selects it, Delete removes the embed whole. Edit Alt Text… (context menu, Format › Image, VoiceOver action) opens a one-field popover: for `![alt](path)` it rewrites the alt text; for `![[name]]` it writes `![[name|alt]]`, keeping a trailing numeric width part where one exists. An existing width is never changed or dropped.
- **PDFs and other embeds.** A PDF embed draws as a file chip with its symbol, name and Open (the existing PDF sheet); Reading still draws the first page. An embed of any other attachment (an imported file Halo keeps by name) draws as the same chip, with Open only when Halo can show it.
- **Remote images.** An `https` image draws an inert 64 pt placeholder: "Image from host" with "Show in Reading View", which only switches the view; Reading keeps the existing Load image, Load All, consent and Offline rules. An `http` image is a browser link, as in Reading. Nothing in Live Preview calls the remote image loader.

### D11. Accessibility (synthesis section 2.9; DESIGN.md)

Every control is an accessibility element with a plain name and action: block "+" ("Insert block", out of the tree while hidden), checkbox (checkbox role, value, press), table cells (cell role, row and header names, editable, press opens the cell editor), table buttons, callout type and fold, code language and Copy, image (its alt text as the description, Edit Alt Text action), file chip.

Choosers and the link editor: the size grid is a group whose selected cell reads "4 columns by 3 rows" and is announced on each arrow key, Return commits it and VoiceOver's press does the same; the language list and the Other… field are labelled "Code language"; the link editor's fields are labelled "Link text" and "Link target", and the first responder follows D5. Each returns focus to the note's caret when it closes.

An existing table is entered from the keyboard with Up and Down Arrow, or Return on the table selected as a unit (D9). Every action also exists in the menu bar, which the keyboard reaches with ⌃F2 and the chords, so nothing needs a pointer: Insert (the catalog), Format (block kinds, Indent, Outdent, Link…, Edit Link…), Format › Table (D9), Format › Callout (Type ▸, Fold or Unfold, Collapsed by Default, Expanded by Default, No Default Fold), Format › Code (Language ▸, Copy Code) and Format › Image (Edit Alt Text…). The spike records whether VoiceOver speaks hidden syntax characters in Live Preview text; if it does and an override of the text view's accessibility string APIs that keeps ranges cannot stop it, Live Preview reads like Source does today (no worse), the design records it as a known limitation, and Reading remains the clean way to listen. ⌃⌥ chords while VoiceOver runs are handled in D15.

### D12. Views, default and the Settings row (owner request settles old O2, O5, O6)

`NoteEditorMode` becomes `livePreview`, `source`, `reading`. Live Preview and Source are the same `sourceView` with display on or off, so switching between them changes drawing only: the switch itself is no edit, and the caret and top block stay. Pending text is committed at any switch, as the base "Saving versions" requirement says for a mode switch, so a note with no edits writes no version. The toolbar picker shows Live Preview, Source, Reading. ⇧⌘E switches to Reading and back to the note's last editing view; from a note opened in Reading it goes to the default. No new chord.

Settings › Notes gains one row, "Open notes in" with Live Preview and Source (`notes.editingView`, Live Preview when missing or unknown, reset by Reset Settings). The toolbar picker changes the open note's view until it closes, as Obsidian's default mode and per-tab toggle work. The row and the Live Preview picker item exist only once the spike and the slice 2 gates pass (D6). Remote images in Live Preview use D10's inert placeholder (old O6 settled as its recommendation).

### D13. Measurement gates (synthesis D21, D30, section 7, R26)

**Typing.** `EditorTypingPerformanceTests` (opt-in `HALO_PERF_TESTS=1`, `-c release`, public API only, never in CI) gains a matched Live Preview arm: the same fixture and seed, 20 positions, 2,000 inserts and 500 deletes per arm, each timed from the edit through viewport layout and synchronous styling and display. The Live Preview arm runs with a `completionSource` whose results are accepted and, from slice 4b on (and in the spike), with at least three local images decoded and visible near the edit positions; at least 500 timed edits fall where completion or an image is active, and the Source arm uses the same indices. Both arms and both matched subsets pass p95 under 16 ms and p99 under 33 ms. The receipt records counts, p50, p95, p99 and max per arm, device, OS, Xcode, commit and fixture. It runs in the spike, at the end of slice 2, again in slice 3b with its table positions typing in the cell, and in slice 4b with images. Missing witnesses (no accepted completion, no visible image, TextKit 1) or any skipped test invalidate the run. Source measured p95 2.00 ms and p99 2.53 ms when 15a shipped; that is context, not a baseline.

**Halo writes.** `BusyWindowPerformanceTests` (AppTests, opt-in) gains a Live Preview arm: a Halo write to an open 50,000-word note in Live Preview, including the display and attachment rebuild after the reload, holds the editor read-only under 200 ms at p95, as the base requirement asks of Source.

**Dictation.** Slices 1 to 3 add no background work: their edits and display run on the main actor within the edited block or viewport, and a test asserts that `LivePreviewDisplay` and its attachment providers start no detached task. `SourceStyler`'s existing large-note pass (a `Task.detached` at `.userInitiated`, which Source uses today) also sets `.haloSyntax`; it keeps its priority and is not newly parked, so Live Preview adds no dictation-path work there either. Slice 4b adds background image decoding, so it adds a Debug-only `notes-live` load to `make g0` (an open Live Preview note scrolling through local images, decoding for real, parked by `NotesWorkGate`) and passes the shared gate on at least 200 ABBA pairs in the lead's idle-Mac slot (p50 load over idle at most 1.05, p95 under the reporter's cap, the gate's other clauses). A no-op load does not count. This is supplementary coverage, not a release G0 condition.

### D14. Byte fidelity and Obsidian compatibility (synthesis D15, D26; report 14 sections 3.2 and 3.3)

**Editor round trip.** `LiveEditingRoundTripTests` (AppTests, default `make test`) opens synthetic notes with every component and awkward text (CRLF, combining marks, emoji, CJK, RTL, malformed links, YAML, code, images) in a temporary encrypted library, switches through every view, moves the caret through every block (by selection and arrows, never the end-of-note Down Arrow that D7 makes an edit), saves, closes and reopens, and asserts identical UTF-8 bytes, identical taint runs and no new version. Every control (each catalog insert, Turn Into, list key, table edit, type, fold marker, language, link edit, alt text) is then applied once and checked three ways: the bytes outside the edited range are unchanged, the result parses to the intended block, and one Undo restores the exact bytes and runs. `expectOnlyChanged` lives in `HaloNotesTests`, so AppTests gets its own copy (`AppTests/EditAssertions.swift`).

**Interoperability, automated.** `LiveEditingInteropTests` (AppTests, default `make test`) builds a synthetic library of 50 notes only through the rendered controls (no typed Markdown), exports it with the vault exporter to a temporary folder, checks each file's syntax forms against the Obsidian forms in D2 and D10 (callout header, fold marker, fence info string, GFM delimiter and alignment, checkbox, wikilink with display text, `\|` in tables, embed with alt), imports the folder into a second temporary library, and asserts zero broken links, zero property type changes and identical bodies. The exporter rewrites wikilink targets to relative paths and the importer maps them back, so the fixture is one flat folder of notes with unique titles, and bodies are compared after the import's own link rewrite. The existing `make vault-acceptance` 1,000-note round trip is re-run once on the final slice with these notes added to its fixture. Agents can run both.

**Interoperability, manual (owner-optional).** `TEST_RUNNER_HALO_VAULT_KEEP_OBSIDIAN_FIXTURE=1 make vault-acceptance` keeps the synthetic export; the owner may open it in Obsidian 1.15.1 or newer and look at the components. It is recorded if done and blocks nothing, replacing old O3. Report 14 section 3.3 says so.

### D15. Shortcuts (synthesis 5.5; `LibraryShortcuts`)

New menu chords, added to `NoteShortcuts` and the shortcut table with owner `add-notes-live-editing`, status bound while Notes ship. The lists, Quote and Table follow Apple Notes, the Mac's built-in notes app:

| Item | Chord | Why this chord |
|---|---|---|
| Body Text | ⌃⌥⌘0 | ⌥⌘ digits are view modes and ⌃⌘ digits Calendar views; ⌃⌥ digits are inspector tabs; Apple Notes' ⇧⌘B, ⇧⌘T and ⇧⌘H are taken in Halo |
| Heading 1, 2, 3 | ⌃⌥⌘1, ⌃⌥⌘2, ⌃⌥⌘3 | same family as Body Text |
| Bulleted List, Numbered List, Checklist | ⇧⌘7, ⇧⌘9, ⇧⌘L | Apple Notes' chords; ⇧⌘8 (Notes' dashed list) stays free |
| Quote | ⌘' | Apple Notes' Block Quote |
| Code Block | ⌥⌘C | free in Halo, which has no Font menu |
| Table… | ⌥⌘T | Apple Notes' Table; Halo has no toolbar toggle on it |
| Link…, Edit Link… | ⌘K (existing) | with a selection or the caret in a link; otherwise the palette |

⇧⌘L is also the default chord of the system Services item "Search With Google"; an app menu item takes precedence in its own windows, as in Apple Notes.

Keys inside the editor extend the meaning of existing rows instead of adding a second row for the same key (the table allows each chord once): Return "Open, or a new list item or table row in a note", Space "Quick Look, or check a selected checkbox in a note", Escape "Close the Palette, or leave a table cell", and new rows Tab "Indent a list item or next table cell" and ⇧Tab "Outdent a list item or previous table cell". ⌫ "End a list item or heading at its start in a note" extends Calendar's reserved "Delete Event" row when Calendar ships, and is its own row otherwise. `ShortcutCollisionTests` checks the built menus against the table, so a chord AppKit or another menu already uses fails the build's tests. Inline Code keeps no chord (⌘E is Correct Dictation, 15a M2). The Keyboard Shortcuts sheet reads the table, so it lists them.

**VoiceOver.** ⌃⌥ is the VoiceOver modifier, so while VoiceOver runs it takes every chord that holds both ⌃ and ⌥. The Keyboard Shortcuts sheet (`ShortcutSheetInputs.make(voiceOverRunning:)`, as `add-onboarding-shortcuts` does for Control and Option) then marks each such row "VoiceOver uses this chord. Use the menu instead." This covers the new ⌃⌥⌘ rows and the existing ⌃⌥ inspector tab rows with one rule; the menus still reach every item. ⇧⌘J (Apple Notes' Subheading) is free in `LibraryShortcuts` if the owner later wants one heading chord that VoiceOver does not take; this change does not bind it.

### D16. Look (DESIGN.md Touchstone; 15a D20)

Touchstone as it is. Nothing is gold. Controls are ink-2 symbols with the soft rounded hover fill and no outline at rest. The table uses the Reading table's lines and fonts; the active cell has the neutral selection fill. Callout heads use the Reading callout symbols on the sunken fill. The code head is Martian Mono 11 ink-2. A selected image or unit has a 1 pt ink-2 outline.

**Gutter.** The note column gains a 24 pt leading gutter in front of the existing 20 pt inset, in Live Preview, Source, Reading, the As of view (the same `NoteEditorView`) and the title alike (`NoteEditorView.fitMeasure` and `NoteItemView`), so the text stays aligned with the title and does not move at a view switch. Measured from the text container's leading edge (the x `NoteLayoutFragment` measures `ruleOffset` from): the column edge is 44 pt left, the margin rule spans 10 to 8 pt left (`ruleOffset` 10, `ruleWidth` 2), and block fills start at the edge itself (`blockFillRect`). The block "+" is centered 28 pt left of the text, so its 20 pt target spans 38 to 18 pt left: 6 pt from the column edge and 8 pt clear of the rule. The "+" is ink-3 on ground at rest and ink-2 on its sunken hover fill; `Scripts/design-contrast/check.py` classifies both uses and `contrastTests` declares them in the existing `nontext_3` group (the 3:1 control floor), measured in light, dark, lightHC and darkHC. The measure stays 680 pt; at narrow widths it loses the gutter's 24 pt. History's Comparing diff keeps its own layout, a line list with its own marker column rather than the note laid out in the measure. Notes text now starts 24 pt further in than Dictations, meetings and Home; DESIGN.md Layout ("Content inset 20") and the Notes "Measure" bullet record that exception in slice 1.

**Keyboard focus.** In-note controls (the "+", table buttons and header menu, callout and code pop-ups, chips) show the system focus ring when they have keyboard focus. That ring is graphite, the app-wide `focus.ring` token, as in the shared date picker. DESIGN.md's "Nothing in a note is gold or graphite" is about the note's content; the focus ring is the keyboard target's chrome, and DESIGN.md gains that exception in slice 1.

**Choosers and the link editor.** Popovers that take key (D2): xl 12 radius, an opaque `surface` fill, the system window shadow, no glass, rows as in the completion popover; the size grid's chosen cells use the neutral selection fill, never graphite or gold, as the completion rows do; Return commits, Escape and ⌘W close, focus returns to the caret. DESIGN.md's Notes editor section gains them, Live Preview, the reveal rule and these controls in the slice that ships each; the colors are existing tokens, so the contrast check needs only new component uses classified.

### D17. Privacy and logging (synthesis section 8 items 10 and 12)

No passive network: no render, caret move, view switch, link edit or image placeholder calls a loader or opens a URL. Text services stay as 15a set them in the cell editor and the popovers. The link editor does not unfurl URLs. Images decrypt in memory only, as the Privacy Policy already says, so it does not change. New log lines carry codes and counts only (`notes live preview spike result=`, `notes component insert kind=`, `notes table edit kind=`, `notes image decode ms=`), never note text, titles, URLs, languages, alt text, file names or their lengths.

### D18. Provenance on rendered components (15a D8; DESIGN.md "Text from outside Halo")

`NoteLayoutFragment` draws the margin rule beside paragraphs. Lines that a view draws instead (table rows under a skipped line, callout and code heads, a collapsed closing fence, image and chip lines) would otherwise lose it. Each such view draws the same 2 pt ink-3 rule at the same x beside any row or unit whose source range holds text that is not first-party: the grid per row, a head beside its line, an image or chip beside its unit. The help stays "Text you didn't write in Halo". The "Text from outside Halo" rotor still visits these ranges; for a range inside a unit it returns that unit's accessibility element, and for a range in a table cell it returns the cell. A Live Preview fixture with a pasted table row, an imported code block and an imported image covers it in tests and in the `notes-live-table-foreign` and `notes-live-foreign` snapshots.

## Files each slice owns

| Slice | Owns (new or changed) |
|---|---|
| 1 | `Packages/HaloNotes/Sources/HaloNotes/BlockEdits.swift` (new); `Packages/HaloUI/Sources/HaloUI/Notes/{NoteComponent,LinkEditor,ComponentChoosers,BlockInsertButton}.swift` (new), `{SlashCommand,NoteEditing,HaloTextView,InsertPicker,CompletionModel,CompletionPopover,NoteEditorView}.swift`; `Packages/HaloUI/Sources/HaloUI/Library/LibraryShortcuts.swift`; `App/MainMenu.swift`, `App/MainWindowController.swift`, `App/Notes/{NoteEditorHost,NoteInsertSource,NoteItemView,NoteFixtures}.swift`, `App/Shortcuts/ShortcutSheetInputs.swift`, `App/WindowSnapshot.swift`; `Design/System/tokens.json` and `Scripts/design-contrast/check.py` (the "+" pair); tests beside each |
| 2 | `Packages/HaloUI/Sources/HaloUI/Notes/{SourceStyle,SourceStyler,NoteEditorView,NoteLayoutFragment,HaloTextView,NoteEditing}.swift`, `LivePreviewDisplay.swift` (new), `Settings/NotesSettingsView.swift`; `Packages/HaloUI/Tests/HaloUITests/EditorTypingPerformanceTests.swift`; `App/Notes/{NoteEditorHost,NoteItemView,NotesSettings,NoteFixtures}.swift`, `App/Settings/SettingsFixtures.swift`, `App/MainWindowController.swift`, `App/WindowSnapshot.swift`; `AppTests/{LiveEditingRoundTripTests,EditAssertions,BusyWindowPerformanceTests}.swift` |
| 3a | `Packages/HaloNotes/Sources/HaloNotes/{MarkdownTable,HaloInline}.swift`; `Packages/HaloUI/Sources/HaloUI/Notes/{ReadingPlan,NoteEditing,HaloTextView}.swift`; `App/MainMenu.swift`, `App/MainWindowController.swift`, `App/Notes/NoteFixtures.swift`, `App/WindowSnapshot.swift` |
| 3b | `Packages/HaloUI/Sources/HaloUI/Notes/{NoteTableView,TableCellEditor}.swift` (new), `{SourceStyler,LivePreviewDisplay,NoteEditorView,HaloTextView}.swift`; `App/Notes/{NoteEditorHost,NoteInsertSource,NoteFixtures}.swift`, `App/WindowSnapshot.swift` |
| 4a | `Packages/HaloNotes/Sources/HaloNotes/EmbedEdits.swift` (new); `Packages/HaloUI/Sources/HaloUI/Notes/{NoteEditing,HaloTextView}.swift`; `App/MainMenu.swift`, `App/MainWindowController.swift`, `App/Notes/NoteFixtures.swift`, `App/WindowSnapshot.swift`; `AppTests/KeyboardOnlyEditingTests.swift` (new) |
| 4b | `Packages/HaloUI/Sources/HaloUI/Notes/{CalloutHeadView,CodeHeadView,NoteImageView,NoteImageStore,FileChipView}.swift` (new), `{SourceStyler,LivePreviewDisplay,LinkEditor}.swift`; `App/Notes/{NoteEditorHost,NoteAttachments,NoteFixtures}.swift`, `App/WindowSnapshot.swift`; `App/G0/{G0Plan,NotesLiveLoad}.swift`, `AppTests/{G0RunnerTests,LiveEditingInteropTests,VaultScaleAcceptanceTests,KeyboardOnlyEditingTests}.swift` |
| all | `README.md`, `CLAUDE.md`, `DESIGN.md`, `Packages/HaloUI/CLAUDE.md`, `Packages/HaloNotes/CLAUDE.md`, `docs/research/00-synthesis.md`, `docs/research/14-second-brain.md` in the slice that ships each claim |

Not touched: `Packages/HaloData`, `App/Notes/NotesCoordinator.swift`, `App/Notes/NotesWorkGate.swift` (slice 4b only calls `waitUntilOpen()` through an injected closure), `ReadingRenderer.swift` and `ReadingAttachments.swift` (no slice changes Reading drawing; D6's amendment would), `Inspector/HistoryViews.swift` (the Comparing diff keeps its layout, D16), lockfiles, manifests, `docs/legal/`.

## Integration with tracks in flight

- **Voice commands in notes** (`feature/add-voice-commands`, worktree `voice-notes`). It changes `App/Notes/NotesCoordinator.swift`, `App/Notes/NotesWorkGate.swift`, `App/Shortcuts/ShortcutSheetInputs.swift`, `Packages/HaloUI/Sources/HaloUI/Shortcuts/{ShortcutSheet,KeyCapView}.swift`, the new `Packages/HaloUI/Sources/HaloUI/Commands/` panel, `App/AppDelegate.swift` and `App/WindowSnapshot.swift`, and applies results with `HaloTextView.insert(_:runs:actionName:)`. Overlap here: `App/WindowSnapshot.swift` (additive entries), `App/Shortcuts/ShortcutSheetInputs.swift` (slice 1 adds the ⌃⌥ VoiceOver marking of D15, a small additive change), and the table cell rule, which its design files under "`notes-live-edit` slice 2" and is slice 3b here with the same behavior. Its selection capture reads the storage selection, which Live Preview does not change. Whichever lands second rebases.
- **Ask writing notes** (`feature/agent-notes`). It changes `App/Notes/NotesCoordinator.swift` and `App/WindowSnapshot.swift`, and its writes reach an open note through `HaloTextView.reload(_:runs:)`. This change does not edit the coordinator. Live Preview rebuilds its display and attachments after a reload (timed by D13's busy-window arm), an open cell editor re-reads its cell or closes when the table is gone, and slice 3b's tests make a Halo write while a cell is being edited and lose no key.
- **notes-ai** (next-base plan, not started). It adds Organize Words to the Format menu and an empty-note row, and edits `NoteEditorHost.swift`, `NoteItemView.swift` and `WindowSnapshot.swift`. Organize Words is off in a table cell (D9). Slice 1's gutter changes `NoteItemView.swift`'s title padding; whichever lands second rebases. Its BUILD-ORDER placement before the formatted view stays valid for slice 2.
- **The next-base draft `add-notes-live-edit`.** Superseded by this change; its branch names (`feature/notes-formatted`, `-tables`, `-images`) map to slices 2, 3 and 4, and its image width and crop become `add-notes-image-editing`.

## Risks and stop conditions

| Risk | Control | Stop condition |
|---|---|---|
| K1 (R26). Same-length paragraphs break caret, selection, IME, Find or links | D6 spike points 2, 3, 5; their checks ported into default-run tests; the lead's real IME run (task 2.11); D14 round trips | Any dropped or changed byte, invalid caret position or broken composition |
| K2 (R26). Keystrokes cost too much with display, completion and images | D7 redraws only changed paragraphs; D13 matched gate per slice and the busy-window arm | p95 at or over 16 ms or p99 at or over 33 ms in either arm, or TextKit 1 |
| K3. A control writes Markdown that parses as something else or breaks Obsidian reading | D2 block isolation and parse-back tests; D5 escaping; D9's GFM cell rule; D14 interop test | A component that does not parse back as itself |
| K4. Layout moves when the caret enters a block | Block markers never reveal; inline reveal only for the touched element; none during drags; units never reveal | Not a stop; snapshots and the owner's use decide polish |
| K5. A cell editor loses keys or taint during a Halo write or autosave | Same-string cell storage, minimal edits, immediate writes, D9 tests | Any lost key or changed run in `TableCellEditingTests` |
| K6 (section 8 item 10). A render or stale image leaks or resurrects content | D10 inert placeholders, generation fences, cache cleared on close and lock | Any loader call from Live Preview, or a purged image drawn |
| K7 (D30). Image decoding slows dictation | `NotesWorkGate`, one decode at a time, D13 G0 load | Gate fails or the load is not real |
| K8. VoiceOver speaks hidden syntax | D11 override attempt, known limitation otherwise | Not a stop; controls must still be reachable and pressable (spike point 6 is) |
| K9. Provenance lost on rendered lines | D18 rules on views, rotor mapping, fixtures and snapshots | Third-party text drawn without its rule or missing from the rotor |
| K10. Crowded files with voice commands, Ask writes and notes-ai | Files table above; additive snapshot entries; rebase on landing | None |

## Decisions taken without the owner

Each can be overridden. Live Preview is the default once its gates pass, with Settings › Notes "Open notes in" for people who prefer Source (owner request; old O2). ⇧⌘E returns to the note's last editing view (old O5). Remote images in Live Preview are inert placeholders that open Reading (old O6). The manual Obsidian open is optional; the automated export and import test is the gate (old O3). Slice 4b adds the supplementary `notes-live` G0 load (old O7). File ownership is the table above (old O8). The chords in D15. Block markers never reveal; emphasis, code spans and tags reveal at the caret (R-P3); links never reveal and are edited in the link editor (C-P5). Marker changes add the blank lines isolation needs, a split numbered list keeps its later numbers, and Backspace joins a later quote line to the line before (C-E1). Navigation adds a line after a block that ends the note (C-P2). Tab at a body paragraph's start in Live Preview beeps (C-P7). The 24 pt leading gutter with the "+" 28 pt left of the text (D16). Dates insert as links to the daily note. Image width and crop are a follow-up. A withheld spike stops slices 3b and 4b until a reviewed amendment. Owner-only checks are listed in tasks.md and none of them blocks a merge.

## Review decisions

Two independent reviews (engineering; product, design, accessibility and privacy) asked for changes. Every finding is resolved below; "Accepted" names where the plan now says it.

Engineering, blocking:

- **R-E1. The withhold fallback had no design.** Accepted with a narrower outcome. Writing a Reading-based grid, heads and cell editor now would design for a path that only exists if the spike fails. Instead D6 stops slices 3b and 4b on `withhold` until a reviewed amendment, records the known needs for it, and splits slices 3 and 4 so their edit models and menu commands (3a, 4a) ship in Source either way, which keeps the "edit rendered components" half reachable without in-text views. The spec's "Spike fails" scenario says exactly that.
- **R-E2. Cell text model and taint.** Accepted: D9 makes the cell editor's storage the cell's exact source text, so offsets map by a constant, and every key becomes the minimal edit of its sub-range with its own attributes. The code-span pipe case is settled by adopting GFM's split rule (item 15), so no whole-cell re-escape exists. Tasks 3.1 and 3.6 add the property test, the third-party run case and the re-read after Undo and Redo.
- **R-E3. "/" and the catalog contradicted each other.** Accepted: D2 lists which rows open choosers, what changes against `SlashCommandTests`, Insert Template… as a "/" extra, and the surface-extras rule the comparison test uses.
- **R-E4. MODIFIED requirements dropped base clauses.** Accepted: the delta restores "Load and Load All SHALL ask first" and "dotted when unresolved, never in an accent or gold color" (now for Live Preview too). Also found while checking: the base Find requirement lists ⌘E, which 15a M2 gave to Correct Dictation; the delta now says Use Selection for Find has no chord instead of dropping ⌘E silently.

Engineering, non-blocking:

1. Find versus units: accepted (D7 "Find", tasks 2.4, 3.6, 4.5 and 4.6).
2. Files table: accepted; the table lists every file the tasks touch, per sub-slice.
3. Block "+" placement: accepted (D2, D16 gutter, snapshot with third-party text).
4. Large-note open: accepted (D7 "Large notes", task 2.4).
5. Busy-window Live Preview arm: accepted (D13, task 2.9).
6. Spike checks in default-run tests: accepted (task 2.4 ports them into `LivePreviewDisplayTests`).
7. Real IME: accepted; the lead's GUI-slot run with a signed build is a slice 2 merge condition (task 2.11).
8. Unit navigation: accepted (D6 point 2, D7 "Units", task 2.4).
9. Cell Undo mechanism: accepted (D9 "Undo").
10. `willInteract` forwarding: accepted (D9).
11. Interop byte identity: accepted (D14: flat fixture, unique titles, comparison after the import's link rewrite).
12. Report 14 section 3.3: accepted (updated in this revision).
13. Saving at a view switch: accepted (D12 follows the base rule; a clean note writes no version).
14. Skip guard on the typing gate: accepted; tasks.md defines the gate command once, with the guard, and every slice reuses it.
15. Pipes in code spans: accepted; GFM's rule, tested against `HaloMarkdown` (D9, task 3.1).
16. Turn Into over several paragraphs: accepted (D3, task 1.1).
17. `expectOnlyChanged` copy and the chord note: accepted (D14; D15 now follows Apple Notes, see product item 3).

Product, blocking:

- **R-P1. The "/" contract.** Accepted: D2 states the "/" list, the comparison, the pending `/query` with exact restore and no Undo on cancel, and that choosers take key and return focus.
- **R-P2. Dropped guarantees.** Accepted, same as R-E4.
- **R-P3. Reveal showed Markdown in the block being edited.** Accepted for block markers: they never reveal in Live Preview, markers are not caret positions, and Backspace at a block's content start outdents or ends it (D4, D7). Inline reveal at the caret is kept, as a recorded decision: with delimiters hidden at zero width, the positions just inside and just outside `**` look the same, so typing after bold text would be bold or not with no way to see why. Showing the delimiters of only the element the caret touches removes that ambiguity without moving other text, and someone who does not know Markdown never has to type them (Format, ⌘B). Obsidian uses the same rule. If the owner's use shows it confuses, a follow-up can try caret affinity instead.
- **R-P4. The "+" covered the margin rule.** Accepted: the 24 pt gutter (D16), one button that follows the pointer and else the caret, hidden while typing (D2), and a snapshot with third-party text.
- **R-P5. Provenance on rendered units.** Accepted (D18).
- **R-P6. Spike point 6 had no disposition.** Accepted: points 1 to 6 withhold, and the qualification requirement names VoiceOver.

Product, non-blocking:

1. Numbered lists: accepted; sequential lists renumber within the same edit (D4).
2. Insert menu placement: accepted; between Edit and Format, the sentence corrected (D2).
3. List chords: accepted; Apple Notes' ⇧⌘7, ⇧⌘9 and ⇧⌘L (D15).
4. ⌃⌥ chords under VoiceOver: accepted, applied as one rule to every ⌃⌥ row in the sheet (D15), which also covers the existing inspector tabs; that is broader than asked, but two rules for the same modifier would disagree.
5. "Image or PDF…": accepted (D2, D10).
6. Chooser accessibility and look: accepted (D11, D16).
7. Focus rings: accepted as a recorded exception rather than a custom neutral ring. The system ring is what keyboard and Full Keyboard Access users look for, `focus.ring` is graphite app-wide, and the shared date picker already uses it; DESIGN.md gains the sentence (D16).
8. Link editor details: accepted (D5).
9. Indent unit: accepted (D4).
10. Menu items for keyboard-only use: accepted (D10, D11).
11. Motion: accepted; cuts (D7).
12. Blocks section: accepted; All only, disabled in Reading and a cell (D2).
13. Report 14 section 3.3: accepted, same as engineering item 12.
14. Empty-note hint: not taken. The reviewer marked it optional, the "+" and the Insert menu already make insertion visible, and `notes-ai` plans its own empty-note row, so a second empty-note element here would collide with it.

Confirmation round (fresh engineering and product reviewers of `3df40a9d8`). Every finding is resolved below; "C-E" is engineering, "C-P" product.

Engineering, blocking:

- **C-E1. Kind changes and Backspace left lazy-continuation lines.** Accepted. D3 now states one isolation rule for every marker change (Turn Into, Format, Backspace, Return on an empty item or quote line), the spec's "Block kinds without Markdown" allows exactly those blank lines, and task 1.1 parses each case back with `HaloMarkdown`. Where the two reviewers offered different behaviors, these were chosen:
  - Backspace or Body Text on a middle list item gives body text in place with blank lines around it (Apple Notes, which D15 already follows), not an indented continuation under the item above (the reviewer's Notion and Google Docs option). A continuation paragraph needs a blank line inside the item, which makes the whole list loose, or a soft break that joins the line to the item's paragraph; neither is the body text the person asked for.
  - A numbered list split this way keeps its later numbers (`3. c`), the product reviewer's choice, rather than renumbering the tail from its own start. CommonMark draws a list's start number as written, so the split changes only the edited line and its blank lines, and Apple Notes and Google Docs also keep counting.
  - Backspace at the start of a later quote or callout body line joins it to the line before, the product reviewer's choice, rather than splitting the block. Backspace deletes a line break in every editor; splitting stays available through Turn Into › Body Text, which does split (the engineering reviewer's rule for that case).
  - Turn Into › Heading over a paragraph of several lines joins the lines with spaces rather than heading only the first line, because the person chose the whole paragraph. The words are kept; the line breaks are not, and one Undo restores them.
  - Return on an empty middle item splits with the caret on an empty line between the halves. Until something is typed there the halves still parse as one loose list, because Markdown has no empty paragraph; typing makes two blocks, and Backspace on the still-empty line joins them again.
  - The same review also found that Return or Backspace on an empty *last* item left an empty line directly under the list, where typed text would continue the last item. D4 now ends the list with a blank line and puts the caret on the line after it, and the spec scenario "Continue and end a list" says so.
  - One correction to the finding's reasoning: `BlockScanner` does model lazy continuation (`continueLazily`), so Source styling already agrees with the parser. The fix is unchanged: the bytes must say what the person meant.

Engineering, non-blocking:

1. Point 7 fallback: accepted. D6 gives point 7 its own line, `Table disposition: grid` or `literal`; `literal` stops slice 3b as `withhold` does, and tasks 3.4 to 3.12 check both lines.
2. Archive under `withhold`: accepted. The first sentence of "Styled source mode" is conditional on qualification, and task 5.2 removes the requirements for unbuilt code from the delta before archiving, with a grep check.
3. Marker snapping at a selection boundary: accepted (D7: a selection end exactly at a line start is kept; ⌘A then Delete case in task 2.4 and the spec).
4. Nested list depth: accepted (D7, the D7 table, task 2.4, the `notes-live-preview` snapshot, the spec).
5. `\|` in the cell editor: accepted (D9: one caret position, the even-backslash rule, the range not re-trimmed per key; task 3.5).
6. File table gaps: accepted (3a and 4a list `NoteFixtures.swift` and `WindowSnapshot.swift`; 4a and 4b list `KeyboardOnlyEditingTests.swift`; 4a no longer lists `LinkEditor.swift`, see C-P10).
7. Task 1.9's suites: accepted (`ShortcutSheetInputsTests` added).
8. The detached-task assertion: accepted (D13 scopes it to `LivePreviewDisplay` and its attachment providers and says the existing large-note pass keeps its priority).

Product, blocking:

- **C-P1. Existing tables could not be entered by keyboard or VoiceOver.** Accepted (D9 "Entering a table", D11, the spec's "Tables edited as tables" and "Components are reachable by keyboard and VoiceOver", tasks 3.5 and 4.10). One difference from the suggestion: Down and Up Arrow enter the cell under the caret's horizontal position, not always the first header cell, which is how Down and Up move everywhere else; the first or last cell is the fallback past the grid's edge. With the table selected as a unit, Format › Table's row and column items are off and Delete Table is on (the reviewer allowed either; acting on an implied cell would be invisible).
- **C-P2. Continuing and leaving blocks in Live Preview.** Accepted. Quotes and callouts continue with Return and end with Return on an empty line (D4); a code block, table, quote or callout inserted at the note's end is followed by a blank line and an empty line (D2); for a note that already ends in one, Down Arrow on its last line, Escape from a cell and a click below add that line as one Undo (D7 "Leaving a block at the end of a note"); a collapsed closing fence is a unit (D7, D10). The spec's "Presentation never changes the note" names this one navigation edit as its only exception.

Product, non-blocking:

1. "+" pointer tracking: accepted (D2: the block at the pointer's height, gutter included, kept while over the button; inline items at the caret or on a new line after the block; out of the accessibility tree while hidden).
2. "+" geometry and contrast: accepted with the reviewer's 28 pt center (D16). One correction: block fills start at the text container's edge (`blockFillRect`); the 12 pt the reviewer saw is the rendering bounds that hold the rule, so D16 states the rule and edge distances only. The pair is declared in the existing `nontext_3` group.
3. Gutter in DESIGN.md and other views: accepted. Slice 1 amends DESIGN.md Layout and the Notes "Measure" bullet. The As of view uses `NoteEditorView`, so it takes the gutter with no extra code. History's Comparing diff does not: it is a line list with its own marker column, not the note laid out in the measure, and aligning it would mean changing `HistoryViews.swift` for no reading benefit.
4. Turn Into and Backspace on middle lines: accepted, merged with C-E1.
5. Link reveal: accepted. Links never reveal in Live Preview; their edges resolve outward and their target changes only in the link editor (D7). R-P3's reasoning still holds for emphasis, code spans and tags, whose delimiters have no other place to be edited. Owner-overridable.
6. Typed text that is Markdown: recorded as a known limitation (D7; DESIGN.md in task 2.12). "Keep as Typed" is a possible follow-up, not built here.
7. Tab at a body paragraph's start: accepted (D4: beep in Live Preview at the content start, a tab after the first character, Source unchanged).
8. Re-picking a date: accepted (D5: the link editor shows the shared date picker for a daily note target; D2: help lines for Date… and Today's Date).
9. Nested lists: accepted, same as C-E4.
10. Edit Link… in two slices: accepted; slice 1 owns it, and task 4.2 and D10 no longer list it.
11. Size grid fill: accepted (D16: the neutral selection fill).
12. ⇧⌘J: recorded in D15 as free for a later VoiceOver-safe heading chord; not bound, because the reviewer marked it optional and the menus already reach every heading.

## Spike result

Pending. Filled by task 2.2.

## Measurements

Pending: spike typing and fidelity, slice 2, 3b and 4b integrated typing, the busy-window arm, slice 4b G0, interop runs.
