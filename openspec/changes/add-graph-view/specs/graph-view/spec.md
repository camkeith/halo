# Spec Delta: graph-view

## ADDED Requirements

### Requirement: Graph is an eligible library view with stable focus

Halo SHALL ship the existing Graph section as the global route after rows 16a and 18a are integrated. Graph mode SHALL use shared navigation, mode memory and shortcuts. Eligible Note, Meeting and Person details SHALL offer Show in graph; the inspector SHALL offer a local mini graph. Routes SHALL preserve scoped selection and Back. Search-to-focus and reversible highlighting SHALL NOT widen eligibility.

#### Scenario: Switch to Graph from an approved section
- **WHEN** the owner invokes the reserved ⌥⌘5
- **THEN** it opens Graph mode only where `LibraryViewMode.modes(for:)` offers `.graph` under O2's approved section list (recommended: Graph, People, Home and Meetings)

#### Scenario: Open a meeting's local Graph
- **WHEN** the owner chooses Show in graph for a retained recorded meeting
- **THEN** its exact typed ID becomes the local focus at depth one, the same item can be found in Graph as list, and Back restores the source route and selection
- **AND** a removed or inaccessible target cannot be retargeted by title or appear from cached state

#### Scenario: Search in a scoped Graph
- **WHEN** two eligible nodes match a name and another similarly named node is outside the Lens
- **THEN** Halo offers the eligible candidates, waits for explicit selection before focusing, and does not change source scope or replace the separate library search ranking

#### Scenario: Inspect a focused item's mini graph
- **WHEN** the owner selects an eligible item and opens its inspector mini graph
- **THEN** it shows the same scoped depth-one neighborhood as the corresponding local Graph, and opening the full view carries the typed focus and preserves the return route
- **AND** a scope change or source removal invalidates any stale mini graph and its actions

#### Scenario: Clear a connection highlight
- **WHEN** the owner highlights a node's eligible connections and then toggles the highlight off or presses Escape in the canvas
- **THEN** the original presentation returns without changing the Lens, selection, stored layout or relationship data

### Requirement: Graph displays scoped relationships without asserting more than their evidence

Graph SHALL display eligible A/B/C/E with typed shapes, neutral styling, validity and provenance, with keyboard and list parity. Local depth one to three SHALL use PPR only over eligible accepted A/C/E, excluding hubs, capped at 150 nodes; B SHALL NOT drive traversal. One Event node SHALL represent each exact Calendar series. Hiding hubs SHALL be opt-in. In the global Graph, items the canvas does not draw SHALL stay in the list, Find and Connections.

#### Scenario: Recurring Calendar invitations with a missing occurrence
- **WHEN** several in-scope occurrences represent one recurring series and an eligible recorded meeting links to it
- **THEN** Graph shows one outline-capsule Event with recurrence count and keeps the recorded Meeting separate with exact identity evidence
- **AND** the gaps do not imply attendance, an invitation is labelled as such, and hover and Connections expose the relation type and validity

#### Scenario: A dense neighborhood is bounded without inventing facts
- **WHEN** accepted edges coexist with weak mentions, co-occurrence, draft decisions and a frequent attendee
- **THEN** global Graph keeps the attendee node unless explicitly hidden, hides their weak edges until hover or selection, labels old/superseded relations, and excludes weak, draft and otherwise ineligible edges from rank and traversal
- **AND** local Graph returns at most 150 nodes, and labels material limits rather than implying no further connections exist

#### Scenario: A local Graph leaves out a hub
- **WHEN** a hub is within the chosen depth of a local Graph's item
- **THEN** the hub is in neither that page's canvas, list, Find nor Connections, and the page says how many hubs are left out and offers Open Graph
- **AND** Open Graph shows the global Graph in one click, on the dates of that page and with Hide hubs off
- **AND** the global Graph has each of those hubs in its list, Find and Connections, with Hide hubs on or off

#### Scenario: Hide hubs
- **WHEN** global Graph opens with default visibility on a frame that has a hub
- **THEN** the hubs stay drawn, and their weak edges are culled until hover, focus or selection
- **AND** Hide hubs is offered and off until chosen; choosing it hides the hubs and their edges from the canvas only, and a saved view keeps the choice
- **AND** a frame without a hub offers no Hide hubs control

