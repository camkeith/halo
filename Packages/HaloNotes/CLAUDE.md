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
| `InlineSource`, `LinePrefix`, `LineContainer`, `ReferenceDefinitions` (internal) | `Sources/HaloNotes/InlineSource.swift` | the true place of inline text on a paragraph's later lines and in table cells, where swift-markdown's columns are wrong: it makes cmark's own copy of the text and follows cmark's count |
| `Link.holdsTarget(in:)`, `Link.destination(_:angled:)` (internal) | `Sources/HaloNotes/LinkGuard.swift` | the check before every rewrite of a link: the text at `targetRange` is that link's destination, read with its escapes and entities |
| `NoteDocument`, `Block`, `BlockKind`, `Link`, `Tag`, `TaskItem`, `Footnote`, `FootnoteReference`, `Callout`, `InlineSpan` | `Sources/HaloNotes/NoteDocument.swift` | the parse result; every range is a UTF-16 range into the original string; depth 0 blocks tile the note with the gaps between them |
| `BlockScanner` | `Sources/HaloNotes/BlockScanner.swift` | the per-keystroke line scanner: `scanAll(_:)`, `scanBlock(containing:in:from:state:)`, `tokens(of:in:)`, `wikilink(at:in:)` (the target, anchor and display of a wikilink or embed token, for the editor's link styling), `State` (front matter, fence, table, container) carried across block ends |
| `FrontMatter`, `FootnoteDefinitions` | `Sources/HaloNotes/PrePass.swift` | the pre-pass cuts with exact ranges (front matter only at offset 0, after an optional byte order mark; footnote definitions with continuation lines, never inside code) |
| `LineTable` | `Sources/HaloNotes/LineTable.swift` | swift-markdown (line, UTF-8 column) to UTF-16 offsets; `\n`, `\r\n` and `\r` line endings |
| `FrontMatterReader`, `FrontMatterEditor`, `Property`, `PropertyValue`, `PropertyType` | `Sources/HaloNotes/Properties.swift` | the YAML subset (plain and quoted scalars, block and flow lists, `[[links]]`); anything else is an unsupported entry kept verbatim; edits rewrite only the key's lines and create front matter when absent |
| `NoteFixture` | `Sources/HaloNotes/NoteFixture.swift` | `large(words:seed:)`, the deterministic note for the performance gates |
| `TextChange` | `Sources/HaloNotes/TextChange.swift` | the result of every Halo edit: the new text and each replacement's original and updated UTF-16 range; nothing outside them changes. `difference(from:to:)` gives the one smallest replacement between two strings (the editor's reload after a write, D15) |
| `LinkRewriter` | `Sources/HaloNotes/LinkRewriter.swift` | `renaming(from:to:in:)`: wikilinks, embeds and link-valued properties to the old title key, anchors and display text kept, YAML quotes escaped |
| `VaultLinks`, `VaultLinkTarget`, `VaultOccurrence` | `Sources/HaloNotes/VaultLinks.swift` | resolves a vault link to one source path, a tie, or unresolved; `importing` rewrites resolved targets and reports every note occurrence, escaping Markdown destinations and YAML property values in place |
| `VaultTitles`, `VaultTitleAssignment` | `Sources/HaloNotes/VaultTitles.swift` | gives each imported note a title; a collision takes a folder-path suffix, then a number |
| `VaultImportPlanner`, `VaultImportPlan`, `VaultPreparedNote`, `VaultPreparation`, `VaultAttachment` | `Sources/HaloNotes/VaultImportPlan.swift` | classifies a listing and prepares note titles, rewritten bodies and link occurrences; accepts referenced images and PDFs only when the bytes match the editor's types; reports skips, opaque files, title conflicts, oversized notes, rejected attachments and notes that are not UTF-8; nothing is written to the library |
| `VaultMarkdownExport`, `VaultExportNote`, `VaultExportAttachment`, `VaultExportFile` | `Sources/HaloNotes/VaultMarkdownExport.swift` | the current Obsidian snapshot as bytes: `halo-id` is the library note id, links become paths in the snapshot, and a tie stays as written; `Plan.render` takes every link the library recorded for the text and rewrites nothing when they are not the links the parser finds now; `linksLeftAsWritten` counts the links to exported objects that could not be rewritten; nothing is written to a folder |
| `TagEditor` | `Sources/HaloNotes/TagEditor.swift` | `adding(path:in:)`, `removing(path:includingDescendants:in:)` (drops a body tag's `#`), `renaming(from:to:in:)`, `isValidPath(_:)`; paths compare level by level through `TitleKey` |
| `TemplateExpander`, `MomentFormat` | `Sources/HaloNotes/Templates.swift` | `{{title}}`, `{{date}}`, `{{time}}`, `{{date:FORMAT}}`, `{{time:FORMAT}}` with Moment tokens; `Expansion.run(start:end:)` maps a template taint run onto the expansion |
| `HTMLToMarkdown` | `Sources/HaloNotes/HTMLToMarkdown.swift` | `convert(_:)` with its own tolerant tokenizer; never renders HTML or loads a resource; nesting capped at 128 |
| `MentionFinder` | `Sources/HaloNotes/MentionFinder.swift` | `mentions(of:in:)`: whole-word, case-insensitive occurrences of a title or alias outside code, links, body tags and front matter; the longer term wins an overlap (unlinked mentions, D10). `excludedRanges` gives the skipped ranges, so the app's name suggestions (add-knowledge-graph) read the same prose |
| `BlockIDs`, `TodayAppend`, `MentionLinker` | `Sources/HaloNotes/SmallEdits.swift` | `ensure(in:blockRange:existing:)` (six base-36 characters, ` ^id`), `line(text:time:)` and `appending(_:to:)` for Today, `link(occurrence:in:title:)` |

## Rules

- Pure Swift: Foundation, `Markdown` and `HaloCore` only. No AppKit, SwiftUI, store, network or file access in `Sources/` (the HTML converter holds no `URLSession` and never loads a resource; tasks 4.4 and 10.4 grep for it).
- Every range is a UTF-16 range (`NSRange` semantics) into the original string, never a `String.Index` or a UTF-8 offset, so HaloUI, HaloData's taint runs and the editor agree. Ranges land on grapheme boundaries (`RoundTripTests`).
- Never use a swift-markdown range of an inline node without `Parser.inlineRange`: on a later line of a paragraph its columns count from the first line (add-notes-editor D3). A change of swift-markdown or swift-cmark reruns `LinkPositionPropertyTests` with many notes.
- A rewrite of a link asks `Link.holdsTarget(in:)` first. When it is false the link stays as written, and import and export count it.
- A parser change that finds other links, or puts them elsewhere, makes the Obsidian export leave a note's links as written until the note is indexed again. Say so in the change, or have the store index every note again.
- Edits are byte exact: every edit returns a `TextChange`, and bytes outside its replacements are identical to the input (line endings, front matter formatting, unknown YAML and a byte order mark included). Each edit suite asserts it.
- Parsing never changes text: the depth 0 blocks and the gaps between them tile the input, and two parses of the same input are equal.
- Titles, aliases, tag levels and property names compare through `HaloCore`'s `TitleKey`, never a case-insensitive `String` compare or SQLite `lower()`.
- Confinement: only files under `Packages/HaloNotes/` (its sources and its own tests) import `Markdown`, and only this manifest names swift-markdown or swift-cmark (lint guard 19, `notesConfinement`). Only `Halo.app` links HaloNotes, directly and through `HaloUI`; no XPC service imports it (smoke check 19, `notesConfinement`). `HaloAppTests` imports it without linking it (`link: false`).
- Never log a title, body, link target, tag, property name or value, alias, attachment name or host. `HaloLog.notes` lines carry codes, counts and durations only (the guard rejects interpolations of `title`, `body`, `text`, `name`, `path`, `host` and `alias`).

## Tests

- Fixtures in `Tests/HaloNotesTests/Fixtures/` (CommonMark sample, Obsidian features, CRLF, byte order mark, Unicode, empty, one line) are the round-trip corpus; HaloUI and App tests read them by a `#filePath`-relative path.
- `ScannerDifferentialTests` runs `BlockScanner` against `HaloMarkdown.parse` over every fixture; the only allowed differences are in its `knownDifferences`, each naming the CommonMark rule (link reference definitions and reference links today).
- `LinkPositionTests` lists every line shape a link can be on, `LinkRewritePositionTests` runs import, both exports and rename over them, and `LinkPositionPropertyTests` generates 4,000 notes: each reported range holds its own link, no link swift-markdown reads is lost, and a rewrite changes destinations only. `HALO_LINK_NOTES=<n>` runs n notes for each of its eight seeds.
- `ParsePerformanceTests` is opt-in (`HALO_PERF_TESTS=1 swift test -c release --package-path Packages/HaloNotes --filter ParsePerformanceTests`), never in CI: 20 parses of the 50,000-word `NoteFixture`, p95 under 150 ms (42.6 ms on the M4 Max, design.md Measurements). Tests use public API only, so `-c release` builds them.

## Build and test

- `swift test --package-path Packages/HaloNotes` runs the package suites without Xcode.
- `make test` runs every HaloNotes suite through the Halo scheme (`HaloNotes/HaloNotesTests`), as CI does.
- `make lint` runs guard 19 (`notesConfinement`); `make smoke` runs check 19.
