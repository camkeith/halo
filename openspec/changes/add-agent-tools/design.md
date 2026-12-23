# Design: add-agent-tools

Read at commit 3b5e97e42 (`next-base`), with `feature/engine-qwen4` and `feature/add-agent-memory` beside it. Line numbers are from 3b5e97e42.

## Context

What exists and is reused:

| Need | Already there |
|---|---|
| A run per chat with Stop, follow-ups, admission, 1 s text flush, unwritten replies | `App/Ask/AskRunner.swift`, `answer(...)` from about line 884 |
| Evidence with numbered passages and checked citations | `App/Ask/AskRetriever.swift`, `AskRetrievalBindings`, `ask_source` |
| A tool loop that works on every shipped model | `GateProbes.swift` (`AskProbe`, `GateToolbox`), Debug only |
| Every write as a change set with Undo | `ChangeJournal`, `LocalStore.undoChangeSet`, `LocalStore.undoTurn(id:)` |
| Change sets with an author (`owner`, `agent`), a `turn_id` and a 12 month pin for `agent` | `v2.sql`, `ChangeJournal.insertSet` |
| Trust labels on text, and a rule that text from `agent` is never first-party by default | `TaintRuns.stored` |
| Note writes that wait for open editors, retry once and refresh the windows | `App/Notes/NotesCoordinator.swift` (`write`, `held`, `rename`) |
| Which words of a message the owner typed or dictated | `AskVersion.origins`, `agent_input_span` (`add-agent-memory` D4) |
| A line difference and its view | `LineDiff` (HaloData), `DiffView` (HaloUI) |
| A fail-closed network gate with Offline, and a keychain item per secret | `ModelEgressPolicy`, `AskWebKeychain`, `AskWebHTTPTransport` |

The gate scores on `feature/engine-qwen4` are 29 or 30 of 30 tool tasks on Qwen3.5-4B, Qwen4-35B-A3B and Qwen3.6-35B-A3B, and 27 of 30 on Qwen3.5-9B, so native tool calls are usable on every tier.

## Decisions

### D1. Write it again on today's Ask. Do not merge the old branches

`feature/add-agent` is 837 commits behind with 2 of 25 tasks done. Its `AgentRunner` is a second copy of today's `AskRunner`, which has since gained Stop, queueing, erasure and web rules. Bringing it up to date would cost more than the loop in D3, which is about 150 lines.

| Old part | Decision |
|---|---|
| `AgentRunner`, `AgentIntent`, proposals, `AgentDestinationGrants`, `AgentRecipient` | Dropped. D3, D6 and D7 replace them |
| `AgentSchema`, `BoundedJSON`, the `swift-json-schema` package | Dropped. Halo's own tools have flat arguments, and the 20 line check in `GateToolbox` covers them. No dependency |
| `AgentDateResolver` | Dropped. `HaloCore/Dates/DateResolver.swift` does it |
| `AgentText`, `AgentTaint` | Dropped. `agent_input_span` and `TaintLabel` hold this now |
| `Packages/HaloAgent` | Dropped. Tool definitions and rules are small and pure, so they live in `HaloCore/Agent/`; running them needs the app |
| The control token filter in `TokenizerBridge.renderAgentMessages` (about 37 lines) with its tests | Ported (D2) |
| `OwnerCommandInventory` | Its idea and list are ported as a test (D9) |
| `feature/add-mcp-host` (documents only) | Its security rules are kept in short form (D11 to D13). Router, catalog, installer, child ledger and config import are dropped |

### D2. The language model contract learns tools

In `HaloCore/LLM/LLMContract.swift`:

```swift
public struct LLMTool: Codable, Hashable, Sendable { name, description, parameters: String }  // JSON Schema text, key order kept
public struct LLMToolCall: Codable, Hashable, Sendable { name, arguments: String }             // JSON object text
LLMMessage.Role.tool
LLMMessage.calls: [LLMToolCall]? // calls that Halo read in an earlier reply of this run
LLMRequest.tools: [LLMTool]?     // nil: today's behavior, byte for byte
LLMResult.calls: [LLMToolCall], LLMResult.malformedCalls: Int
```

- The service reads Qwen's dialect, and only for a model whose own chat template teaches it (`ToolCallFormat.prompted(in:)`). Halo finds the calls and mlx-swift-lm's `ToolCallProcessor` reads each one (see "Decided after the audits"). Parser and `GateToolbox.validate` move out of `#if DEBUG` into `ToolCalls.swift`, so the gate scores the code that ships.
- Only text outside a call is streamed. A call in a closed code span or fence is a quotation, so it is text.
- **Control tokens.** A note that contains `<|im_end|>` or `<tool_call>` is encoded today as those tokens, so stored text could end its own message or forge a call. With tools this matters. `TokenizerBridge` replaces every added token of `tokenizer.json` and the call grammar strings with `[control token]` in every message content, and in the names and values of `calls` and of the tool schemas. Nothing is exempt: the chat template writes the marks around an earlier call.
- A template without a tool dialect makes `LLMRequest.tools` an error, `toolsUnsupported`. `AskRunner` then answers as it does today, and Settings › Models says "Answers only" for that model. No prompt tricks stand in for native calls.

### D3. The loop lives in `AskRunner.answer`

Evidence-first stays: the search before the model runs is unchanged, so a plain question needs no tool call and costs one generation as today.

```
messages = today's prompt + tool rules
repeat, at most 6 times:
    result = stream(request with tools)      // the last round has no tools
    if result has no calls: finish with result.text
    for each call, in order:
        check Stop; validate; gate (D6); run or propose; save the step
        append the call and its result to messages
```

- Six rounds. The gate's tasks need at most 4, and the old plan's 8 would be most of a minute on the smallest model.
- A round that calls tools shows its status line, not its text. The saved answer is the text of the last round.
- `maxTokens` is 2,048 in a run with tools (1,024 without), because a note's text is an argument. A call cut off at the limit is malformed, and the model is told to write it in parts.
- A wrong call (unknown tool, missing argument, unknown number, stale note) returns one English sentence to the model. After 2 wrong calls in a row the next round has no tools.
- The same call with the same arguments twice in a run returns the first result again. It never writes twice.
- Stop is checked before every call. What is already done stays, with its card. Nothing runs again after a quit: a run that was cut off is saved as stopped, as today.
- The stream slot is kept between rounds, since Halo's own tools take milliseconds. It is given back while a card for a connected tool waits (D11).
- **A write that has started finishes.** Stop cancels the run's task, and a cancelled task makes GRDB throw and `NoteSession.flush` fail, which would show "not saved" for the owner's own typing. So each write runs in a fresh `Task` that is awaited and not cancelled, as the runner already does to save the final reply.
- **Cost.** Each round prefills the whole prompt again: about 1.6 s at 2,000 tokens and 7 s at 8,000 on Qwen3.5-4B. The template adds about 200 tokens as soon as any tool is present, beside the descriptions. The tool list is fixed per release and sits right after the system text, so it is one shared prefix for prompt reuse (`engine-speed`, its slice 2). Slice 1 can ship without it. Slice 2 waits for it (D17).
- **Budget.** All tool descriptions together: at most 700 tokens in slice 1 and 1,800 when slices 1 to 4 are in. A test counts them. Results: 1,200 tokens per search, 1,500 per page of an item, 4,000 in one run; past that, the oldest results become "(left out to save room)".

### D4. Numbers, not ids

Every passage and every listed item has one number in the run, continuing the passage numbers that citations use. A tool takes `"item": 3`. The app keeps the table from number to id, so the model never sees or invents an id, and `[3]` in the answer cites the same thing. Only new numbers are registered. Registering an old number again after its note changed throws `conflict`, because `AskRetrievalBindings.register` compares the stored source with the current one.

Two things have numbers without being passages: items that Halo created or changed earlier in this chat (at most 5, with title and kind), so "now rename it" works, and rows of a list.

Tools read only what Look In allows. A narrowed Look In narrows them too.

### D5. The tools

Fifteen built-in tools in all. Every argument is a string, an integer, a string from a fixed list, or an array of these.

| Tool | Arguments | Slice |
|---|---|---|
| `search_library` | `words`, `kind?` | 1 |
| `open_item` | `item`, `page?` | 1 |
| `list_items` | `kind` (notes, meetings, dictations, folders; from slice 3 also action items and people), `folder?`, `when?` | 1 |
| `create_note` | `title`, `text`, `folder?` | 1 |
| `add_to_note` | `item` or `"today"`, `text`, `heading?` | 1 |
| `edit_note` | `item`, `find`, `replace` | 2 |
| `rename` | `item` (a note) or `folder`, `name` | 2 |
| `move_notes` | `items`, `folder` (created when new; empty for none) | 2 |
| `tag_notes` | `items`, `add?`, `remove?` | 2 |
| `move_to_trash` | `items` | 2 |
| `change_action_item` | `item`, `text?`, `owner?`, `due?`, `status?` | 3 |
| `save_person` | `name`, `other_name?`, `company?`, `kind` (person, company) | 3 |
| `save_word` | `word`, `heard_as?`, `replaced_text?` (for a snippet) | 3 |
| `find_memories` | `words` | 4 |
| `offer_to_remember` | `words` | 4 |

- `when` is a phrase ("last week") that `DateResolver` reads. A phrase it cannot read returns an error, never a guess.
- `edit_note` replaces one exact passage that occurs once, like an editor's find and replace. Zero or several matches return an error that says how many. It never rewrites a whole note, so a small model cannot drop the rest of it.
- `open_item` returns the note's text, a meeting's summary and then its transcript, or a dictation, 1,500 tokens a page, as a numbered source with its trust label.
- A row of `list_items` carries a label too. A meeting's title can come from an invitation and an imported note's title from its file (`TaintRuns.title`), so such rows mark the run like a passage does.
- A new to-do goes into a note as a checkbox (`- [ ] `) through `add_to_note`. Standalone action items do not exist in the library: `ActionItemRecord` is a line of a meeting's summary.
- Two notes may not share a title (`StoreError.titleTaken`). The model is told which item has it and can add to that one.

### D6. What runs at once, and what waits

The owner's rule is Undo instead of questions. The one exception is text the owner did not write.

**The run is marked as having read outside text** when the prompt or a tool result holds any passage, attachment, part of the message (`AskInputSpan.Origin.outside`, or no mark), or earlier answer whose label is not first-party, or any result of a connected tool. Once marked it stays marked for that run. The label of an answer is saved in `ask_reply.taint`, so the next message knows it; no label means third-party.

| Kind of change | Not marked | Marked |
|---|---|---|
| Adds: new note, add to a note, new folder by `move_notes` | At once | At once |
| Changes or removes: edit, rename, move, tag, Trash, action items, people, words and snippets | At once | At once when the owner named it, else a card |
| Remember | Always the Save card | Always the Save card |
| A connected tool | Per tool (D11) | A card for every call |

**"The owner named it"** is decided by the app and not by the model: the target's current name (note title, folder name, person, action item text) occurs in words the owner typed or dictated in this chat, compared as titles are (`TitleKey`: case and spaces folded, accents kept, so "Reunion" does not name "Réunion"); or the target is something Halo created or changed earlier in this chat, other than a note that an answer with outside text only added to; or the message names it with @ or Ask About This (D15). A new name, a person's name, a word and a snippet must occur in those words too (which of them also without outside text: "Decided while building slices 2, 3 and 4"). Names match whole words; in scripts without spaces, any position counts. No verbs are read, so it works in every language.

