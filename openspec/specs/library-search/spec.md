# Spec Delta: library-search

## Purpose

Full-text search over the encrypted library with Obsidian-style operators plus Halo's own, translated safely into FTS5, returned grouped by kind with excerpts, honest about operators the build cannot serve, and fast enough to update as the user types.

## Requirements

### Requirement: Query language

The search parser SHALL accept bare terms (all must match), double-quoted phrases, upper-case `OR`, a leading `-` for negation, parentheses, and the fields `file:`, `content:`, `tag:`, `path:`, `type:`, `after:`, `before:` and `has:audio`. The parser SHALL NOT throw on any input, and SHALL report problems as short sentences. A word followed by a colon that is not a field SHALL be a plain term.

#### Scenario: Plain words
- **WHEN** the query is `pricing tiers`
- **THEN** only items containing both words match

#### Scenario: Phrase and OR
- **WHEN** the query is `"launch plan" OR roadmap`
- **THEN** items containing the phrase "launch plan" or the word roadmap match

#### Scenario: Negation
- **WHEN** the query is `budget -draft`
- **THEN** items containing budget and not draft match

#### Scenario: Lone negation
- **WHEN** the query is `-draft`
- **THEN** every visible item without the word draft matches, newest first, with no excerpt

### Requirement: Filter placement and problems

Filters (`tag:`, `path:`, `type:`, `after:`, `before:`, `has:`) SHALL apply only at the top level of the query. A filter inside parentheses or OR SHALL be treated as plain text with the problem "Filters work outside parentheses and OR." `person:` SHALL add the problem "person: isn’t a filter. Search for the name, or open People."

#### Scenario: Filter in a group
- **WHEN** the query is `(tag:work OR budget)`
- **THEN** `tag:work` is searched as text and the problem line reads "Filters work outside parentheses and OR."

#### Scenario: Unknown type
- **WHEN** the query is `type:email`
- **THEN** nothing matches and the problem line names the accepted values among the visible kinds

#### Scenario: Not a field
- **WHEN** the query is `12:30`
- **THEN** it is searched as text and no problem is reported

### Requirement: Operators and visible kinds

An operator that can match no visible kind SHALL NOT fail silently. With Notes hidden, `tag:` and `path:` SHALL be dropped with the problem "Ignored tag: and path:, which only apply to notes." When no visible kind has a title, `file:x` SHALL be searched as the plain term `x` with the problem "Dictations have no title. Try content:." A `type:` value naming a hidden kind SHALL be an unknown value. With the field empty and focused, a hint row SHALL list only operators that can match a visible kind.

#### Scenario: Tag in the shipping build
- **WHEN** the shipping registry is used and the query is `budget tag:work`
- **THEN** dictations containing budget match and the problem line reads "Ignored tag: and path:, which only apply to notes."

#### Scenario: Hidden type
- **WHEN** the shipping registry is used and the query is `type:note`
- **THEN** nothing matches and the problem line reads "type: takes dictation."

#### Scenario: Hint row
- **WHEN** the shipping registry is used and the empty search field is focused
- **THEN** the hint row lists phrases, negation, `after:` and `has:audio`, and no `tag:`, `path:` or `file:`

### Requirement: Safe translation to FTS5

Every term and phrase SHALL reach FTS5 as a quoted string with inner double quotes doubled. No user text SHALL be emitted as FTS5 syntax. The last bare term SHALL be emitted as a prefix query. An unbalanced quote or parenthesis SHALL close at the end of the query. A query with no positive text SHALL run without `MATCH`, `snippet()` or `bm25()`. Library search SHALL NOT fail with an invalid-query error for any input and SHALL NOT report "Search couldn't read that query." for any parsed input.

#### Scenario: Syntax characters
- **WHEN** a dictation contains the words near, a, b and c and the query is `NEAR( a* ^b "c`
- **THEN** search returns that dictation and reports no "Search couldn't read that query." problem

#### Scenario: Fuzz
- **WHEN** 10,000 seeded random strings over the operator alphabet are searched
- **THEN** none throws and none reports "Search couldn't read that query."

#### Scenario: Prefix while typing
- **WHEN** a note contains "quarterly" and the query is `quart`
- **THEN** the note matches

#### Scenario: Filters only
- **WHEN** the query is `after:2026-12-01`
- **THEN** every visible item created on or after that local day matches, newest first, with no excerpt

### Requirement: Field and filter meaning

`file:` SHALL match titles only and exclude dictations. `content:` SHALL match note bodies and dictation raw, cleaned and corrected text and exclude meetings. `tag:x` SHALL match notes tagged `x` or any descendant `x/...`, compared without regard to case, with `_` matched literally. `path:x` SHALL match notes whose folder path starts with the segments of `x`. A leading `-` on `tag:`, `path:` or `type:` SHALL exclude.

#### Scenario: Nested tag
- **WHEN** a note is tagged `project/halo` and the query is `tag:Project`
- **THEN** the note matches