#### Scenario: Hide the owner once Halo knows who that is
- **WHEN** no node is flagged as the owner's own identity
- **THEN** no node is hidden as the owner, no You hidden chip is drawn, and nothing guesses the owner from the Mac's account name
- **AND** once a self identity exists, that node alone is hidden by default, with a You hidden chip and Show that restores it without widening the Lens

#### Scenario: A month holds more items than its row draws
- **WHEN** a Strata month holds more than 40 eligible items
- **THEN** the row draws 40, keeping pinned items, then a local focus, then the items with the most connections, mentions included, and states how many more there are
- **AND** Graph as list and Find still reach every one, and selecting one draws it at the end of its own row

#### Scenario: Read shapes and edge details without color
- **WHEN** an eligible action item and place appear and the owner hovers their relation or opens its keyboard equivalent
- **THEN** the action item uses a checkbox square, the place uses a pin, both have readable type labels, and the relation shows its type, validity and status

### Requirement: Native layout provides a stable first frame and encrypted pins

Halo SHALL render with `CAMetalLayer`, instanced edges, signed-distance shapes and a backing-scale glyph atlas. Web SHALL persist x/y and pins in the encrypted library. Strata SHALL persist x and pins, and derive y from activity through the committed end. Explicit pin and unpin SHALL be undoable. The display link SHALL stop at rest, when obscured or without a canvas. Canvas and dock SHALL use no gold. Connections reserves gold for provenance anchors.

#### Scenario: Open a graph with no saved layout
- **WHEN** an authorized backfill has produced a graph with no saved positions
- **THEN** cold open and resident paths can seed from the same scoped snapshot, Strata starts in time bands or the labelled undated band, and a non-Reduce-Motion user sees usable positions improve without a blocking full solve
- **AND** a Reduce Motion user has the list while the settled graph prepares

#### Scenario: Pin in Web and switch back to Strata
- **WHEN** the owner drags and releases a visible node in Web, opens Strata, and later returns to Web
- **THEN** Web restores the pinned x and y from the encrypted library and Strata independently derives y from the committed time
- **AND** pin and unpin each enter Undo and background checkpoints never enter Undo

#### Scenario: Reset the pinned positions
- **WHEN** the owner confirms Reset Pinned Positions in Settings › Privacy
- **THEN** every pin of both layouts is removed in one undoable change, and Undo restores each position
- **AND** an item erased after the reset, or one whose place came from erased evidence, takes only its own old place out of Undo
- **AND** evidence, items and saved views are unchanged, the confirmation says the old positions are kept for Undo, and a closed library reports instead of resetting part of them

### Requirement: TimeStrip applies shared Lens with distinct preview and commit

Graph SHALL reuse TimeStrip with `activity_day` counts, accessible controls, During for half-open evidence/validity overlap and As of for effective retained state at the end handle. Shared Lens covers range, mode, people, tags and query; kinds and sources stay local. Brush preview SHALL NOT write, fetch or settle positions. Heard SHALL default hidden and require an eligible provider.

#### Scenario: Scrub through a DST transition
- **WHEN** the owner resizes the brush across a local DST boundary, first cancels, then selects the range again with the keyboard and commits
- **THEN** interim canvas visibility uses only in-memory filtering, the previous Lens and positions survive cancellation, accessible bounds use local civil time, and the equivalent keyboard commit publishes once and settles only the affected Strata region
- **AND** Calendar and Timeline receive the same shared range without inheriting Graph kinds or sources

#### Scenario: Select a preset or use Play
- **WHEN** the owner opens the preset picker or starts Play
- **THEN** presets offer 7, 30 and 90 days, Year, All and Around this item where eligible; Play previews As of with Strata y pegged to the Play window end and does not publish a shared Lens without explicit commit

#### Scenario: Commit a range inside the loaded one
- **WHEN** the owner commits a During range contained in the loaded finite range, with the same source scope and an unchanged library
- **THEN** the committed graph equals a fresh read of that range, degrees, hubs, activity and rows included, without reading the library's evidence again
- **AND** All time, As of, a wider range, another scope and a changed library are read again

