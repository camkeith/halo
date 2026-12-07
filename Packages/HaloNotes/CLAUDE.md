# HaloNotes

The Halo Markdown profile in pure Swift: parsing notes into plain `Sendable` values, link and tag extraction, templates and text-to-text edits. No AppKit, no SwiftUI and no store access. Built by `add-notes-editor`; this guide grows with that change. The repository guide is the root [CLAUDE.md](../../CLAUDE.md).

## Manifest

- `Package.swift`: swift-tools 6.2, platform macOS 26.0, product `HaloNotes`, targets `HaloNotes` and `HaloNotesTests`. Warnings are errors in both.
- Depends on `HaloCore`, swift-markdown 0.9.0 (exact, product `Markdown`) and swift-cmark 0.9.0 (exact, declared directly so the transitive pin is exact). SwiftPM prunes swift-markdown's plugin-only swift-docc-plugin and SymbolKit, so neither is in `Package.resolved`.
- `Tests/HaloNotesTests/Fixtures/` is a test resource (`.copy("Fixtures")`), so `Bundle.module` resolves under SwiftPM and xcodebuild.

## Public types that exist today

| Type | File | Role |
|---|---|---|
| `HaloNotes` | `Sources/HaloNotes/HaloNotes.swift` | `profileVersion` (1), the Halo Markdown profile version |
| `HaloMarkdown` | `Sources/HaloNotes/HaloMarkdown.swift` | `parse(_:) -> NoteDocument`, the full parse off the main thread: pre-pass, swift-markdown with smart punctuation off, then the Halo inline pass outside code, HTML, autolinks and Markdown links |
| `NoteDocument`, `Block`, `BlockKind`, `Link`, `Tag`, `TaskItem`, `Footnote`, `FootnoteReference`, `Callout`, `InlineSpan` | `Sources/HaloNotes/NoteDocument.swift` | the parse result; every range is a UTF-16 range into the original string; depth 0 blocks tile the note with the gaps between them |
| `BlockScanner` | `Sources/HaloNotes/BlockScanner.swift` | the per-keystroke line scanner: `scanAll(_:)`, `scanBlock(containing:in:from:state:)`, `tokens(of:in:)`, `wikilink(at:in:)` (the target, anchor and display of a wikilink or embed token, for the editor's link styling), `State` (front matter, fence, table, container) carried across block ends |
| `FrontMatter`, `FootnoteDefinitions` | `Sources/HaloNotes/PrePass.swift` | the pre-pass cuts with exact ranges (front matter only at offset 0, after an optional byte order mark; footnote definitions with continuation lines, never inside code) |
| `LineTable` | `Sources/HaloNotes/LineTable.swift` | swift-markdown (line, UTF-8 column) to UTF-16 offsets; `\n`, `\r\n` and `\r` line endings |
| `FrontMatterReader`, `FrontMatterEditor`, `Property`, `PropertyValue`, `PropertyType` | `Sources/HaloNotes/Properties.swift` | the YAML subset (plain and quoted scalars, block and flow lists, `[[links]]`); anything else is an unsupported entry kept verbatim; edits rewrite only the key's lines and create front matter when absent |
| `NoteFixture` | `Sources/HaloNotes/NoteFixture.swift` | `large(words:seed:)`, the deterministic note for the performance gates |
| `TextChange` | `Sources/HaloNotes/TextChange.swift` | the result of every Halo edit: the new text and each replacement's original and updated UTF-16 range; nothing outside them changes |
| `LinkRewriter` | `Sources/HaloNotes/LinkRewriter.swift` | `renaming(from:to:in:)`: wikilinks, embeds and link-valued properties to the old title key, anchors and display text kept, YAML quotes escaped |
| `TagEditor` | `Sources/HaloNotes/TagEditor.swift` | `adding(path:in:)`, `removing(path:includingDescendants:in:)` (drops a body tag's `#`), `renaming(from:to:in:)`, `isValidPath(_:)`; paths compare level by level through `TitleKey` |
| `TemplateExpander`, `MomentFormat` | `Sources/HaloNotes/Templates.swift` | `{{title}}`, `{{date}}`, `{{time}}`, `{{date:FORMAT}}`, `{{time:FORMAT}}` with Moment tokens; `Expansion.run(start:end:)` maps a template taint run onto the expansion |
| `HTMLToMarkdown` | `Sources/HaloNotes/HTMLToMarkdown.swift` | `convert(_:)` with its own tolerant tokenizer; never renders HTML or loads a resource; nesting capped at 128 |
| `MentionFinder` | `Sources/HaloNotes/MentionFinder.swift` | `mentions(of:in:)`: whole-word, case-insensitive occurrences of a title or alias outside code, links, body tags and front matter; the longer term wins an overlap (unlinked mentions, D10) |
| `BlockIDs`, `TodayAppend`, `MentionLinker` | `Sources/HaloNotes/SmallEdits.swift` | `ensure(in:blockRange:existing:)` (six base-36 characters, ` ^id`), `line(text:time:)` and `appending(_:to:)` for Today, `link(occurrence:in:title:)` |

## Rules

- Confinement: only files under `Packages/HaloNotes/` (its sources and its own tests) import `Markdown`, and only this manifest names swift-markdown or swift-cmark (lint guard `notesConfinement`). Only `Halo.app` links HaloNotes, directly and through `HaloUI`; no XPC service imports it (smoke check `notesConfinement`). `HaloAppTests` imports it without linking it (`link: false`).
- Never log a title, body, link target, tag, property name or value, alias, attachment name or host. `HaloLog.notes` lines carry codes, counts and durations only (the guard rejects interpolations of `title`, `body`, `text`, `name`, `path`, `host` and `alias`).

## Tests

- Fixtures in `Tests/HaloNotesTests/Fixtures/` (CommonMark sample, Obsidian features, CRLF, byte order mark, Unicode, empty, one line) are the round-trip corpus; HaloUI and App tests read them by a `#filePath`-relative path.
- `ScannerDifferentialTests` runs `BlockScanner` against `HaloMarkdown.parse` over every fixture; the only allowed differences are in its `knownDifferences`, each naming the CommonMark rule (link reference definitions and reference links today).
- `ParsePerformanceTests` is opt-in (`HALO_PERF_TESTS=1 swift test -c release --package-path Packages/HaloNotes --filter ParsePerformanceTests`), never in CI. Tests use public API only, so `-c release` builds them.

## Build and test

- `swift test --package-path Packages/HaloNotes` runs the package suites without Xcode.
- `make test` runs every HaloNotes suite through the Halo scheme (`HaloNotes/HaloNotesTests`), as CI does.
