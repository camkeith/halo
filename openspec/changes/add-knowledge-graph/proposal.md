# Proposal: add-knowledge-graph

## Why

Finding a passage and knowing which person, meeting series or decision it refers to are different jobs. In the research corpus, plain hybrid retrieval answered 71.3% of questions, the extracted graph variant 73.8% (not a significant improvement), and the gold-fact variant 86.3%. These are research results, not shipping scores. Build from evidence Halo can trace and let the owner resolve ambiguity instead of asking a model to choose identities. Keep hybrid passage ranking as the baseline ([synthesis](../../../docs/research/00-synthesis.md) D14, §10 row 18a; [graph evaluation](../../../docs/research/gap-context-graph-value-eval.md) §§5, 6 and 10).

## What Changes

- Extend the Notes editor's encrypted bi-temporal graph with entities, aliases, provenance-scoped addresses, mentions, co-occurrence, activity days, distinct pairs and suppressions. Seed existing eligible notes for entities and layers B and C, and reconcile the committed meeting-notes producer. Replay must not create facts or duplicate edges. Add structured attendance, organization membership, and meeting-to-event identity with one Event node per recurring Calendar series and evidence per occurrence.
- Extend the skippable **Build your brain** sheet with separate Calendar history and Contacts offers. Calendar backfill is 12 months for owner-enabled calendars; exclude events without another attendee. Contacts seeds names only after opt-in, also available from People. Contacts affiliation evidence needs a separately approved field scope. Both offers reuse Vault's recovery gate before any provider read or backfill write and have a Forget control. No Calendar or Contacts writes.
- Ship People with a Companies toggle, Person and Organization pages with state timelines, and a review Inbox for salient ambiguity, address conflicts, alias collisions and blocked supersession. Add journaled identity and relationship edits, with Undo and distinct/suppression rules. Unlinked mentions use the shared alias index without breaking authored links or Vault's per-occurrence target decisions.
- Supply state cards and bounded `get_entity`, `graph_neighbors` and `timeline` readers with exact, resolvable evidence. Provide explicit, bounded PPR over eligible accepted A/C/E edges only; no graph boost to `search_memory`. Supply layer E write and provenance contracts for the later agent, not an agent or transport, and a confirmed Person lookup and identity binding for row 16c without storing voice profiles. Extend explicit Vault export with eligible layer E link-valued properties and validity.
- Reuse `Evals/brain/` for G4 (layer C precision by tier) and G5 (identity and review load). Gate graph work against dictation with G0 before merge. No gate has been run by this proposal.

## Capability and dependencies

New capability: `knowledge-graph`. Reuse Notes links and journal, Vault consent/Forget and export, and Retrieval time windows, citations and eval paths. Required predecessors are `add-notes-vault` (15b) and `add-context-retrieval` (18), including their Notes, meeting and evidence contracts. [Design](design.md) lists the branch and exact commit read for each unmerged dependency and the provisional migration assignment. Require integrated implementations before enabling the joins; a proposal commit is not an implementation receipt.

## Out of scope

- Graph canvas, layout, timeline strip, Graph as list and Show in graph (19a); layer D extraction, suggestions and G9 (19b); Ask, tool dispatch, recipient resolution/send authorization, and Calendar or Contacts writes (19); Graph/Ask linkage (19c).
- No claims as retrieval keys, entity-based chunk expansion, PPR in default context, reranker, graph database or new model. No new standalone dictation, Heard, voiceprint, screen or MCP ingestion. Do not turn recording permission, an import, or a stored dictation into consent for another source.
- No new permission broker, retention policy, backup scheme, connected Vault, external export path or nightly workflow. This change supplies tests and producers for the existing release and nightly gates.
