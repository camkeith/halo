# Design: add-library-views

## Context

`develop` at 1687d7b has the empty-library main window from `add-local-store`:

- `Packages/HaloUI/Sources/HaloUI/MainWindowView.swift`: a two-column `NavigationSplitView` with four fixed rows (`LibrarySection`: home, meetings, notes, dictations). The detail is `EmptyStateView` or `LibraryListView` (title and `yyyy-MM-dd HH:mm`, one `ScrollView`, `ground` under the safe areas).
- `Packages/HaloUI/Sources/HaloUI/LibraryViewState.swift`: pure values (`LibrarySnapshot`, `LibraryItem`, `LibraryListRow`, `LibraryViewState`) tested by `LibraryViewStateTests`. Home's empty sentence names meetings, and the Dictations sentence hard-codes "Fn".
- `App/MainWindowController.swift`: hosts the view with `sceneBridgingOptions = .all`, frame autosave `HaloMainWindow`, and `makeWindow()` for snapshots and tests with an empty snapshot (`MainWindowView()` at line 24, `MainWindowView(snapshot:)` at line 71). `App/AppDelegate.swift` fills it from `LocalStore.libraryRows(_:)` for the three kinds in `refreshLibrary`. A failed store open (line 152) and a failed list (line 170) are swallowed, so the window keeps the empty snapshot. A test host and a snapshot run never open the store.
- `Packages/HaloData`: `LocalStore` actor; schema v1 (`dictation`, `meeting`, `note`, `recording`, FTS5 `dictation_fts`, `meeting_fts`, `note_fts` with `secure-delete`) and v2 (change journal: `change_set`, `change_field`, note versions, `note.trashed_at`, and the `note_journal_ad` trigger that nulls the values of every `note` field of a purged note and tombstones each change set holding one). There are public `search(_:query:)` (a raw FTS5 `MATCH` that throws `invalidQuery`), `libraryRows` (dictations are titled with the literal `'Dictation'`; transcript text is never selected), `dictationRawText(id:)`, `noteBody(id:)`, `trashNote`, `restoreNote`, `deleteNoteNow`, `undoChangeSet` and `undoTurn`. `ChangeJournal.storedFields` accepts only the `title` and `body` fields, and `ChangeJournal.undo` requires every field of a set to name one note, so undoing a `trashed-note` or `restored-note` set throws `invalidJournal` today. Every public call runs inside `exclusive`, a FIFO lock whose waiters ignore Task cancellation, and `exclusive` is not reentrant. Retention purges notes 30 days after `trashed_at`.
- Dictations: on `develop` the only caller of `LocalStore.insertDictation` outside tests is the Debug `-HaloSeedStore` seeder (`App/AppDelegate.swift` line 189). The writer of real dictations is `add-dictation-history` (synthesis row 10, same wave, not merged). The Privacy Policy says dictation text is not written into the library; that sentence is `add-dictation-history`'s to change.
- `Packages/HaloPlatform/Sources/HaloPlatform/Hotkeys/DictationShortcuts.swift`: global, user-recordable hotkeys through `KeyboardShortcuts` with defaults Pause ⌃⇧Space, Paste Last Transcript ⌃⌘V and Copy Last Transcript ⌃⌘C; Toggle has no default; Fn is the hold key. `DictationShortcuts.refusal` refuses only chords used by another dictation action.
- `App/MainMenu.swift`: App, Edit, View (Show Sidebar ⌃⌘S, Enter Full Screen ⌃⌘F), Window and Help menus, every item nil-targeted. No shortcut collision check exists in the repository yet.
- `App/WindowSnapshot.swift`: the Debug-only whole-window snapshot list (`main-window` is the empty window).

Sources: synthesis section 10 rows 10, 15 and 15a, 2.9, 5.1 items 15, 19 and 21, 5.2 to 5.6, D15 (everything user-editable is journaled), D26 (Halo Markdown bodies), R38 (hotkey collision check); [14-second-brain.md] sections 2.3 (sidebar order, no Timeline section), 3.2 and 3.4 (Halo Markdown, `#tags`, front matter), 3.3 (quick switcher, palette, search operators "Obsidian's operators plus `type:`, `person:`, `after:`, `before:`, `has:audio`", nested tags), 4.1 (Trash and Undo) and 12.1 (row 15 brain scope); [15-always-on-timeline.md] "Reading a day" (the Lens is shared across Calendar, Timeline, Graph and Ask; kinds and sources stay per surface); [01-wispr-flow.md] 3.14 (history rows with Copy, keyboard history navigation, VoiceOver); DESIGN.md Layout, Elevation, Shapes, Typography, Sidebar and view modes, Meeting list (the day ledger), Empty, loading and error states and Motion; `fix-main-window-chrome` D2 and D3; the wave-1 lead notes (ownership, visible-when-shipped, migration numbering).

## Goals / Non-Goals

**Goals:** the final sidebar order and registry; navigation, view modes and the Lens; search with operators; the palette and switcher; folders and nested tags with journaled Undo; the Trash view; loading and unavailable states; keyboard and VoiceOver access; the collision check, including Halo's global hotkeys; whole-window snapshots of every new screen; no placeholder screen and no dead control in what the user can reach.

**Non-goals:** the editor and anything that creates a note, the Board view, Calendar Year and Day grains, embeddings, People, Graph and Ask (see proposal, Out of scope).

## Decisions

### D1. Extend the merged window and do not replace it

`LibrarySection`, `LibraryViewState`, `MainWindowView`, `EmptyStateView` and `MainWindowController` stay and grow. `LibrarySnapshot` keeps its three arrays. `LibraryItem` gains `kind`, `folderID`, `tagIDs` and `preview` (D3), and the new fields have defaults so existing call sites and tests compile. `LibraryViewStateTests` keeps passing with updated expectations where the section list changed. New HaloUI files go in `Packages/HaloUI/Sources/HaloUI/Library/`. App-side wiring goes in `App/Library/`. HaloUI's rule holds: views take value state and action closures (`LibraryWindowState`, `LibraryActions`). The live `@Observable` model (`LibraryWindowModel`, `@MainActor`) lives in the App and is the only object that calls `LocalStore`. It takes the store and one injected search function (default: the store's `searchLibrary`), so hosted tests can drive out-of-order completions (task 11.3).

### D2. Section registry: visible only when shipped, ⌘ digits by position

`LibrarySection` cases in fixed order: `home, ask, notes, meetings, dictations, people, graph, actionItems, inbox` (primary), then `folders, tags, trash` (the Library group), then `sources`. `LibrarySectionRegistry` is a value type holding the set of shipped sections. `LibrarySectionRegistry.shipping` is the compile-time set for this build. Tests and snapshot fixtures pass their own registry, so there is no launch argument and no debug path in a user flow.

`shipping` in this change: `home`, `dictations`. Reasons:

- Home is the landing section. Dictations are written to the library by `add-dictation-history` (synthesis row 10, same wave), which also owns the Dictations content view and the dictation item view. On `develop` nothing outside the Debug seeder writes a dictation, so this change carries a **merge-order dependency**: it merges into `develop` only after `add-dictation-history`, and task 16.9 checks for a non-Debug `insertDictation` caller before merge. Without that writer Home and Dictations could never fill, which is the same "section nobody can fill" case that hides Notes. If the lead ever has to merge this change first, `dictations` leaves `shipping` in the merge commit and `add-dictation-history` adds it back (one line, the same mechanism 15a uses for Notes); that path also hides Home, because Home with no visible kind is a placeholder (`visibleSections` drops Home when `visibleKinds` is empty).
- `notes`, `folders`, `tags` and `trash` are complete in this change but stay out of `shipping`, because nothing in the app can create a note until `add-notes-editor` (15a), which depends on this change, ships the editor. An empty Notes section with no way to write a note, and a Trash nobody can fill, would be the placeholder screens the owner ruled out. 15a adds those four to `shipping` (one line) and its tasks run this change's snapshot entries again. Folders, tags and Trash are note-only in this change, so they follow Notes.
- `meetings` waits for `add-meeting-capture` (16). It is visible on `develop` today, but nothing creates a meeting. `ask` waits for `add-agent` (19), `people` and `inbox` for `add-knowledge-graph` (18a), `graph` for `add-graph-view` (19a), `actionItems` for `add-meeting-notes` (17), and `sources` for `add-notes-vault` (15b).

