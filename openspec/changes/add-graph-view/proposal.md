# Proposal: add-graph-view

## Why

A People page or a search result explains one item at a time. Graph should let the owner see who or what was connected in a period, inspect which source supports a connection, and open that exact evidence. A readable first frame and a keyboard-accessible list matter more than drawing every edge. The Metal research measured offscreen geometry, not an interactive window with labels, data loading and VoiceOver; the proposal gates the actual app rather than treating that result as acceptance.

Scope: [synthesis](../../../docs/research/00-synthesis.md) D19, D28, D30, D33, §7 and §10 row 19a; [second-brain report](../../../docs/research/14-second-brain.md) §7. New capability: `graph-view`.

## What Changes

- Ship Graph in the existing library window and a Graph mode alongside Timeline where supported (People and Graph). Offer Strata by default and Web as an alternative, global and local depth controls, pins, search to focus, reversible highlighting, and a small local graph in the item inspector. Open the matching local view from eligible notes, meetings and people with **Show in graph**.
- Render through native Metal with instanced edges, signed-distance shapes, a backing-scale glyph atlas and no idle frame loop. Open from a resident or cold-built snapshot and seed a usable layout when positions do not exist. Give a Calendar series one Event node, not one for every occurrence; hide only You by default, cull weak hub edges and expose **Hide hubs** as an opt-in.
- Dock the shared TimeStrip with graph activity, presets, a brush, and **During** and **As of** modes. Dragging filters immediately without moving the layout; committing settles Strata. Keep range, mode, people, tags and query shared through Lens, with kinds and sources local to Graph. Play is a should.
- Provide Graph as list with the same scope and selection, accessible Connections with exact provenance anchors and history, and journaled relationship edits that reuse the graph owner's validation and Undo. Persist layout and pins in the encrypted library. Saved views are a should, separate from ordinary per-section mode memory.
- Amend Touchstone design at apply time. Run hosted renderer, atlas, parallel tree, shared brush and 200-child accessibility spikes before committing to the implementation. Require measured frame and G0 evidence on the integrated candidate.

## Dependencies

The only direct roadmap predecessor is row 18a, `add-knowledge-graph`: proposal read from `feature/add-knowledge-graph` at `1f7fe9a0d740ffa49df75df19d0ef2f54d911fb1`. Its graph projection, exact evidence router, invalidation and journal APIs must be implemented before the Graph route is enabled. Reuse the transitive Time Views Lens and TimeStrip contract from `feature/add-time-views` at `f712aa4c512d67d716ad7d88e6b1bd45ae74d11d`; the named proposals are not implementation receipts. See [design](design.md) for integration order, provisional schema and gate ownership.

## Out of scope

- No new ingest, OS permissions, retention schedule, graph database, web view, package, inference path or rank changes. Do not automatically turn Calendar visibility, Heard or dictation history into eligible graph evidence.
- No layer D claims, suggestions UI, Accept/Hide suggestions, model runs or G9 (19b). No Ask dispatch, ⌘J, answer-to-Graph links, or Graph-as-list handoff to Ask (19c after 19 and 19a). No separate Timeline sidebar, "As known on" mode or new nightly workflow (25 owns scheduling).
- This proposal does not enable any feature, perform measurements, or approve a fallback for a failed must gate.
