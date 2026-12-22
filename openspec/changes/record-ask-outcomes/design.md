# Design: record-ask-outcomes

Read against `develop` 52ee18610, `feature/agent-notes` 5f86dd2ac (its migration is being renamed to `v47-ask-steps`) and `feature/connected-tools` fe77a572f. D numbers of `add-agent-tools` are written "tools D8".

## Context

- `ask_step.state` allows `read`, `proposed`, `running`, `applied`, `declined` and `failed`.
- `AskSteps.settle` runs at launch. A `running` step with change sets becomes `applied`. One without them goes back to `proposed` if it holds arguments, and is deleted if not. That is right for the library, where no change set proves that nothing happened. A connected call never has a change set.
- `beginStep` stores no arguments for a call that runs without a card, and `saveStep` accepts arguments only for `proposed`. It takes a server's id but not its name or address, and it only inserts. No store call turns a waiting card into `declined`.
- Halo records which notes, meetings and memories an answer has read. Of dictations and other chats it keeps only those that the finished answer cites.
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
| `failed` | It was allowed and never left | `failed` |
| `declined` | The card was closed unsent: Don't Allow, Stop, 5 minutes without an answer, or Offline while it waited | `declined` |

The names are those of the card, except `sending`: `running` in the table belongs to library writes. While a step is `running`, two triggers let the answer live although a note it read is being changed (tools D7). A connected call must not have that effect, so it never uses `running`, `beginStep` or `endStep`. `settle` stays as it is.

### D2. One store call for each moment

| Moment | Store call | State after it |
|---|---|---|
| The card appears | `saveStep`, now also with `destination` | `proposed` |
| Allow, or a call that needs no card | `beginCall` | `sending` |
| The server answered, answered with an error, did not answer, or was never reached | `endCall` | `sent`, `refused`, `unknown`, `failed` |
| Don't Allow, Stop or 5 minutes. Also Offline, a changed tool or a removed server while the card waits | `declineCall` | `declined` |
| The next launch | `markInterruptedReplies` | `sending` becomes `unknown`, a waiting connected card `declined` |

- **`saveStep`** throws `invalidChat` when it gets a server without a destination, or a destination without a server. So every connected card can be drawn from its row in every state, also when the server is gone.
- **`beginCall(step, serverID, destination, arguments, at)`** inserts a row as `sending`, or turns a `proposed` card into `sending` only if it still is `proposed`. A second press throws `conflict`. It throws `invalidChat` when the answer is gone or erased, or when something it read was erased meanwhile (D3). It returns the row, and the request is made from that row, so what is sent is what the card showed. If it throws, nothing is sent and the card says "Nothing was sent."
- **`endCall(id, outcome)`** turns `sending` into `sent`, `refused`, `unknown` or `failed`, once. It also works on an answer that was erased meanwhile, because the outcome is still true.
- **`declineCall(id)`** turns a `proposed` row with a server into `declined` and clears its arguments, once, and returns whether it did. Allow and the 5 minutes can come at the same moment: the first one wins, and the other changes nothing. Library cards are not its business.

`beginCall` commits with `durableWrite` (`synchronous = FULL`), as a dictation does when it starts. An ordinary commit can be lost when the power fails, and then a request would have left without a trace. `endCall` is an ordinary write: if it is lost, the row still says `sending`, and the next launch makes it `unknown`, which is true.

`endCall` runs in a task that Stop does not cancel, like a library write (tools D3). A cancelled task would make the database refuse it.

**At launch,** `markInterruptedReplies` does two more things in its transaction:

- `sending` becomes `unknown`.
- `proposed` with a `server_id` becomes `declined` without its arguments. The answer that waited for that card has ended, and permission ends with Quit (tools D11). A library card keeps waiting, as today.

### D3. What the record keeps, and for how long

- `arguments`: the exact JSON that was sent (`MCPArguments.json`), in `sending`, `sent`, `refused` and `unknown`. `failed` and `declined` clear it, because nothing left.
- `destination`, a new column: the server's name, address and kind as the card showed them, from the moment the card appears. The owner can rename or remove a server later, and the record must still say where the text went, or would have gone.
- Never the token, and not the answer. The answer is already a numbered source of the reply (tools D11).

State and destination stay until the chat is erased. The text of a chat in Trash stays with it. **It goes earlier when something the answer used is erased:**

