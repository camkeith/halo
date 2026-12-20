# Design: add-notes-live-editing

## Context

Base: `develop` at `acc9f4320`, where `add-notes-editor` (15a) is merged but not archived. Nothing was built, run or measured to write this plan. Statements about TextKit 2 behavior are for the spike (D6) to prove.

Sources: [synthesis](../../../docs/research/00-synthesis.md) D1 (TextKit 2, no web view), D15 (one encrypted store, everything user-editable journaled), D21 and D30 (dictation first, `make g0`), D26 (Halo Markdown, Obsidian links, remote resources only on a click), section 5.5 (shortcuts), section 7 (typing p95 under 16 ms), section 8 items 10 and 12 (remote resources, text services), R26 (live preview is large and easy to get wrong) and row 15c. [Report 14](../../../docs/research/14-second-brain.md) section 3.3 (editor, the spike's 50k-word gate and the Obsidian round trip) and 3.4 (Halo Markdown, the remote-resource rule). `add-notes-editor` design D5 (one `HaloTextView`, styled Source, Reading, the per-keystroke rule, the typing gate), D8 (taint as an editor attribute), D11 (completion, "/", Format, task boxes) and D12 (attachments, embeds, remote images).

What exists in the code at the base:

- `HaloTextView` (`Packages/HaloUI/Sources/HaloUI/Notes/HaloTextView.swift`) holds the note's Markdown in one `NSTextStorage` on TextKit 2. `SourceStyler` restyles the edited block on the main thread and later blocks off it. `NoteLayoutFragment` draws block fills and the margin rule for text from outside Halo.
- `NoteEditing.swift`: `replace(_:selecting:actionName:)`, the one edit primitive (one `shouldChangeText`, one storage edit, one `didChangeText`, one named Undo), the Format commands, task toggling and link following.
- `SlashCommand.swift`: 15 commands that replace `/query` with Markdown. `InsertPicker.swift` and `App/Notes/NoteInsertSource.swift`: the toolbar's plus button (notes, meetings, dictations, Choose Image or PDF…).
- `NoteEditorScrollView` (`NoteEditorView.swift`) owns a source view and a separate read-only Reading view rendered from a `ReadingPlan`.
- `NoteSession` saves `view.string` and `view.taintRuns` after 2 s idle, at most every 10 s while typing, and on blur, mode switch, close and quit. Each save is a version in the change journal.
- `HaloNotes`: `BlockScanner` (line-based blocks and inline tokens, callout types, table headers), `LineTable` (UTF-8 to UTF-16 offsets), `SmallEdits` (block ids, Today append, mention links), `TextChange`, and the vault exporter and importer.

**The rule for the whole change: the string in the text storage is the note.** Live Preview is another way to draw it, and every control writes Markdown through `replace(_:selecting:actionName:)`. Then saving, Undo, versions, taint, find, export, links, dictation and Ask writes need no second path.

## Decisions

### D1. Scope, slices and what was kept (owner request; synthesis 15c, D26, R26)

The owner's request has two halves: add components without Markdown, and edit them rendered. The first needs no new rendering, so it ships first and alone (slice 1). The second needs the risky part (slice 2), then the two components that need their own views (slices 3 and 4).

| Slice | Delivers | Needs | Size |
|---|---|---|---|
| 1 | Component catalog, Insert menu, block "+", context menu, toolbar Blocks, Format and Turn Into, choosers, link editor, list keys, chords. Works in Source. | 15a only | M |
| 2 | TextKit 2 spike, then Live Preview of inline syntax, headings, lists, checkboxes, dividers and quotes; three-view picker; Live Preview default; Settings row | spike | L |
| 3 | Tables as grids with cell editing, rows, columns and alignment | 2 (or the D6 fallback) | L |
| 4 | Callouts with type and fold, code blocks with language and Copy, links edited in place, inline images with alt text, file chips, remote placeholders, supplementary G0 | 2 (or the D6 fallback) | M |

Slices 3 and 4 can be built in either order.

Kept from `add-notes-live-preview`: TextKit 2 only on the real `HaloTextView`, the spike before production wiring with a stop rule, the matched typing gate with completion and inline images, the dictation G0 gate for added background work, no remote fetch on render, accessibility as a stop condition, and byte round trips through views, Undo and save. Dropped: the eight open owner decisions (settled below), Source as the default, line-level reveal (replaced by block-level, D7), the remote-image owner choice (settled in D12), and the Obsidian receipt as a blocker (D14).

Kept from the next-base draft `add-notes-live-edit` (`b20791ab4`): same-length display paragraphs through `NSTextContentStorageDelegate` (D7), `MarkdownTable` edits that touch only changed rows (D9), a cell editor that writes into the note at once (D9), list continuation (D4) and the Reading fallback (D6). Not kept: image width and crop, which go to a follow-up (`add-notes-image-editing`), because the owner's current request is components and rendered editing, and crop adds attachment lifecycle and Privacy Policy work this change otherwise avoids.

### D2. One component catalog, every surface (owner request; 15a D11)

A new `NoteComponent` (`HaloUI/Notes/NoteComponent.swift`) lists each component once: title, SF Symbol, kind (block or inline), the chooser it needs, its chord if any, and a pure edit builder in `HaloNotes` (`BlockEdits`). Every surface reads this one list, so they cannot drift, and a test asserts they match:

- **"/" menu.** `SlashCommand` becomes a view over the catalog. Filtering and Return work as today. The menu shows each row's symbol and chord.
- **Insert menu.** A new top-level menu after Format, present only when Notes ship (as Format is). It holds the catalog in groups, then the existing Edit › Insert… (renamed "Note, Meeting or Dictation…") and Edit › Insert Template… ("Template…"), which move here with their selectors unchanged. One menu for inserting, as in Pages and Numbers.
- **Block "+".** A 20 pt button in the leading content inset beside the caret's block and beside the block under the pointer. It opens the catalog as a menu. A block component goes on a new line after that block, or replaces it when the block is empty. It is a view placed with `firstRect(forCharacterRange:)`, never a character or an attachment, so it changes no text. VoiceOver names it "Insert block". Keyboard users reach the same items through "/" and the Insert menu.
- **Context menu.** `HaloTextView.menu(for:)` gains Insert (the catalog), Turn Into (D3) and, in later slices, the component's own items (Table, Callout, Code, Link, Image).
- **Toolbar plus.** `InsertPicker` gains a Blocks section above Related, Recent and Results, filtered by the same search field. Its rows insert at the caret like the other surfaces.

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
| Link | link editor (D5) | `[text](url)` |
| Note link | link editor, note mode | `[[Title]]` or `[[Title\|text]]` |
| Image or file | file panel (the existing `chooseAttachment`) | `![[name]]` through the existing encrypted attachment path |
| Date | shared date picker (`add-date-picker`) | a link to that day's daily note, as `@` writes it |
| Today's date, current time | none | plain text, as today |

A block component always lands where it parses as itself: on its own line, with a blank line before and after when the neighbor is a paragraph (so `---` never turns the line above into a setext heading and a table never joins a paragraph), and none added next to a blank line or between list items. `BlockEdits` returns the edit and the caret, and its tests parse each result with `HaloMarkdown` to prove the intended block came out. A custom code language accepts letters, digits, `+`, `#`, `-` and `.` only, so the fence stays valid.

### D3. Changing a block's kind (Format menu, Turn Into)

Format gains Body Text, Bulleted List, Numbered List, Quote, Callout and Code Block beside its Heading 1 to 3 and Checklist, plus Indent and Outdent. The context menu's Turn Into holds the same block kinds. Each item rewrites only the marker of every line in the selected blocks as one edit: a heading becomes a list item by swapping `## ` for `- `, a paragraph becomes a callout by adding `> [!note]` and `> ` prefixes, a callout or quote becomes body text by removing them. Code Block wraps the selected lines in fences and Body Text on a code block removes its fences, leaving the content byte-exact. Turn Into is off in front matter and tables.

### D4. Lists without markers (draft D4)

Return at the end of a list item starts the next item with the same marker, the next number, or an empty checkbox, keeping the indent and any `> ` prefix. Return on an empty item removes its marker and ends the list. Return in the middle of an item moves the rest into the new item. Tab and Shift-Tab in a list item indent and outdent it by the list's own indent unit (the indent of its nearest parent, else two spaces for `-` and three for `1.`). Later numbers are never renumbered, because that would change lines the person did not touch. None of this runs in code blocks, front matter or while marked text is composing, or while the completion popover is open (it keeps Return and Tab). Each key is one Undo. It applies in Source and Live Preview.

### D5. The link editor (owner request; 15a D11, D12)

`LinkEditor` (`HaloUI/Notes/LinkEditor.swift`) is a popover with two fields: Text and Target. Target is a search field over notes (the `[[` completion source and `TitleMatcher`), which also accepts a URL; a target that is a note writes `[[Title]]`, or `[[Title|text]]` when the text differs, and a URL writes `[text](url)`. Anchors (`#heading`, `#^block`) come from the same completion as today. Buttons: Remove Link (keeps the text), Open (follows it with the existing `LinkPolicy`), Done. It opens from Insert › Link…, Insert › Note Link…, Format › Link… and ⌘K with a selection (as today), and Format › Edit Link… or ⌘K with the caret inside a link. ⌘K with an empty selection outside a link stays the library palette (synthesis 5.5). A note title that does not read back as one exact link falls back to `InsertItem.link(title:url:)` with the note's `halo:` URL, as the plus picker does today. The editor never fetches a URL or a page title.

### D6. A spike decides Live Preview, with a fallback (synthesis D1, R26; report 14 section 3.3)

Before any slice 2 code, a spike on a scratch branch proves D7 on the real `HaloTextView` with synthetic notes only. It passes only if all hold:

1. Typing on `NoteFixture.large(words: 50_000, seed: 15)` in Live Preview, with completion results accepted and at least three decoded local images visible, stays under 16 ms at p95 and 33 ms at p99, and so does a matched Source arm on the same edit indices (D13).
2. Caret, click, drag selection, arrow keys, word selection and Find land on the right characters in paragraphs with hidden syntax, also with CRLF, emoji, combining marks, CJK and right-to-left text.
3. Composing Japanese text with marked text works in a paragraph with hidden syntax.
4. The view stays on TextKit 2 (`didSwitchToTextKit1` false, `textLayoutManager` non-nil).
5. The custom paragraph has the same UTF-16 length as its source range, and `textStorage.string` never changes.
6. VoiceOver can reach and press an attachment's control (a checkbox) inside the text. Whether VoiceOver speaks hidden syntax characters is recorded (D11); it is not a stop condition.
7. A multi-line table can be one view with its other lines skipped or collapsed, and a text view placed over it keeps first responder while those lines change (slice 3's need).

The spike records its numbers and observations in this file under "Spike result" and sets the one status line below. A missing, inconclusive or failed spike on 1 to 5 withholds Live Preview: no picker item, no setting, no claim. Notes keep opening in Source. Then slices 3 and 4 attach the same grid, headers, link editor, image view and alt editor to the Reading view instead, whose views already exist and whose checkbox already edits the source through `toggleTask(markerAt:)`; Reading is planned again when a cell or popover closes, not on each key. If only 7 fails, slice 3 uses collapsed zero-height lines instead of skipping. Slice 1 ships either way.

Spike disposition: pending

### D7. Live Preview drawing (synthesis D1, D26; draft D2, D3)

`SourceStyler` already finds every piece of syntax to dim it. It also marks those ranges with a new attribute, `.haloSyntax` (`NoteSyntax`: `hidden`, `bullet`, `taskBox`, `rule`, later `tableRow`, `fence`, `calloutHead`, `image`, `file`), at no extra scan cost. A new `LivePreviewDisplay` (`HaloUI/Notes/LivePreviewDisplay.swift`) is the `NSTextContentStorageDelegate`. For a paragraph with `.haloSyntax` outside the revealed set it returns an `NSTextParagraph` of exactly the same UTF-16 length (Apple's header requires it): hidden ranges get a near-zero font and clear color, a bullet marker draws as a bullet, a checkbox, a rule and later an image, a table header or a callout head draw as one attachment through `NSTextAttachmentViewProvider` with the rest of their syntax hidden. All other attributes are copied, so fills, taint rules and styles still draw. Attachments are kept by start offset and moved with each edit, as `SourceStyler` moves its entries, so a focused control survives typing elsewhere.

**What reveals.** While the editor is first responder, the blocks at both ends of the selection show their block markers (`#`, `- `, `1. `, `> `, a callout's `[!type]`, fences). An inline element (emphasis, strike, highlight, code span, link, note link, tag) shows its syntax when the caret or selection touches it. Nothing reveals without focus, so a note opens fully rendered. During a mouse drag nothing changes until mouse up. Units never reveal in Live Preview and are edited through their controls: checkboxes, dividers, tables, images and file chips. A deletion or selection that would take part of a unit takes the whole unit (Backspace after a divider first selects it, a second Backspace deletes it, one Undo). Source shows all of them as Markdown.

**Redraw.** A caret move redraws only blocks that entered or left the revealed set, with `edited(.editedAttributes, …)`, which sends no text-change notification, so nothing is saved and no Undo is registered. While an edit is pending (`pendingEdit`), the revealed set waits until `didChangeText`, because block positions are old until then.

| Markdown | Live Preview, away from the caret |
|---|---|
| `#` to `######`, `**`, `*`, `_`, `~~`, `==`, backticks of a code span, ` ^id` | hidden |
| `[[Note]]`, `[[Note\|text]]`, `[text](url)`, `<url>` | the shown text, underlined in ink as Source does (dotted when unresolved) |
| `-`, `*`, `+` list markers | a bullet; `1.` stays |
| `- [ ]`, `- [x]` | a checkbox (D8) |
| `>` | hidden, on the quote fill |
| `---`, `***`, `___` | a rule |
| tables, callouts, fenced code, images, files | literal and dimmed until slices 3 and 4 draw them |
| front matter, raw HTML, footnotes, escapes, unresolved or malformed syntax | literal, as in Source |

Copy gives Markdown with taint runs, as today. A plain click places the caret; ⌘-click and ⌘⏎ follow a link, as in Source (15a D5). Find reveals the match it selects.

### D8. Checkboxes and dividers (15a D11)

A checkbox is a unit. A click toggles `[ ]` and `[x]` through `toggleTask(markerAt:)`: one character, one Undo, as in Reading. Arrow keys step over it as one character; Shift-arrow selects it. With the selection exactly on a checkbox, Space toggles it instead of typing. VoiceOver exposes it as a checkbox with its state and press action. A divider is a rule, selectable as one unit and deleted whole.

### D9. Tables (draft D6, D7; report 14 section 3.3)

`MarkdownTable` (new, `HaloNotes`) reads the table at an offset (header, delimiter with alignments, rows, cells with trimmed ranges and shown text) and returns edits: set a cell, insert and delete a row or column, set a column's alignment (`---`, `:---`, `:---:`, `---:`), delete the table. Rules: only touched lines change; spacing, alignment markers and line endings elsewhere stay as written; a typed `|` is stored as `\|` and a pasted line break becomes a space; a cell ending in an odd number of backslashes keeps a space before the next pipe; a row that would stop being a row gets outer pipes; a table whose header and delimiter split into different cell counts stays text. `ReadingPlan.cells(in:)` moves into it so both views agree on what a cell is. `HaloInline.wikilink` learns that `\|` inside a table is the display separator (`[[Note\|text]]`, Obsidian's form), so such links stop reading as target `Note\`.

In Live Preview the header line draws one `NoteTableView` (an `NSView` grid with the Reading table's lines and fonts), and the other lines are skipped. One cell editor, a `HaloTextView` with the note's paste provider, text services policy and reading style and `allowsUndo` off, sits over the active cell as a subview of the note view. Every change in a cell goes into the note at once through one new note-view function (`shouldChangeText`, replace, `didChangeText`), so autosave, quit, export, Reading and Ask writes never miss it. All typing in one stay in a cell is one Undo, "Edit Cell"; a paste, a dictation, a format command or leaving the cell starts a new step. Adding or deleting a row or column and changing alignment are one Undo each.

Keys: Tab and Shift-Tab move between cells; Tab in the last cell adds a row. Return moves down and adds a row at the end. Up and Down leave the cell at its first and last line. Escape puts the caret after the table. Controls: "Add row" and "Add column" buttons at the table's edges on hover and while a cell is active, a column header menu (Align Left, Center, Right; Add Column Before, After; Delete Column), and the context menu and Format › Table (Add Row Above, Below; Add Column Before, After; Delete Row; Delete Column; Align; Delete Table). Delete Row is off on the header; Delete Column is off on the only column. Format › Table also works in Source with the caret in a table, through the same `MarkdownTable` edits.

In a cell: Dictate and Insert write into the cell with line breaks and pipes made safe; a pasted or chosen image becomes an embed in that cell; block components, Turn Into, Insert Template and Organize Words (`notes-ai`) are off; a voice command's plain result goes into the cell and a result with blocks goes after the table (the rule `add-voice-commands` already states). Tables inside quotes or lists, and tables over 1,000 cells, stay literal in Live Preview; Reading draws them.

### D10. Callouts, code blocks, links and images (slice 4; 15a D12)

- **Callouts.** Away from the caret, the `> [!type]` line draws a head view: the type's symbol and title, a type menu (Note, Tip, Warning, Danger, Quote; an existing other type shows checked as "Other: name" so it is never lost) and a fold chevron. Choosing a type rewrites only the type word (one Undo). The chevron folds the callout's body on screen only; it changes no text and is forgotten when the note closes. "Collapsed by Default" in the callout's menu writes Obsidian's `-` fold marker after `]` (and "Expanded by Default" writes `+`, and None removes it), one Undo each, and Live Preview and Reading start folded when `-` is present. The body stays editable text on the quote fill, and its `> ` prefixes hide as for quotes.
- **Code blocks.** Away from the caret, the opening fence draws a head view with a language pop-up (the D2 list plus Other…) and Copy; the closing fence collapses. The pop-up rewrites only the info string (one Undo). Copy puts the code's text on the pasteboard, plain text plus Halo's taint runs, and says "Copied". The content stays editable in Martian Mono on the sunken fill; Return and Tab inside it type as in Source (no list keys). Putting the caret on a fence reveals both fences. No syntax highlighting.
- **Links.** A rendered link or note link shows its text. Format › Edit Link…, ⌘K with the caret in it, the context menu, or a pause of the pointer over it with ⌥ held opens the link editor (D5) on that link; Done rewrites only that link's span (one Undo).
- **Images.** A local image (`![[name.png]]` or `![alt](name.png)` that resolves to a note attachment) draws inline at its natural width capped to the 680 pt measure, from bytes decrypted in memory by the existing attachment read, decoded with ImageIO off the main thread at no more than the measure's pixel width, into an in-memory cache of at most 64 MB, never to disk. Reads wait for `NotesWorkGate.waitUntilOpen()`, so a note with pictures never competes with a dictation. The cache clears on note close and library lock, and a result for a closed note, an older content generation or a purged attachment is dropped. An image is a unit: a click selects it, Delete removes the embed whole. Edit Alt Text… (context menu, Format, VoiceOver action) opens a one-field popover: for `![alt](path)` it rewrites the alt text; for `![[name]]` it writes `![[name|alt]]`, keeping a trailing numeric width part where one exists. An existing width is never changed or dropped.
- **Files.** A PDF or other attachment embed draws as a chip with its symbol, name and Open (the existing PDF sheet); Reading still draws the first page.
- **Remote images.** An `https` image draws an inert 64 pt placeholder: "Image from host" with "Show in Reading View", which only switches the view; Reading keeps the existing Load image, Load All, consent and Offline rules. An `http` image is a browser link, as in Reading. Nothing in Live Preview calls the remote image loader.

### D11. Accessibility (synthesis section 2.9; DESIGN.md)

Every control is an accessibility element with a plain name and action: block "+" ("Insert block"), checkbox (checkbox role, value, press), table cells (cell role, row and header names, editable), table buttons, callout type and fold, code language and Copy, image (its alt text as the description, Edit Alt Text action), file chip. Every action also exists in the menu bar (Insert, Format and its Table, Callout and Code submenus), which the keyboard reaches with ⌃F2 and the chords, so nothing needs a pointer. The spike records whether VoiceOver speaks hidden syntax characters in Live Preview text; if it does and an override of the text view's accessibility string APIs that keeps ranges cannot stop it, Live Preview reads like Source does today (no worse), the design records it as a known limitation, and Reading remains the clean way to listen.

### D12. Views, default and the Settings row (owner request settles old O2, O5, O6)

`NoteEditorMode` becomes `livePreview`, `source`, `reading`. Live Preview and Source are the same `sourceView` with display on or off, so switching between them changes drawing only: nothing is saved and the caret and top block stay. The toolbar picker shows Live Preview, Source, Reading. ⇧⌘E switches to Reading and back to the note's last editing view; from a note opened in Reading it goes to the default. No new chord.

Settings › Notes gains one row, "Open notes in" with Live Preview and Source (`notes.editingView`, Live Preview when missing or unknown, reset by Reset Settings). The toolbar picker changes the open note's view until it closes, as Obsidian's default mode and per-tab toggle work. The row and the Live Preview picker item exist only once the spike and the slice 2 gates pass (D6). Remote images in Live Preview use D10's inert placeholder (old O6 settled as its recommendation).

### D13. Measurement gates (synthesis D21, D30, section 7, R26)

**Typing.** `EditorTypingPerformanceTests` (opt-in `HALO_PERF_TESTS=1`, `-c release`, public API only, never in CI) gains a matched Live Preview arm: the same fixture and seed, 20 positions, 2,000 inserts and 500 deletes per arm, each timed from the edit through viewport layout and synchronous styling and display. The Live Preview arm runs with a `completionSource` whose results are accepted and, from slice 4 on (and in the spike), with at least three local images decoded and visible near the edit positions; at least 500 timed edits fall where completion or an image is active, and the Source arm uses the same indices. Both arms and both matched subsets pass p95 under 16 ms and p99 under 33 ms. The receipt records counts, p50, p95, p99 and max per arm, device, OS, Xcode, commit and fixture. It runs in the spike, at the end of slice 2, again in slice 3 with its table positions typing in the cell, and in slice 4 with images. Missing witnesses (no accepted completion, no visible image, TextKit 1) invalidate the run. Source measured p95 2.00 ms and p99 2.53 ms when 15a shipped; that is context, not a baseline.

**Dictation.** Slices 1 to 3 add no background work: their edits and display run on the main actor within the edited block or viewport, and a test asserts that Live Preview starts no detached task. Slice 4 adds background image decoding, so it adds a Debug-only `notes-live` load to `make g0` (an open Live Preview note scrolling through local images, decoding for real, parked by `NotesWorkGate`) and passes the shared gate on at least 200 ABBA pairs in the lead's idle-Mac slot (p50 load over idle at most 1.05, p95 under the reporter's cap, the gate's other clauses). A no-op load does not count. This is supplementary coverage, not a release G0 condition.

### D14. Byte fidelity and Obsidian compatibility (synthesis D15, D26; report 14 sections 3.2 and 3.3)

**Editor round trip.** `LiveEditingRoundTripTests` (AppTests, default `make test`) opens synthetic notes with every component and awkward text (CRLF, combining marks, emoji, CJK, RTL, malformed links, YAML, code, images) in a temporary encrypted library, switches through every view, moves the caret through every block, saves, closes and reopens, and asserts identical UTF-8 bytes, identical taint runs and no new version. Every control (each catalog insert, Turn Into, list key, table edit, type, fold marker, language, link edit, alt text) is then applied once and checked three ways: the bytes outside the edited range are unchanged (`expectOnlyChanged`), the result parses to the intended block, and one Undo restores the exact bytes and runs.

**Interoperability, automated.** `LiveEditingInteropTests` (AppTests, default `make test`) builds a synthetic library of 50 notes only through the rendered controls (no typed Markdown), exports it with the vault exporter to a temporary folder, checks each file's syntax forms against the Obsidian forms in D2 and D10 (callout header, fold marker, fence info string, GFM delimiter and alignment, checkbox, wikilink with display text, `\|` in tables, embed with alt), imports the folder into a second temporary library, and asserts zero broken links, zero property type changes and byte-identical bodies. The existing `make vault-acceptance` 1,000-note round trip is re-run once on the final slice with these notes added to its fixture. Agents can run both.

**Interoperability, manual (owner-optional).** `TEST_RUNNER_HALO_VAULT_KEEP_OBSIDIAN_FIXTURE=1 make vault-acceptance` keeps the synthetic export; the owner may open it in Obsidian 1.15.1 or newer and look at the components. It is recorded if done and blocks nothing, replacing old O3.

### D15. Shortcuts (synthesis 5.5; `LibraryShortcuts`)

New menu chords, added to `NoteShortcuts` and the shortcut table with owner `add-notes-live-editing`, status bound while Notes ship:

| Item | Chord | Why this chord |
|---|---|---|
| Body Text | ⌃⌥⌘0 | ⌥⌘ digits are view modes and ⌃⌘ digits Calendar views; ⌃⌥ digits are inspector tabs |
| Heading 1, 2, 3 | ⌃⌥⌘1, ⌃⌥⌘2, ⌃⌥⌘3 | same family as Body Text |
| Numbered List, Bulleted List, Checklist | ⇧⌘7, ⇧⌘8, ⇧⌘9 | Google Docs' list chords; ⇧⌘3 to ⇧⌘5 are the system's screenshots |
| Quote | ⌘' | Apple Notes' Block Quote |
| Code Block | ⌥⌘C | free in Halo, which has no Font menu |
| Table… | ⌥⌘T | Apple Notes' Table; Halo has no toolbar toggle on it |
| Link…, Edit Link… | ⌘K (existing) | with a selection or the caret in a link; otherwise the palette |

Keys inside the editor extend the meaning of existing rows instead of adding a second row for the same key (the table allows each chord once): Return "Open, or a new list item or table row in a note", Space "Quick Look, or check a selected checkbox in a note", Escape "Close the Palette, or leave a table cell", and new rows Tab "Indent a list item or next table cell" and ⇧Tab "Outdent a list item or previous table cell". `ShortcutCollisionTests` checks the built menus against the table, so a chord AppKit or another menu already uses fails the build's tests. Inline Code keeps no chord (⌘E is Correct Dictation, 15a M2). The Keyboard Shortcuts sheet reads the table, so it lists them.

### D16. Look (DESIGN.md Touchstone; 15a D20)

Touchstone as it is. Nothing is gold. Controls are ink-2 symbols with the soft rounded hover fill and no outline. The table uses the Reading table's lines and fonts; the active cell has the neutral selection fill. Callout heads use the Reading callout symbols on the sunken fill. The code head is Martian Mono 11 ink-2. A selected image or unit has a 1 pt ink-2 outline. The block "+" is ink-3 at rest and ink-2 on hover. DESIGN.md's Notes editor section gains Live Preview, the reveal rule and these controls in the slice that ships each; the colors are existing tokens, so the contrast check needs only new component uses classified.

### D17. Privacy and logging (synthesis section 8 items 10 and 12)

No passive network: no render, caret move, view switch, link edit or image placeholder calls a loader or opens a URL. Text services stay as 15a set them in the cell editor and the popovers. The link editor does not unfurl URLs. Images decrypt in memory only, as the Privacy Policy already says, so it does not change. New log lines carry codes and counts only (`notes live preview spike result=`, `notes component insert kind=`, `notes table edit kind=`, `notes image decode ms=`), never note text, titles, URLs, languages, alt text, file names or their lengths.

## Files each slice owns

| Slice | Owns (new or changed) |
|---|---|
| 1 | `Packages/HaloNotes/Sources/HaloNotes/BlockEdits.swift` (new); `Packages/HaloUI/Sources/HaloUI/Notes/{NoteComponent,LinkEditor,ComponentChoosers,BlockInsertButton}.swift` (new), `{SlashCommand,NoteEditing,HaloTextView,InsertPicker,CompletionModel}.swift`; `Packages/HaloUI/Sources/HaloUI/Library/LibraryShortcuts.swift`; `App/MainMenu.swift`, `App/MainWindowController.swift`, `App/Notes/{NoteEditorHost,NoteInsertSource,NoteFixtures}.swift`, `App/WindowSnapshot.swift`; tests beside each |
| 2 | `Packages/HaloUI/Sources/HaloUI/Notes/{SourceStyle,SourceStyler,NoteEditorView,NoteLayoutFragment,HaloTextView}.swift`, `LivePreviewDisplay.swift` (new), `Settings/NotesSettingsView.swift`; `Packages/HaloUI/Tests/HaloUITests/EditorTypingPerformanceTests.swift`; `App/Notes/{NoteEditorHost,NoteItemView,NotesSettings,NoteFixtures}.swift`, `App/Settings/SettingsFixtures.swift`, `App/MainWindowController.swift`, `App/WindowSnapshot.swift` |
| 3 | `Packages/HaloNotes/Sources/HaloNotes/{MarkdownTable,HaloInline}.swift`; `Packages/HaloUI/Sources/HaloUI/Notes/{NoteTableView,TableCellEditor}.swift` (new), `{ReadingPlan,LivePreviewDisplay,NoteEditorView}.swift`; `App/Notes/{NoteEditorHost,NoteInsertSource}.swift`, `App/MainWindowController.swift`, `App/MainMenu.swift` |
| 4 | `Packages/HaloUI/Sources/HaloUI/Notes/{CalloutHeadView,CodeHeadView,NoteImageView,NoteImageStore,FileChipView}.swift` (new), `LivePreviewDisplay.swift`; `Packages/HaloNotes/Sources/HaloNotes/EmbedEdits.swift` (new); `App/Notes/{NoteEditorHost,NoteAttachments}.swift`; `App/G0/{G0Plan,NotesLiveLoad}.swift`, `AppTests/G0RunnerTests.swift` |
| all | `README.md`, `CLAUDE.md`, `DESIGN.md`, `Packages/HaloUI/CLAUDE.md`, `Packages/HaloNotes/CLAUDE.md`, `docs/research/00-synthesis.md` in the slice that ships each claim |

Not touched: `Packages/HaloData`, `App/Notes/NotesCoordinator.swift`, `App/Notes/NotesWorkGate.swift` (slice 4 only calls `waitUntilOpen()`), lockfiles, manifests, `docs/legal/`.

## Integration with tracks in flight

- **Voice commands in notes** (`feature/add-voice-commands`, worktree `voice-notes`). It changes `App/Notes/NotesCoordinator.swift`, `App/Notes/NotesWorkGate.swift`, `App/Shortcuts/ShortcutSheetInputs.swift`, `Packages/HaloUI/Sources/HaloUI/Shortcuts/{ShortcutSheet,KeyCapView}.swift`, the new `Packages/HaloUI/Sources/HaloUI/Commands/` panel, `App/AppDelegate.swift` and `App/WindowSnapshot.swift`, and applies results with `HaloTextView.insert(_:runs:actionName:)`. Overlap here: `App/WindowSnapshot.swift` (additive entries), the shortcut sheet (this change edits only the table it reads), and the table cell rule, which its design files under "`notes-live-edit` slice 2" and is slice 3 here with the same behavior. Its selection capture reads the storage selection, which Live Preview does not change. Whichever lands second rebases.
- **Ask writing notes** (`feature/agent-notes`). It changes `App/Notes/NotesCoordinator.swift` and `App/WindowSnapshot.swift`, and its writes reach an open note through `HaloTextView.reload(_:runs:)`. This change does not edit the coordinator. Live Preview rebuilds its display and attachments after a reload, an open cell editor re-reads its cell or closes when the table is gone, and slice 3's tests make a Halo write while a cell is being edited and lose no key.
- **notes-ai** (next-base plan, not started). It adds Organize Words to the Format menu and an empty-note row, and edits `NoteEditorHost.swift`, `NoteItemView.swift` and `WindowSnapshot.swift`. Organize Words is off in a table cell (D9). Its BUILD-ORDER placement before the formatted view stays valid for slice 2.
- **The next-base draft `add-notes-live-edit`.** Superseded by this change; its branch names (`feature/notes-formatted`, `-tables`, `-images`) map to slices 2, 3 and 4, and its image width and crop become `add-notes-image-editing`.

## Risks and stop conditions

| Risk | Control | Stop condition |
|---|---|---|
| K1 (R26). Same-length paragraphs break caret, selection, IME, Find or links | D6 spike points 2, 3, 5; D14 round trips | Any dropped or changed byte, invalid caret position or broken composition |
| K2 (R26). Keystrokes cost too much with display, completion and images | D7 redraws only changed blocks; D13 matched gate per slice | p95 at or over 16 ms or p99 at or over 33 ms in either arm, or TextKit 1 |
| K3. A control writes Markdown that parses as something else or breaks Obsidian reading | D2 block isolation and parse-back tests; D14 interop test | A component that does not parse back as itself |
| K4. Layout moves when the caret enters a block | Block-level reveal, none during drags, units never reveal | Not a stop; snapshots and the owner's use decide polish |
| K5. A cell editor loses keys during a Halo write or autosave | Immediate writes into the note, busy replay, D9 tests | Any lost key in `TableCellEditingTests` |
| K6 (section 8 item 10). A render or stale image leaks or resurrects content | D10 inert placeholders, generation fences, cache cleared on close and lock | Any loader call from Live Preview, or a purged image drawn |
| K7 (D30). Image decoding slows dictation | `NotesWorkGate`, one decode at a time, D13 G0 load | Gate fails or the load is not real |
| K8. VoiceOver speaks hidden syntax | D11 override attempt, known limitation otherwise | Not a stop; controls must still be reachable and pressable |
| K9. Crowded files with voice commands, Ask writes and notes-ai | Files table above; additive snapshot entries; rebase on landing | None |

## Decisions taken without the owner

Each can be overridden. Live Preview is the default once its gates pass, with Settings › Notes "Open notes in" for people who prefer Source (owner request; old O2). ⇧⌘E returns to the note's last editing view (old O5). Remote images in Live Preview are inert placeholders that open Reading (old O6). The manual Obsidian open is optional; the automated export and import test is the gate (old O3). Slice 4 adds the supplementary `notes-live` G0 load (old O7). File ownership is the table above (old O8). The chords in D15. Dates insert as links to the daily note. Image width and crop are a follow-up. Owner-only checks are listed in tasks.md and none of them blocks a merge.

## Spike result

Pending. Filled by task 2.1.

## Measurements

Pending: spike typing and fidelity, slice 2, 3 and 4 integrated typing, slice 4 G0, interop runs.
