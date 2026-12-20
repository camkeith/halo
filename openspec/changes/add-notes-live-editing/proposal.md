# Proposal: add-notes-live-editing

## Why

The owner asked: "also with notes, it should be easy to add in components without knowing markdown syntax or editing rendered components too right".

Today a note has two views. Source shows every Markdown character, dimmed. Reading shows the finished page, but only its checkboxes act. The "/" menu inserts 15 block kinds as raw Markdown (`SlashCommand.swift`), the Format menu covers bold, italic, strikethrough, highlight, inline code, three headings, checklist and link, and the toolbar's plus button inserts notes, meetings, dictations and files. A person who does not know Markdown cannot add a callout of a chosen type, a code block in a language, a table of a chosen size or a dated link, and cannot change any of them after they exist without editing pipes, fences and brackets.

The earlier plan for row 15c (`add-notes-live-preview`) only hid inline syntax off the caret line, kept tables, code and callouts literal, kept Source as the default and left eight decisions to the owner. The owner's request settles the main ones: components are added through visible controls, edited in their rendered form, and the rendered editor is where a note opens. Synthesis D1, D26 and R26 still hold: TextKit 2 only, the note stays Halo Markdown, and hiding syntax in an editable view is risky, so it sits behind a spike with a stop rule.

## What Changes

The work ships in four slices. Each one can merge and ship on its own.

- **Slice 1, add every component without Markdown (no spike).** One component catalog drives every insert surface: the "/" menu, a new Insert menu, a "+" button beside the caret's block, an Insert submenu in the context menu and a Blocks section in the toolbar's plus picker. Components: body text, headings 1 to 3, bulleted, numbered and checklist lists, quote, callout (with its type), code block (with its language), table (with its size), divider, link, note link, image or file, date, today's date and the current time. Choosers ask only what a component needs: a table size grid, a callout type menu, a code language list, the link editor (text and target), the file panel and the shared date picker. The Format menu and a context menu Turn Into submenu change a block's kind. Return continues a list and Tab indents it. New chords for headings, lists, quote, code block and table join the shortcut table. All of this writes Obsidian-compatible Halo Markdown and works in today's Source view.
- **Slice 2, Live Preview (after the spike).** A third editing view, Live Preview, draws the same Markdown string rendered: headings, emphasis, links and note links show as formatted text, list markers as bullets, checkboxes as boxes that toggle by click or Space, dividers as rules, quotes on their fill. A block shows its Markdown only while the caret or selection is in it, and an inline element only while the caret touches it. Once the spike and the integrated typing gate pass, notes open in Live Preview. Source stays one click away in the toolbar and Reading is unchanged. Settings › Notes gains "Open notes in" (Live Preview or Source).
- **Slice 3, tables edited as tables.** In Live Preview a table is a grid. Click a cell and type. Tab and Shift-Tab move between cells, Return adds a row, buttons and menus add and delete rows and columns and set a column's alignment. Each change is a text edit of only the rows it touches.
- **Slice 4, callouts, code blocks, links and images.** A callout shows its type with a picker and folds. A code block shows a language picker and Copy. A link or note link opens a small editor for its text and target. A local image draws inline, with alt text editing. A PDF or other attachment is a file chip. A remote image stays an inert placeholder that loads nothing.
- **What never changes.** The stored note is Halo Markdown, byte-exact for anything the person did not edit. Every rendered edit is one Markdown edit through the editor's existing edit and save path, so it has one Undo and lands in the note's version history like typing. Showing, switching views and moving the caret never change the note. Nothing rendered fetches a remote resource.
- **Gates.** A TextKit 2 spike with a stop rule precedes slice 2. Typing in Live Preview on a 50,000-word note stays under 16 ms at p95 and 33 ms at p99 with completion and local images, matched against Source. Slice 4's background image decoding passes a supplementary `make g0` run. Byte round trips run through every view, Undo and save. An automated export and import fixture test proves Obsidian-compatible output; a manual open in Obsidian is optional and blocks nothing. VoiceOver reads and acts on every component and the keyboard reaches every control.

## Capabilities

- Modified capability: `notes-editor`. Changes the view and default rules, text size, the typing gate, slash commands and the Format menu, task boxes, following links and remote images for Live Preview, and adds component insertion, block editing, Live Preview, rendered tables, callouts, code blocks, links, images, accessibility, dictation and interoperability requirements.

## Out of Scope

- Changes to Halo Markdown, SQLCipher, the schema, versions, taint encoding, the graph, indexing, attachment storage or the Privacy Policy. No migration, dependency, model, download or network.
- Image width and crop (the next-base draft `add-notes-live-edit` slices 3 and 4) move to a follow-up, `add-notes-image-editing`, that builds on slice 4's image view. This change leaves an existing `|320` width in an embed byte-exact.
- Syntax highlighting inside code blocks, dragging blocks, rows or columns, sorting tables, pasting CSV, footnote and front matter editors (the inspector's Properties tab already edits properties), note and PDF embeds drawn inside Live Preview (Reading draws them), a floating format bar.
- Vault import and export code (`add-notes-vault`), hover preview, tabs and splits (`add-notes-workspace`), Organize Words and spoken notes (`notes-ai`), voice commands (`add-voice-commands`).

## Impact

- Prerequisite: `add-notes-editor` (15a) as merged in `develop` at `acc9f4320`. Archive it before this change, because this change modifies `notes-editor` requirements that `openspec/specs/` does not hold yet.
- Code: `HaloNotes` (pure block, table and link edits), `HaloUI` (catalog, menus, Live Preview display, grid, headers, image view, link editor), `App` (menus, note host, settings, fixtures, snapshots, one Debug G0 load). `HaloData` is not touched.
- Docs: README.md, CLAUDE.md, DESIGN.md (Notes editor), `Packages/HaloUI/CLAUDE.md`, `Packages/HaloNotes/CLAUDE.md`, synthesis D26, R26, the typing row and row 15c, report 14's plan row.
- Supersedes `add-notes-live-preview` (this directory, renamed) and the next-base draft `add-notes-live-edit` (`docs/plans/after-0.0.2/notes-live-edit` at `b20791ab4`); design.md lists what was kept.
