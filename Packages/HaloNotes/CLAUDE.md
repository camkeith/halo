# HaloNotes

The Halo Markdown profile in pure Swift: parsing notes into plain `Sendable` values, link and tag extraction, templates and text-to-text edits. No AppKit, no SwiftUI and no store access: it turns text into plain `Sendable` values and text into text. Built by `add-notes-editor` (design.md D2 to D4, D9, D10, D13, D16, D17, D19). `HaloUI` uses it for the editor's per-keystroke styling and the Reading view; the App uses it to index notes for the store (`App/Notes/NoteIndexAdapter.swift`, behind HaloData's `NoteIndexing`) and for every text edit the notes coordinator makes. The repository guide is the root [CLAUDE.md](../../CLAUDE.md).

## Manifest

- `Package.swift`: swift-tools 6.2, platform macOS 26.0, product `HaloNotes`, targets `HaloNotes` and `HaloNotesTests`. Warnings are errors in both.
- Depends on `HaloCore`, swift-markdown 0.9.0 (exact, product `Markdown`) and swift-cmark 0.9.0 (exact, declared directly so the transitive pin is exact). SwiftPM prunes swift-markdown's plugin-only swift-docc-plugin and SymbolKit, so neither is in `Package.resolved`.
- `Tests/HaloNotesTests/Fixtures/` is a test resource (`.copy("Fixtures")`), so `Bundle.module` resolves under SwiftPM and xcodebuild.

## Public types