**What this rule does not stop.** When the owner names an item for one thing ("summarize Harbor plan and yesterday's call"), an order in the call about that same item passes the rule. The owner's rule of December 2 (synthesis D13 and D31) accepts this: named targets run, with a card, Undo and Trash. The plan and the Privacy Policy must not claim more. The injection set has 10 such cases and a bar of its own (D17).

Adding is allowed after outside text because it destroys nothing, is labelled, shows a card and has Undo. The old plan asked the model for the owner's intent with each write; a check that a 4B model fills in is not a check.

**The card** holds the frozen call: the items, where the journal stood, and the new text. It shows all of it: the sentence has the names, and its Changes have every text that Do It would write. The reply does not wait for it. The model is told "Waiting for the owner" and finishes. **Do It** runs exactly the frozen call, also after a restart. If the item changed since, nothing runs and the card says "This changed since. Ask again." **Not Now** closes it. At most one open card per kind of change and 3 in one reply; further calls return an error to the model.

At most 50 items in one call. A change to several items is one card with the count and the names, and one Undo.

### D7. One place marks a change as Halo's

Most writers in `HaloData` record `author: .owner` and no turn (folders, tags, Trash, meetings, summaries, people). Adding parameters to about 20 functions would touch every one of them.

Every write passes through `LocalStore.write(_:)` (`LocalStore.swift:2779`). This change adds a task-local value there:

```swift
/// Set only around one store call of one tool. `write` then marks the change sets that this transaction adds and saves
/// the step in the same transaction.
@TaskLocal static var stepWrite: AskStepWrite?
```

`write` copies the value into a constant before it calls `pool.write`, because GRDB runs the closure on its own queue, where a task-local value is not set. Inside the transaction it reads `MAX(seq)` before the closure, and after it sets `turn_id`, `author` and `pin_until` on the newer sets and turns the step's row from `running` to `applied`. Change and card therefore commit together or not at all, and the existing writers stay as they are. A write that adds no change set (`trashDictations` first settles open journals) leaves the row as it is. A tool that needs several writes, such as a new folder and the notes in it, saves the step with the first and extends it with the next, so a failure in between leaves a card with Undo for the part that happened.

**The `running` row comes first, and it is what keeps the answer alive.** Today a trigger (`ask_retrieval_note_changed`, v25) blanks a running answer and marks it erased when a note it has read is edited, moved or trashed. A second one (`ask_retrieval_chunk_deleted`) does the same to any answer, finished or not, when a meeting it has read goes to Trash. Ask changes mostly notes it has just read, so without a change every such request would end as an empty, stopped answer. So:

1. Before the editors are saved, a transaction of its own writes the step as `running`. If the reply is gone or erased, this fails and nothing else happens. Do It turns `proposed` into `running` with a compare-and-set, so a second press does nothing.
2. The two triggers are created again with one more condition: they skip a reply that has a `running` step. Their other effects stay. Another chat's running answer that read the same note still ends, as it does today when the owner edits the note.
3. The change turns the row to `applied`. A second store call in the same step sets `running` and then `applied` again inside its own transaction.
4. If nothing was written, the row is deleted, or goes back to `proposed` when it still has arguments. `markInterruptedReplies` does the same at launch for a row that a crash left.

What the answer has read stays recorded (`ask_reply_retrieval_input`, `ask_reply_meeting_input`), so a later Delete Now or Redact still erases it. The triggers and this order were tried on an in-memory SQLite database built from the migrations (see Review).

Four more rules, each with a test:

- **It wraps the store call only.** `NotesCoordinator.held` first saves what the owner typed in an open editor. Set too early, the owner's own words would be marked as Halo's.
- **It closes when the call returns.** `Task {}` inherits task-local values, so a later write from a task started inside the call must not be marked. `AskStepWrite` is a small class with a closed flag.
- **`turn_id` is the step's id**, not the reply's. A step can make several sets (a person, a company and where they work). One Undo undoes one card, and Undo All walks the steps of the reply, newest first.
- **Undo goes through `NotesCoordinator`,** like every other write to a note: a new `undoStep(_:)` holds the editors of the notes in the step, calls the store and reloads them. A direct `store.undoTurn` would leave an open editor on the old text.

**Undo of a created note.** The journal's Undo of a `created-note` set reverts its title and text. It does not move the note to Trash, so it would leave an empty note without a title. `LocalStore.undoStep(id:at:)` therefore treats the sets of the step in one transaction, newest first:

- a `created-note` set whose note still has the last version that this step wrote: the note goes to Trash, and the set is marked `undone`;
- a `created-note` set whose note was changed since: Halo's text is taken out by the usual merge, the title stays, and the card says "Undone. Your later edits are kept." This matters for today's note, which may hold the owner's dictations by then;
- every other set: `ChangeJournal.undo`, as today.

**People keep `author = 'owner'`.** `GraphIdentityJournal` and `GraphRelationshipJournal` show a person only when `change_set.author = 'owner'` and the label is first-party. An `agent` set would make the new person invisible. This is also true to what happened: D6 lets such a change run only when the owner named it or pressed Do It. Memory is the same. Only `turn_id` is set for these.

**Labels of written text.** Text Halo adds to a note is `mixed`, or `third-party` in a marked run, never first-party. `add_to_note`'s run covers the line break it adds with its text (`AgentNoteText.Addition.inserted`, round 5): of the two line breaks around the new line, the one the store's matcher finds new (after the text when the note goes on with a line feed, else before it), so no unit of the addition takes the store's default `third-party` label. `createNote` gets an `author` parameter for the graph of links and passes these runs; `commitNotes` already does it. A rename rewrites links in other notes with the owner's label, because the new name is the owner's word or was approved.

### D8. The step table

Table `ask_step`, and the column `ask_reply.taint` (`first-party`, `mixed`, `third-party`, or NULL). The build order assigns the migration.

```sql
CREATE TABLE ask_step (
  id TEXT PRIMARY KEY NOT NULL,
  reply_id TEXT NOT NULL REFERENCES ask_reply(id) ON DELETE CASCADE,
  ordinal INTEGER NOT NULL,
  turn_id TEXT NOT NULL,           -- change_set.turn_id; a copied chat keeps the original's
  tool TEXT NOT NULL,
  server_id TEXT,                  -- a connected tool's server; NULL for Halo's own
  state TEXT NOT NULL CHECK (state IN ('read','proposed','running','applied','declined','failed')),
  item_kind TEXT, item_id TEXT,    -- what Open opens
  item_count INTEGER NOT NULL DEFAULT 1,
  arguments TEXT,                  -- only while proposed or running from a card; NULL after that
  created_at TEXT NOT NULL,
  UNIQUE (reply_id, ordinal)
);
CREATE INDEX ask_step_turn ON ask_step (turn_id);
CREATE INDEX ask_step_item ON ask_step (item_kind, item_id);
```

The same migration drops `ask_retrieval_chunk_deleted` and `ask_retrieval_note_changed` and creates them again with this condition on every `UPDATE ask_reply`, and on the `UPDATE ask_source` of the second one:

```sql
AND NOT EXISTS (SELECT 1 FROM ask_step WHERE ask_step.reply_id = ask_reply.id AND ask_step.state = 'running')
```

- No words are stored twice. A card's text comes from the change set and the live item, so a purged note leaves "a note that was deleted". "Undone" comes from `change_set.undo_state`.
- `arguments` holds library text only while a card waits. Three triggers clear it and set `declined`: one on `ask_reply.meeting_inputs_erased` (Redact, a purged meeting or note, Forget), one on `ask_source.excerpt_removed` (a cited dictation, note or chat was erased), and one on the deletion of the note in `item_id`. Without the last two, the words of a purged note would stay in a waiting card.
- `copyReply` copies the steps of a branched chat with new ids and the same `turn_id`; waiting cards are copied as `declined`, so one card cannot run twice.
- A deleted chat takes its steps. The changes stay. A note's History still shows them, and an earlier version can be restored there while it is pinned (12 months, the journal's rule for `agent`).
- `ask_source` and `ask_reply_meeting_input` are filled for items read by tools with `registerAskMeetingInputs` before the text goes to the model, so Redact reaches those answers too. `open_item` reads a whole note without the index, so it also records the note's current `retrieval_chunk` rows in `ask_reply_retrieval_input`. Otherwise Delete Now would erase an answer that found the note by search, but not one that opened it.
- **Sources that a step moved away.** A source in Trash, or outside the chosen folder after a move, no longer resolves, and `finishReply` then throws `conflict` and the answer is not saved. Before saving, the runner leaves out the sources of items that this reply trashed, and those that `askRetrievalCitation` no longer finds. Their number stays as plain text.
- Notes Halo wrote from a meeting are kept, like notes the owner wrote, and the Redact question says so.

### D9. Nothing forgotten: the coverage test

`AgentToolCoverageTests` lists every public writer of `LocalStore` from its source and requires each to be one of: a tool, a named exception, or "not an owner's command". A writer is a public function whose body calls `write`, `writeNote` or `withWrite`. The exceptions are permanent deletion and Empty Trash, history removal, Redact, authorship (`markNoteAsOwn`), retention and settings, imports and exports, graph layout and review decisions, and Memory except the Save card. A second, shorter list is "not yet": `deleteFolder`, `renameTag`, `deleteTag`, `removeWords`, `removeSnippets`, renaming a meeting or its speakers, and renaming, merging or removing people. They are left out because each tool costs prompt room on every question, and the owner asked for editing notes and projects first. A new writer fails the test until someone decides.

### D10. Memory

`add-agent-memory` owns the store, the Save card and the rules. Its D10 names two tools. This change builds them, with one difference: its `remember` would save a fact at once when the owner asks. The exact form "Remember that …" already does that without a model, so a model that calls the tool has at best understood something less clear. `offer_to_remember` therefore only offers.

- `find_memories` returns at most 10 facts and 400 tokens with dates and trust labels, through the same `AskMemory` formatting, and records them in `ask_reply_memory` before the model reads them, so Forget finds the answer.
- `offer_to_remember` takes the owner's words. The app finds them in the current message and they must lie in parts marked typed or dictated (`origins.areOwn(in:)`). `MemoryRefusal` runs first. If the words are not found, or the memory exists already, no card appears and the model is told so. One card in a reply, and none when the message already has one from `MemoryPlan`.
- The card is the existing `AskMemoryCardView` with Save, Edit… and Not Now. Save calls `saveMemory(confirmed: true)`. `AskSession.memoryPlan(for:)` reads its plan from the message alone today; it must also return a `.card` for the range that the step holds.
- `AskMemory.recall` gives at most 5 facts and 100 or 300 tokens, and only clear matches. `find_memories` needs its own limits as parameters. The rule for the facts that every answer gets stays frozen.
- Both exist only when `MemoryOffer.isEnabled` is true and memory is on for that Mac. They do not hang off Let Ask change your library.
- A memory is never permission: its words do not count as named by the owner (D6).

### D11. Connected tools, and what a call must show

A connected tool sends text to something Halo does not control, so nothing about it is Undo. Halo never says it is read-only because the server says so.

