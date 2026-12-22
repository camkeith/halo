# Design: record-ask-outcomes

Read against `develop` 52ee18610, `feature/agent-notes` 5f86dd2ac (its migration is being renamed to `v47-ask-steps`) and `feature/connected-tools` fe77a572f. D numbers of `add-agent-tools` are written "tools D8".

## Context

- `ask_step.state` allows `read`, `proposed`, `running`, `applied`, `declined` and `failed`.
- `AskSteps.settle` runs at launch. A `running` step with change sets becomes `applied`. One without them goes back to `proposed` if it holds arguments, and is deleted if not. That is right for the library, where no change set proves that nothing happened. A connected call never has a change set.
- `beginStep` stores no arguments for a call that runs without a card, and `saveStep` accepts arguments only for `proposed`.
- `MCPSendCard.State` already knows `waiting`, `running`, `sent`, `refused`, `unknown`, `failed` and `declined`. Only the library does not.
- `MCPCallError.Reach` already says whether a failed call never left, was answered, or is unknown.

## Decisions

### D1. A connected call has its own states

| State in `ask_step` | Meaning | Card |
|---|---|---|
| `proposed` | Waits for the owner | `waiting` |
| `sending` | Recorded. The request may have left | `running` |
| `sent` | The server answered | `sent` |
| `refused` | The server answered with an error | `refused` |
| `unknown` | It left, or may have, and no answer came | `unknown` |
| `failed` | It never left | `failed` |
| `declined` | Don't Allow, Stop or 5 minutes without an answer | `declined` |

The names are those of the card, except `sending`: `running` in the table belongs to library writes. While a step is `running`, two triggers let the answer live although a note it read is being changed (tools D7). A connected call must not have that effect, so it never uses `running`, `beginStep` or `endStep`. `settle` stays as it is.

### D2. Written before it leaves

Two store calls, in `AskStep.swift`:

- **`beginCall(step, serverID, destination, arguments, at)`** inserts a row as `sending`, or turns a `proposed` card into `sending` only if it still is `proposed`. A second press throws `conflict`. It throws `invalidChat` when the answer is gone or erased. The request is handed to the connection only after this returns. If it throws, nothing is sent and the card says "Nothing was sent."
- **`endCall(id, outcome)`** turns `sending` into `sent`, `refused`, `unknown` or `failed`, once. It also works on an answer that was erased meanwhile, because the outcome is still true.

`beginCall` commits with `durableWrite` (`synchronous = FULL`), as a dictation does when it starts. An ordinary commit can be lost when the power fails, and then a request would have left without a trace. `endCall` is an ordinary write: if it is lost, the row still says `sending`, and the next launch makes it `unknown`, which is true.

`endCall` runs in a task that Stop does not cancel, like a library write (tools D3). A cancelled task would make the database refuse it.

**At launch,** `markInterruptedReplies` does two more things in its transaction:

- `sending` becomes `unknown`.
- `proposed` with a `server_id` becomes `declined` without its arguments. The answer that waited for that card has ended, and permission ends with Quit (tools D11). A library card keeps waiting, as today.

### D3. What the record keeps

- `arguments`: the exact JSON that was sent (`MCPArguments.json`), in `sending`, `sent`, `refused` and `unknown`. `failed` and `declined` clear it, because nothing left.
- `destination`, a new column: the server's name, address and kind as the card showed them. The owner can rename or remove a server later, and the record must still say where the text went.
- Never the token, and not the answer. The answer is already a numbered source of the reply (tools D11).

The record goes with its chat. The triggers that clear a waiting card already clear any row with arguments and leave these states alone, so Redact and Delete Now need no new trigger. Forget does the same in `MemoryEraser`. The card then says "What was sent has been removed from this chat." Halo cannot take back what a server received, and the Privacy Policy says so.

A branched chat gets a copy of finished calls with their arguments, because its answer shows the same card. Its rows belong to the copied answer, whose inputs are copied too, so an erasure reaches both. A `sending` row is not copied.

**The smaller version, if the owner does not want the text kept:** `endCall` clears `arguments`. The card shows the text until the chat is closed, and later "Halo does not keep what was sent." State and destination stay. That is one line in `endCall` and one in the spec.

### D4. After an unknown outcome, ask first

`MCPGrants.need` gets one more argument, `lastCallUnknown`. When it is true, a call that would run without asking shows the card with Allow Once and Don't Allow, under the line "An earlier call may have worked."

It is true when the latest finished call of that tool of that server in the chat is `unknown`. It is read from the table, so it survives a quit. It ends when the owner has allowed one more call and the server answered. This covers the model trying again within the answer, a later question, and Retry.

Halo does not compare arguments. A model that tries again often words them differently, so a comparison would miss the case that matters.

### D5. The migration rebuilds the table

SQLite can replace a CHECK in place only when it has a name, and this one has none. So the migration makes the table again, as `v9-dictionary-snippet-trash` did for two others:

```sql
CREATE TABLE ask_step_new (
  id TEXT PRIMARY KEY NOT NULL,
  reply_id TEXT NOT NULL REFERENCES ask_reply(id) ON DELETE CASCADE,
  ordinal INTEGER NOT NULL,
  turn_id TEXT NOT NULL,
  tool TEXT NOT NULL,
  server_id TEXT,
  state TEXT NOT NULL CONSTRAINT ask_step_state CHECK (state IN (
    'read','proposed','running','applied','declined','failed','sending','sent','refused','unknown')),
  item_kind TEXT,
  item_id TEXT,
  item_count INTEGER NOT NULL DEFAULT 1,
  arguments TEXT,
  destination TEXT CHECK (destination IS NULL OR json_valid(destination)),
  created_at TEXT NOT NULL,
  UNIQUE (reply_id, ordinal)
);
INSERT INTO ask_step_new
  (id, reply_id, ordinal, turn_id, tool, server_id, state, item_kind, item_id, item_count, arguments, created_at)
SELECT id, reply_id, ordinal, turn_id, tool, server_id, state, item_kind, item_id, item_count, arguments, created_at
FROM ask_step;
DROP TABLE ask_step;
ALTER TABLE ask_step_new RENAME TO ask_step;
CREATE INDEX ask_step_turn ON ask_step (turn_id);
CREATE INDEX ask_step_item ON ask_step (item_kind, item_id);
```

**Tried on 2026-12-21** with Python's SQLite 3.54.0 in memory, on a schema made from all 45 migrations of `feature/agent-notes`:

- Every row, both indexes and all 110 triggers came through unchanged. The foreign key and integrity checks passed.
- With the launch rule of D2, `sending` became `unknown` and kept its arguments, a waiting connected card was declined, and a waiting library card stayed.
- Purging a note that an answer had read cleared the arguments of its sent call and of the branched copy, kept state and destination, and left another answer's call alone.
- `endCall`'s update worked on an erased answer, once and not twice. Deleting the chat removed all rows.
- Before the change, the same two calls ended as section Why of the proposal says.

The app's own library is SQLCipher 4.20.0, which is SQLite 3.54.1. The migration test there is task 1.1.

The constraint has a name now, so the next state is an in-place change. If `feature/agent-notes` touches its migration again before it merges, naming the constraint there would save this rebuild. That is an offer, not a request to hold the branch.

**Rejected.** A second table for connected calls would need its own copies of seven triggers and a shared order with the other steps. A column beside `state` would still need a value of `state` that `settle` and the triggers do not act on.

### D6. "Nothing was changed in your library."

The app writes this line. The model has no part in it.

- While it answers, `AskRunner` notes whether the model called a tool that changes the library, whatever came of it: wrong arguments, an unknown item, a title that is taken, changes turned off, a failed write. A call that nobody could read counts too when change tools were offered.
- `finishReply` stores `changed_nothing = 1` when that is so and the reply has no step in `applied` or `proposed`. It checks this in the same transaction that saves the answer.
- The line stands under the answer, in the place of the change cards, in secondary ink. VoiceOver reads it after the answer. It appears when the answer is finished, not while it is written.
- It says "in your library", because a connected tool may have changed something elsewhere.

**Why a flag and not a `failed` row for each try.** Every row that is not a read is drawn as a card. A model that got its first call wrong and its second right would show a failed card beside the good one.

**What it does not catch.** A model that calls no tool and writes "Done, I added it" gets no line. The app cannot know that a change was asked for without reading the owner's words, and tools D6 rules that out so that the rules work in every language. A line under every plain answer would soon be ignored. The bar of tools D17 (at most 1 false claim in 60) decides whether a model gets write tools at all, and task 2.4 makes that test count the two cases apart.

This differs from NOCA on purpose. There a model judges whether the evidence is enough. Here the app compares with its own journal.

### D7. Order and switches

- Slice 1 must be merged before `ConnectedToolsOffer.isEnabled` becomes true. It can be commits on `feature/connected-tools` or a branch of its own before task 5.5 is wired. It is in no hurry and holds up no merge.
- Slice 2 must be merged before the first model is listed in `AgentOffer.writers`.
- Migrations are registered last, with the next free number at the merge, one per slice: `ask-calls` and `ask-changed-nothing`.

## Risks

- **A rebuild of a table that triggers use.** Tried above. The migration test repeats it on the app's own SQLite, from a library with rows in every state.
- **The durable commit adds time before each send.** It has not been measured for this table. It comes once per connected call, beside a network request of far longer. Task 1.2 measures it.
- **More questions after an unknown call.** With a server that often drops the connection, each next call asks. That is the point. It stops at the first answer.
- **Two places that must agree:** the table's states and `MCPSendCard.State`. A test maps every one.

## Open questions

The owner decision is in `proposal.md`, with its default. There is no other.
