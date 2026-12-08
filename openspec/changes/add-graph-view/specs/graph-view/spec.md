# Spec Delta: graph-view

## ADDED Requirements

### Requirement: Graph is an eligible library view with stable focus

Halo SHALL ship Graph in the existing library, with Graph mode in People and Graph, using the shared navigation, mode memory and shortcut registry. Eligible Note, Meeting and Person details SHALL offer Show in graph; the inspector SHALL offer a local mini graph. Routes SHALL preserve scoped selection and Back. Scoped search-to-focus and reversible highlighting SHALL NOT widen eligibility.

#### Scenario: Open a meeting's local Graph
- **WHEN** the owner chooses Show in graph for a retained recorded meeting
- **THEN** its exact typed ID becomes the local focus at depth one, the same item can be found in Graph as list, and Back restores the source route and selection
- **AND** a removed or inaccessible target cannot be retargeted by title or appear from cached state

#### Scenario: Search in a scoped Graph
- **WHEN** two eligible nodes match a name and another similarly named node is outside the Lens
- **THEN** Halo offers the eligible candidates, waits for explicit selection before focusing, and does not change source scope or replace the separate library search ranking

### Requirement: Graph displays scoped relationships without asserting more than their evidence

Graph SHALL display eligible A/B/C/E with typed shapes, neutral styling, validity and provenance. Local depth one to three SHALL use PPR only over eligible accepted A/C/E, excluding hubs, capped at 150 nodes. B SHALL NOT drive traversal. One Event node SHALL represent each exact Calendar series. Only the owner node SHALL be hidden by default, with Show available; hide other hubs only by opt-in.

#### Scenario: Recurring Calendar invitations with a missing occurrence
- **WHEN** several in-scope occurrences represent one recurring series and an eligible recorded meeting links to it
- **THEN** Graph shows one outline-capsule Event with recurrence count and keeps the recorded Meeting separate with exact identity evidence
- **AND** the gaps do not imply attendance, an invitation is labelled as such, and hover and Connections expose the relation type and validity

#### Scenario: A dense neighborhood is bounded without inventing facts
- **WHEN** accepted edges coexist with weak mentions, co-occurrence, draft decisions and a frequent attendee
- **THEN** global Graph keeps the attendee node unless explicitly hidden, hides their weak edges until hover or selection, labels old/superseded relations, and excludes weak, draft and otherwise ineligible edges from rank and traversal
- **AND** local Graph returns at most 150 nodes and labels material limits rather than implying no further connections exist

### Requirement: Native layout provides a stable first frame and encrypted pins

Halo SHALL use native Metal in a `CAMetalLayer` view with instanced edges, signed-distance shapes and a backing-scale glyph atlas. Strata SHALL be the default, using activity through the committed end for month bands. Web SHALL persist x/y and Strata x only, in the encrypted library. The display link SHALL stop at rest, when obscured or without a canvas. Canvas and dock SHALL use no gold; Connections reserves gold for provenance anchors.

#### Scenario: Open a graph with no saved layout
- **WHEN** an authorized backfill has produced a graph with no saved positions
- **THEN** cold open and resident paths can seed from the same scoped snapshot, Strata starts in time bands or the labelled undated band, and a non-Reduce-Motion user sees usable positions improve without a blocking full solve
- **AND** a Reduce Motion user has the list while the settled graph prepares

#### Scenario: Pin in Web and switch back to Strata
- **WHEN** the owner drags and releases a visible node in Web, opens Strata, and later returns to Web
- **THEN** Web restores the pinned x and y from the encrypted library, Strata independently derives y from the committed time, and the pin/unpin action is undoable without undoing background checkpoints

### Requirement: TimeStrip applies shared Lens with distinct preview and commit

Graph SHALL reuse TimeStrip with `activity_day` counts, accessible controls, During for half-open evidence/validity overlap and As of for effective retained state at the end handle. Shared Lens covers range, mode, people, tags and query; kinds and sources stay local. Brush preview SHALL NOT write, fetch or settle positions. Heard SHALL default hidden and require an eligible provider.