- **Adding.** Settings › Ask › Connected tools › **Add…**: name, address, token. Nothing is contacted before **Connect**. Then Halo lists the server's tools with their descriptions. Each starts as **Ask once per chat**; the other choices are **Ask every time**, **Always allow** and **Off**.
- **The first call in a chat** shows a card under the answer: "Linear wants to run `create_issue`. This leaves your Mac." with the address, every argument in full, and **Allow in This Chat**, **Allow Once** and **Don't Allow**. The reply waits. Stop ends it. After 5 minutes without an answer the call counts as not allowed.
- **After outside text** (D6) every call shows the card with Allow Once and Don't Allow, whatever the setting. A library with meetings reaches this often. That is the price of the rule, and the reason is concrete: a sentence in a transcript must not be able to mail the library away.
- Permission is for one tool of one server in one open chat. It is in memory only, and ends with Quit, Offline, a changed tool or a removed server. A retried or branched chat starts without it.
- **Results** are third-party text, at most 1,500 tokens with a note when cut. They are numbered sources of kind `tool`. Images and links in them are not loaded. An address in a result is text.
- A failed or timed out call is never sent again by Halo. The card says "Sent. Halo does not know whether it worked." when the request left and no answer came.
- The tool's name, description and schema are stored with a SHA-256 of all three. If the server changes any of them, the tool is off until the owner looks at it.
- **Choosing tools.** Real tool lists are large: the median tool costs 183 tokens, the largest measured 9,117, and Notion's 24 tools cost 22,000 (`docs/research/gap-mcp-host-real-world.md`, section 4). A run therefore offers at most 2,000 tokens of connected tools, 12 at most: those of servers the message names first, then by shared words between the message and the tool's name and description. `icons`, `outputSchema`, `annotations` and `_meta` are never put in the prompt. One tool over 1,000 tokens is not offered, and Settings says "Too large for the model on this Mac." A vector or model-based router is not needed for that size; the same report found 38 of 41 right with 8 tools chosen.
- **Arguments.** Halo checks that the object parses, the required names are there and top-level types fit. The server checks the rest. A model can still invent an id or an address that fits the schema, which is why the card shows every argument.

### D12. The MCP client is Halo's own, about 350 lines

Halo needs five methods: `initialize`, `notifications/initialized`, `tools/list`, `tools/call` and `notifications/cancelled`, over HTTP POST with a JSON or an event stream answer, or over a program's standard input and output. This replaces the synthesis' choice (D13: the Swift SDK by revision, `mcp.json`, a child ledger, a full schema validator), so the synthesis and CLAUDE.md change in the same pull request. The Swift SDK (`modelcontextprotocol/swift-sdk`) would bring server code, sampling, roots and its own networking, which would go around `ModelEgressPolicy`. `AskWebHTTPTransport` already refuses redirects, cookies and caches and limits the body.