⌘1 to ⌘9 go to the visible primary sections by position, as the lead notes direct: today ⌘1 is Home and ⌘2 is Dictations. When all nine ship, the map is exactly synthesis 5.5 (Home ⌘1 through Inbox ⌘9). The shortcut lives in the View menu and in each row's help tag, never inside the row (DESIGN.md Sidebar). Library rows and Sources have no digit. The tradeoff is K3.

Kinds follow sections: `visibleKinds` is `note` when `notes` is shipped, `meeting` when `meetings` is shipped, and `dictation` when `dictations` is shipped. Home, search, the palette and the switcher only show visible kinds, so a hidden section never leaks rows (a Debug-seeded note stays invisible in a build without the Notes flag).

**Controls follow the registry too.** A control that can never act in this build is omitted, not disabled: the List "Organize" menu and the note entries of the row context menu exist only when `notes` is shipped; the Lens tag control exists only when `tags` is shipped and at least one tag exists; Home's kinds menu exists only when `visibleKinds.count >= 2`; Search Everything is offered only when the wider scope has more visible kinds than the current one; operators whose kinds are all hidden report a problem (D8). Disabling stays for transient states only (a mode the current section lacks, Back at the root, Move to Trash while a text field is editing).

Sidebar layout: the primary sections with no group header, then a `Section("Library")` with Folders (a disclosure tree), Tags (a disclosure tree built from paths) and Trash, then `Section("Sources")` (hidden today). The footer row is DESIGN.md's: the installed dictation model's display name in Martian Mono and a plain "On this Mac" line. Clicking it opens Settings › Models (`SettingsWindowController.show(tab: "Models")`). With no model installed it reads "Download a speech model" and opens the same pane. Templates and Recipes (15a) are not in this footer yet.

### D3. One detail column holding a navigation stack, plus owner seams

