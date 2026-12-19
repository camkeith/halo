# Proposal: add-agent-memory

## Why

Halo keeps what the owner wrote and said, but it cannot be told something once and use it later. Ask searches passages. It has no place for "I prefer short answers", and no record that a fact changed in October.

The owner approved a memory that can be seen, corrected and forgotten, that keeps its sources and dates, and that has to beat plain search before it may affect an answer.

## What Changes

1. **Memories.** A memory is one sentence of at most 280 characters, a fact or a preference, with its source and its dates. It lives in one place. The notes, calls and dictations stay as they are.
2. **Told, not guessed.** A memory exists only because the owner said "remember that", typed it, or chose Remember on a passage. When a request is not clear, Halo shows a Save card and never claims that it saved.
3. **Whose words.** Halo stores where each part of an Ask message came from. Only words the owner typed or dictated can change how Halo answers, and only after Save on a card that shows the exact sentence.
4. **Versions.** A change adds a version and closes the old one. "What was true in October" reads the versions.
5. **Forget.** It erases every version and what Halo made from it, after saying how many answers will be cleared. It offers to erase the dictation that spoke it, and names the owner's items that still say it.
6. **Ask** reads memories beside its passages and cites them. Below 48 GB the prompt is no longer than today's. A fact is added only when it clearly matches the question.
7. **A Memory section** in the sidebar, and one switch that turns memory off.
8. **A measured gate.** Nothing is shown and no answer changes until memory beats word and meaning search on 680 held-out questions written by a different agent.

Nothing ships from this commit. It holds the design and the simulation behind the gate.

## Capabilities

### New Capabilities

- `agent-memory`: what a memory is, where it may come from, how it changes, how it is used, forgotten and measured.

### Modified Capabilities

None. The joins with Ask are stated in the new capability.

## Impact

- `HaloData`: migration `v44-agent-memory` (four tables, two columns, nine triggers), a memory journal and Forget. One table, `agent_input_span`, is shared with `add-agent`.
- `HaloCore`: the "remember that" reader, the refusal check, date rules and the prompt block. `App` and `HaloUI`: message origins in the composer, the Memory section, Ask's cards and one settings switch.
- `Evals/memory/`: a development set, a held-out set, a scorer and the gate simulation.
- The Privacy Policy gains a paragraph when it ships. No new dependency, no network use, no new model, no background work.

## Out of Scope

- Facts a model suggests, and the assistant's memory tools. Each is a later change (design D10).
- Memory vectors, filing memories under people, graph edges made from memories, and "Still true?" reminders.
- Turning the library into memories in bulk, or learning from answers Halo wrote.
- Memory of secrets or of other people's health, and standing permission for the assistant to act.
- Sync between devices, and exporting memories. No plaintext copy is written anywhere.
