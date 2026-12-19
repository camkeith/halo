# Tasks: add-agent-memory

Nothing here has run. Each task names what it needs and how it is checked. "Merged" means in the release branch. Parts 1 and 2 do not need the assistant. Tests use invented data, temporary libraries and no network. Model and speed runs wait for a quiet Mac the lead schedules.

Merge order: `semantic-search` (v41) and `small-requests` (v43) before 1.2. `v44-agent-memory` is registered after both.

## 1. Part 1: told memories in today's Ask

- [ ] 1.1 Write the development and held-out sets and the scorer in `Evals/memory/` (D10), and record the held-out SHA-256 values in `design.md`, before any ranking or wording rule exists. Needs: nothing. Verify: `python3 -B -m unittest discover -s Evals/memory` rejects missing, extra and changed questions; the commit is older than 1.6's first.
- [ ] 1.2 Add migration v44 with its tables, checks and triggers. Needs: v41 and v43 merged. Verify: `swift test --package-path Packages/HaloData --filter 'MigrationTests|MemoryStoreTests'` upgrades an empty and a filled library, opens it twice, and shows that a preference with another author or label and an edit to a saved row are refused.
- [ ] 1.3 Save, change, correct, end, join duplicates, Undo and as-of reads (D3). Needs: 1.2. Verify: `MemoryStoreTests` covers each row of D3's table, unknown dates, ranges, two open facts, a day at a clock change, and journal rows that hold no words.
- [ ] 1.4 Forget, and what follows a source through Trash, Put Back, erasing, redaction, expiry and thinning (D6). Needs: 1.3. Verify: `MemoryForgetTests` finds the token before Forget and nowhere after it in tables, decrypted pages, free pages, the log and other files; also a reply in progress, a copied chat, an edited turn and an uncited use.
- [ ] 1.5 "Remember that", the pasted-text flag in the composer, the refusal check and Remember… on a selection (D2, D4). Needs: 1.3. Verify: `MemoryCommandTests` and `MemoryRefusalTests` in `HaloCore`, and an Ask test that counts zero model calls; cases for a transcript, an import, a paste, a drop and a Service.
- [ ] 1.6 Give Ask the instruction block and matching facts inside the passage budget, with citations, behind one off flag (D5). Needs: 1.2, 1.3 and search by meaning merged. Verify: `AskMemoryTests` checks caps, equal total prompt size, escaped markup, dates, Use memory off, and that the flag off gives a byte-identical prompt.
- [ ] 1.7 The Memory section, the switch in Settings › Ask and the citation card (D7). Needs: 1.3 to 1.5. Verify: snapshot entries for empty, full, detail, history, edit, forget question, limit, off and not-passed states in light and dark with `make snapshots ONLY=memory`; keyboard and VoiceOver labels in tests; a live VoiceOver check by the owner.
- [ ] 1.8 File memories under people and companies, list them on People pages, save a dated workplace as an edge, and follow merge and Forget of a person. Needs: `ship-graph` merged; Part 1 can ship without it, with every memory in one list. Verify: `MemoryPeopleTests` covers merge, separate, a forgotten person and no second copy of a workplace.
- [ ] 1.9 Score the held-out set once, arms A to D, for each default model, with the delay. Needs: 1.1 to 1.7, installed models, a quiet Mac. Verify: the report in `Evals/memory/` has all 150 questions per arm and a pass or fail for each rule of D10. A failed or missing rule keeps memory hidden.
- [ ] 1.10 Turn it on for the models that passed: the registry line, README.md, CLAUDE.md, package guides, DESIGN.md and the Privacy Policy with its app copy. Needs: 1.9 passed, O1, O2, O4 and O5 settled or their defaults kept. Verify: `make lint`, `make build`, `make smoke`, `make test`, `make docs-check`, and an independent review of 1.4.

## 2. Part 2: suggestions

- [ ] 2.1 Build the held-out passages for suggestions and commit them first. Needs: 1.1. Verify: the scorer rejects an incomplete run.
- [ ] 2.2 The daily pass with its own migration for text already read, the quote check and the refusal check (D4). Needs: 1.10. Verify: `MemorySuggestionTests` with a fake model covers the window cap, AC, idle, meeting, key-down, 8 GB, unchanged text, other labels, and a forgotten fact that is not proposed again from the same text.
- [ ] 2.3 Waiting rows with Remember and Don't Remember, and Suggest memories in Settings › Ask. Needs: 2.2. Verify: snapshots, and a test that a waiting fact is in no prompt.
- [ ] 2.4 Measure precision and time per model, and `make g0` with the pass as the load. Needs: 2.2, a quiet Mac; base-chip numbers need a base-chip Mac. Verify: D10's second gate, recorded per model. Models without a pass show no switch.

## 3. Part 3: the assistant

- [ ] 3.1 Register `find_memories` and `remember`, and put accept, Forget and the switch on the list of things no tool may do. Needs: 1.10 and `add-agent` 2.1, 2.2, 2.3, 3.2, 3.3 and 3.4. Verify: `AgentToolCoverageTests` and `AgentA1Tests` with one exact result and one Undo case for `remember`; limits, cursors and stale cursors.
- [ ] 3.2 Join the taint latch and `intent_ref`: a memory never grounds an action. Needs: 3.1 and `add-agent` 4.3. Verify: `AgentA2Tests` with planted memories, accepted facts from calls, and edited ones; zero unapproved writes.
- [ ] 3.3 Score the assistant on a new held-out set with more questions of several steps. Needs: 3.1, `add-context-retrieval` and `add-knowledge-graph` readers merged, a quiet Mac. Verify: more right answers than Part 1 on several steps, no type worse by more than one question, and the added seconds per extra tool step.