The window stays a two-column `NavigationSplitView` (sidebar and detail). The detail is a `NavigationStack`. Its root is the section's collection in the active view mode at full width. Opening an item (⏎ or a double click in Timeline, List or Calendar) pushes `LibraryRoute.item(kind, id)`. Back is the toolbar's system back button and the View › Back menu item (⌘[, D14), which pops the path held in `LibraryWindowState` and is disabled at the root. The collection keeps its selection and scroll position across a push and pop.

Why not the three columns DESIGN.md draws: (1) Calendar's week and month grids need the full width, and a 280 to 420 pt content column cannot hold seven readable day columns. (2) In this change the only item view is read-only, so a permanent third column would mostly say "Nothing selected", which is a placeholder pane. (3) Pushing keeps one scroll view per visible column, so the `fix-main-window-chrome` D3 rule stays simple. DESIGN.md Layout and synthesis 5.2 and 5.4 are amended to match (D17). Later changes fit this structure: 16a's Day page is a pushed route at full width; 17's item view is a pushed route whose own body holds the Notes, Summary and Transcript tabs and the Split mode, and the inspector (Ask, Info) arrives with those item views as a trailing `.inspector` on the pushed view; 15a may add a note-beside-list split (a "should").

**Owner seams.** `LibraryItemRef` is `enum { case item(ItemKind, String), section(LibrarySection) }`. `MainWindowView` takes `ownerView: @MainActor (LibraryItemRef) -> AnyView?`, passed by the App, so HaloUI never imports another owner's types.

- `.item(kind, id)`: a non-nil view replaces the built-in item view. `add-dictation-history` returns its dictation view, 15a its note view, 17 its meeting view.
- `.section(section)`: a non-nil view replaces the built-in collection at the stack root. `add-dictation-history` returns its Dictations content view for `.section(.dictations)`. While a section root is owned: the view-mode picker and the Lens bar are not drawn (the owner's view receives the window's `Lens` through the environment and may honor it); the toolbar search field stays, and while a query is active the shared search results replace the root as in every section; Back, ⌘1 to ⌘9 and the palette work unchanged.

When `ownerView` returns nil for an item, HaloUI's `LibraryItemView` renders a read-only dictation: the preview line as the title (Archivo 28, ink); a Martian Mono 11 ink-2 metadata line with the kind and the localized date and time (D5 formats); then the text set in `HaloTokens` `readingHuman` (SF Pro 14/20, DESIGN.md Typography for words a person said) inside the 680 pt reading measure, leading-aligned and selectable; and a Copy toolbar button. The text is the cleaned text, or the raw text when there is none. Notes and meetings have no built-in item view: they are hidden until 15a and 16, and 15a and 17 each ship their own through `.item`. In a fixture registry with notes, ⏎ on a note pushes only when the App returns a view for it.

**Dictation previews.** Every dictation is titled "Dictation" in `libraryRows`, so rows would be indistinguishable. `LocalStore.dictationPreviews(ids:) -> [String: String]` returns, for each id, the first line of the cleaned text (else the raw text), trimmed and cut to 120 characters in SQL (`substr`). The model reads previews on demand for the rows it shows and stores them in `LibraryItem.preview`; `libraryRows` keeps its add-local-store rule of never selecting transcript text. The preview is the row title for dictations in Timeline, List, Calendar cells and the item view. `LocalStore.dictationTexts(ids:) -> [String: String]` (cleaned else raw) serves the item view and Copy. No `itemText(kind:id:)` is added; notes keep the existing `noteBody(id:)`.

**Copy.** Edit › Copy (⌘C) and a context-menu Copy on one or more selected dictation rows in Timeline, List or search results copy their text, cleaned else raw, joined by one blank line, in row order. This is a copy the user asked for, so it is a normal `NSPasteboard.general` string with no concealed or transient marking, which is what the Privacy Policy says about pressing Copy ("the text is copied normally"). The copied rows confirm by motion: their time glyphs cross-fade to a checkmark for `quick` (140 ms) and back, with no toast. `add-dictation-history` reuses this action and does not add another.

### D4. View modes and their memory

`LibraryViewMode`: `timeline, list, calendar, board, graph` with fixed View menu chords ⌥⌘1 to ⌥⌘5 (synthesis 5.3). Applicability, from synthesis 5.3 restricted to what ships:

| Section | Modes in this change |
|---|---|
| Home | Timeline, List, Calendar |
| Notes | Timeline, List |
| Meetings (hidden) | Timeline, List, Calendar |
| Dictations | Timeline, List |
| A folder, a tag | List (synthesis 5.3: List applies to all collections) |
| Trash | List |

Board (Action items) is built by `add-meeting-notes` (row 17), and Graph by `add-graph-view`. The View menu only contains the modes this build can show (Timeline, List, Calendar). ⌥⌘4 and ⌥⌘5 are reserved in the collision table (D14). The toolbar picker (leading group, segmented, SF Symbols with text labels for VoiceOver) shows the section's modes and hides itself when there is only one. A View menu item for a mode the current section lacks is disabled; that is a transient state, because another section offers it. The last mode per section is stored in `UserDefaults` under `library.mode.<section>`. Tests use `UserDefaults(suiteName:)`. The default is Timeline where it applies, otherwise List.

### D5. Timeline and the Lens

The Timeline is the DESIGN.md day ledger without the parts that belong to later changes. Items are grouped by local calendar day, newest day first. A day header is SF Pro 13 semibold ("Today", "Yesterday", otherwise the weekday) with the date in Martian Mono. In each row: the start time in Martian Mono 11 ink-3 in a 64 pt gutter; the title (a dictation's preview, D3) in SF Pro 13 semibold ink, one line, truncated at the tail; the second line in caption ink-2 with the kind and, for notes, the folder. Rows are separated by rule lines, not cards. Selection is the system's neutral selection. There is no "now" line, since nothing records into the library yet (16 and 16a add it), so the Timeline has no gold. It is a `List` with sections (native selection, ↑↓, ⏎, type-select) with `scrollContentBackground(.hidden)` and `ground` under the safe areas.

Formats: times use `Date.FormatStyle` hour and minute in the user's locale and hour cycle (a 12-hour user reads "3:42 PM"), dates a fixed-width localized numeric date; both in Martian Mono with tabular digits. Tests pin `en_US_POSIX` and a fixed time zone.

`Lens` (HaloUI value): `range: DateInterval?` (nil is All time), `tagPaths: Set<String>` and `query: String`. There is one Lens per window, following report 15 ("Calendar, Timeline, Graph and Ask share the Lens range, mode, people, tags and query"). People and the During or As of mode join with 18a and 19a. **The Lens applies the same way everywhere:** its range and tags filter Timeline, List, Calendar and search results in every section. Kinds are per surface: `kinds: [LibrarySection: Set<ItemKind>]`. Home offers each visible kind plus "All kinds" (the default) when two or more kinds are visible (D2), and other sections have one kind.

The Lens bar sits above Timeline and List as a pinned header row inside the column's single scroll view (`safeAreaInset(edge: .top)`, opaque `ground`, no glass); Calendar's header carries the same range as its visible period (D7). The bar holds a range menu (All time, Today, This week, This month, Custom…), tag tokens (sm radius 4, D2 visibility), Home's kinds menu (D2 visibility), and Clear (shown only when the Lens is not All time with no tags). Custom… opens a popover with two date fields (From, To) whose values are shown in Martian Mono, an inline error line when To is before From ("The end date is before the start date."), and Cancel and Apply buttons (Apply is the default button). The query is the toolbar search field (D9), so it is not typed twice. With a non-empty query, Timeline shows the search hits in day buckets, each row with its FTS excerpt as the second line.

**Filtered empty.** When the library has items but the Lens hides all of them, the collection shows the filtered-empty state, distinct from the library-empty state: Archivo 24 "Nothing in this range", one sentence naming the range ("Nothing on Friday, 4 December." or "Nothing from 1 to 7 December."), and one action, Show All Time, which clears the range. The library-empty copy is used only when the section has no items at all.

Filtering is pure (`LibraryViewState.timeline(lens:kinds:calendar:)`) and tested, including a daylight-saving transition in `America/New_York` (2026-11-01) and a fixed `en_US_POSIX` calendar for headers.

### D6. List

A SwiftUI `Table` with the columns Title, Kind, Created (Martian Mono), Folder and Tags, sortable by Title and Created, with multi-select. Folder and Tags columns exist only when `notes` is shipped. The row context menu offers Open and Copy (dictations, D3), and, only when `notes` is shipped, Move to Folder…, Tags… and Move to Trash (⌘⌫); the toolbar "Organize" menu with the same note actions exists only when `notes` is shipped. With notes shipped, the note actions are disabled for a selection that holds no note, which is a transient state. `Table` owns its scroll view. It sets `scrollContentBackground(.hidden)`, paints `ground` with `ignoresSafeAreaEdges: .all`, and uses `.scrollEdgeEffectStyle(.hard, for: .top)` under the pinned header (DESIGN.md Scroll edges). Selection into Ask and Export are out of scope (19, 15b).

**Organization sheets** (DESIGN.md Inputs; built here, visible with Notes): each is a sheet on the main window with a title in SF Pro 13 semibold, one field or list, an inline error line in caption below the field (never an alert), Cancel, and a default button that is disabled while the input is invalid.

- Move to Folder…: a searchable folder tree with "Top level" first; default button Move.
- Tags…: a token field of the selection's tags with autocomplete from existing paths; removing a token untags, typing a new path tags; default button Done. Errors: "Tags use letters, digits, _ and -, with / between levels." and "A tag needs at least one letter."
- New Folder… and Rename Folder: one name field. Errors: "A folder named 'x' already exists here." and "Folder names can't contain /." Default buttons Create and Rename.
- Rename Tag: one path field. Error "A tag named 'x' already exists." Default button Rename.
- Delete Folder: an `NSAlert` "Delete the folder 'Clients'? Its notes move to 'Work'." with Delete and Cancel (undoable, so not destructive-styled). Delete Tag: "Remove the tag 'review' from 12 notes?" with Remove and Cancel.

### D7. Calendar: Week and Month

Calendar shows the Lens range as a week or a month. A segmented Week and Month control sits in the column header, with Today, a previous chevron and a next chevron as plain buttons. Their keyboard equivalents ⌘← and ⌘→ are reserved for 16a, so the buttons have none in this change; the period commands are reachable from the keyboard through the palette ("Previous Period", "Next Period", "Today") and by Tab to the header buttons. The first weekday comes from `Calendar.current`. The month grid always has 6 rows of 7 days, and days outside the month are drawn in ink-3. A day cell lists up to three items (time in Martian Mono 11, title or preview in SF Pro 12 ink, one line) and then "+N more". Choosing "+N more" or a day number switches to Timeline with the Lens range set to that day. The week view has seven columns that each list all of that day's items, inside one vertical scroll view for the whole grid.

Keyboard: a day cell is focusable; the arrow keys move the focused day (crossing into the previous or next period moves the Lens range); Return opens the focused day in Timeline; the focus ring is the system focus ring in graphite (the accent). The grids are pure values (`CalendarGrid.week(containing:calendar:)`, `.month(containing:calendar:)`, `CalendarGrid.move(_:from:)`) and are tested for the first-weekday variants and a daylight-saving week. Navigating sets the Lens range to the visible week or month. Switching to Calendar shows the period that holds the Lens range start, or today when the range is All time. Applies to Home (and Meetings when it ships). Year and Day grains, the coverage line, density shading and the Day page are 16a.

### D8. The search language and its FTS5 translation (`HaloData`)

`SearchQuery.parse(_:visibleKinds:)` never throws. It returns an expression tree, filters and `problems` (short sentences the field shows under itself). The grammar:

```
query   := orExpr
orExpr  := andExpr ("OR" andExpr)*            (OR is upper case, as in Obsidian and FTS5)
andExpr := unary+
unary   := "-" primary | primary
primary := "(" orExpr ")" | field ":" value | "\"" phrase "\"" | term
field   := file | content | tag | path | type | after | before | has
```

- Text: a bare term matches any text column of the kind. `"a b"` is a phrase. `file:x` matches the title only (notes and meetings; dictations have no title, so a query with `file:` excludes dictations). `content:x` matches the body only (note body, dictation raw and cleaned text; meetings have no content, so they are excluded).
- Filters at the top level of the conjunction only: `tag:x` (the note has tag `x` or a descendant `x/…`, compared without regard to case), `path:x` (the note's folder path starts with the segments `x`, for example `path:Work/Clients`), `type:` (`note`, `meeting`, `dictation`, singular or plural), `after:YYYY-MM-DD` (created on or after the start of that local day), `before:YYYY-MM-DD` (created before the start of that local day; these are Gmail's semantics), and `has:audio` (a `recording` row exists for a dictation or meeting). `-tag:x`, `-path:x` and `-type:x` exclude. `tag:` and `path:` restrict results to notes. A filter inside parentheses or after OR is kept as plain text, and `problems` says "Filters work outside parentheses and OR." An unknown value (`type:email`, `after:yesterday`) adds a problem and does not match anything; the `type:` problem names the accepted values among the visible kinds ("type: takes dictation.").
- **Visible kinds.** An operator that can match no visible kind never fails silently. `tag:` and `path:` with notes hidden are dropped with the problem "tag: and path: arrive with Notes." `file:` when every visible kind lacks a title is searched as a plain term with the problem "Dictations have no title. Try content:." `type:` naming a hidden kind is an unknown value. `has:audio` and `content:` match dictations, which are visible.
- Descendant tag matching compares `path_key = ?1 OR substr(path_key, 1, length(?1) + 1) = ?1 || '/'`, never `LIKE`, so `_` in a tag is not a wildcard.
- Negated text at the top level becomes `rowid NOT IN (SELECT rowid FROM <fts> WHERE <fts> MATCH ?)`. A minus inside OR or parentheses is dropped with a problem, because FTS5 has only binary `NOT`.
- Emission: every term and phrase is emitted as an FTS5 string (`"…"`, with `"` doubled), so no user text reaches FTS5 syntax. Column filters use `{title}:` or `{body}:` (and `{raw_text cleaned_text}:` for dictations). The last bare term gets a prefix `*` so results update as you type. An unbalanced quote or parenthesis closes at the end of the query.
- **Two statement shapes.** A query with positive text uses `MATCH` with `snippet()` and `bm25()`. A query with no positive text (filters only, or a lone negation such as `-draft`) uses a second statement over the kind's base table with no `MATCH`, no `snippet()` and no `bm25()` (FTS5 auxiliary functions need a `MATCH`), returns a nil excerpt and orders newest first. `SearchResultsView` draws a hit with no excerpt as title and time only.
- The other problem sentences (task 7.1): "Minus works outside parentheses and OR." for a dropped minus, "after: takes a date like 2026-12-01." (and the same for `before:`) for an unreadable date, and "has: takes audio." for another `has:` value. Each problem is listed once.
- `person:` is not recognized in this change. It adds the problem "person: arrives with People." Every other `word:` that is not a field is a plain term, so `12:30` still searches.

A fuzz test feeds 10,000 seeded random strings over the operator alphabet and asserts that `searchLibrary` never throws and never returns the problem "Search couldn't read that query." (K4). The old `search(_:query:)` stays for its current callers and tests.

### D9. Search results, scope and budget

`LocalStore.searchLibrary(_ query: SearchQuery, kinds: Set<SearchScope>, range: DateInterval? = nil, calendar: Calendar, limit: Int = 200) async throws -> SearchResults`. `calendar` (with its time zone) turns `after:` and `before:` into local day starts; `range` is the Lens range. It runs one statement per kind and returns hits grouped by kind. Each hit has id, kind, title (a dictation's preview, D3), `createdAt` and an optional excerpt from `snippet(<fts>, -1, '\u{E000}', '\u{E001}', '…', 12)`. The UI turns the private-use markers into semibold ink runs. That is a neutral highlight: gold-wash is only for cited spans. Hits are ordered by `bm25` and then newest first (D8 for queries without text). A per-kind total is shown when it is more than the limit ("Showing 200 of 1,204"). Trashed notes are excluded, as `search` already does.

**Cancellation and the store lock.** `searchLibrary` checks `Task.isCancelled` right after it acquires `exclusive` and again before each per-kind statement, and returns `SearchResults.cancelled` without running SQL when the task was cancelled while it waited. So a burst of keystrokes queues waiters but runs only the newest query's statements. A search that arrives while a write or retention holds the lock waits for it; that is accepted, and the generation check in `LibraryWindowModel` keeps a slow older result from replacing a newer one. The budget below is measured with no other work.

**Errors.** Only an FTS5 query-syntax error (which D8's quoting makes unreachable, and the fuzz checks) maps to empty results with the problem "Search couldn't read that query." Storage errors (`notOpen`, key or I/O failures) are thrown, and the model shows the unavailable state (D20). Neither path logs anything but the error case name.

The UI is the toolbar `.searchable` field (trailing group). ⌘⇧F focuses it through `.searchFocused` and fills nothing in. The scope is the current section: Home is every visible kind, and a folder or tag adds `path:` or `tag:`. While a query is active, the collection shows "Results" grouped by kind (List and Calendar switch to the grouped results; Timeline buckets them by day, D5). With an empty field focused, one hint row lists operators that can match a visible kind (in the shipping build: `"exact phrase"`, `-word`, `after:2026-12-01`, `has:audio`).

The no-result state follows DESIGN.md: "No matches for 'pricing tiers' in dictations." When the Lens range is set, the sentence names it ("No matches for 'pricing' in dictations this week.") and the one action is Search All Time, which clears the range. Otherwise, when the scope is narrower and the wider scope has more visible kinds (D2), the one action is Search Everything. Otherwise there is no action. Results stream in. Each keystroke cancels the previous task, and stale results are never drawn over newer ones.

Budget: first results under 100 ms (DESIGN.md) at p95 on 10,000 seeded items (4,000 notes, 4,000 dictations, 2,000 meetings, 50 tags, 20 folders) on the M4 Max. The test is opt-in (`HALO_PERF_TESTS=1`, D19) because GitHub-hosted runners vary.

### D10. Command palette (⌘K) and quick switcher (⌘O)

One HaloUI component, `CommandOverlay`, in two modes. It is an overlay in the main window's detail, top-centered at `paletteTopInset` (64 pt) with width `paletteWidth` (560 pt). The shape is xl radius 12 with the DESIGN.md popover shadow (0 8 24 at 14 percent) and an opaque `surface` fill, because its list scrolls and glass never goes on scrolling content. It has a search field (SF Pro 15) and a result list (32 pt compact rows, ink titles, ink-2 secondary text, shortcut hints in Martian Mono 11 ink-2 on the trailing edge). Motion: in, a 2 pt rise plus a fade over `quick` (140 ms); out, a fade. Under Reduce Motion both are a 120 ms fade. Keys: ↑↓ move, ⏎ runs, Esc closes. A click outside or a section change closes it. Focus returns to where it was.

- **Palette (⌘K).** Commands from a static `PaletteCommand` table whose availability comes from the registry and the window state. The commands: Go to <each visible section>, View as Timeline, List or Calendar (when they apply), Search Library (focuses ⌘⇧F with the typed text), Show Trash and New Folder… (both visible with Notes), Previous Period, Next Period and Today (in Calendar), Open Settings, Halo Diagnostics, and Copy Last Transcript (listed only while a last transcript exists; window state carries that flag from the dictation controller). Its hint shows the user's recorded chord for that action from `ShortcutLookup`, or none when nothing is recorded. Running it copies and confirms by motion (the row's glyph cross-fades to a checkmark for `quick` 140 ms, then the palette closes). Paste Last Transcript is not in the palette: it pastes into the frontmost app's focused field, and while the palette is in use that is Halo's own closing field, so it has no target. Titles of items in visible kinds come after the commands; dictations are excluded because they have no title (search finds them). A last row, "Search for '<text>'", runs the full search. ⌘K with a selection in an editor is 15a.
- **Switcher (⌘O).** Notes, folders and tags by title. ⏎ opens the item, folder or tag. The File menu item and the chord exist only when `notes` is shipped, so in this build there is no ⌘O. Create by title comes with 15a.

`TitleMatcher` (pure): case- and diacritic-insensitive subsequence match. Score: +3 for a match at a word start, +2 for each consecutive matched character, +5 when the whole query is a prefix of the title. Ties go to the shorter title, then the newer one, then the id. Tests pin the ranking and the performance budget: under 16 ms per keystroke on 10,000 titles (opt-in timing, D19).

Key handling (K10): the view forwards keys to `CommandOverlayState.handle(_:)`. The first implementation uses `onKeyPress` on the field. A hosted test (task 11.2) posts real key events to the focused field; if ↑, ↓ or ⏎ do not reach the reducer, the field becomes a small `NSViewRepresentable` `NSTextField` whose delegate answers `control(_:textView:doCommandBy:)` for `moveUp:`, `moveDown:`, `insertNewline:` and `cancelOperation:`, and the choice is recorded under "Review notes".

### D11. Folders and tags schema: migration `v3-library-views`

New file `Packages/HaloData/Sources/HaloData/Migrations/v3-library-views.sql`, registered after `v2` with identifier `v3-library-views`. Its SHA-256 is pinned in `LocalStore` and `MigrationTests` like v1 and v2. `v1.sql` and `v2.sql` are not edited. The lead may renumber the identifier's position at merge (wave-1 notes). The file is self-contained.

```sql
CREATE TABLE folder (
  id TEXT PRIMARY KEY NOT NULL,
  parent_id TEXT REFERENCES folder(id),
  name TEXT NOT NULL,
  name_key TEXT NOT NULL,
  created_at TEXT NOT NULL
);
CREATE UNIQUE INDEX folder_sibling_name ON folder (ifnull(parent_id, ''), name_key);

CREATE TABLE tag (
  id TEXT PRIMARY KEY NOT NULL,
  path TEXT NOT NULL,
  path_key TEXT NOT NULL UNIQUE,
  created_at TEXT NOT NULL
);

CREATE TABLE note_tag (
  note_id TEXT NOT NULL REFERENCES note(id) ON DELETE CASCADE,
  tag_id TEXT NOT NULL REFERENCES tag(id) ON DELETE CASCADE,
  PRIMARY KEY (note_id, tag_id)
) WITHOUT ROWID;
CREATE INDEX note_tag_tag ON note_tag (tag_id);

ALTER TABLE note ADD COLUMN folder_id TEXT REFERENCES folder(id) ON DELETE SET NULL;
CREATE INDEX note_folder ON note (folder_id);
```

- `name_key` and `path_key` are `String.folding(options: [.caseInsensitive], locale: nil)` computed in Swift, because SQLite `NOCASE` folds ASCII only.
- Folder names: trimmed, not empty, at most 120 characters, no `/` (it separates path segments in `path:`), and unique among siblings. A move that would create a cycle throws `StoreError.invalidFolder`. A tag path follows Obsidian's tag rules: letters, digits, `_`, `-` and `/` separating levels, no empty level, and at least one non-digit character. A leading `#` is stripped, and anything else throws `StoreError.invalidTag`. Parent tags are implied by paths (`project` exists in the tree when `project/halo` does), as in Obsidian.
- A note purge deletes its `note_tag` rows through the cascade. The note row and its `folder_id` go together, so no derived-data handler is needed. The tag and folder tables hold owner-typed names that are not note content.
- Folders and tags apply to notes only in this change (proposal, Out of scope).

**Contract with 15a and 15b (tags in text).** Synthesis D26 and report 14 sections 3.2 and 3.4 make a note body Halo Markdown, byte-identical to export, with `#tags` and a YAML front-matter `tags` property. To keep one source of truth: `note_tag` is the **tag index**, not the canonical store. Until 15a, owner-assigned tags live only in the index (notes are hidden, so no user data depends on this). When 15a's `HaloNotes` exists, an owner-assigned tag is the note's front-matter `tags` property; 15a migrates existing index rows into front matter once, and from then on rebuilds `note_tag` from body `#tags` and front-matter `tags` on every note write. `tagNotes`, `untagNotes`, `renameTag` and `deleteTag` then become journaled body edits (front matter, and body `#tags` for rename and delete) with the existing three-way-merge Undo, one change set per call. 15b exports front-matter `tags` unchanged. The write API and the journal's `tags` note field are therefore **provisional**: `Packages/HaloData/CLAUDE.md` says so, and 15a owns their final shape. Folders have no Markdown representation (Obsidian maps them to directories), so `folder` and `note.folder_id` are canonical and 15b maps them to directories.

### D12. Journaled filing and tagging with Undo

Synthesis D15 puts every user-editable object through the change journal, and report 14 section 4.1 and the audit note on bulk changes ("tagging 48 notes ... as one Undo") make a bulk change one change set. `ChangeJournal` gains:

- Note fields `folder` (before and after folder id, or null), `tags` (a sorted JSON array of tag ids) and `trashed_at` (already written by `trash` and `restore`). They are stored in `change_field.before_value` and `after_value`. These are ids and instants, not text.
- Object kinds `folder` (fields `name` and `parent`) and `tag` (field `path`). Their before and after values are owner text and ids.
- Message keys: `filed-notes`, `tagged-notes`, `untagged-notes`, `created-folder`, `renamed-folder`, `moved-folder`, `deleted-folder`, `created-tag`, `renamed-tag` and `deleted-tag`. Messages render from live names ("Moved 3 notes to Clients"), and when the referenced object is gone they fall back to a sentence with no name ("Moved 3 notes").

**Multi-object change sets.** `ChangeJournal.undo`, `recordUndo`, `insertSet`, `messageRefs` and the message renderer are generalized from one note to many objects. `message_refs` carries `{"objects": [{"kind", "id"}...], "count": n}`; the existing single-note shape still decodes. `undo` groups stored fields by `(object_kind, object_id)` and applies compare-and-swap per field: a field is reverted only if its current value equals the change's after value, otherwise it lands in `keptFields`. `title` and `body` keep their note-version path; all other fields are plain column writes. `recordUndo` writes one inverse change set over the same objects, so Redo is `undoChangeSet(id: result.recordedChangeSetID)`.

**Purge and bulk sets.** Membership and filing are stored as `note` fields, so the v2 `note_journal_ad` trigger (frozen) nulls those values and tombstones the whole set when any member note is purged (Delete Now, Empty Trash, 30-day retention). Decision: purging one member tombstones the whole bulk set, and Undo reports "This change can't be undone because a note in it was erased." This keeps v2 unchanged and keeps no purged note's id in a live set; the cost is small (purges are rare next to Undo, and tags are provisional, D11). The same holds for `deleted-folder` and `deleted-tag` sets, which hold the moved or untagged notes' fields: they are tombstoned when one of those notes is purged.

- Undoing `deleted-folder` re-inserts the folder row with the same id, name and parent. If the parent is gone, the folder goes to the top level, and if a sibling has the same name, the field is kept and the folder is not re-created. Notes (trashed or not) whose folder is still the deleted folder's parent move back. Undoing `deleted-tag` re-inserts the tag unless its `path_key` is taken, and restores the set's `note_tag` rows.
- Undoing `trashed-note` clears `trashed_at` when it still equals the set's after value; undoing `restored-note` sets it back. Both are compare-and-swap like every other field.
- Deleting a folder moves all its notes, trashed ones included, and its child folders to its parent (or the top level) in one change set. It never trashes notes. When a child folder's name is already taken among the parent's children, the delete throws `StoreError.invalidFolder` and writes nothing (task 3.1), so the owner renames one of them first; the Delete Folder alert reports it as "A folder named 'x' already exists in 'Work'." Because trashed notes move too, a note's `folder_id` always names a live folder or NULL, so Restore only clears `trashed_at` (D13). Renaming a tag rewrites the paths of its descendants in the same change set. Renaming onto an existing path throws `StoreError.tagExists`, and the UI shows "A tag named 'x' already exists." under the field.
- **Retention of names.** When a `deleted-folder` or `deleted-tag` set is 30 days old, `runRetention(at:)` sets `before_value` and `after_value` to NULL in every `change_field` whose `object_kind` and `object_id` name that folder or tag (the `created-*`, `renamed-*` and `deleted-*` sets alike, and for a tag its descendants' rows rewritten by the delete) and marks every such set `expired`. This matches Trash's 30 days, so a deleted folder's name is gone from the journal everywhere. `PurgeScanTests` covers a create, rename and delete sequence.
- **Applied in section 5.** Single-note sets (`created-note`, `edited-note`, `trashed-note`, `restored-note`, `marked-own`) keep the older `[{"kind","id"}]` refs; organization sets write `{"count", "objects"}`, where `objects` holds only the folder or tag the message names (ids, never names) and `count` the notes the call applied to. A recorded `undone` set copies the original's refs and renders "Undid a change". Undo order: re-created folders, folder renames and moves, tag re-creation and renames, notes, then the undo of a folder or tag creation, which deletes it only when no note (trashed or not) and no child folder is still in it, and otherwise keeps `name` or `path`. A note field whose earlier folder or tag no longer exists is kept. Name expiry runs only for a folder or tag that is still gone and whose latest deletion is 30 days old, and marks only `available` sets `expired` (a tombstone stays a tombstone). `UndoResult.unavailableReason` carries "This change can't be undone because a note in it was erased." for a tombstone and "This change is too old to undo." for an expired set. Messages: "Moved 3 notes to Clients", "Tagged 3 notes with #review", "Removed #review from 3 notes", "Created the folder Clients", "Renamed a folder to Clients", "Moved the folder Clients", "Deleted the folder Clients", "Renamed a tag to #work", "Deleted the tag #review", each falling back to a sentence with no name ("Moved 3 notes", "Deleted a folder").

**Undo in the App.** `LocalStore` is an actor, so each Undo handler starts a `Task`. NSUndoManager files a registration as Redo only while `isUndoing` is true, which is synchronously inside the handler. So the handler (1) starts `let undoTask = Task { try await store.undoChangeSet(id:) }`, then (2) synchronously registers the Redo action, whose closure awaits `undoTask.value` and calls `undoChangeSet(id: result.recordedChangeSetID)`, and registers the next Undo the same way. Redo never waits on a registration made after an `await`. Action names are "Move to Folder", "Tag", "Remove Tag", "Move to Trash", "Restore", "New Folder", "Rename Folder", "Delete Folder", "Rename Tag" and "Delete Tag". Delete Now and Empty Trash are not undoable, and their confirmations say so. A hosted test runs Undo, Redo, Undo through `NSWindow.undoManager`.

New `LocalStore` API: `folders() -> [FolderRow]` (id, parentID, name, noteCount); `createFolder(name:parentID:at:)`, `renameFolder(id:name:at:)`, `moveFolder(id:parentID:at:)` and `deleteFolder(id:at:)`, each returning a change set id; `tags() -> [TagRow]` (id, path, noteCount); `fileNotes(ids:folderID:at:)`, `tagNotes(ids:path:at:)` (creates the tag when needed), `untagNotes(ids:tagID:at:)`, `renameTag(id:path:at:)` and `deleteTag(id:at:)` (provisional, D11); `trashRows() -> [TrashRow]`; `emptyTrash()`; `dictationPreviews(ids:)` and `dictationTexts(ids:)` (D3). `trashNote` and `restoreNote` gain `@discardableResult` change set ids. `libraryRows(.note)` also returns `folderID` and `tagIDs` through new `LibraryRow` fields with defaults. Counts exclude trashed notes.

### D13. Trash view

Rows come from `trashRows()`: title (SF Pro 13 semibold ink), "Trashed <date>" and "Erased in 12 days" (Martian Mono 11 ink-2, D5 formats), newest trash first. The erase day is `trashed_at` plus 30 days. That is the existing retention rule, read and not changed. "Erased today" appears when fewer than 24 hours remain. The actions (context menu, toolbar and multi-select) are Restore, Delete Now… and Empty Trash…. Both destructive actions use a confirmation alert with a destructive button: "Delete 'Q1 planning' now? This can't be undone." and "Erase 14 notes now? This can't be undone." `deleteNoteNow` purges one note. `emptyTrash()` takes `exclusive` once and calls the private `purgeNoteNow` path per note inside it (never the public `deleteNoteNow`, because `exclusive` is not reentrant), then makes one `wal_checkpoint(TRUNCATE)` check. Restore clears `trashed_at`; the note's `folder_id` is already a live folder or NULL (D12), so the note returns to its folder when that folder exists and to the top level otherwise. The empty state: "Trash is empty" with "Notes you delete stay here for 30 days, then Halo erases them." There is no button, because there is nothing to act on.

### D14. Shortcut table, menus and the collision check

`LibraryShortcuts` (HaloUI, pure) lists `(chord, meaning, owner, status, scope)`. Status is `bound` (this build binds it in a menu or view), `reserved` (a planned change owns it), `system` (AppKit or macOS owns it) or `global` (a Halo global hotkey default, which takes the chord before any menu item sees it, even inside Halo).

- Bound in this change: ⌘1 to ⌘9 by position (D2), ⌥⌘1 to ⌥⌘3, ⌘⇧F, ⌘K, ⌘[ (View › Back), ⌘⌫ (Move to Trash, only with Notes), ⌘O (only with Notes), ⌘C (Copy, the existing Edit item).
- Already bound: ⌃⌘S, ⌃⌘F, ⌘, ⌘Q ⌘H ⌥⌘H ⌘W ⌘M ⌘Z ⇧⌘Z ⌘X ⌘V ⌘A.
- Global (owner `add-dictation`): Pause ⌃⇧Space, Paste Last Transcript ⌃⌘V, Copy Last Transcript ⌃⌘C, and Fn (the hold key, not a menu chord). Global (owner 16, planned): ⌥⌘R Record. HaloUI does not depend on HaloPlatform, so the table carries these rows as data, and a new public `DictationShortcuts.defaultChords: [ShortcutAction: SessionHotkey]` in HaloPlatform, built from the same values as the `KeyboardShortcuts.Name` initials, is the source; `ShortcutCollisionTests` (AppTests already imports HaloPlatform without linking it) asserts the table's global rows equal it, so they cannot drift.
- Reserved, with owners: ⌃⌘G, ⌘←, ⌘→, ⌘+, ⌘− (16a); ⌥⌘4 (17); ⌥⌘5 (19a); ⌥⌘I, ⌘N, ⌘T, ⌘F, ⌥⌘S (15a); ⌘⇧N, ⌥⌘P, ⌥⌘B, ⌃1, ⌃2, ⌃3, ⌘⇧⏎ (16 and 17); ⌘J (19); ⌃⌘T (16a).

Menus: the View menu gains the visible sections (digit chords), a separator, "as Timeline", "as List" and "as Calendar" (⌥⌘1 to ⌥⌘3), "Back" (⌘[, disabled at the stack root), a separator, "Command Palette…" (⌘K), and the existing items. The Edit menu gains "Search Library" (⌘⇧F). A File menu with "Open Quickly…" (⌘O), "New Folder…" and "Move to Trash" (⌘⌫) is built only when `notes` is shipped. The menu is built from the registry, so the absence of these items in this build is not a dead control. Every item is nil-targeted. `AppDelegate` answers at the end of the responder chain and forwards to `MainWindowController`, which opens the window first when it is closed.

**⌘⌫ and text fields.** AppKit offers a ⌘ key-down to the main menu's key equivalents before the field editor's `keyDown`, so a bound ⌘⌫ would take delete-to-line-start away from the toolbar search field, the palette field and later 15a's editor. `validateMenuItem` disables Move to Trash while the key window's first responder is an `NSText` (a field editor or text view) or the overlay is open, as Finder does; the key event then reaches the text.

**User-recorded global hotkeys.** A user can record any chord for the four dictation actions. `DictationShortcuts.refusal` gains an `inApp: [SessionHotkey: String]` parameter (default empty, so add-dictation's callers and tests keep compiling); the Settings recorder passes the `bound` and `reserved` menu chords from `LibraryShortcuts`, and a matching chord is refused with "Halo uses this shortcut for <meaning>." This touches add-dictation's file with the smallest seam (one parameter), which the wave-1 ownership rule allows. `DictationShortcutsTests` gains the cases.

`AppTests/ShortcutCollisionTests` builds `MainMenu.make()` with the shipping registry and with a registry that has every section this change can show. It fails when two items share a key equivalent and modifier mask, when a `reserved` or `global` chord is bound by any item (the message names the chord and owner), or when a `bound` `menu`-scope chord in the table has no menu item (or the reverse). In-view chords (↑↓, ←→ in the Calendar grid, ⏎, Space, Esc) are listed with scope `view` and excluded from the menu walk.

### D15. Chrome, fixtures and snapshots

Every new column view follows `fix-main-window-chrome` D2 and D3: one scroll view that fills the column (`List`, `Table` or `ScrollView`), `ground` painted with `ignoresSafeAreaEdges: .all`, content inside the safe area with the 20 pt content inset, and no titlebar-separator, toolbar-background or blur code. The Lens bar and the Calendar header are `safeAreaInset` rows on that one scroll view, so no second scroll view and no band. `MainWindowChromeTests` gains parameterized cases for Timeline, List, Calendar Month and the Trash view, using the same capture comparison (skipped when `TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1`, as on CI).

`App/Library/LibraryFixtures.swift` (Debug) builds fixed states: a fixed instant `2026-12-04T15:00:00Z`, time zone `America/Los_Angeles`, locale `en_US`, a 30-item library across three kinds where every dictation has distinct, realistic cleaned text (so previews differ), two nested folders, a three-level tag tree, four trashed notes, a registry with every section this change can show (`home, notes, dictations, folders, tags, trash`), and the shipping registry with dictations only.

`WindowSnapshot` entries, one line each (38 `library-*` entries plus `main-window`). ScreenCaptureKit captures one window, so sheets, the Custom range popover and alerts are captured as their own windows (the sheet or popover content hosted in a window of its own size, and `NSAlert.window` after `layout()`); the range menu is a system `NSMenu` and is not captured.

- Shipping registry (what users get): `library-shipping-home-timeline`, `library-shipping-home-list`, `library-shipping-home-calendar-month`, `library-shipping-home-calendar-week`, `library-shipping-dictations-timeline`, `library-shipping-dictations-empty`, `library-shipping-home-empty`, `library-shipping-item-dictation`, `library-shipping-search-results`, `library-shipping-search-none`, `library-shipping-search-none-range`, `library-shipping-search-problem`, `library-shipping-search-hint`, `library-shipping-search-capped`, `library-shipping-lens-empty`, `library-shipping-lens-custom`, `library-shipping-palette`, `library-shipping-footer-no-model`, `library-shipping-loading`, `library-shipping-unavailable`.
- Fixture registry with Notes (what 15a turns on): `library-home-timeline`, `library-home-timeline-lens`, `library-home-list`, `library-home-list-multiselect`, `library-home-calendar-month`, `library-notes-timeline`, `library-folder`, `library-tag`, `library-trash`, `library-trash-empty`, `library-switcher`, `library-sheet-move-to-folder`, `library-sheet-tags`, `library-sheet-new-folder-error`, `library-sheet-rename-folder`, `library-sheet-rename-tag-error`, `library-alert-delete-folder`, `library-alert-empty-trash`.
- `main-window`: the shipping registry with an empty library, kept.

Windows show fixture data only, never the user's.

### D16. Privacy and logging

No network. `HaloLog.store` gains one line built by a pure formatter, `SearchLogLine(ms:kinds:hits:)`, that takes only integers and renders `search ms=<n> kinds=<n> hits=<n>` with `privacy: .public`; error paths log only the error's case name. Queries, snippets, titles, previews, folder names and tag paths are never logged and never written outside the encrypted store. The Lens and the palette's text live in memory. Only per-section view modes go to `UserDefaults`. Search over dictation text shows that text in the window only. Copy writes to the general pasteboard only when the user asks (D3).

### D17. Amendments

- **DESIGN.md, Sidebar and view modes:** the order becomes Home, Ask, Notes, Meetings, Dictations, People, Graph, Action items and Inbox, then Library (Folders, Tags, Trash; Smart collections and Bookmarks with 15a) and Sources. A section appears only when its feature has shipped. ⌘1 to ⌘9 go to the visible primary sections by position. View modes: Timeline, List, Calendar, Board and Graph, and each section shows only its own. Controls that cannot act in a build are omitted (D2).
- **DESIGN.md, Layout:** the main window is a sidebar and one detail column holding a navigation stack. Its root is the collection at full width, items push, and the inspector arrives with the item views that need it. The palette and switcher overlay is described with its tokens.
- **DESIGN.md, Empty, loading and error states:** rows for Trash, a folder, a tag, the filtered-empty Lens state, the library-unavailable state (D20), the search problem line and the no-result sentence with a range.
- **Synthesis 5.2:** the diagram becomes SIDEBAR plus DETAIL (a navigation stack: the collection at full width, items push, the inspector on the pushed item view); Library holds Folders, Tags and Trash; the visible-when-shipped rule is added. **Synthesis 5.4:** the header, tabs and Split mode belong to the pushed item view, and the inspector is the item view's trailing inspector. **Synthesis 5.5:** ⌘1 to ⌘9 go "to the visible sections by position (Home ⌘1 to Inbox ⌘9 when all ship)", rows are added for Move to Trash ⌘⌫ and Back ⌘[, the global defaults (⌃⇧Space, ⌃⌘V, ⌃⌘C) are listed as reserved for dictation, and a reserved line lists ⌃⌘G, ⌘← / ⌘→ and ⌘+ / ⌘− (16a). **Synthesis section 10:** under row 15, a note that Board ships with row 17's Action items; under row 15a, the D11 tag contract (owner tags become front-matter `tags`, `note_tag` is an index rebuilt from text, 15a owns the final tag write API); under row 10, that `add-dictation-history` merges before row 15 and supplies the Dictations section root through the `.section` seam.
- **tokens.json:** `layout.paletteWidth` 560 and `layout.paletteTopInset` 64, regenerated with `make design`.

### D18. Merging with the other wave-1 changes

Merge order: `add-dictation-history` first, then this change (D2). `add-dictation-history` owns the Dictations content view, the dictation item view and their view models, and plugs them in through D3's `ownerView` closure: `.section(.dictations)` for the collection root and `.item(.dictation, id)` for the item. This change still builds the Dictations Timeline and List, which serve as the fallback when `ownerView` returns nil and as the Home rows; Home, Calendar cells and search rows are always this change's and use the preview (D3). Copy on dictation rows (D3) is this change's and the owner reuses it. Both changes touch `AppDelegate` near `refreshLibrary`. This change moves library loading into `LibraryWindowModel`, so the conflict is resolved by calling the model, and the owner's views are wired in `App/Library/LibraryOwnerViews.swift` (one function returning the closure). `add-capture-hub` touches no file of this change. Migration numbering: see D11.

### D19. Performance suites (opt-in)

`Packages/HaloData/Tests/HaloDataTests/SearchPerformanceTests.swift` and `Packages/HaloUI/Tests/HaloUITests/TitleMatcherPerformanceTests.swift` run only when `HALO_PERF_TESTS=1`. Otherwise they report as skipped through `.enabled(if:)`. The data suite seeds 10,000 items in a temporary store with `MemoryKeyStore` in one transaction, runs 200 queries from a fixed list (terms, phrases, OR, negation, `tag:`, `path:`, `after:`) and asserts p95 under 100 ms. The matcher suite asserts p95 under 16 ms per keystroke over 10,000 titles. Neither suite touches the network or the real store. CI never sets the variable. The correctness tests on the same seeded shape (smaller, 1,000 items) run in every `swift test` and `make test`.

Measured 2026-12-07 on the development M4 Max (16 cores, macOS 26.1), with `swift test` (unoptimized Debug code), no MLX build or benchmark running and a busy desktop (load average about 16 from other apps): search p95 68.3 ms over the 200 queries (budget 100 ms); title matcher p95 7.96 ms per keystroke over 10,000 titles (budget 16 ms). The first run of the matcher suite failed at p95 59 ms: in Debug the per-title buffer closures, the generic buffer subscripts and range iterators in the scoring loop, and a full sort of every match (up to all 10,000 titles for a one-letter query) were not optimized away, while Release met the budget. `TitleMatcher` now folds every title into one flat buffer, scores through raw pointers with `while` loops, and keeps only the best `limit` matches in order by binary insertion (plain-value keys, so no comparison copies a title); `CommandOverlayTests.limitKeepsTheSameOrderAsTheFullRanking` checks that a limited ranking is the prefix of the full one. The Debug app (`make run`) is what the owner uses day to day, so the budget holds there too.

### D20. Library load states

`LibraryWindowState.load` is `.loading`, `.ready` or `.unavailable`. The model starts in `.loading`; DESIGN.md's rule holds, so nothing is drawn for the first 300 ms and skeleton rows (rule lines with `fill` blocks, no shimmer) appear only after that. A failed store open (today swallowed in `AppDelegate.openStore`) or a thrown storage error from a list or search read sets `.unavailable`, which uses the Touchstone empty-state form: Archivo 24 "Couldn't open your library", one factual sentence "Your dictations are still on this Mac." (built from visible kinds), and one action, Try Again, which re-opens the store and reloads. The library-empty copy is never shown unless a load succeeded with zero items. `notOpen` while a test host or a snapshot run has no store stays `.ready` with the empty snapshot, as today.

Empty states (D2, D5): Home's sentence is built from `visibleKinds` ("Dictations you make on this Mac appear here." in the shipping build; meetings and notes are named only when visible). The Dictations sentence names the configured dictation key through the same `chordName(_:)` the status menu uses ("Hold Fn in another app. The dictation appears here." with the default key). Home and Dictations each have one action, "Dictation Settings…", which opens Settings on the Dictation tab (`show(tab: "Dictation")`), where the key is chosen and tested. Trash keeps no action (nothing to act on).

### D21. Keyboard and VoiceOver

- Each Timeline and List row is one accessibility element whose label is "<time>, <title or preview>, <kind>" (for example "3:42 PM, Send the pricing deck to Ana, dictation").
- Each Calendar day cell is one focusable element labeled "<weekday> <day> <month>, <n> <kinds>" ("Friday 4 December, 3 dictations"); "+N more" is a button labeled "<n> more on <day>". Arrow keys, Return and the focus ring follow D7.
- Search excerpts carry the matched runs with an accessibility attribute (`AttributedString` `accessibilityTextCustom` "match") so VoiceOver can announce them; the visible marking stays semibold ink.
- Keyboard paths: ⌘1 and ⌘2 to sections, Tab from the sidebar to the collection, ↑↓ and type-select in rows, ⏎ to open, ⌘[ to go back, ⌘C to copy, ⌘⇧F to search, ⌘K for every command including Calendar periods.
- A hosted test walks the accessibility tree of the main window in Home Timeline, List and Calendar Month (fixture data) and asserts every row and day cell exposes a non-empty label of that form and every button a title.

## Risks / Trade-offs

- **K1. Built but hidden.** Notes, folders, tags, Trash and ⌘O are not reachable in this build. Mitigation: full unit coverage, a fixture registry in snapshots and chrome tests, and 15a's task list re-runs these snapshots when it flips the flag.
- **K2. `Table` and `List` chrome.** Both draw their own backgrounds and header material. Mitigation: `scrollContentBackground(.hidden)`, `ground` under the safe areas, the hard top scroll edge for the table header, and the parameterized chrome capture test.
- **K3. ⌘ digits shift when a section ships** (Dictations moves from ⌘2 to ⌘5 once Ask, Notes and Meetings exist). This is accepted by the lead's rule. It avoids gaps and dead chords. Release notes for the change that ships a section say so.
- **K4. FTS5 syntax from user text.** Every term is quoted, column filters are fixed strings, and the fuzz test asserts both no throw and no "Search couldn't read that query." problem. Only an FTS5 syntax error maps to that problem; storage errors are thrown (D9, D20). Only the case name is logged.
- **K5. Filters at scale and the store lock.** `tag:` and `path:` join through the new indexes, and the opt-in budget at 10,000 items guards them. Search waits behind a running write or retention (D9), and cancelled waiters run no SQL.
- **K6. Journal regressions.** `storedFields`, `undo`, `recordUndo`, `insertSet`, the message refs and `mergedNote` change. Every HaloData suite runs in the verify steps, not just the new ones.
- **K7. Migration collision** with another wave-1 change. Self-contained file, digest pinned, the lead renumbers.
- **K8. `NavigationStack` inside the split view's detail on macOS 26.** The back button and `navigationTitle` bridging through `sceneBridgingOptions` must still put the title and subtitle in the window toolbar, and ⌘[ is not relied on from the system back button: View › Back pops the path itself. A chrome test asserts the window title after a push, and a hosted test asserts Back restores the selection.
- **K9. ⌘⇧F focus.** `.searchFocused` with a toolbar `.searchable` field on macOS 26.1. The menu action sets a `focusSearch` request in the window state, and the view binds it to `.searchFocused`. A hosted test asserts that the toolbar search field becomes first responder. If SwiftUI does not focus it, the fallback is to find the window's `NSSearchToolbarItem` and call `beginSearchInteraction()`. That fallback is recorded in this file if it is used. Result (task 11.2): `.searchFocused` focused the field on macOS 26.1; no fallback.
- **K10. Overlay key handling.** `onKeyPress` may not see ↑↓ and ⏎ while a macOS `TextField`'s field editor handles `moveUp:`, `moveDown:` and `insertNewline:`. The reducer is unit-tested, a hosted test posts real key events (task 11.2), and D10 records the `NSTextField` delegate fallback. Result (task 11.2): `onKeyPress` received Down, Return and Escape from the field; no fallback.
- **K11. Calendar correctness.** First weekday and daylight-saving weeks are pure functions with tests in several time zones.
- **K12. Snapshot interference.** Another Halo instance on this Mac can steal key status. Rerun `make snapshots` once before treating `key=false` as real (lead notes).
- **K13. Merge order.** If `add-dictation-history` slips, this change waits, or the lead takes the D2 fallback (Dictations and Home hidden until it lands). Task 16.9 makes the check explicit.
- **K14. Provisional tag writes.** 15a reworks the tag write path into text (D11). Mitigation: the API is small, marked provisional, and notes are hidden until 15a, so no user data depends on it.
- **K15. Calendar scroll edge.** A `ScrollView` whose top holds a row of labels (weekday names, a week of day numbers) makes macOS 26 draw a hard titlebar pocket in the window color, a band behind the toolbar that `scrollEdgeEffectStyle` and `scrollEdgeEffectHidden` did not remove. The grid sits in a `LazyVStack`, which keeps the soft edge; the parameterized chrome capture guards it (task 11.2).

## Migration Plan

One additive migration. Existing notes get `folder_id` NULL and no tags. Nothing is backfilled. A store opened by an older build after this migration is not supported (the same as v2). Rollback is a store restore, as in `add-change-journal`.

## Open Questions

1. Notes visibility before 15a (D2). The decision is hidden. A reviewer who wants Notes visible now would also need a create path, and that belongs to 15a.
2. Two columns plus a stack (D3) against DESIGN.md's three columns. The decision is two columns with an amendment, and 15a may add the note-beside-list split.
3. Deleting a folder moves its notes up (D12). Apple Notes trashes them instead. The decision protects owner text, and a reviewer may prefer the Apple Notes behavior.
4. `after:` and `before:` semantics (D8, Gmail's). Obsidian has no date operators to follow.

## Review decisions

Plan review findings of 2026-12-06, applied unless listed here.

- **Copy uses concealed pasteboard marking (product, rows have no Copy action): partly rejected.** Copy is added as asked (D3), but as a normal pasteboard write. The Privacy Policy on `develop` says that when the user presses Copy "the text is copied normally and can reach your other devices through Universal Clipboard"; concealed and transient marks are for Halo's own paste-and-restore. Marking a user Copy concealed would contradict the published policy and surprise clipboard managers the user relies on.
- **Delete-tag undo restores memberships of notes that still exist (platform, multi-object undo): replaced.** The v2 trigger is frozen and tombstones a set when any member note is purged, so partial undo is not offered. D12 records the decision and the message; `OrganizationUndoTests` covers it.
- **Trash empty state action (product, Home empty copy): not added.** The finding's fix names Home and Dictations; Trash has nothing to act on when empty, and an action there would be a dead control.
- **Dates in a localized numeric style (product, hard-coded formats): applied with a fixed width.** Times follow the user's hour cycle; dates use a localized fixed-width numeric style so the Martian Mono column stays aligned.
- **Ordering of the duplicate findings.** The two collision findings, the two ⌘⌫ findings, the two ⌘[ findings, the two Dictations-shipped findings and the two cancellation findings are each applied once (D2, D9, D14).

## Review notes

Whole-window review of the 38 `library-*` entries and `main-window` (task 12.2, 2026-12-07), each in light and dark from `make snapshots`, as composited PNGs at 2x.

Checked on every main-window entry: no band behind the toolbar (the ground runs under the toolbar in Timeline, List, Calendar Week and Month, search, Trash and the item view); the ground runs under the floating sidebar; content keeps the 20 pt inset on both sides; no gold anywhere (selection is neutral, today's day number is a graphite tab, matched search words are semibold ink); no glass on scrolling content; the palette and switcher are opaque `surface` with the popover shadow, top-centered at 64 pt; the toolbar shows only controls that can act (no mode picker over a load, an error, an empty library or results; the Organize menu and Trash toolbar only with Notes); dictation rows read as distinct text; the sidebar footer reads "Parakeet Ultra / On this Mac" or "Download a speech model". Sheets and the Custom range popover were checked at their own size with their inline errors ("A folder named 'Clients' already exists here.", "A tag named 'review' already exists."), and the two alerts with their D13 copy, the destructive style only on Empty Trash.

Fixed during review, then rendered again:

- Calendar month cells wrapped the time onto two lines ("2:02 / PM"). The time is now one fixed line and the title truncates first.
- Calendar keyboard focus started on the first cell AppKit reached (the leading 29 November); it now starts on today, or on the period's first day when today is not shown.
- Grouped search results (List and Calendar while searching) are ordered by relevance across days but showed only a time. A row from another day now shows its day ("3 Dec") in the gutter, as Mail's list does; today's rows keep the time.
- The toolbar subtitle said "0 dictations" while the library was loading or could not be opened; it is now empty until a load succeeds.
- Ledger rules (Timeline, results, Trash) ran into the window's trailing edge; they now stop at the trailing content inset, matching the leading one.
- Tags…: autocomplete suggestions sat below the reserved error line, detached from the field; they now sit directly under the field.
- Fixtures: trashed dates were in the future (the day offset was negated); search fixture hits now carry the dictation preview as their title, a snippet-length excerpt and whole-word marks, as `searchLibrary` returns them; sheet and popover windows are sized to their content, so no band of window color shows under them; a query is typed after the window takes its appearance, because a toolbar search field given text before the snapshot sets the dark appearance kept light-mode (black) text.

Accepted as drawn: the List table's alternating rows and selection run edge to edge, as the system `Table` draws them in Finder and Mail; the alert windows are system `NSAlert` glass, captured over nothing, so their fill is lighter than over a real window; while searching, the subtitle still counts the collection (spec: "how many items the collection shows"), and the result count is the group header's.

Capture note: other Halo worktrees were running hosted tests and a real-app acceptance run during this review, which took key status from some snapshot windows (`key=false`) in several runs. Every `library-*` entry was reviewed from a run in which it was key, and the final run, started once no other worktree's Halo was running, wrote all 78 `library-*` and `main-window` PNGs with `key=true` and passed `make snapshots`.

## Dependency pins

No dependency is added. FTS5, `snippet()` and `bm25()` are part of the SQLite inside the vendored SQLCipher amalgamation, which `add-local-store` builds with FTS5 enabled (the v1 FTS tables prove it). SwiftUI `Table`, `NavigationStack`, `.searchable`, `.searchFocused` and `.inspector` are system frameworks on macOS 26.0.

| Package | Pinned | Upstream, checked 2026-12-06 | License | Source |
|---|---|---|---|---|
| SQLCipher (vendored amalgamation) | 4.20.0 | latest release `v4.21.0`, published 2026-12-01. Not adopted here. An upgrade is its own change with the vendor script and binding checks | BSD-3-Clause | https://github.com/sqlcipher/sqlcipher/releases/tag/v4.21.0 |
| GRDB.swift (fork in `Vendor/GRDB`) | 7.12.1 | latest release `v7.12.1`, published 2026-11-30, so the pin is current | MIT | https://github.com/groue/GRDB.swift/releases/tag/v7.12.1 |

The migration digest for `v3-library-views.sql` (task 2.1): SHA-256 `3b19bfa2f59a04d3be8fc1a49c298a18a6a0e2e4f1b1baa82d0d9a3145ac7e65`, pinned as `migrationV3Digest` in `LocalStore` and asserted by `MigrationTests`.