#### Scenario: Underscore is literal
- **WHEN** notes are tagged `a_b/x` and `axb/x` and the query is `tag:a_b`
- **THEN** only the note tagged `a_b/x` matches

#### Scenario: Folder path
- **WHEN** a note is in folder Work › Clients and the query is `path:work/clients`
- **THEN** the note matches, and a note in Work only does not

### Requirement: Date and audio filters

`after:D` SHALL match items created at or after the start of local day D. `before:D` SHALL match items created before the start of local day D, in the calendar and time zone passed to search. `has:audio` SHALL match dictations and meetings with a stored recording.

#### Scenario: Date range
- **WHEN** items exist on 2026-11-30, 2026-12-01 and 2026-12-02 local time and the query is `after:2026-12-01 before:2026-12-02`
- **THEN** only the 2026-12-01 item matches

#### Scenario: Audio
- **WHEN** one dictation has a recording and another does not, and the query is `has:audio`
- **THEN** only the dictation with the recording matches

### Requirement: Results

Search SHALL return hits grouped by kind (notes, meetings, dictations; only visible kinds), each with title (a dictation's preview), creation time and, when the query has positive text, an excerpt whose matched words are marked. Hits SHALL be ordered by relevance, then newest first. Each kind SHALL return at most 200 hits, with the total shown when it is larger.

#### Scenario: Excerpt marking in ink
- **WHEN** a note body contains "the pricing tiers changed" and the query is `pricing`
- **THEN** the hit's excerpt contains "pricing" marked as a match, drawn in semibold ink and never in gold

#### Scenario: Cap
- **WHEN** 250 dictations match
- **THEN** 200 are returned and the total 250 is reported

### Requirement: Result grouping and filters

Results grouped by kind SHALL be headed "Best matches" (with "showing 200 of 1,204" when capped), and each of their rows SHALL show its date, never a time alone, so the relevance order reads as intended. Trashed notes SHALL NOT be returned. Results SHALL honor the Lens range.

#### Scenario: Trashed note
- **WHEN** a matching note is in Trash
- **THEN** it is not in the results

#### Scenario: Lens range
- **WHEN** the Lens range is 2026-12-01 and dictations matching `pricing` exist on 2026-11-30 and 2026-12-01
- **THEN** only the 2026-12-01 dictation is returned

### Requirement: Search errors

Only an FTS5 query-syntax error SHALL map to empty results with the problem "Search couldn't read that query." A storage error SHALL be thrown and SHALL show the library-unavailable state, never the problem line.

#### Scenario: Store closed
- **WHEN** search runs on a store that is not open
- **THEN** it throws `notOpen` and the window shows "Couldn't open your library"

#### Scenario: Query over a library that failed to open
- **WHEN** the library could not be opened and a query is typed in the toolbar field
- **THEN** the detail shows "Couldn't open your library" with Try Again, never a blank column or earlier results

### Requirement: Search field, scope and states

Command-Shift-F SHALL focus the toolbar search field. The scope SHALL be the current section: Home searches every visible kind, and a folder or tag adds its path or tag filter.

#### Scenario: Focus
- **WHEN** Command-Shift-F is pressed in the main window
- **THEN** the toolbar search field is the first responder

### Requirement: No-result state

With no results, the window SHALL show "No matches for '<query>' in <scope>.", naming the Lens range when one is set, with at most one action: Search All Time when a range is set, otherwise Search Everything when the wider scope has more visible kinds.

#### Scenario: No results in a section
- **WHEN** Dictations is selected in a fixture registry with notes and the query matches nothing
- **THEN** the window shows "No matches for 'x' in dictations." and Search Everything

#### Scenario: No results in a range
- **WHEN** the Lens range is this week and the query matches nothing this week
- **THEN** the sentence names this week and the one action is Search All Time

### Requirement: Search cancellation

Each keystroke SHALL cancel the previous search. A search cancelled while waiting for the store SHALL run no statement. Older results SHALL NOT replace newer ones.

#### Scenario: Out of order completion
- **WHEN** a slow search for `a` finishes after a fast search for `ab`
- **THEN** the results for `ab` stay on screen

#### Scenario: Burst of keystrokes
- **WHEN** ten searches are started while the store lock is held and each cancels the one before
- **THEN** only the last search runs its statements

### Requirement: Search budget and privacy

On a seeded store of 10,000 items, search SHALL return first results at p95 under 100 ms on the development M4 Max. This check SHALL run only when `HALO_PERF_TESTS=1` is set and SHALL never run in CI. Search SHALL NOT log a query, an excerpt, a title, a preview, a folder name or a tag path. Logs SHALL contain only counts and durations.

#### Scenario: Opt-in budget
- **WHEN** the performance suite runs with `HALO_PERF_TESTS=1`
- **THEN** the p95 of 200 fixed queries is under 100 ms

#### Scenario: Default run
- **WHEN** the suite runs without the variable
- **THEN** the timing test is skipped and correctness tests still run

#### Scenario: Log content
- **WHEN** a search runs
- **THEN** the store log line contains only `ms`, `kinds` and `hits` integers
