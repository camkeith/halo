# Proposal: add-agent-memory

## Why

Halo keeps what the owner wrote and said, but it cannot be told something once and use it later. Ask searches passages. It has no place for "I prefer short answers", and no record that a fact changed in October.

The owner approved a memory that can be seen, corrected and forgotten, that keeps its sources and dates, and that has to beat plain search before it may affect an answer.

## What Changes

1. **Memories.** A memory is one sentence of at most 280 characters with a kind (fact, preference or instruction), its source and its dates. The notes, calls and dictations stay as they are.
2. **Told, not guessed.** In the first version a memory exists only because the owner said "remember that", typed it, or chose Remember on a passage. Facts a model suggests come later and wait for the owner's OK.
3. **Versions.** A change adds a version and closes the old one. "What was true in October" reads the versions.
4. **Forget.** It erases every version and everything made from it, with no Undo.
5. **Ask.** Today's Ask reads memories beside its passages and cites them. The assistant gets two memory tools beside its search, people, timeline and graph tools.
6. **A Memory section** in the sidebar, and one switch that turns memory off.
7. **A measured gate.** Nothing is shown and no answer changes until memory beats word and meaning search on a held-out set.

Nothing ships from this commit. It holds the design only.

## Capabilities

### New Capabilities

- `agent-memory`: what a memory is, where it may come from, how it changes, how it is used, forgotten and measured.

### Modified Capabilities

None. The joins with Ask, the graph and the assistant are stated in the new capability.

## Impact

- `HaloData`: migration `v44-agent-memory` (four tables), a memory journal and Forget. `HaloCore`: the "remember that" reader, the refusal check, date rules and the prompt block. `App` and `HaloUI`: the Memory section, Ask's cards and one settings switch.
- `Evals/memory/`: a development set, a held-out set and a scorer.
- The Privacy Policy gains a paragraph when the first part ships. No new dependency, no network use, no new model.

## Out of Scope

- Turning the library into memories in bulk, learning from answers Halo wrote, and any memory no owner approved.
- Memory of secrets or health, and standing permission for the assistant to act.
- A new graph, changes to the `edge` table, typed relations found by a model (`add-graph-suggestions`), and sync between devices.
- Exporting memories. No plaintext copy is written anywhere.