| What happens | Reached by |
|---|---|
| A dictation is erased: deleted, Erase Immediately, Empty Trash, or the end of Keep dictations (30 days unless changed) | Today only when the finished answer cites it. **New trigger** |
| Another chat is deleted, also at the end of Keep chats | Today only when cited. **New trigger** |
| A meeting is redacted, deleted or moved to Trash. Put Back does not bring the text back | The triggers there are |
| A note is deleted for good, or the version that was read leaves its History, by hand or by thinning | The triggers there are |
| A note that was read is edited, moved or put in Trash while the answer is still being written | The triggers there are |
| A note that Halo made or changed earlier in the chat is deleted for good. Its title is in the prompt | **New trigger** |
| A memory is forgotten | Today only when the answer ends with it or the text repeats its words. **New statement** in `MemoryEraser` |

Where the arguments are gone, the card of a `sent`, `refused` or `unknown` call says "What was sent has been removed from this chat." `failed` and `declined` never held any, so they say only "Nothing was sent." and "Not sent." Halo cannot take back what a server received, and the Privacy Policy says so.

**A list of what each answer has read.** `ask_reply_item_input` holds an answer's id, a kind (`dictation`, `chat` or `note`) and an item's id, and no text. It works like `ask_reply_meeting_input`, which does the same for meetings:

- `registerAskMeetingInputs` writes it. The runner and `AgentReader` already hand it every passage before the model sees it. Today it passes over dictations and chats. The runner now also gives it the notes of `changedItems`.
- A follow-up question copies the rows of the earlier answers in its prompt, as it does for meetings and memories, but leaves out items that no longer exist. Otherwise a chat with one expired dictation could never send again.
- Three delete triggers clear the arguments of every step of an answer that lists the item. They also decline a waiting library card, which would otherwise keep the words of an uncited dictation in the same way.
- **Erased between reading and sending.** An answer that read a note or a meeting ends when that is erased. One that read a dictation goes on, and could still send its words after the trigger has run. So `beginCall`, and `saveStep` when it stores arguments, throw `invalidChat` when a listed item is gone.
- **Forget** ends the answers that a fact can have shaped, but of a preference only those that repeat it, and it erases single messages of chats that stay. So before it deletes the memory, `MemoryEraser.erase` also clears the arguments of every answer that had the memory in its prompt (`ask_reply_memory`) or lists a chat with an erased message. This clears more than it must, which is the safe side.
- A tool of a later slice that puts other text into the prompt adds its item here first.

**What this does not reach.** The answer's own words stay when a dictation is erased, as today, and a later call can send them from there. An answer from before the migration listed only what it cited. The name of a folder or a tag stays in a sent text after the folder or tag is deleted.

**A branched chat** gets a copy of finished calls with their arguments, because its answer shows the same card. The answer's list is copied too, so an erasure reaches both. A `sending` row is copied as `unknown`: the copied answer is a stopped one, the request may have left, and D4 must hold in the new chat as well.

**The smaller version,** if the owner does not want the text kept or the tests of tasks 1.4 and 1.4a cannot be met: `endCall` and the launch rule clear `arguments`. The card shows the text until the chat is closed, and later "Halo does not keep what was sent." State and destination stay. The table and its triggers are then left out. A call that ran without asking could no longer be looked up later, and after a crash the owner would have to check the server without knowing what was sent.

**Rejected.** A list per call instead of per answer: the words can come from an earlier answer in the chat, so each call would have to collect the same chain again. Ending the whole answer when a dictation it read is erased, as for meetings: with the default setting, answers about dictations would go blank after 30 days.

### D4. After an unknown outcome, ask first

`MCPGrants.need` gets one more argument, `lastCallUnknown`. When it is true, a call that would run without asking shows the card with Allow Once and Don't Allow, under the line "An earlier call may have worked."

**The rule:** among the calls of that tool, of that server, in that chat, whose state is `sent`, `refused` or `unknown`, the newest is `unknown`. `declined`, `failed` and a card that waits do not count, because in them nothing reached the server. So Don't Allow, or a try that never left, does not end the rule. It ends when the owner has allowed one more call and the server answered it, also with an error.

The newest is the row that was added last (`rowid`), not the one with the latest time, because the Mac's clock can be set back. The rule is read from the table, so it survives a quit. It covers the model trying again within the answer, a later question, and Retry.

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
PRAGMA legacy_alter_table = ON;
ALTER TABLE ask_step_new RENAME TO ask_step;
PRAGMA legacy_alter_table = OFF;
CREATE INDEX ask_step_turn ON ask_step (turn_id);
CREATE INDEX ask_step_item ON ask_step (item_kind, item_id);