#### Scenario: A note changed after the As of instant
- **WHEN** a note link changed or its relation ended after the end handle and the owner opens its provenance
- **THEN** eligibility, validity and exact retained historical content come from that instant and source revision, never from current text; if the source was thinned or removed the anchor no longer resolves

### Requirement: List and Connections make Graph accessible

Graph as list SHALL provide native paged navigation, the same committed Lens, eligibility, focus and selection, exact provenance and equivalent keyboard actions. Canvas SHALL provide up to 200 salient VoiceOver elements with kinds and rotors, favor focused nodes, explain limits and keep stable focus while idle or settling. The strip SHALL announce bounds and counts. Increase Contrast, Differentiate Without Color and Reduce Motion SHALL preserve scope, reading and actions.

#### Scenario: A VoiceOver user selects a node below the canvas cutoff
- **WHEN** the canvas exposes its most salient 200 children and the desired node is available in Graph as list
- **THEN** the user can find it, focus it, inspect exact Connections and return to the canvas without losing Lens or selection, and no dropped AX item is mistaken for destroyed evidence

#### Scenario: Reduce Motion
- **WHEN** Reduce Motion is on and a layout or focus change occurs
- **THEN** layout settles offscreen with the list usable, the camera does not fly, and reversible highlight toggles without animation

### Requirement: Owner graph edits and source fences use the encrypted journal

Graph SHALL route owner relationship changes through the typed layer E journal with evidence, validity, conflict and revision checks. Derived or historical evidence SHALL NOT be silently rewritten. Graph SHALL fence stale output and actions on generation/access change. Purge SHALL outrank pins, saved views and Undo.

#### Scenario: A relationship edit races with removal of its source
- **WHEN** the owner requests an end or supersede action and the cited source is redacted or purged before commit
- **THEN** the stale edit is rejected, late render and AX data cannot republish removed material, and the prior link is not silently rewritten or recreated by Undo

#### Scenario: Graph is hidden during ordinary lock, then reopened
- **WHEN** the store locks while canvas, list and inspector are open
- **THEN** their private output and pending evidence taps are invalidated; reopening requires an authorized snapshot and no layout cache provides evidence on its own

#### Scenario: Reopen a named view after a source is removed
- **WHEN** the owner reopens a named view whose source was Forgotten
- **THEN** the versioned descriptor revalidates its references, never restores the source or its evidence, and creating, editing and deleting named views goes through the journal
- **AND** the saved descriptor omits free-text queries and transient selection

### Requirement: Actual renderer work meets responsiveness and dictation gates

Graph SHALL qualify its renderer, labels, tree, TimeStrip and accessibility in the real window. Brush SHALL update on the next frame; steady idle SHALL submit no frames. Graph work SHALL defer to the shared DictationGuard and pass M4 Max G0 before a public release. Background reading before the first visit SHALL happen at most once per launch, only while the library window is visible, and SHALL stop for a hidden window, a dictation, a meeting, memory pressure or a low battery.

#### Scenario: Measure time and frame budgets at scale
- **WHEN** the hosted benchmark opens a 20k-node graph with persisted layout cold, commits the brush, and exercises pan and zoom with actual labels
- **THEN** SQL through first present is at most 150 ms on M4-class and 400 ms on M1; Strata settle is at most 300 ms and 1 s respectively
- **AND** pan and zoom meet 8.3 ms at 20k visible nodes/50k edges on M4-class, and 16.7 ms with a visible edge cap near 20k on M1

#### Scenario: Dictation overlaps an active renderer and tree solve
- **WHEN** the production Graph workload runs under the shared paired G0 harness with at least 200 matched pairs and actual progress before and after the guard
- **THEN** no new Graph GPU work is submitted while guarded, CPU exits at bounded work boundaries, and dictation does not wait on the graph store
- **AND** the one-sided 95% paired p50 ratio upper bound is ≤1.05, absolute dictation and cleanup budgets pass, applicable GPU step p99 is ≤150 ms, and in-flight drain is ≤300 ms
- **AND** unmeasured chips, missing producer work and an offscreen geometry run do not qualify the hosted graph or full release matrix