#### Scenario: Scrub through a DST transition
- **WHEN** the owner resizes the brush across a local DST boundary, first cancels, then selects the range again with the keyboard and commits
- **THEN** interim canvas visibility uses only in-memory filtering, the previous Lens and positions survive cancellation, accessible bounds use local civil time, and the equivalent keyboard commit publishes once and settles only the affected Strata region
- **AND** Calendar and Timeline receive the same shared range without inheriting Graph kinds or sources

#### Scenario: Select a preset or use optional Play
- **WHEN** the owner opens the preset picker, or starts Play in a build that ships it
- **THEN** presets offer 7, 30 and 90 days, Year, All and Around this item where eligible; Play previews As of with Strata y pegged to the Play window end and does not publish a shared Lens without explicit commit

#### Scenario: A note changed after the As of instant
- **WHEN** a note link changed or its relation ended after the end handle and the owner opens its provenance
- **THEN** eligibility, validity and exact retained historical content come from that instant and source revision, never from current text; if the source was thinned or removed the anchor no longer resolves

### Requirement: List and Connections make Graph accessible

Graph as list SHALL provide native paged navigation, the same committed Lens, eligibility, focus and selection, exact provenance and equivalent keyboard actions. Canvas SHALL provide up to 200 salient VoiceOver elements with kinds and rotors, favor focused nodes, explain limits and keep stable focus while idle or settling. The strip SHALL announce bounds and counts. Increase Contrast, Differentiate Without Color and Reduce Motion SHALL preserve scope, reading and actions.

#### Scenario: A VoiceOver user selects a node below the canvas cutoff
- **WHEN** the canvas exposes its most salient 200 children and the desired node is available in Graph as list
- **THEN** the user can find it, focus it, inspect exact Connections and return to the canvas without losing Lens or selection, and no dropped AX item is mistaken for destroyed evidence

### Requirement: Owner graph edits and source fences use the encrypted journal

Graph SHALL route owner relationship changes through the typed layer E journal with evidence, validity, conflict and revision checks. Derived or historical evidence SHALL NOT be silently rewritten. Graph SHALL fence stale output and actions on generation/access change. Purge SHALL outrank pins, saved views and Undo.

#### Scenario: A relationship edit races with removal of its source
- **WHEN** the owner requests an end or supersede action and the cited source is redacted or purged before commit
- **THEN** the stale edit is rejected, late render and AX data cannot republish removed material, and the prior link is not silently rewritten or recreated by Undo

#### Scenario: Graph is hidden during ordinary lock, then reopened
- **WHEN** the store locks while canvas, list and inspector are open
- **THEN** their private output and pending evidence taps are invalidated; reopening requires an authorized snapshot and no layout cache provides evidence on its own

#### Scenario: Reopen an optional saved view after a source is removed
- **WHEN** a build supporting saved views reopens one whose source was Forgotten
- **THEN** the versioned descriptor revalidates its references, never restores the source or its evidence, and saved-view changes go through the journal

### Requirement: Actual renderer work meets responsiveness and dictation gates

Graph SHALL qualify its renderer, labels, tree, TimeStrip and accessibility in the real window. Brush SHALL update on the next frame; steady idle SHALL submit no frames. Graph work SHALL defer to the shared DictationGuard and pass M4 Max G0 before merge.

#### Scenario: Measure time and frame budgets at scale
- **WHEN** the hosted benchmark opens a 20k-node graph with persisted layout cold, commits the brush, and exercises pan and zoom with actual labels
- **THEN** SQL through first present is at most 150 ms on M4-class and 400 ms on M1; Strata settle is at most 300 ms and 1 s respectively
- **AND** pan and zoom meet 8.3 ms at 20k visible nodes/50k edges on M4-class, and 16.7 ms with a visible edge cap near 20k on M1

#### Scenario: Dictation overlaps an active renderer and tree solve
- **WHEN** the production Graph workload runs under the shared paired G0 harness with at least 200 matched pairs and actual progress before and after the guard
- **THEN** no new Graph GPU work is submitted while guarded, CPU exits at bounded work boundaries, and dictation does not wait on the graph store
- **AND** the one-sided 95% paired p50 ratio upper bound is ≤1.05, absolute dictation and cleanup budgets pass, applicable GPU step p99 is ≤150 ms, and in-flight drain is ≤300 ms
- **AND** unmeasured chips, missing producer work and an offscreen geometry run do not qualify the hosted graph or full release matrix