CREATE TABLE ask_reply_item_input (
  reply_id TEXT NOT NULL REFERENCES ask_reply(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('dictation','chat','note')),
  item_id TEXT NOT NULL,
  PRIMARY KEY (reply_id, kind, item_id)
) WITHOUT ROWID;
CREATE INDEX ask_item_input_item ON ask_reply_item_input (kind, item_id);
INSERT OR IGNORE INTO ask_reply_item_input
SELECT reply_id, kind, item_id FROM ask_source WHERE kind IN ('dictation','chat') AND excerpt_removed = 0;

CREATE TRIGGER ask_step_dictation_input_erased AFTER DELETE ON dictation BEGIN
  UPDATE ask_step SET arguments = NULL,
    state = CASE WHEN state IN ('proposed','running') THEN 'declined' ELSE state END
  WHERE arguments IS NOT NULL AND reply_id IN (
    SELECT reply_id FROM ask_reply_item_input WHERE kind = 'dictation' AND item_id = old.id);
END;
-- The same for a chat (ask_step_chat_input_erased, on ask_conversation) and a note (ask_step_note_input_erased).
```

**The two PRAGMA lines are needed.** Nine triggers on other tables name `ask_step`. While the table is gone, SQLite refuses the rename with "error in trigger ask_step_reply_erased: no such table: main.ask_step". Apple's SQLite hides this, because it has the old behavior on by default. The app's SQLCipher build does not: neither its compile settings nor its default flags turn it on.

**Tried on 2026-12-21** in memory, on a schema made from all 45 migrations of `feature/agent-notes`, with SQLite 3.54.1 as it is built by default and with Apple's 3.54.0. Both gave the same results:

- Every row, both indexes and all 110 triggers came through unchanged, and three triggers were added. The foreign key and integrity checks passed. Without the PRAGMA lines, 3.54.1 stopped at the rename.
- A dictation that was read and sent but not cited: before the change its words stayed after it was erased. With the change the arguments were cleared, and state and destination stayed. The same held for a follow-up question, a branched copy, another chat, and the title of a note Halo had changed. Another answer's call was left alone.
- A dictation erased between reading and sending was found by the check of `beginCall`. The next question in that old chat was not blocked.
- A meeting moved to Trash cleared the arguments. So did deleting a note, removing the version that was read, and editing the note while the answer was being written. Editing it, or moving it to Trash, after the answer was finished did not. The statement for Forget reached an answer that had the memory in its prompt and one that had read the chat, and left a third alone.
- `declineCall` and `beginCall` on one card: whichever came first won, and the second changed no row.
- With the launch rule of D2, `sending` became `unknown` and kept its arguments, a waiting connected card was declined and kept its destination, and a waiting library card stayed.
- D4's query was true for unknown alone, unknown then declined, unknown then failed, and sent then unknown. It was false for unknown then sent, and unknown then refused.
- `endCall`'s update worked on an erased answer, once and not twice. Deleting the chat removed all rows of both tables.
- Before the change, the two calls that a quit cuts off ended as section Why of the proposal says.

The app's own library is SQLCipher 4.20.0, which is SQLite 3.54.1. The migration test there is task 1.1.

The constraint has a name now, so the next state is an in-place change. If `feature/agent-notes` touches its migration again before it merges, naming the constraint there would save this rebuild and its PRAGMA lines. That is an offer, not a request to hold the branch.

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

- **A rebuild of a table that triggers use.** Tried above. The migration test repeats it on the app's own SQLite, from a library with rows in every state. A test with the system's SQLite proves nothing here.
- **A way into the prompt that nobody lists.** Then the words of an erased item would stay in a sent text. Task 1.4a sends one marked word from every kind of item through the real runner and looks for it after each erasure. The smaller version of D3 is the way out.
- **Text that goes sooner than a person expects.** A card can lose its text after 30 days, or when a meeting goes to Trash. The card says that it was removed, and the Privacy Policy names the reasons.
- **The durable commit adds time before each send.** It has not been measured for this table. It comes once per connected call, beside a network request of far longer. Task 1.2 measures it.
- **More questions after an unknown call.** With a server that often drops the connection, each next call asks. That is the point. It stops at the first answer.
- **Two places that must agree:** the table's states and `MCPSendCard.State`. A test maps every one.

## Open questions

The owner decision is in `proposal.md`, with its default and with what happens if the tests do not pass. There is no other.