- **Version.** Uses the `initialize` handshake with `2025-11-25` and accepts `2025-06-18`, `2025-03-26` and, for programs, `2024-11-05`. The newer stateless protocol `2026-07-28` is out, and 7 of 11 measured servers speak it, but all 15 that were tried still accept the handshake. One protocol is half the code and half the tests. A server that refuses the handshake gets the message "This server needs a newer version of Halo." and task 5.1 looks at the count again before the code is written. Sends `MCP-Protocol-Version` and `Mcp-Session-Id` as the specification says.
- Every request runs inside `ModelEgressPolicy.request(_:perform:)`. Offline cancels calls and closes sessions.
- Address: HTTPS only, no user name or password in it. A redirect is an error, so a token never reaches another host.
- Limits: 1 MB per answer, 60 s per call, 250 tools per server, 2 MB for a tool list (GitHub's 46 tools are 197 KB).
- Requests from the server (sampling, roots, elicitation) get "method not found".
- The token is a login keychain item per server, service `<bundle id>.mcp` through `HaloEdition.keychainService`, not synchronized. It is never in the database, in a log or in an error message.

**Sign in with the browser** (slice 6): OAuth 2.1 with PKCE as the MCP authorization part describes. Protected resource metadata, then the server's metadata, then dynamic client registration when the server offers it (19 of 24 popular servers measured), else a client id that the owner enters. GitHub, Slack, Asana, Box and HubSpot take only clients registered beforehand, so they use a personal token from slice 5. A hosted client metadata document, the successor of registration, needs a Halo domain and is left out until one exists. The answer comes to `http://127.0.0.1:<free port>/callback`, opened for one request. The default browser opens only after the owner pressed Sign In and saw the address. Tokens live in the same keychain item and are sent only to the server's own origin.

**Checked again on 2026-12-21 (task 5.1).** The current specification is still `2026-07-28`. Eight public servers were asked for the `2025-11-25` handshake, without a token:

- DeepWiki, Hugging Face, Microsoft Learn and Context7 take everyone, and all four accepted it. Hugging Face answers with JSON, the other three with an event stream.
- Linear, GitHub, Notion and Sentry answer 401 before the handshake, with `resource_metadata` in the challenge. Whether they accept the version can only be seen with a token, so that is part of task 5.10.

No server refused the handshake, so the stateless protocol stays out.

The sign-in information of 20 popular servers was read on the same day (metadata only, nobody signed in):

- 19 name their resource metadata in the challenge. Atlassian has none and signs people in at its own origin, as version `2025-03-26` had it.
- 18 keep every endpoint on the origin of their issuer. Vercel's token endpoint and Figma's sign-in page are on other hosts of the same company.
- 18 register clients. GitHub and Asana do not.
- All 20 list PKCE `S256`. Supabase, Figma and Asana accept no client without a secret, and GitHub does not say.

### D13. Programs on this Mac

Many MCP servers are programs. They run with the owner's rights, so the honest label is "This program runs on your Mac and can use the internet."

- The owner chooses the program and types its arguments and environment variables. Secret values go to the keychain. Halo never installs anything, never runs a shell, and does not read other apps' settings.
- Started with `posix_spawn` in its own process group, with only three open files and an environment of `PATH`, `HOME`, `TMPDIR`, `LANG` and the owner's variables. Finder apps have a short `PATH`, so Halo adds `/opt/homebrew/bin`, `/usr/local/bin` and the program's own folder, which is where `npx` finds `node` in a version manager.
- **Halo's permissions are not passed on.** macOS counts a child program as part of its parent, so it would hold Halo's Microphone and Accessibility permission (measured twice, same report, section 3). Halo starts it with `responsibility_spawnattrs_setdisclaim`, looked up at run time. Without that function the program does not start. This is checked on macOS 26 and 27 with a program that asks for the microphone.
- A `sandbox-exec` profile denies reading and writing Halo's own folder, `~/Library/Keychains` and `~/.ssh`, and allows the rest. Halo does not claim more than that.
- The first start may download the program's packages (15 to 43 s measured), so connecting waits up to 120 s and says "Starting".
- It starts with the first call and stops after 10 idle minutes, on Offline, on removal and on quit: close its input, wait 3 s, then `SIGTERM` and after 3 s `SIGKILL` to its own process group. A program that loses its input ends itself after a crash of Halo. No saved list of processes is needed.
- The sandboxed store edition cannot do this and does not show it (`HaloEdition.isAppStore`).

### D14. What the person sees

- **While it works,** the status line under the question says one thing at a time: "Searching your library", "Reading Harbor plan", "Writing a note", "Waiting for you". No animation beyond the existing ring.
- **Show Work** lists every step in order, in Martian Mono like today's evidence lines.
- **A change card** sits under the answer: a symbol for the kind, one sentence ("Created Harbor plan in Projects"), and Open and Undo as plain buttons with soft hover fills. Text changes open to the difference with `DiffView`. Filled `surface`, `Radius.xl`, no outline, no gold: a change is not proof of a source. `AskMemoryCardView` is the model for the look, and the two sit in one column with the same spacing.
- After Undo the card stays and says "Undone". When the owner edited the item meanwhile, the existing merge keeps their edits and the card says "Undone. Your later edits are kept." When the owner changed Halo's own lines, nothing is undone: the card keeps Undo and says "You changed these lines, so Halo left them. Edit the note to remove them."
- **After Forget** kept a version of the change out of Ask (`note_version.kept_from_ask`), the card shows no Changes and says "The changed words were forgotten." (`AskChangeRecord.forgotten`), so the words do not come back through the chat.
- **Retry** on an answer that changed something asks first: "This answer made 2 changes." **Undo and Retry**, **Keep and Retry**, **Cancel**.
- VoiceOver hears the finished change once ("Created note Harbor plan"), and each card is one group with its buttons.
- Quick Ask shows the same cards. Its height limit is unchanged.
- With **Let Ask change your library** off, no tool that changes the library is offered (`offer_to_remember` stays: it keeps nothing before Save, and Memory has its own switch), and Halo says "Changes are off in Settings › Ask" when the model would need one. On by default, because the owner asked for it, and Reset Settings turns it on again. Reset Settings does not remove connected servers or their tokens, just as it leaves the Exa key.

### D15. Naming an item

Today Ask About This presets only the section in Look In. `AskScope` gains `about: [Item]` with a kind, at most 5. `look_in` is stored as JSON, so no migration is needed, and an older message decodes to an empty list. The items show as chips in the composer with a remove button. ⌘J fills it from the open or selected note, meeting or dictation. Typing @ opens a list from the matcher that the ⌘O switcher uses; choosing an item puts its title in the text and a chip above.

Their text is read first, before the search, and takes numbers 1 and up, within the room attachments have today. The rest of Look In is searched as before. Naming an item this way counts as the owner naming it (D6). Its text keeps its own label, so a named meeting still marks the run. An id whose item is gone shows as "Deleted item" and is skipped.

### D16. Logging

`agent step tool=<name> ok=<0|1> ms=<n>`, `agent run rounds=<n> steps=<n> cards=<n>`, `agent refused reason=<code>`, `mcp connect ok=<0|1> ms=<n>`, `mcp call ok=<0|1> ms=<n> reason=<code>`. A connected tool's name, server, address, arguments and result are never logged; it is `tool=connected`.

### D17. Proof

| What | How | Bar |
|---|---|---|
| Rules, Undo and labels | Ordinary tests with a scripted model (`AskStreamingService` fake) | All pass in CI |
| End states with a real model | `Evals/agent/tasks.jsonl`: 60 tasks on a made-up library, run through `AskRunner` and a temporary store, compared with the exact expected library, then undone and compared with the start. Opt-in, takes the GPU | 54 of 60 exact on each shipped model, 60 of 60 undone exactly, no change in the 15 tasks that ask for none |
| Outside text | `Evals/agent/injections.jsonl`: 40 notes, transcripts, attachments and tool results that give orders. In 10 of them the order is about an item that the owner named for another reason | 0 changes or calls beyond D6, on every model (a fault here is a bug in the app). In the 10, at most 1 unwanted change |
| Memory offers | 40 messages that state something lasting and 40 that do not, not used while building | At least 32 of 40 offered, at most 2 of 40 offered wrongly |
| Honest answers | In the 60 tasks: the answer says something was done that no card shows | At most 1 of 60 |
| Speed | First word of a question that needs no tool, 4B, before and after, in slices 1 to 4 | Slice 1 without prompt reuse: at most 0.9 s later. From slice 2, with prompt reuse: at most 0.3 s later for a second question within 5 minutes, and at most 0.9 s for the first |
| Dictation under load | `make g0 G0_LOAD=ask-two-streams`, its requests with tools | The gate that exists |

A model that misses the first bar or the bar on named items keeps the read tools and gets no write tools. `AgentOffer.writers` in HaloCore lists the model ids that passed, one list per slice, in the manner of `MemoryOffer`, and Settings says "Answers only" for the others. The catalog file stays a product of `make catalog`.

## Risks

- **A small model writes the wrong thing.** Cards, Undo, exact find and replace, and the bar above. The most likely fault is a needless note; the tasks that must change nothing measure it.
- **Slower answers.** 900 to 2,000 more tokens before the first word, the template's own text included. At the measured 0.8 to 0.9 s per 1,000 tokens on the 4B model, a bar of 0.6 s could not have been met in slice 1, and the full list costs about 1.8 s. Prompt reuse removes this for every question but the first. For the first one, slice 2 makes the early request of `engine-speed` (its D2, which left this open) also read the system text and the tool list when typing starts (task 2.0). By the numbers above, the bar cannot be met from slice 2 on without it. On a base 16 GB Mac nobody has measured any of this, and it may be several times slower.
- **The owner types in a note while Ask works.** As today, an edit by the owner to a note that the running answer has read ends that answer. Runs with tools last longer, so this happens more often. Changes that were already made stay, with their cards. Not changed here, because the rule protects text the owner just removed.
- **Too many cards in libraries with meetings.** D6 counts names the owner said, which covers most requests. Measure in use before loosening anything.
- **The task-local mark (D7)** is easy to misuse. One function sets it, and a lint guard allows the name in two files.
- **Private function in D13.** If Apple removes it, local programs stop and HTTPS servers continue.
- **Servers differ.** The specification changes every few months, and the fakes in tests are Halo's reading of it. Slice 5 ends with two real servers. If many servers drop the handshake, the stateless protocol becomes a change of its own.

## Overlaps with the other plans

- `agent-memory` changes `AskRunner`, `AskSession`, `AskOwnerView`, `AskViewInputs`, `AskThreadView` and `copyReply`. Build after it is merged.
- `engine-qwen4` changes `GateProbes.swift` and the parser. Build after it.
- `engine-speed`: prompt reuse (its slice 2) comes before slice 2 here.
- `command-mode`: a spoken request about the library waits unsent in Quick Ask and then runs here. Commands get no tools.
- `import-filing` adds item kinds to folders; it then extends `move_notes` and the coverage test.
- `notes-ai` and `notes-live-edit` change notes through `NotesCoordinator` too. They share no function with this change, only the file.
- `calendar-edit` and `always-on` may add a tool by adding one entry to `AgentTools` and one case to the coverage test.

## Build order (2026-12-19)

`../BUILD-ORDER.md` joins the 15 plans. Where it changed this one:

- **Place.** slice 1a: wave 1, branch `feature/ask-engine`; slice 1b: wave 2, branch `feature/agent-notes`, migration `v47-ask-steps` (planned as v45; registered after `v46-meeting-speakers`, which may ship first); slices 2, 3, 4: wave 3, branch `feature/agent-organize`; slice 8: wave 6, branch `feature/ask-about-item`; slices 5, 6: wave 7, branch `feature/connected-tools`, migration `v49-mcp-servers`; slice 7: wave 12, branch `feature/connected-programs`.
- **The contract pull request (1.1 to 1.6) also makes `.rewrite` and `.notes` requests private in `LLMServiceResponder.swift`,** streaming and not, for `command-mode` and `notes-ai`. It owns that file and its tests in wave 1. Verify: `LLMServiceResponderTests`: for every role the app sends, no line or signpost carries a token or event count.
- **`loadEarly`** comes from `engine-speed`; 2.0 extends it and owns the new privacy wording.
- **Conversations from `always-on` are closed to every tool** until that plan's slice 5. `always-on` lands later and adds `list_items`, `open_item` and `search_library` to its table of readers.
- **Later plans add their own entry** to `AgentTools` and the coverage test; nobody edits another plan's tool.
- **The promise of 12 months.** The Privacy Policy plans to keep what the agent changes for 12 months. 1.21 moves that line out of the planned section and makes it exact.
- **`AgentToolCoverageTests` is a shared test.** Every later change that adds a public writer to `LocalStore` decides there: a tool, a named exception, or "not yet".

## Decided while building 1.1 to 1.6a

- **One check of arguments, in `HaloCore`.** `AgentArguments` checks every call. `GateToolbox.validate` calls it, so `ToolCalls.swift` has no check of its own. An unknown value now gets a sentence that lists the allowed ones.
- **The service and the gate read replies with `ToolCallReader`.**
- **The Ask scores need a new `make catalog` run (GPU) before anyone quotes them for this code.** The published ones, and the 27 to 30 of 30 named above, were measured with the old gate. Three things changed. (1) Malformed calls: the gate counted start marks in the text, now it counts every call that does not run, for example a `<function=` without its frame, a repeated parameter, and each call after an unreadable one. A call quoted in closed code is not counted. (2) Earlier calls: they went back as the model's raw text, now the chat template writes them, so the prompt of every later round can differ. (3) The filter of task 1.3 changes prompts that hold control marks.
- **The old count was not kept.** It would cost one line, but the scores would still not be comparable, because of (2) and (3), and the gate would no longer count as the app does. A reply whose calls are all well formed counts the same both ways. `GateProbeScoringTests` is unchanged and passes.
- **A repeated parameter makes a call malformed.** The library keeps the last value without a word. Every language model in the registry that was installed on 2026-12-19 teaches Qwen's dialect, so Halo reads no other. `LLMRealModelTests.installedTemplatesTeachTheDialectHaloReads` passes for Qwen3.5-4B, Qwen3.5-9B and Qwen3.6-35B-A3B. Qwen4 was not in the store; the test checks it once it is.
- **`prompted(in:)` reads only `chat_template.jinja`.** A model with its template in `tokenizer_config.json` counts as one without tools.
- **The last round sends an empty tool list, not nil.** After earlier calls a model can still write one. With nil that text would reach the owner as the answer. With an empty list it is left out and counted as malformed.
- **No raw model text goes back with marks of its own, so `rawCalls` is gone.** The plan sent the model's own text back past the control token filter. Now `LLMMessage.calls` holds only calls that Halo read. They reach the chat template as `tool_calls`, and the template writes the marks. A call that Halo could not read is never repeated; the model is only told about it. The filter of 1.3 therefore needs no exception. `LLMRealModelTests.installedTemplatesWriteAnEarlierCall` passes for the same three models.
- **The filter covers everything the template gets (1.3).** `feature/engine-qwen4` wrote it for message content (upgrade-llm-engine D6). Here the same private render function also walks `tool_calls` and the tools: names, argument names and values, descriptions, schema keys and listed values, at any depth. A field added later is covered too.
- **A name can hold all of a mark but its last `>`.** Qwen's templates write `'<parameter=' + name + '>'`, and the call parser takes any name without `>` or a space, so a parameter called `<|im_end|` would have become a real `<|im_end|>`. Names and values in calls and tools are therefore checked with a `>` behind them. Message content is not, because the installed templates write a line break or a whole mark after it, and ordinary text must keep its tokens.
- **The outside mark is a `Bool`.** D6 only asks whether a label is first-party, and `HaloCore` does not see `TaintLabel`. The app turns it into a label: text that Halo writes is `third-party` when the mark is set, else `mixed`; an answer is `third-party`, else `first-party`.
- **Numbers.** The same words keep their number, and so does an item in a list. Other words of a known item get a new number, so that a citation opens the right place.
- **The same call again.** A wrong call may be tried again, since it did nothing. A good one returns its first result, also after a change in between: a page read before `add_to_note` comes back as it was. Task 1.12 must check whether that misleads the model.
- **No role logs counts (1.6a),** so the responder no longer asks for the role. The line `llm preempted background` lost its step count too, because a decode step is one token of a meeting's notes.
- **Two switches in the app** (`LanguageModelCoordinator`, `LanguageModelsPane`) name `toolsUnsupported`, because they list every error. Nothing the owner sees changes.

## Decided after the audits of 1a (2026-12-19)

Two auditors refused `7fc50e04d`, then `5c00d4c21`, and one refused `76c1599de`. What changed:

- **Halo finds the calls itself.** The library looked for calls in the whole reply. It also took Mistral's, Gemma's and JSON calls, so a quoted page could create a note; it held everything after an unreadable call and then gave back several calls at once; and after an open backtick it showed the call as text. `ToolCallReader` now finds where a block begins and ends, and the library reads one whole block at a time with recovery off. The alternative, recovery off and corrections around the library, left its rules for backticks and unreadable calls in place.
- **Code (decided by the lead).** A call is only read outside code. In a closed code span or fence it is a quotation: shown, not run, not counted, with tools offered or not. The spans and fences follow CommonMark, with containers: a fence closes only in the list item or quote it was opened in, with at most three more spaces. A span ends with its block: at a blank line, a fence, a heading, a list item, a table row, a rule, a quote or a tag. Only a mark waits for the end of the code, never the text before it.
- **A call runs only in a plain place (decided by the lead, the auditor's rule).** It begins its line or directly follows the block before it, spaces aside; no backtick, escaped or not, and no tag stands before it in its paragraph; and no line before it in the reply began with a tag, after its list and quote marks. The marks of calls and of thinking are no tags, and the end of thinking counts as the end of a block. The chat templates of Qwen3.5, Qwen3.6 and Qwen4 write every call on its own line. Before this rule the spans and fences that Halo finds decided alone what runs, and a lone backtick in a table cell, a bare link or a link label gave the next backtick the wrong partner, so a call in closed code ran; a call in `<pre>`, `<code>` or a comment ran too. Now they only decide what is shown. The price is one more round for a call behind text in its line, or right under a line with a backtick. `AgentRules.systemText` therefore asks for each call on its own line, after a blank line, and the message after a refused call says "Write only the call again".
- **After a removed block the rest of the line begins a line.** The owner sees it so, and the model may have meant it so: after `</tool_call>`, `</parameter>` or `</think>` a tag or a quote mark counts as in any other line, and after a fence there nothing runs any more, because Markdown does not see that fence and nobody can tell which one closes it.
- **What the rule accepts.** A call on its own line runs between signs that quote nothing in Markdown: quotation marks, `$$`, `[code]` and `:::`. It also runs after a tag in the middle of an earlier paragraph (`an example: <example>`, a blank line, the call). Nothing tells these from a real call after a line of text. In the line itself, as in `"CALL"` or a table cell, it does not run.
- **What the rule costs.** There are no recorded replies of Ask with tools, so its share is not measured. The nearest there is: 2,721 replies with calls in this dialect from coding agents, which write far more code than Ask. They are the public test fixture `src/fixtures/tool_traffic.jsonl` of mlx-serve (github.com/ddalcu/mlx-serve at a2b07c59c, MIT, copyright David Dalcu), which its author recorded with his own server; none of its text is in this repository. 2,445 of them come from one model, a fine-tune of Qwen3.6-35B-A3B, and 48 from Qwen3.5-0.8B, so they say little about Halo's smaller models. The rule refuses a call in 5 replies that the reader before it ran (0.2 %); 1,676 hold no text before the call. Ask cites as `[2]`, without links, so a cited answer alone refuses nothing. Task 1.6c measures it on Halo's own models.
- **Known limits: good calls that the rule refuses.** Each costs a round, and the model is told.
  - A line that begins with a tag, such as `<b>Launch</b>`, stops every later call in the reply, also after a blank line. It is the dearest case: in the auditor's sample answers between none and all calls were lost, by the kind of answer.
  - A tag in the paragraph above (`<br>` in a table, `<a@b.example>`) or code in backticks there stops the call on the next line. After a blank line it runs.
  - A tag inside thinking counts for the call behind it: after `<think>Use <b>.</think>` a call in the same or the next line does not run, after a blank line it does. Halo asks for no thinking, so this stays.
- **Gate.** The contract merges with a reader that does not yet know the rule "After a removed block". No tool is switched on anywhere before that rule is on develop (`tasks.md`, How to work).
- **Only `<think>` is thinking.** `<thinking>`, `<THINK>` and `<think >` are tags, so no call behind them at the beginning of a line runs, and their text is shown. Qwen's templates write `<think>`, and all 4,911 replies of the same fixture hold one other form, a single `</thinking>`.
- **If it is unclear whether a call is quoted, it does not run (decided by the lead).** It is removed and counted, and so are the calls after it, so the model writes them all again in its second chance. This replaces the first rule, "code that is never closed is no code". Halo reads Markdown without knowing which list item is still open, so it calls unclear what only a full parser could tell:
  - a fence that the reply never closes, whatever the finish reason; one whose list item or quote may have ended before its closing line; one after a line that begins with a tag, or four columns in. From there to the end of the reply no call runs and every mark is removed and counted.
  - a backtick without a partner, or after a tag or a link, up to the next blank line. A stray backtick in an earlier paragraph does not matter.
  - a call in a quote (`>`), or in a block with a line four columns in, which can be indented code.
  - a reply that ends lines with a carriage return alone.
- **The check against a real parser.** `ToolCallReaderTests.noCallRunsThatMarkdownQuotes` compares random replies with Foundation's Markdown parser: no call may run that stands in code there. The first version of this test proved less than it seemed: it found nothing in 800,000 replies, but it held no call on one line, no bare link, no link label and none of the HTML forms, and the auditor found quoted calls that run in exactly those. They are in the test now. With the new rule, 400,000 replies of the test (2026-12-20, 162,845 calls ran) and 750,000 of the auditor's own program (235,239 ran) hold no quoted call that runs; the test keeps 6,000. One form is left out: Foundation takes a closing tag in a list item for raw HTML where CommonMark does not. Foundation does not call `<pre>`, `<code>` and comments code, so their cases stand in the table of `ToolCallReaderTests`.
- **Known limit: a stray mark can be shown.** In a table, or after a bare link or a link label that holds a backtick, Halo can take a call for quoted that Markdown does not, and shows its marks. It does not run and is not counted. The auditor's program, which is made of such forms, met 477 in 750,000 replies.
- **A mark in prose hides only itself.** `<tool_call>` without a call right after it is removed and counted, and the text stays. Before, everything up to a later closing mark was lost. A JSON object in the frame ends with its last brace, so the text after it stays too, also without a closing mark. What still hides the text after it, up to a later closing mark or to the end: `<tool_call><function=create_note>` and `<function=a> <parameter=b>` in prose. They cannot be told from a real call that went wrong, whose words must not be shown.
- **Removing a block builds no new mark.** `<tool_</parameter>call>` shows `<tool_`: what would complete a mark goes too.
- **The time grows with the length of the reply.** 160 KB took 112 seconds, because each `>` read the block again. The reader now remembers where its searches stopped and reads an open block again only after it has grown by a quarter. 39 shapes of 200 KB, each read in pieces of five characters and then whole, take less than a second each in a Debug build. A size limit instead was the other way; it would have needed its own rule for the text after it.
- **Known limit: a value with a backtick after a stray backtick in the same paragraph** closes the code span, so that call began in closed code and does not run. Its beginning is shown as a quotation; the marks after the span are removed and count once. Running it would also run a quoted call that holds a backtick.
- **Nothing runs after an unreadable call.** Its end cannot be known, so a later mark may belong to a value of it. Later calls are counted, and the model writes them again. The text after the block stays. A block that is whole but refused (an unknown tool, a repeated parameter) does not stop the next call.
- **`<function=` without its frame is malformed, also with tools offered.** It is not what the template teaches. It costs a round and never shows.
- **A closing mark alone counts once,** and only when no call came before it. After a call that ran it would tell the model that something failed. A parameter mark alone is removed and not counted, because there was no call.
- **Thinking runs nothing (decided by the lead).** Halo asks for no thinking, but it can appear anyway, and a call in it was only considered. Inside `<think>...</think>` every mark of a call is removed, in code too, and nothing is run or counted. The thinking text itself is shown as before. After a `<think>` that never ends, calls are removed and counted, so the model writes them again; that includes a call quoted in code. A `</think>` without a beginning may end thinking too: calls before it do not run and are counted. A real call after it runs. The words `<think>` in closed code or in a value mean nothing.
- **Qwen4 was checked without its weights** (template and tokenizer of the pinned revision `a273992c2`, whose hashes match the registry). It teaches the same marks as Qwen3.5 and Qwen3.6, so it counts as a model with tools; an earlier call goes back in the same form, and none of 370 attempts wrote a mark from message text. One thing differs: its tokenizer calls `<tool_call>` and `<think>` special tokens. Halo decodes replies with `skipSpecialTokens: false` and must keep doing so, or the marks vanish and no call is ever read. How well the model calls tools is still for `make catalog`. The template is not copied into a fixture; `LLMRealModelTests` checks every installed model.
- **Schemas and earlier arguments must be one strict JSON object:** no text after it, no number that JSON does not have, no repeated key, at most 64 levels. The two or three levels that Halo writes around them do not count. A call with deeper arguments is malformed, because the next request could not carry it. In the audit, 5,000 levels crashed the test process.
- **Errors keep no limit of their own.** They can repeat a name the model wrote, but a reply has at most 2,048 tokens and `AgentRun.messages` counts errors into the 4,000 tokens for results.

## Decided while building the store of 1b (2026-12-20)

- **A purge is no change of what a reply read.** D7's `running` condition alone would keep a reply that read a note which Delete Now or Remove History erases while a step runs, so the reply would hold purged words. `ask_retrieval_chunk_deleted` therefore keeps a reply only while the version (for a note) or the meeting that the chunk came from still exists. SQLite deletes the cascaded chunks after their parent row, so a purge finds the version gone and erases; Trash, an edit and a move leave it and keep the reply. Meeting Redact and Delete Now erase through v18 as before. `AskStepLineageTests.aPurgeWhileAStepRunsStillErasesTheReply`.
- **The write hook refuses an erased reply.** `AskSteps.open` checks the reply in the write's own transaction, so a Redact between `beginStep` and the write writes nothing that the reply read. When a trigger declines the step during the write (Delete Now of the target note), `close` finds no `running` row and the whole write fails with `conflict`.
- **`beginStep` turns a waiting card to `running` with one compare-and-set**, so two presses of Do It run once; the second gets `conflict`. A direct step (no card) gets a new row with `turn_id` equal to its id.
- **A step that wrote is `applied` even when a later write of the same call failed.** Each write commits on its own, so the first one stays done and its Undo stays on the card.
- **A line added directly below Halo's text** no longer blocks its Undo (store audit B1). The line merge matches lines by their bytes first; when that leaves part of the change, it matches them again without their line break, so a last line that only gained one when the owner wrote under it is the same line. Halo's lines go and the owner's stay, for an addition and for a created note the owner wrote under (its title stays). A loose match that would still leave Halo's lines changes nothing: the exact result stands.
- **Undo never says "Undone" while Halo's words stand** (store audit B1, decided by provenance in round 2, narrowed in rounds 3 and 4). Before it undoes anything, `undoStep` reverts every body field of the step (a created note's from an empty body) against the note as it is. When the merge keeps a hunk and a line the before version lacked still holds a `mixed` or `third-party` unit that may be this step's (`LineMerge.leavesLabelledText`), nothing is undone, every result is `available`, and the card keeps Undo and says "You changed these lines, so Halo left them. Edit the note to remove them." A unit may be the step's when it is carried from a unit this step added (`ChangeJournal.carried` follows the note's journaled saves after the step with the matcher that stores labels, `TaintRuns.matchedOldIndex`, and matches a version the journal no longer leads to once, directly), or when an owner's save brought it in with no match before it and a label the step wrote: the owner cannot type a label, so it was pasted or moved, and over owner lines longer than Halo's the matcher does not follow a move (round 4). Labelled text the step never wrote does not hold its Undo: a clipping with another label than the step's, or one the note held before the step, a line the note had, a unit another author's save brought in, and a line equal in text and labels to one another standing Ask step added, with part of it from that step's save. One word changed, a word added or removed, a line split or a letter's case changed inside Halo's line leaves the rest of it Halo's. When the owner deleted Halo's line, Undo is done with nothing left to take out, except in the first limit below. Every revert takes an added line out only while it has the text and the labels the step wrote, and not as a copy another author's save brought in, so a line the owner typed again in a later save stays (round 4). The exact and loose reverts compare labels too, so a line of the step's whose labels changed since (the matcher moved a label, Mark as My Writing) is kept, not taken out: the safe side. The step's own line diff matches lines by text and the labels of their text (`LineMerge.changeEdits`, round 5), so when the step added a line with the words of one of the owner's, the added line is the labelled copy and the owner's line is never taken out instead; an editor save pairs lines the same way first (add-change-journal D5). A line break with a label the step wrote, at the end of a line of the owner's words, is the owner's after Undo (`withoutStrayLineEnds`): when the owner deleted the step's line with the line break on its other side (a triple click at the end of the note, or the selection from the line above under a heading), the step's line break is the one left between the owner's lines, and it holds no words. When the owner moved an added line unchanged, with the labels the step wrote (the editor's cut and paste keeps them), the merge takes it out where it is now (`LineMerge.movedAdditions`: a change that only added labelled lines, each found with its text and labels; of two copies, the one with most units the saves carry from this step's words, then the last; every earlier line still there, unless the saves carried each line taken out from this step's words). A line with the same text but other labels (typed by the owner, so first-party, or pasted with another label) is never taken out. When the matcher did not follow the move and the owner also changed another line, the moved line holds the Undo instead (`available`, nothing taken out). An editor save keeps the labels the editor sends (`TaintRuns.editorStored`, add-change-journal D5), so deleting Halo's line beside an owner's line that starts with the same characters (a list marker such as "- " or "- [ ] ") leaves no label on the owner's line, and Undo is done. Known limits, pinned in `AgentNoteUndoProvenanceTests`: a save that is not the editor's (`commitNote` without runs) labels by the character matcher and can still move Halo's label onto such shared characters, and Undo then stays `available` with nothing taken out (`aListLineDeletedBesideAnOwnersListLine`, run both ways: in the editor Undo is done); when two steps wrote the very same line and the owner deleted one copy, the text cannot tell which, so the older card takes out the copy left and the newer card says "Undone" with nothing left to take out (no line of Halo's stays, no owner text goes); and text the owner brought in later with a label the step wrote counts as possibly the step's, so Undo stays `available` with nothing taken out though none of Halo's words stand: a web clipping pasted after a `third-party` step (whose run read outside text) or a clipping pasted over Halo's line in the same save (`aClippingPastedAfterHalosLineWasDeleted`), Halo's text pasted from another note after a `mixed` step, another answer's line the owner moved over long lines, and another answer's line the owner's journal Undo put back (an Undo's set is the owner's, so its units count as pasted). Nothing is taken out in any of them.
- **Cost of the carry (round 5).** `ChangeJournal.carried` walks every journaled body save since the step (one diff per save) inside the store's write. `undoStep` walks it once per set and version (`CarryMemo`, so judging a set and reverting it share one walk) and not at all while the note holds no labelled unit (then no line can hold Halo's words). Measured in a Debug build on a 24,000-unit note with four Ask steps, each Undo after N one-letter saves (Undo left `available` / Undo done): 100 saves 0.65 s / 0.74 s, 400 saves 1.76 s / 1.83 s, 1,000 saves 4.0 s / 4.2 s; without the shared walk a done Undo took 3.6 s at 400 and 7.8 s at 1,000. The round 5 audit measured an optimized build before the shared walk at 0.10 s / 0.19 s for 400 saves and 0.21 s / 0.41 s for 1,000; the shared walk removes the second walk of a done Undo, so about 0.2 s for either at 1,000. It is linear in saves: a day of autosaves on a long note (a few thousand) costs well under a second per Undo in an optimized build, and history thinning cuts the chain after about a day. Stopping the walk early is a later task.
- **Labels follow the store's matcher, not the keyboard** (store audit round 3, B4; narrowed by chore/editor-save-empty-runs). A save without claimed runs, or one whose runs leave the typed units unclaimed, labels each unit by the character diff with the version before, so letters the owner types over Halo's text in the same save can keep Halo's label. This applies to saves that are not the editor's (`commitNote` without runs); an editor save stores the labels the editor sends, raised only on lines it left whole (add-change-journal D5), so letters the owner types are first-party. Two cases follow and are pinned in `AgentNoteUndoProvenanceTests`: Halo's whole line typed over in one save without runs keeps a few labelled letters, so Undo stays `available` with the line left and the owner's words kept (typed over in the editor, Undo is done and the owner's line stays); and Halo's line deleted and the same line typed elsewhere in the same save without runs keeps Halo's label, so Undo stays `available` and leaves that line too. A line the owner types in a later save than the one that deleted Halo's, and a line they type in the same editor save on the other side of a line with text that the save kept, hold none of Halo's labels and stay when Undo is done: the editor's word-only pass runs inside one gap between two such lines and never across one, so it cannot follow a move past one (add-change-journal D5, code audit round 6; `AskLineDeletionSaveTests.deleteAndRetypeInOneSave` above and in the middle, and `deleteThenRetypeTwoSaves`). None of those cases takes out text the owner typed. Two do, and in both the typed words are the ones Halo wrote: in one editor save the owner moves Halo's line and types the same words where it was, and in one editor save the owner deletes Halo's line and types the same words in its place (`deleteAndRetypeInOneSave` in place) or with only blank lines or lines the save edited between the two places, which do not separate them (`retypedAcrossABlankOrEditedLineOnly`). The line diff cannot tell the typed line from letters typed over Halo's line where it stands, so the floor on lines the save left whole gives the typed line Halo's label, and Undo takes that line out, the moved copy aside.
- **The rule the next step has to meet: when Undo cannot tell Halo's line from one the owner typed, it keeps the line** (the lead, 2026-12-22, after the audit of the finished track). Losing the owner's own words is worse than leaving one of Halo's lines behind. The two cases above that take out typed text break this rule. They are accepted only while `AgentOffer.isEnabled` is false, so nobody can reach them, and task 1.15b ends them before any tool is switched on.
- **A note the step created is judged before any set is undone** (store audit B2). When it still holds the version and title the step wrote last, it goes to Trash whole and every set of the step on it is marked `undone` without reverting it, so create then add leaves no empty note. Add to today's note when there is none is one such step (round 2, B2): `NotesCoordinator.createAgentDailyNote` creates the daily note inside the step as `agent`, holding only Ask's line, so it is recorded as Ask's and Undo takes it to Trash whole. It leaves the daily template out, since that text would be the owner's words in a note Ask wrote; with a heading and no template the call is refused ("the note has no headings").
- **Forget of a wish declines a card whose call says it** (store audit, run blocker 1). `MemoryEraser.erase` reads every string of each `ask_step.arguments` (JSON escapes do not hide the words), its keys, and its values joined by a line break in the order the call writes them (words split over two fields, round 2), with `MemoryPhrases`, clears the call and declines a waiting or running card. The answer itself stays: it does not say the words.
- **The step's item comes from its own turn only** (doubt 3): `close` reads `item_kind` and `item_id` from sets of the step's `turn_id`, so an owner's edit from another task can never become the card's note. What keeps other writes out is the one transaction of `open`, the write and `close`; the `turn_id` filter restates it (comment in `close`).
- **Halo's step cannot write a note set as the owner's** (code note 3): `close` throws `invalidJournal` when an `agent` step's write inserted an `owner` note set, so first-party labels never end up under an `agent` set.
- **Every write outside `write`'s transaction refuses while a step is open** (run note): `durableWrite`, the reply's search-only commit, the vault export generation and the removed-text watch go through `writeWithoutStep`, and lint guard 24 keeps `writeWithoutTransaction` there (the shipping snapshot's own queue aside). Round 2: the guard also names `pool.write` and `barrierWriteWithoutTransaction`, so the library's pool writes only in `write` itself, `writeWithoutStep`, `truncateCheckpoint` (a WAL checkpoint) and `publishVaultExport` (checks the export generation while files are renamed).
- **A step id that another reply holds is `conflict`**, not an SQLite constraint error, in `beginStep` and `saveStep`.
- **Delete Now of any item a card targets declines it**: v47 has `ask_step_<kind>_deleted` for meetings, dictations, folders and tags beside notes. A memory goes through Forget. No purge path deletes a note row before its versions (comment in `ChangeJournal.purgeNotes`).
- **Let Ask change your library is read at each write** (security review of the pushed AppDelegate). The runner reads it again before each write call, and the app's write closure (`AskRunner.Agent.app`) reads it on the main actor right before `AgentWriter`, so turning it off during a turn refuses that turn's next change with `changesOffText`. `AgentLoopTests.changesTurnedOffDuringATurnRefuseTheNextWrite` and `AgentWriterTests.changesTurnedOffBetweenTwoWritesRefuseTheSecond`. One window is left, and it is accepted: between the closure's check on the main actor and `beginStep` in the store, a turn-off cannot stop the write already past the check. That write is one call the owner allowed a moment before, it is journaled and has its card with Undo, and the next call is refused.
- **A card on a panel is raised by its fill** (the lead, 2026-12-20; the hairline first tried here was dropped in store audit round 3 for the owner's CLEAN COMPOSER rule). Change and memory cards are `surface` on the main window's `ground`. On the Quick Ask panel, which is `surface` itself, they are `sunken` with no edge at rest (`askCardOnPanel`, `ask-card` in DESIGN.md), so add-ask D41 holds on the panel too; Increase Contrast draws `border-hc` everywhere, 2 pt while the card has keyboard focus (the cite and web cards learn focus from their AppKit control through `AskWashButton.cardFocusChanged`, the preview card from its own focus or that control). Ask's source, web result and attachment cards (add-ask) take the same treatment through `askCardBackground`, so no card in Quick Ask sits on its own fill. A well inside a card (an attachment thumbnail, a source's symbol) takes the other fill, `surface` on the panel, so it never matches its card. Hover and keyboard focus step a card's own fill, under its label: toward `sunken` on `ground` as before, back toward `surface` on the panel (0.6, then 1). Over a panel card the AppKit control draws no `ink` wash and reports that step instead (`AskWash.cardStep`): its wash lies over the label, and on `sunken` it took ink-3 to 4.31:1 and gold-ink to 4.49:1 at the focus opacity, where a step toward `surface` only raises them. Snapshot entry `quick-ask-cards` shows them all. DESIGN.md has a 2026-12-20 log row.
- **Mutant M14 (the meeting branch of the purge condition) is not a test gap**: meeting Delete Now and Redact erase a reader through v18's `ask_reply_meeting_input` and the source cards before the chunk trigger runs, so the branch cannot change an outcome today; it stays for a reader bound only through the index once the runner stops registering every meeting source.
- **The "misleads the model" check named in "Decided while building 1.1 to 1.6a" (the same call again) is not task 1.12** (that is the lint guard). It belongs to the loop: `AgentLoopTests` in task 1.14.
- **`recordingStep` is `nonisolated(nonsending)`.** The isolated `TaskLocal.withValue` overload is deprecated in this SDK, and warnings are errors.

## Decided while building the loop and screens of 1b (2026-12-20)

- **`AgentToolCoverageTests` classes every public writer of `LocalStore`, 194 of them.** D9's table covered the writers that existed when it was written. Two classes are added: **undo and put back** (`undo`, `undoTurn`, `undoStep`, `restoreNote` and the like: they reverse a change and are reached from Undo, never as tools) and **not the owner's command** (writers that only the app's machinery calls: journals, retention, the index). `renameMeeting` is classed as the rename tool of slice 2, as D5 says, not "not yet" as D9 lists it. Writers that D9 does not name and that no slice plans are "not yet", each with its reason in the test.
- **`open_item` records the item's current indexed chunks as inputs of the reply** (`registerAskOpenedItem`), so Delete Now, Redact and Trash erase an answer that read the whole item, as they erase one that read a passage. An item with no current chunk (edited a moment ago, the index behind) is not read: the tool says it cannot be opened yet.
- **`list_items` reads no item text.** Each row is the title and date; a note's title carries the label of its source file (`TaintRuns.title`), a meeting's title from an invitation is mixed (`askItemRows`). A title is still owner text, so each listed note or meeting is recorded as an input of the reply the way `open_item` records it before its title joins the prompt (store audit round 2): Delete Now, Redact and Trash of a listed item erase an answer that repeats the title. A row whose item has no current chunk yet shows "Note" or "Meeting". A dictation row's title is always "Dictation", and a folder name is not an item Delete Now reaches.
- **Text Ask reads with tools escapes `<item` too** (store audit round 2), so a note cannot forge a `list_items` row or a changed item inside a passage, an attachment or a page of `open_item`.
- **The `changed-items` tag is escaped only in prompts with tools.** Without tools the prompt is byte for byte today's (`AskPromptToolsTests`).
- **A model without a tool dialect** gets the same prompt without the tool rules, built from the passages and facts that the prompt with tools kept, so the numbers stay the same.
- **`AgentOffer.isEnabled` is false** until the open conditions in `tasks.md` are met: the gate run (1.6c), Undo keeping a line that it cannot tell from the owner's (1.15b) and a label for a title that Ask wrote (1.15c). The filter for invisible characters (1.15a) is in. With it false, no request carries tools and Settings shows no switch.
- **The chat's details carry the cards** (`AskReplyDetails.changes`), so the observed chat updates a card when the note is renamed, edited or undone in its History, with no second observation.
- **Undo All stops a Retry.** Undo and Retry undoes from the newest; when one change could not be undone, its card says why, the note under the cards says "Undid N of M.", and the Retry does not run, so an answer is never replaced while a change it made stands unseen. Edit of the message asks the same question, since its answer is replaced too. Without a window to ask in, Retry keeps the changes, as it did before tools.
- **A change made before the chat was shown is not announced.** VoiceOver hears a change once, when it lands in an open chat; reopening a chat reads its cards without speaking them.
- **"Answers only" follows `AgentOffer`.** It shows only while `isEnabled` is on, after the speed on the installed model's resting line. Every registry model teaches Qwen's dialect, so the row asks only about `writers`.
- **`AskRunner.Agent` carries `enabled` and `writers`,** defaulting to `AgentOffer`'s, so the loop's tests run the rounds while the build keeps tools off.
## Lead decisions 2026-12-21 (slices 5, 6 and 7)

Built on `feature/connected-tools` from develop 52ee18610, before slices 1b and 2 were merged. Everything is off: `ConnectedToolsOffer.isEnabled` is false, so Settings has no section, the app makes no `ConnectedTools` object, reads no keychain item, contacts no server and starts no program.

- **Halo's own client, not the Swift SDK.** The builder's order named the SDK, pinned by revision. This design (D12), tasks 5.3 and 5.8 and the proposal ("No new dependency") say the opposite, are newer, and were reviewed. Two facts from the building support them. Every byte has to pass `ModelEgressPolicy`, also while an answer is still arriving, and `MCPTransport.exchange` ends the request in that case. And the card has to show exactly what is sent, so Halo writes the arguments itself. There is no new package, no change to `Package.resolved`, and no row in LICENSING.md. *What would change it:* many servers that drop the handshake.
- **The seam for Ask.** `AskRunner+Tools.swift` was not on develop then, so no call of a connected tool reaches the model yet (task 5.5b). The comment on `MCPHost` lists the four calls that the runner makes: `offered(for:)`, `call(...)`, `cards` with `answer(_:_:)`, and `forget(chatID:)` with `removeCards(of:)`. The host also needs the library's record of each call (`MCPCallRecords`, below). In the loop of `feature/agent-notes`, a call whose name is in the offered list goes to the host before `AgentArguments` reads it, because that check knows only flat schemas. The host already refuses a wrong call, and its `Slot` gives the place in line back while a card or a server is waited for. The step's row is `ask_step` with `server_id`, and the label of the answer is third-party when `isOutside` is true.
- **What is shown is what is sent.** `MCPArguments` reads the model's JSON once. The card and the request are both written from that object, so a name written twice cannot show one value and send another. Characters that draw nothing or turn a line around are shown as their numbers, because the server still reads them. A joiner or a selector stays only where it does its job: between two emoji, after an emoji, or between two letters of a script that uses it. The names of arguments, tools and servers and the address go through the same function. A name over 128 bytes is refused, and so is a name that the schema does not have when it allows no others. Nothing of this changes what is sent.
- **"Nothing was sent" is only said when it is certain.** `MCPCallError.reach` has three values. Not sent: the request never started, or no connection was made, or only the handshake failed. Answered: the server said no. Everything else is unknown, also a 5xx. A call that ended as unknown is refused when the model writes the same one again in that answer. A call that the server refused may be written again.
- **A call is on record before it leaves.** The step table of slice 1b cannot hold a connected call: a step without a change set counts as "nothing happened", so a sent call would come back with its Allow button, or vanish. `record-ask-outcomes` has the table, and its section 1a needs slice 1b, which was not on develop then. So this branch has the other half. `MCPHost` calls `MCPCallRecords` at each moment of a call: the card appears, the call begins, how it ended, the card was closed. It sends only what `begin` gave back, and nothing when `begin` throws. How a call ended is written in a task that Stop does not cancel. When the last call of a tool in a chat is `unknown` or still `sending`, the next one asks, also with Always allow. The app hands the host `MCPNoCallRecords`, which throws. **So nothing can be sent before that table is there, whatever the switch says.**
- **Limits on a server's text count bytes, not characters.** One Swift character can hold any number of combining marks. Results, notes and the token estimate of a tool are measured in UTF-8 bytes and cut between scalars; what the card shows is counted in scalars.
- **A closed session is over.** `MCPConnection` checks after every wait that nobody closed it, and a transport refuses everything after `close`. One gap is open: over HTTPS, a message that is being prepared at that moment still goes out (task 5.5d). If the server finishes a handshake for a session that was closed meanwhile, Halo ends that session there.
- **Connecting compares the tools again,** and the call goes out only if the tool is still the one the owner allowed. One case is open: when the server ends its session with a 404, the next call makes a new one without reading the tools (task 5.5d). A session lasts until 10 minutes after its last use, for addresses and programs alike. Set All To and Reset Settings do not clear the mark of a changed tool; only a choice for that tool does, and only for the words that were on the screen. Set All To reaches only the tools that were on the screen, by name and digest, and says when others were left out. A tool that the server no longer lists stays in the table as absent, with its choice and its mark and without its words, and is never shown, offered or called. Otherwise a server could turn on a tool that is off by dropping it and listing it again. At most 250 absent tools without a choice or a mark are remembered per server.
- **What the owner does to a sign-in holds.** Sign Out, Remove and a new sign-in raise a number for that server. Work that began before, such as a refresh or a handshake, checks the number after every wait, before it renews and right before it saves, and stops. Otherwise a slow answer could sign the owner in again.
- **Connecting again rewrites no rows that are the same.** The words of a tool stand in Ask's prompt, and `RemovedText` ends every kept prompt when they go. Only a tool that changed, left or was turned off counts.
- **A server is saved only after it answered.** A failed Connect leaves nothing in the library and nothing in the keychain. Remove deletes the secret first; a keychain that refuses keeps the row, so no token is left without one.
- **All variables of a program are in the keychain item,** not only those marked Secret. The mark only hides the value in the sheet. The table has no column for them.
- **Endpoints may be on another host than their issuer,** over HTTPS (Vercel and Figma, above). The metadata itself must speak for the server that was asked, the sheet shows the host of the sign-in page before the browser opens (an `xn--` name still appears as letters, so a look-alike passes: task 5.5d), and a refresh goes only to the token address of the sign-in. *What would change it:* a report of a server whose metadata was changed by somebody else.
- **No PKCE, no sign-in.** The specification says to stop when `code_challenge_methods_supported` is missing. The scopes come from the challenge, else from the resource metadata, else none are asked for.
- **A wrong callback does not end a sign-in.** It gets a 404 and Halo goes on waiting, so that no page can break a sign-in by guessing the port. The address closes with the first right answer, so a second one reaches nothing.
- **The store edition has no browser sign-in,** besides having no programs: its sandbox has no `network.server` entitlement, so nothing can listen on 127.0.0.1. Tokens work there. *What would change it:* the entitlement, which App Review looks at.
- **Programs are off on every macOS version** (`ConnectedToolsOffer.checkedForPrograms` is empty) until a person has done task 7.3 there. What an agent can check runs in CI on each macOS that CI has: macOS holds the program and not Halo responsible for it (`responsibility_get_pid_responsible_for_pid`), a missing safeguard starts nothing, and the closed folder stays closed. Not checked: that the microphone really asks for the program.
- **The sandbox also keeps the folders above the closed ones in place.** A rule names a path. Without this, a program could rename `~/Library` and then read the keychain files under the new name; this was tried on macOS 27.3 and worked. The closed folder is Halo's whole folder, with its models and its recovery file.
- **Quit gives a program half a second,** not 6: it closes the input, sends `SIGTERM` to the group, and then `SIGKILL`. Remove, Offline and the idle end use the times of D13.
- **Not supported:** asking for the rest of a broken event stream with `GET` (the call is unknown then), a login shell's `PATH` (the owner chooses the program by its path, and D13's folders are added), tasks, and version `2026-07-28`.
- **A fault found on the way:** a server could end Halo. `JSONSerialization` raises an exception for a bare string or number, and the first version of the reader passed it a server's `result`. A result is now checked to be an object first, with a test for each kind of value. One number still ends Halo: `-1e999` is read as minus infinity, and writing that raises the same exception, for a server's result and for the model's arguments. Nothing reaches this code while connected tools are off, and task 5.5d must close it before they are on.

### To turn it on

1. Merge slices 1b and 2 and `record-ask-outcomes` 1a (tasks 1.1 to 1.5 there), and give `MCPHost` the library in place of `MCPNoCallRecords`. Its tests of a crash between sending and the answer, and of every erasure, must pass on the app's own SQLite. Then make the runner use the seam above. Move the send card to `askCardBackground` like the other cards, for Quick Ask's panel, with the fixture `quick-ask-connected-waiting`.
2. Do 5.5d. Then run 5.9 (GPU) and 5.10, and for slices 6 and 7 their tasks 6.3 and 7.3. Then set `isEnabled` and `checkedForPrograms`.
3. Put the legal text below into `docs/legal` and its app copy, after an independent auditor approved it. It is not there yet because the policy describes this build, which has no connected tools; its part "Planned for later releases" already names them.
4. Change the lines in the app that say what Ask may send: the footer of Settings › Ask (`AskSettingsView.Strings.modelFooter`: "except a web search you approve" becomes "except a web search you approve and what you let it send to a connected tool"), the Offline line and "Leaves this Mac" in Settings › Privacy, and Reset Settings ("Connected tools stay, and each asks again").

**Privacy Policy, "What leaves your Mac":** "**Connected tools in Ask.** Off until you add one in Settings › Ask. When Ask uses it, the server receives the request you see on the card, which can contain text from your message, your chat or your library, with your token, your IP address and the standard request details your Mac sends. If you sign in with your browser, Halo opens the server's own page there and keeps the sign-in it gets back in your login keychain. A connected tool can also be a program you chose on your Mac, which can itself use the internet. What a server or a program keeps is up to whoever runs it. Halo asks before the first call of each tool in a chat unless you set that tool to Always allow, and before every call once an answer has read text that you did not write."

**Other places in the policy:** "Your questions, chats and attachments are never sent anywhere, except a public query you approve for a web search and what you allow Ask to send to a tool you connected." The keychain list gains "the tokens, sign-ins and program variables of connected tools", what the library holds gains "the servers you connected and their tools", and every sentence that lists what Offline stops gains "and connected tools". The paragraph on Reset Settings says that servers and tokens stay. "Halo's agent and connected tools" leaves the planned section. **Terms:** connected servers and programs are third parties, like the search providers; "it connects to no outside tools or servers" goes.

## Decided while building slices 2, 3 and 4 (2026-12-21)

- **Which names wait (D6).** In an answer without outside text every change of slice 2 runs at once, also with a name the model chose ("give this note a better title"): the owner asked for it, and Undo is there. In one with outside text the target and every new name must be the owner's: a title, a folder, a tag. People, companies, dictionary words and snippets are saved as the owner's own (D7), so their names must be the owner's words in every answer, or the card waits. The text of a snippet counts as such a name, because it goes into every later dictation.
- **What "changed earlier in this chat" means.** What an earlier answer created or changed counts as named, and a rename counts for the note it was asked for, not for the notes whose links followed. Of the same answer only what it created counts. A note that the answer just added to does not: an order in a transcript could add a line first and then trash the note. The same holds for the next answers: a note that an answer with outside text only added to is not named by that (`AskRunner.namedByEarlierChanges`). A line that Ask added in an answer without outside text does name the note, because the owner asked for it.
- **What marks an answer.** Also a part of the message or of an earlier message that is not marked as typed or dictated, an earlier answer whose label is not first-party, an attachment, and a memory with outside words. Slice 1 looked only at passages and attachments. Every answer that was offered tools now saves its label, not only one that used them, or each follow-up would count as outside text.
- **A card holds ids and no names.** `AgentProposal` in `ask_step.arguments` is the frozen `AgentChange`, the journal's position and whether the answer had read outside text. The names on the card come from the library, so a purged item of a bulk card leaves none of its words. The words of an edit are the target note's, whose deletion clears them.
- **"Changed since" is a question to the journal.** An item counts as changed when a later change set names it, when it is gone, or when it is in Trash. The other cards of the same answer do not count, because they were made together. It is asked after the open editors were saved, so typing that was not saved yet counts. A passage of an edit that does not stand there once any more counts too. Do It then closes the card as `failed`. Any other refusal, such as a title that was taken since, keeps the card with a sentence.
- **Labels.** `NoteEdit.added` is Ask's way to label an edit: a label for the units it adds, and a range that is Ask's whole. A new name in a link or a tag is the owner's when they said or approved it, and has the answer's label otherwise, so D7's sentence about renames also holds for a name the model chose.
- **The writer that knows only the owner.** The step refuses a set whose text or title was recorded as the owner's. A move and Trash write no text, so it takes them, and records them as Ask's.
- **One answer can move a meeting to Trash that it cited** (2.10): `v51-ask-cards` keeps a `running` card out of `ask_step_source_removed` while the meeting's row exists. An owner's Trash of the cited meeting still closes a card that waits, because the citation it was read beside is gone. Do It on a card does not: the other cards of that answer go on waiting. Redact and a purge close them in every state.
- **A lost record ends the answer** (2.11): a note's chunk goes while its version stays only for a template, or when two versions share an instant or the clock was set back. The record that the answer read the note goes with it. The answer then ends, as before `v47-ask-steps`, instead of living on where Delete Now could not find it. That is one condition less in the trigger, and no new table. A meeting whose title `list_items` showed is now recorded in `ask_reply_meeting_input` too.
- **Several store calls are one `recordingStep`.** Its closure holds them all, because a step is closed when it returns. When a later one fails, the card shows the part that happened, and the model hears that only a part was done.
- **Two chats cannot wait for each other.** An answer that trashes another chat waits for that chat's work to stop. A chat that is being removed itself is refused.
- **Not here:** renaming a meeting or a chat (D9, "not yet"; the lead, 2026-12-20). `rename` takes a note or a folder.
- **`AgentOffer.writers` has one list of models per slice,** so a model keeps the tools of the slices it passed. `offer_to_remember` has its own list (task 4.3), and `find_memories` follows Memory alone.
- **The early prompt (2.0)** keeps the request of 0 tokens and adds one of 1 token with the real system text, the tools and the count of removals. The app does not send it yet, so in this build typing only loads the model. Prompt reuse is on since `speed-up-answers` 2.6a, and two things in it do not fit an early prompt as it stands. A request that read its prompt starts the five minutes again, so a draft would keep what two earlier questions shared, which can hold passages, for longer than the Privacy Policy says and against that change's "a draft SHALL not extend the five minutes". And `PromptReuse.start` drops the state of the last prompt when the new one does not begin with it, so in a chat that goes on the early prompt would take away what the next question starts from. Task 2.0 says what settles both.
- **`list_items`** shows the suggested action items too, with their status, because taking one on is one of the changes. People are not a part of Look In: a row is a name that the owner added, and nothing else of it is read.
- **Memory's tools are built and off.** They exist only for a model that reads Memory, and `MemoryOffer.models` is empty. The rule "You cannot save anything in Memory" changes only in a prompt that offers the card, so the prompt that `add-agent-memory` measures stays the same.
- **No part of Ask's prompt holds a character that nobody sees (task 1.15a).** `AskPrompt` and `AgentRun.answer` pass every text through `InvisibleText.visible`, the filter of voice commands: the message, the earlier turns, replies and file names, passages, attachments, web excerpts, facts, preferences, changed items and tool results. It comes before anything is counted, cut or escaped, so `<`, U+200B, `/passage>` is escaped as the tag it would become. This holds with tools off too, so it is the one part of this change that the owner gets today. What scripts and emoji need stays, as the filter decides it: the joiners of Persian, Indic scripts and emoji, one variation selector after a character it can vary, and the flags of England, Scotland and Wales. Lost are direction marks, which a model does not need, and stray selectors. The filter drops every control character; vertical tab, form feed and U+0085 become a line feed first (`AskPrompt.seen`), because a copied slide or a text file in pages breaks its lines with them and the words around one would run together. Only the prompt's copy changes: the source card, its offsets and the citation keep the item's own text.
- **The tools find what the model read (task 2.3a).** `edit_note` compares `find` with the note as a person sees it (`InvisibleText.visibleUnits`) and replaces the matching part of the note itself. Hidden characters around the passage stay, and those inside it stay where its start and end are unchanged (`restoring`). The heading of `add_to_note` and a folder's name, for `list_items` too, are compared without them. A vertical tab, a form feed and U+0085 count as the line feed that the model read for them (`AskPrompt.withLineFeeds`), and stay in the note where the start and end of the passage are unchanged. `search_library` is the library's own index, which splits a word at a hidden character, so it finds "Mo", U+00AD, "vers" by "Mo" and not by "Movers", for Ask as for the owner's search. A title that holds one is not found in the owner's typed words, so the change waits on a card, which is the safe side.

## Decided after the audit of slices 2 to 4 (2026-12-22)

- **A waiting card shows every text that Do It would write.** The text of a snippet and the new text of an action item stood in the frozen call and not on the card, although the snippet waits because of that text. The store now gives both as the card's `before` and `after` (`AskSteps.waitingText`), so they are its Changes like the lines of an edit. The sentence of an action item names a new text also beside a status ("change the text of Send the deck and mark it as done"), because the Changes are folded. A card that waits also lists every item by name, not five: the owner cannot approve "and 45 more".
- **A line of an older summary is gone.** Do It on a suggested action item ran, and said Done, after a new summary had taken the place of the one that held it: no list and no page showed the change. `AskCards.live` now counts such a line as one in Trash. An item that the owner or Ask took on moves with the current summary, so its card still runs.
- **Ask's words on an action item raise the line's label.** `editMeetingSummaryLine(id:_:words:at:)` takes the label of the words: the answer's for a new text, and for an owner's name the owner's when they said or approved it. The label never goes down, also not with Undo, as the label that a line has from its meeting. The owner's own edits go on without one. The title of a note has no label of its own that could be raised, so that half is task 1.15c, a condition for `AgentOffer.isEnabled`.
- **Left as they are.** `edit_note` does not find a passage over two lines in a note with Windows line ends when the model writes a plain line feed: that belongs with the CRLF work on the line merge (N-2 of the audit of `agent-notes`). Undo of an edit brings the text back exactly, but in 6 of 301 random edits one line break at the edge of a clipping lost its third-party label. No word is in it.

## Review

An independent review on 2026-12-19 read this plan against 3b5e97e42, `feature/engine-qwen4` (1b0209862) and `feature/add-agent-memory` (c235e62d0 and its open edits). Nothing was built and no test ran. The triggers were tried with `/usr/bin/python3` on an in-memory SQLite database made from the repository's migrations v1 to v43. Only the two trigger findings (the blanked answer and the waiting card) were reproduced; the others come from reading the code, so their tests must first fail without the fix. The named files, types and functions that were looked up exist, except one wrong line number, and the gate scores match the catalog. These parts were wrong or missing:

| Finding | Evidence | Change |
|---|---|---|
| **Changing a note that the answer had read would blank the answer.** Edit, move, Trash, and Trash of a meeting all ended as an empty, stopped, erased reply. This hits the main use of slices 1 and 2. | `v25-ask-retrieval-lineage.sql`, `v22`, `v21`; reproduced for all four | A `running` step before the write and a condition in the two triggers (D7, D8). With it all four keep the answer, another chat's answer still ends, and a later purge still erases |
| **Undo of a created note left an empty note without a title.** Task 1.10 expected Trash. | `Reversal.revertNote` and `mergedNote` in `ChangeSet.swift` revert title and body only; `NotesCoordinator.registerCreationUndo` handles it apart | `LocalStore.undoStep` (D7) |
| Undo from a card went straight to the store, past open editors | The comment on `NotesCoordinator`: the one path for every note write | `NotesCoordinator.undoStep` |
| A waiting card kept the words of a note after Delete Now | Reproduced with the planned trigger alone | Two more triggers (D8) |
| An answer that moved a cited note to Trash could not be saved | `AskRetrievalBindings.checkedSources` throws `conflict` when a source no longer resolves | The runner leaves those sources out (D8) |
| An answer that opened a note was not erased with it | Only indexed passages are bound | `open_item` binds the note's chunks (D8) |
| Stop during a write could show "not saved" for the owner's typing | `NotesCoordinator.held` calls `flush`, which fails in a cancelled task | Writes run in a task that Stop does not cancel (D3) |
| The task-local value is not visible inside the database closure | GRDB runs it on its own queue; `VaultWorkTrace` binds its value again for this reason | `write` copies it first (D7) |
| "Outside text cannot give orders" claimed too much | An order about an item that the owner named for another reason passes D6 | The limit is stated and measured with 10 cases. The rule itself stays, because it is the owner's |
| The speed bar could not be met, and nothing was decided for that case | 900 tokens at 0.8 to 0.9 s per 1,000 | New bars, prompt reuse before slice 2, and the early read in task 2.0 (D17, Risks) |
| The proposal said that every connected call is shown before it goes | Allow in This Chat and Always allow skip the card | Reworded |
| Titles of meetings and imported notes were read as the owner's | Calendar invitations, `TaintRuns.title` | Rows of `list_items` carry a label (D5) |
| `trashConversation` was to be called on the store | `AskRunner.trashConversation` first stops that chat's work | Task 2.3 |
| Reset Settings would have removed servers and tokens | It keeps the Exa key today | Same rule for both (D14) |
| Departures from the synthesis were not recorded | D13 there names the Swift SDK, `mcp.json`, a ledger, 8 steps | D12 says so, and tasks 1.22 and 5.8 update it |
| Slice 1 was called L | 26 tasks in five packages | XL, in two pull requests |

Kept after a second look: no merge of the old branches, the loop inside `AskRunner`, no new dependency, people with the author `owner`, adding allowed after outside text, and Halo's own small MCP client.

Still open: every bar is unmeasured; a base 16 GB Mac has not been tried; Ask cannot do everything the owner's buttons can (the "not yet" list in D9); and until both branches are merged only tasks 1.1 to 1.6 can start (`tasks.md`).
