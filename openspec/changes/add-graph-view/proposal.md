# Proposal: add-graph-view

## Why

A People page or a search result explains one item at a time. Graph should let the owner see who or what was connected in a period, inspect which source supports a connection, and open that exact evidence. A readable first frame and a keyboard-accessible list matter more than drawing every edge. The Metal research measured offscreen geometry, not an interactive window with labels, data loading and VoiceOver; the proposal gates the actual app rather than treating that result as acceptance.

Scope: [synthesis](../../../docs/research/00-synthesis.md) D19, D28, D30, D33, §7 and §10 row 19a; [second-brain report](../../../docs/research/14-second-brain.md) §7. New capability: `graph-view`.

## What Changes

- Ship the existing `graph` library section as the global route. For row 19a's Graph mode alongside Timeline, recommend offering `LibraryViewMode.graph` in Graph, People, Home and Meetings, pending owner decision O2. Bind the existing reserved ⌥⌘5 only in sections that offer `.graph`. Offer Strata by default and Web as an alternative, global and local depth controls, pins, search to focus, reversible highlighting, and a small local graph in the item inspector. Open the matching local view from eligible notes, meetings and people with **Show in graph**.
- Render through native Metal with instanced edges, signed-distance shapes, a backing-scale glyph atlas and no idle frame loop. Open from a resident or cold-built snapshot and seed a usable layout when positions do not exist. Give a Calendar series one Event node, not one for every occurrence; hide only You by default, cull weak hub edges and expose **Hide hubs** as an opt-in.
- Dock the shared TimeStrip with graph activity, presets, a brush, and **During** and **As of** modes. Dragging filters immediately without moving the layout; committing settles Strata. Keep range, mode, people, tags and query shared through Lens, with kinds and sources local to Graph. Play previews As of without changing the shared Lens until the owner explicitly commits.
- Provide Graph as list with the same scope and selection, accessible Connections with exact provenance anchors and history, and journaled relationship edits that reuse the graph owner's validation and Undo. Persist Web x/y and Strata x with their pins in the encrypted library and journal explicit pin edits. Named views save structured filters and Graph preferences.
- Amend Touchstone design at apply time. Spike the hosted renderer, atlas, parallel tree and 200-child accessibility path, and repeat the Charts brush spike in the Graph host after 16a's first run. Require measured frame and G0 evidence on the integrated candidate.

## Dependencies

Row 18a, `add-knowledge-graph`, supplies the graph projection, exact evidence router, invalidation and journal APIs. The proposal was read at `1f7fe9a0d740ffa49df75df19d0ef2f54d911fb1`. Graph also depends directly on row 16a, `add-time-views`, for TimeStrip and the Lens split; the proposal was read at `f712aa4c512d67d716ad7d88e6b1bd45ae74d11d`. Synthesis §10 lists only 18a for row 19a, and 16a is not reached through 18a's dependencies 15b or 18. Recommend the PM amend row 19a to `16a, 18a` (O4). Do not enable the Graph route before both contracts are integrated. Proposal SHAs are not implementation receipts. See [design](design.md) for integration order, provisional schema and gate ownership.

## Out of scope

- No new ingest, OS permissions, retention schedule, graph database, web view, package, inference path or rank changes. Do not automatically turn Calendar visibility, Heard or dictation history into eligible graph evidence.
- No layer D claims, suggestions UI, Accept/Hide suggestions, model runs or G9 (19b). No Ask dispatch, ⌘J, answer-to-Graph links, or Graph-as-list handoff to Ask (19c after 19 and 19a). No separate Timeline sidebar, "As known on" mode or new nightly workflow (25 owns scheduling).
- This proposal does not enable any feature, perform measurements, or approve a fallback for a failed must gate.