| Type | File | Role |
|---|---|---|
| `HaloNotes` | `Sources/HaloNotes/HaloNotes.swift` | `profileVersion` (1), the Halo Markdown profile version |
| `HaloMarkdown` | `Sources/HaloNotes/HaloMarkdown.swift` | `parse(_:) -> NoteDocument`, the full parse off the main thread: pre-pass, swift-markdown with smart punctuation off, then the Halo inline pass outside code, HTML, autolinks and Markdown links |
| `NoteDocument`, `Block`, `BlockKind`, `Link`, `Tag`, `TaskItem`, `Footnote`, `FootnoteReference`, `Callout`, `InlineSpan` | `Sources/HaloNotes/NoteDocument.swift` | the parse result; every range is a UTF-16 range into the original string; depth 0 blocks tile the note with the gaps between them |
| `BlockScanner` | `Sources/HaloNotes/BlockScanner.swift` | the per-keystroke line scanner: `scanAll(_:)`, `scanBlock(containing:in:from:state:)`, `tokens(of:in:)`, `wikilink(at:in:inTableRow:)` (the target, anchor and display of a wikilink or embed token, for the editor's link styling; in a table row `\|` is the display separator, Obsidian's `[[Note\|text]]`, and every caller states whether it is in a row: add-notes-live-editing task 1.14), `State` (front matter, fence, table, container) carried across block ends |
| `FrontMatter`, `FootnoteDefinitions` | `Sources/HaloNotes/PrePass.swift` | the pre-pass cuts with exact ranges (front matter only at offset 0, after an optional byte order mark; footnote definitions with continuation lines, never inside code) |
| `LineTable` | `Sources/HaloNotes/LineTable.swift` | swift-markdown (line, UTF-8 column) to UTF-16 offsets; `\n`, `\r\n` and `\r` line endings |
| `FrontMatterReader`, `FrontMatterEditor`, `Property`, `PropertyValue`, `PropertyType` | `Sources/HaloNotes/Properties.swift` | the YAML subset (plain and quoted scalars, block and flow lists, `[[links]]`); anything else is an unsupported entry kept verbatim; edits rewrite only the key's lines and create front matter when absent |
| `NoteFixture` | `Sources/HaloNotes/NoteFixture.swift` | `large(words:seed:)`, the deterministic note for the performance gates |
| `TextChange` | `Sources/HaloNotes/TextChange.swift` | the result of every Halo edit: the new text and each replacement's original and updated UTF-16 range; nothing outside them changes. `difference(from:to:)` gives the one smallest replacement between two strings (the editor's reload after a write, D15) |
| `LinkRewriter` | `Sources/HaloNotes/LinkRewriter.swift` | `renaming(from:to:in:)`: wikilinks, embeds and link-valued properties to the old title key, anchors and display text kept (a table row's `\|` separator too), YAML quotes escaped |
| `BlockEdits` | `Sources/HaloNotes/BlockEdits.swift`, `BlockEdits+TurnInto.swift`, `BlockEdits+ListKeys.swift`, `BlockEdits+RawBlocks.swift` | the component edits every insert surface writes (add-notes-live-editing D2, D3): `Component` (block kinds, lists, quote, callout, code block, table, divider, embed and inline text), `Edit` (the change, the selection after it and the minimal replacements), `insert(_:in:selection:)` (a block goes after the whole top-level block that holds the caret's line, found by one `BlockScanner` pass, takes an empty or marker-only line ending it, never lands inside front matter, a code block or a table's lines, and adds the blank lines isolation needs), `insert(_:in:replacingQuery:)` (a `/query` removed, mid-line too), `region(in:selection:)` (body, front matter, code block or table; a fence with blank lines is one block, adjacent fences stay two, and raw HTML of CommonMark types 1 to 5 runs to its end condition across blank lines as one block), `plusBlock(in:at:)` (the block the gutter's "+" stands beside), `turnInto(_:in:selection:)`, the list and quote keys `returnKey`, `indent`, `outdent`, `backspace` and `backspaceAtContentStart`, `turnIntoRefusal(in:selection:)` (front matter, a table, or, when the lines the change would rewrite (a callout from its head as a whole, and nested lines an item leaving its list cannot move out evenly) reach a raw HTML block at any depth, `html`, or a code block inside a quote, callout or list, `nestedCode`, read from `HaloMarkdown.verbatimBlocks(_:)`), `touchesFencedCode(in:selection:)`, `isValidCodeLanguage(_:)`, `escapingPipes(_:)` (idempotent, for an inline item in a table row) and `tableCellText(_:)` (line breaks as spaces and pipes escaped, for words in one cell). Every edit is byte exact outside its replacements |
| `VaultLinks`, `VaultLinkTarget`, `VaultOccurrence` | `Sources/HaloNotes/VaultLinks.swift` | resolves a vault link to one source path, a tie, or unresolved; `importing` rewrites resolved targets and reports every note occurrence, escaping Markdown destinations and YAML property values in place |
| `VaultTitles`, `VaultTitleAssignment` | `Sources/HaloNotes/VaultTitles.swift` | gives each imported note a title; a collision takes a folder-path suffix, then a number |
| `VaultImportPlanner`, `VaultImportPlan`, `VaultPreparedNote`, `VaultPreparation`, `VaultAttachment` | `Sources/HaloNotes/VaultImportPlan.swift` | classifies a listing and prepares note titles, rewritten bodies and link occurrences; accepts referenced images and PDFs only when the bytes match the editor's types; reports skips, opaque files, title conflicts, oversized notes, rejected attachments and notes that are not UTF-8; nothing is written to the library |
| `VaultMarkdownExport`, `VaultExportNote`, `VaultExportAttachment`, `VaultExportFile` | `Sources/HaloNotes/VaultMarkdownExport.swift` | the current Obsidian snapshot as bytes: `halo-id` is the library note id, links become paths in the snapshot, and a tie stays as written; nothing is written to a folder |
| `TagEditor` | `Sources/HaloNotes/TagEditor.swift` | `adding(path:in:)`, `removing(path:includingDescendants:in:)` (drops a body tag's `#`), `renaming(from:to:in:)`, `isValidPath(_:)`; paths compare level by level through `TitleKey` |
| `TemplateExpander`, `MomentFormat` | `Sources/HaloNotes/Templates.swift` | `{{title}}`, `{{date}}`, `{{time}}`, `{{date:FORMAT}}`, `{{time:FORMAT}}` with Moment tokens; `Expansion.run(start:end:)` maps a template taint run onto the expansion |
| `HTMLToMarkdown` | `Sources/HaloNotes/HTMLToMarkdown.swift` | `convert(_:)` with its own tolerant tokenizer; never renders HTML or loads a resource; nesting capped at 128 |
| `MentionFinder` | `Sources/HaloNotes/MentionFinder.swift` | `mentions(of:in:)`: whole-word, case-insensitive occurrences of a title or alias outside code, links, body tags and front matter; the longer term wins an overlap (unlinked mentions, D10). `excludedRanges` gives the skipped ranges, so the app's name suggestions (add-knowledge-graph) read the same prose |
| `BlockIDs`, `TodayAppend`, `MentionLinker` | `Sources/HaloNotes/SmallEdits.swift` | `ensure(in:blockRange:existing:)` (six base-36 characters, ` ^id`), `line(text:time:)` and `appending(_:to:)` for Today, `link(occurrence:in:title:)` |

## Rules

- Pure Swift: Foundation, `Markdown` and `HaloCore` only. No AppKit, SwiftUI, store, network or file access in `Sources/` (the HTML converter holds no `URLSession` and never loads a resource; tasks 4.4 and 10.4 grep for it).
- Every range is a UTF-16 range (`NSRange` semantics) into the original string, never a `String.Index` or a UTF-8 offset, so HaloUI, HaloData's taint runs and the editor agree. Ranges land on grapheme boundaries (`RoundTripTests`).
- Edits are byte exact: every edit returns a `TextChange`, and bytes outside its replacements are identical to the input (line endings, front matter formatting, unknown YAML and a byte order mark included). Each edit suite asserts it.
- Parsing never changes text: the depth 0 blocks and the gaps between them tile the input, and two parses of the same input are equal.
- Titles, aliases, tag levels and property names compare through `HaloCore`'s `TitleKey`, never a case-insensitive `String` compare or SQLite `lower()`.
- Confinement: only files under `Packages/HaloNotes/` (its sources and its own tests) import `Markdown`, and only this manifest names swift-markdown or swift-cmark (lint guard 19, `notesConfinement`). Only `Halo.app` links HaloNotes, directly and through `HaloUI`; no XPC service imports it (smoke check 19, `notesConfinement`). `HaloAppTests` imports it without linking it (`link: false`).
- Never log a title, body, link target, tag, property name or value, alias, attachment name or host. `HaloLog.notes` lines carry codes, counts and durations only (the guard rejects interpolations of `title`, `body`, `text`, `name`, `path`, `host` and `alias`).

## Tests

- Fixtures in `Tests/HaloNotesTests/Fixtures/` (CommonMark sample, Obsidian features, CRLF, byte order mark, Unicode, empty, one line) are the round-trip corpus; HaloUI and App tests read them by a `#filePath`-relative path.
- `BlockEditsSweepTests` inserts every component at every grapheme caret of a corpus, turns every line and line pair into every kind, and presses the list keys everywhere, checking letters, parse, CRLF and caret invariants.
- `BlockEditsTests`, `BlockEditsSlashTests`, `BlockEditsTurnIntoTests` and `BlockEditsListKeyTests` check each edit's bytes outside its replacements, the parse of the result and the placement rule (helpers in `BlockEditsSupport.swift`).
- `ScannerDifferentialTests` runs `BlockScanner` against `HaloMarkdown.parse` over every fixture; the only allowed differences are in its `knownDifferences`, each naming the CommonMark rule (link reference definitions and reference links today).
- `ParsePerformanceTests` is opt-in (`HALO_PERF_TESTS=1 swift test -c release --package-path Packages/HaloNotes --filter ParsePerformanceTests`), never in CI: 20 parses of the 50,000-word `NoteFixture`, p95 under 150 ms (42.6 ms on the M4 Max, design.md Measurements). Tests use public API only, so `-c release` builds them.

## Build and test

- `swift test --package-path Packages/HaloNotes` runs the package suites without Xcode.
- `make test` runs every HaloNotes suite through the Halo scheme (`HaloNotes/HaloNotesTests`), as CI does.
- `make lint` runs guard 19 (`notesConfinement`); `make smoke` runs check 19.
