# Spec Delta: notes-links

## Purpose

Defines links between notes, the graph core tables they are stored in, rename safety, backlinks, unlinked mentions and tags as text.

## ADDED Requirements

### Requirement: Graph core tables
The store SHALL have `graph_node`, `edge` and `edge_evidence` tables with world-time (`valid_from`, `valid_to`, each with its original time zone) and system-time (`recorded_at`, `expired_at`) fields, an open node kind checked in Swift and a nullable evidence chunk, so later layers add rows, not tables or columns, to them.

#### Scenario: Migration
- **WHEN** a library at the previous schema version opens
- **THEN** the three tables exist, empty, and every existing note body is unchanged

#### Scenario: A later node kind
- **WHEN** a `graph_node` row with a kind this change does not write is inserted
- **THEN** the store accepts it without a table rebuild

### Requirement: Layer A note edges follow every body write
Every write that changes a note body SHALL, in the same transaction, update that note's layer A edges (`LINKS_TO`, `EMBEDS`, and `PROPERTY:<name>` for link-valued properties), with one evidence row per occurrence holding the version, the UTF-16 span, the anchor and the span's taint. A link to a title no note has SHALL point at a ghost node.

#### Scenario: Link added and removed
- **WHEN** note A gains `[[B]]` at 10:00 and loses it at 11:00
- **THEN** one `LINKS_TO` edge from A to B has `recorded_at` 10:00 and `expired_at` 11:00

#### Scenario: Ghost becomes a note
- **WHEN** note A links `[[Hiring loop]]`, no note has that title, and the owner then creates "Hiring loop"
- **THEN** A's edge points at the new note and no ghost node for "hiring loop" remains

#### Scenario: Undo keeps links true
- **WHEN** the owner undoes the change set that added `[[B]]` to A
- **THEN** A's edge to B is expired at the undo's instant

### Requirement: Rename rewrites every referrer in one change set
Renaming a note SHALL rewrite every `[[Old...]]`, `![[Old...]]` and link-valued property that resolves to it in every other note, keeping heading anchors, block anchors and display text, and SHALL record the title change and all rewrites as one change set that one Undo reverts.

#### Scenario: Rename with anchors
- **WHEN** "Q1 planning" is renamed "Q1 plan" and note C contains `[[Q1 planning#Budget|budget]]` and `owner: "[[Q1 planning]]"`
- **THEN** C contains `[[Q1 plan#Budget|budget]]` and `owner: "[[Q1 plan]]"`, and one Undo restores both the title and C's text

#### Scenario: Rename while a referrer is open
- **WHEN** note C is open with unsaved typing that adds its first link to another note, and the owner renames that target before C is saved
- **THEN** C's typing is saved first, C's editor shows the rewritten link, and the typing is still there after Undo of the rename

### Requirement: Heading and block links
Links SHALL resolve to a heading (`#Heading`) or a block (`#^id`) of the target note. Following such a link SHALL open the note scrolled to that heading or block. A link to a heading that no longer exists SHALL still open the note and SHALL be styled as an unresolved anchor.

#### Scenario: Block anchor
- **WHEN** the owner follows `[[Q1 plan#^ab12cd]]`
- **THEN** "Q1 plan" opens scrolled to the block that ends with `^ab12cd`

#### Scenario: Missing heading
- **WHEN** the owner follows `[[Q1 plan#Hiring]]` after the heading "Hiring" was removed
- **THEN** "Q1 plan" opens at the top and the link is styled as an unresolved anchor

### Requirement: Backlinks, outgoing links and As of links
The inspector's Links tab SHALL list backlinks grouped by source note with each occurrence's line, outgoing links with unresolved ones under "Not created yet" and a Create action, and, in an As of view, the links that existed at that instant.

#### Scenario: Backlink line
- **WHEN** note C contains `Ask [[Q1 plan]] owners` and the owner opens "Q1 plan"
- **THEN** the Links tab lists C with the line "Ask Q1 plan owners" and the link text marked

#### Scenario: As of links
- **WHEN** the owner opens "Q1 plan" as of a time before C linked it
- **THEN** the Links tab does not list C

### Requirement: Unlinked mentions
The Links tab SHALL list, collapsed by default, whole-word case-insensitive mentions of the note's title and each of its `aliases` in other non-trashed notes that do not already link to it, outside code, links and front matter. Link SHALL turn one mention into a link and Link All SHALL link every listed mention, each as one change set.

#### Scenario: Alias mention
- **WHEN** "Robert Chen" has `aliases: [Bob]` and note D contains "Bob said yes" with no link
- **THEN** D appears under Unlinked mentions and Link changes D to `[[Robert Chen|Bob]] said yes`

#### Scenario: Not inside code
- **WHEN** note E contains `` `Bob` `` only inside a code span
- **THEN** E does not appear under Unlinked mentions

#### Scenario: Mention ranges are stale
- **WHEN** a source note changes after a mention is listed, so the listed range no longer identifies that occurrence in the current version
- **THEN** Link does not rewrite the stale range, and Link All recomputes matches after saving open drafts and applies only ranges that still match the current versions

### Requirement: Tags are text
A note's tags SHALL be its front matter `tags` values plus its body `#tags`, including nested paths, and the tag index SHALL be rebuilt from them on every body write. The library's Tag, Remove Tag, Rename Tag and Delete Tag actions SHALL edit note text and SHALL each be one change set.

#### Scenario: Tag from the list
- **WHEN** the owner tags three notes `review` from the Notes list
- **THEN** each note's front matter `tags` contains `review` and one Undo removes all three

#### Scenario: Rename a nested tag
- **WHEN** the owner renames the tag `project` to `work` and a note body contains `#project/halo`
- **THEN** that body contains `#work/halo` and the Tags section lists `work/halo`

#### Scenario: Existing index rows move into text
- **WHEN** the app opens a library whose notes have tag index rows from before this change
- **THEN** each such note's front matter `tags` gains those paths and the tag index is unchanged

### Requirement: Removing a tag removes it from the text
Remove Tag and Delete Tag SHALL remove the path from front matter and turn each body `#path` token into plain text by dropping its `#`, so the tag is gone from the note and from the Tags list afterwards. Tokens inside code, links and URLs SHALL stay unchanged.

#### Scenario: Delete a tag used in text
- **WHEN** the owner deletes the tag `review` and a note has `tags: [review]` and the body "please #review this"
- **THEN** the front matter no longer lists `review`, the body reads "please review this", the Tags list has no `review`, and one Undo restores both
