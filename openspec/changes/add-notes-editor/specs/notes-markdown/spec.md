# Spec Delta: notes-markdown

## Purpose

Defines Halo Markdown, the text format of every note, and the `HaloNotes` package that reads and edits it without changing bytes it does not own.

## ADDED Requirements

### Requirement: HaloNotes package and confinement
The repository SHALL contain a pure Swift package `Packages/HaloNotes` with no AppKit, SwiftUI or store dependency, depending only on Foundation, `HaloCore`, and `swiftlang/swift-markdown` 0.9.0 and `swiftlang/swift-cmark` 0.9.0 pinned exactly. Only files under `Packages/HaloNotes/` SHALL import the `Markdown` module or name swift-markdown or swift-cmark in a manifest, and no XPC service SHALL link or import `HaloNotes`.

#### Scenario: Another package imports Markdown
- **WHEN** a Swift file outside `Packages/HaloNotes/` contains `import Markdown`
- **THEN** `make lint` fails on the `notesConfinement` guard and names the file

#### Scenario: HaloNotes tests import Markdown
- **WHEN** a test file under `Packages/HaloNotes/Tests/` contains `import Markdown`
- **THEN** the `notesConfinement` guard accepts it

#### Scenario: Built services
- **WHEN** `make smoke` inspects `HaloSpeech.xpc` and `HaloLLM.xpc`
- **THEN** neither binary contains a `Markdown` or `HaloNotes` symbol and the check passes only then

### Requirement: HaloNotes tests run in CI
The HaloNotes test suites SHALL be a test target of the Halo scheme, so `make test`, and therefore CI, runs them.

#### Scenario: Suites run in CI
- **WHEN** `make test` runs
- **THEN** the result bundle contains `RoundTripTests`, `ParseTests` and `LinkRewriterTests` from `HaloNotesTests`, each passed

### Requirement: Halo Markdown profile
`HaloNotes` SHALL parse CommonMark and GFM (tables, strikethrough, autolinks, task list items) and the Halo additions: YAML front matter, `[[target]]` links with `#heading`, `#^block` and `|display`, `![[...]]` embeds, block ids at the end of a block, nested `#tags` under Obsidian's tag rules, `==highlight==`, `> [!type] Title` callouts, and footnote references and definitions. Raw HTML SHALL stay text. Every reported range SHALL be a UTF-16 range into the original string.

#### Scenario: Wikilink parts
- **WHEN** the body contains `See [[Q1 planning#Budget|the budget]].`
- **THEN** the parse reports one link with target text `Q1 planning`, anchor heading `Budget`, display text `the budget`, and a range covering exactly `[[Q1 planning#Budget|the budget]]`

#### Scenario: Wikilink beside a reference definition
- **WHEN** the body contains `See [[a]] here` and a reference definition `[a]: /x`
- **THEN** the parse reports one wikilink with target `a` and no Markdown link for that text

#### Scenario: Tags that are not tags
- **WHEN** the body contains `#2026`, a `#tag` inside a code span, and `https://example.com/#anchor`
- **THEN** the parse reports no tag for any of them

#### Scenario: Footnote definition survives
- **WHEN** the body ends with `[^1]: Source of the figure.`
- **THEN** the parse reports a footnote definition with label `1` and its text, and the Reading view shows that text

#### Scenario: Emoji before a link
- **WHEN** the body is `👩🏽‍💻 [[Plan]]`
- **THEN** the link range starts at UTF-16 offset 8 and `NSString` substring of that range is `[[Plan]]`

### Requirement: Byte-exact round trip
Loading a note into the editor, styling it in source mode, rendering it in the Reading view, switching modes and saving without an edit SHALL leave the stored body byte-identical. An edit made by Halo (a property edit, tag add or remove, link rewrite, Today append, template insert, block id insert) SHALL change only the bytes of that edit.

#### Scenario: Fixture corpus
- **WHEN** each fixture in `Packages/HaloNotes/Tests/HaloNotesTests/Fixtures/`, including CRLF line endings, a byte order mark, combining marks and a 0-byte note, is loaded, styled, rendered and saved
- **THEN** every saved body equals its fixture byte for byte

#### Scenario: Property edit leaves unknown YAML alone
- **WHEN** a note's front matter holds an anchor, a multi-line scalar and a `status: draft` line, and the owner changes `status` to `done` in the Properties panel
- **THEN** only the `status` line changes and every other byte of the note is unchanged

### Requirement: Typed properties
`HaloNotes` SHALL read the front matter subset (plain and quoted scalars, block and flow lists, `[[links]]` in quoted values) into properties typed `text`, `list`, `number`, `checkbox`, `date` or `link`, and SHALL keep any other YAML as an unsupported entry with its exact text. The store SHALL hold one type per property name across the library; a value that does not fit its name's type SHALL be kept unchanged and flagged.

#### Scenario: First use sets the type
- **WHEN** no note has a property `due` and the owner adds `due: 2026-12-10`
- **THEN** `due` is typed `date` for every note

#### Scenario: Mismatched value
- **WHEN** `due` is typed `date` and another note has `due: next week`
- **THEN** that note keeps `due: next week` and its Properties panel shows "Doesn't match the type date."

#### Scenario: Purged names do not linger
- **WHEN** the only note with a property `salary_bob` is deleted now
- **THEN** no row in `property_type` or `note_property` names `salary_bob`

### Requirement: Templates without code
Template expansion SHALL support only `{{title}}`, `{{date}}`, `{{time}}`, `{{date:FORMAT}}` and `{{time:FORMAT}}`. FORMAT accepts the tokens `YYYY YY MMMM MMM MM M DD D dddd ddd HH H hh h mm ss A a` and keeps other characters literally. Unknown `{{...}}` text SHALL be inserted unchanged. Expansion SHALL carry the template's taint runs onto the inserted text.

#### Scenario: Daily template
- **WHEN** the template `# {{date:dddd, D MMMM YYYY}}` is expanded on 2026-12-07 with the en_US_POSIX locale
- **THEN** the result is `# Monday, 7 December 2026`

#### Scenario: Unknown variable
- **WHEN** a template contains `{{tp.file.title}}`
- **THEN** the expansion contains `{{tp.file.title}}` unchanged

### Requirement: Template time follows the Mac's clock
`{{time}}` SHALL follow the hour cycle of the Mac's locale and 24-hour setting (`h:mm A` or `HH:mm`); an explicit `{{time:FORMAT}}` SHALL be used as written.

#### Scenario: Time in the Mac's hour cycle
- **WHEN** `{{time}} {{time:HH:mm}}` is expanded at 14:02 with the en_US locale, and again with the en_GB locale
- **THEN** the results are `2:02 PM 14:02` and `14:02 14:02`

### Requirement: HTML conversion never fetches
`HaloNotes.HTMLToMarkdown` SHALL convert pasted HTML to Markdown with its own tokenizer and SHALL NOT use `NSAttributedString` HTML import, WebKit or any network API. Images SHALL become `![alt](src)` text.

#### Scenario: Tracking pixel in pasted HTML
- **WHEN** HTML containing `<p>Hi</p><img src="https://tracker.example/p.gif">` is converted with a `URLProtocol` that records requests
- **THEN** the result is `Hi` followed by `![](https://tracker.example/p.gif)` and no request was recorded
