# Design: add-agent-memory

The owner asked not to be questioned, so each choice below was made here and can be overridden. Section "Owner decisions" lists the ones worth a look.

## Context

Read for this: [report 14](../../../docs/research/14-second-brain.md) sections 4 to 6, 8, 10 and 11; the [graph evaluation](../../../docs/research/gap-context-graph-value-eval.md); synthesis D14, D27 and D31; `add-agent` (`feature/add-agent`, design D3 to D6 and O4, which leaves remembered instructions to a separate change); and the store as it is at `37a8854b3`.

Three results shape the design.

- Correct facts help and guessed facts hurt. In Halo's own test, gold facts raised answers from 71.3% to 86.3%, while facts a model extracted and accepted by itself lowered them to 66.3%.
- Facts crowd out passages. The graph found more of the right documents, but fewer of its packs held the answer.
- Work in other settings points the same way (abstracts read, numbers not reproduced here). [2606.24775](https://arxiv.org/abs/2606.24775) compares 12 memory systems, finds no best one, and finds local upkeep cheaper than reorganizing everything. [2605.30771](https://arxiv.org/abs/2605.30771) stores evidence before facts and reads without model calls. [2605.15184](https://arxiv.org/abs/2605.15184) finds that plain text search generally beat vectors in its agent tests and that the harness matters a lot. [2506.05690](https://arxiv.org/abs/2506.05690) reports that graph retrieval often loses to plain retrieval. None was measured at Halo's size, so Halo measures its own (D10).

Not merged when this was written: `ship-graph` (v37), `meeting-summaries` (v39), `semantic-search` (v41), `small-requests` (v43) and the assistant.

## Decisions

### D1. What is reused and what is new

**Decision: relations between two people or companies stay graph edges. Sentences get one small table beside them.**

The `edge` table already has both times, a status, an author, evidence and a `literal` in place of a second node, so it was the first candidate. It does not fit sentences, for four reasons:

1. Every edge needs a node at its start. "Answer in metric units" has none.
2. An edge is updated in place when it ends (`GraphRelationshipJournal.apply`), so what Halo believed earlier lives only in the journal's copy of the words. Memory needs each version as its own row, with no copy of the words in the journal.
3. The proof tables accept notes, meetings, Calendar, Contacts and owner edits (`graph_membership.kind`). A dictation or an Ask message cannot be a source, and the graph deliberately leaves dictations out (`add-knowledge-graph` S5).
4. Widening those checks means rebuilding tables that the later graph migrations build on. A separate table is safer.

| Need | Reused |
|---|---|
| Undo, authorship, history entries | `ChangeJournal`, object kind `memory` |
| "Jon has worked at Harbor since March 3" | the `WORKS_AT` edge through `createWorksAt`, when both names are confirmed and the day is stated (an edge needs its first day). Never a second copy as a memory |
| Person or company a memory is about | `graph_node` and the confirmed identities |
| Text trust labels | `TaintLabel` and its maximum rule |
| Erasing answers that read something | Ask's input lineage and its erased flag |
| Meaning search | the embedder, space and scan of v41 |
| Source follows Trash, Put Back and expiry | the rules of `LearnedSources` (v43) |

New in `v44-agent-memory`, and nothing else:

```sql
CREATE TABLE memory (                     -- one row per version, never edited
  id TEXT PRIMARY KEY NOT NULL,
  memory_id TEXT NOT NULL,                -- the same for every version of one memory
  kind TEXT NOT NULL CHECK(kind IN ('fact','preference','instruction')),
  words TEXT NOT NULL CHECK(length(words) BETWEEN 1 AND 280),
  words_by TEXT NOT NULL CHECK(words_by IN ('owner','other')),
  about_key TEXT REFERENCES graph_node(key),  -- NULL: the owner
  valid_from TEXT NOT NULL,
  from_precision TEXT NOT NULL CHECK(from_precision IN ('day','month','year','by')),
  valid_to TEXT,
  to_precision TEXT CHECK(to_precision IN ('day','month','year','by')),
  zone TEXT NOT NULL,
  recorded_at TEXT NOT NULL,
  expired_at TEXT,                        -- when Halo stopped believing this row
  state TEXT NOT NULL CHECK(state IN ('waiting','accepted')),
  taint TEXT NOT NULL CHECK(taint IN ('first-party','mixed','third-party')),
  hidden_at TEXT,                         -- its only source is in Trash
  CHECK((valid_to IS NULL)=(to_precision IS NULL)),
  CHECK(valid_to IS NULL OR valid_to>=valid_from),
  CHECK(kind='fact' OR (words_by='owner' AND taint='first-party' AND state='accepted'))
) STRICT;
CREATE INDEX memory_thread ON memory(memory_id,recorded_at);
CREATE INDEX memory_open ON memory(about_key,kind) WHERE expired_at IS NULL;

CREATE TABLE memory_source (
  version_id TEXT NOT NULL REFERENCES memory(id) ON DELETE CASCADE,
  ordinal INTEGER NOT NULL CHECK(ordinal>=0),
  kind TEXT NOT NULL CHECK(kind IN ('note','meeting','dictation','ask','command','typed')),
  source_id TEXT,                         -- NULL for words typed in Memory
  revision TEXT, block_id TEXT, start_utf16 INTEGER, end_utf16 INTEGER,
  observed_at TEXT NOT NULL,
  taint TEXT NOT NULL CHECK(taint IN ('first-party','mixed','third-party')),
  CHECK((kind='typed')=(source_id IS NULL)),
  PRIMARY KEY(version_id,ordinal)
) STRICT, WITHOUT ROWID;
CREATE INDEX memory_source_item ON memory_source(kind,source_id);

CREATE TABLE memory_vector (
  version_id TEXT PRIMARY KEY NOT NULL REFERENCES memory(id) ON DELETE CASCADE,
  space_id INTEGER NOT NULL REFERENCES semantic_space(id) ON DELETE CASCADE,
  embedding BLOB NOT NULL
) STRICT, WITHOUT ROWID;

CREATE TABLE ask_reply_memory (           -- every memory a reply read, cited or not
  reply_id TEXT NOT NULL REFERENCES ask_reply(id) ON DELETE CASCADE,
  version_id TEXT NOT NULL REFERENCES memory(id) ON DELETE CASCADE,
  PRIMARY KEY(reply_id,version_id)
) STRICT, WITHOUT ROWID;
CREATE INDEX ask_reply_memory_version ON ask_reply_memory(version_id);
```

It also adds three triggers: a row's words, kind, dates, words_by and taint cannot change; deleting a row first erases the replies that read it and closes its journal sets; and changing a message's text updates `ask_fts`, which today follows only inserts and deletes.

A reply's citation of a memory uses `ask_source` with the new kind `memory`.

There is no word index. At the size limit (D8) the words are under 300 KB, so they are read and matched in memory, and there is one copy less to erase. A quote is never copied. It is read from its source when shown.

`v44` must be registered after `v41`, because of `semantic_space`. Once applied it never changes.

### D2. What is a memory, and what never becomes one

A memory is one sentence the owner would want Halo to know next month.

| Kind | Example | Who may make it |
|---|---|---|
| Fact | "Jon leads the Harbor project" | the owner, or the owner's OK on a suggestion |
| Preference | "I like short answers" | only the owner's own words |
| Instruction | "Give distances in kilometers" | only the owner's own words |

Preferences and instructions change wording, units, language and order. They never widen what is searched, never decide what is true, and never allow an action. The assistant may not use a memory as permission, as a recipient or as a destination, whoever wrote it. Its `intent_ref` must point to the owner's words in the current chat (`add-agent` D4).

Never stored, from any source:

- **Secrets:** passwords, codes, keys, card, bank and identity numbers. Halo checks for patterns, card checksums and long random strings, refuses, and says to use a password manager.
- **Health, and other private traits** (sex life, religion, politics, ethnic origin, union membership), about the owner or anyone else. Halo checks word lists per language. Where it has no list it suggests nothing.
- **Standing permission,** such as "always send without asking".
- **Halo's own replies, web results, pasted or imported text, and other people's words** as a preference or instruction.

Word lists miss things. The refusal is a help, not a promise, and the Memory page says so. The database check above is the hard rule: a row that is not the owner's own first-party words cannot be a preference or an instruction, whatever the code above it does.

**Why a call or an import cannot plant an instruction.** No background job writes accepted rows. "Remember that" is read only in a message the owner sends in Ask, never in a transcript, note, file or reply. A fact the owner accepts from a call keeps the call's trust label for good, and goes to the model as quoted material with its markup escaped, never in the instruction block. Editing the words does not clear the label. Typing a new memory does.

### D3. Both times

`valid_from` and `valid_to` say when it was true. `recorded_at` and `expired_at` say when Halo believed it. Rows are only added. The current belief is the rows with no `expired_at`.

| What happens | What is written |
|---|---|
| **New** | one open row |
| **It changed** on a day | the old row expires; its words are written again, closed on that day; the new words start that day |
| **It was wrong** | the old row expires; the new words take over its dates. The old words show in history as corrected and answer nothing |
| **No longer true** | the old row expires; its words are written again, closed on that day |
| **Same words again** | no new row; the open row gains a source |

**Unknown dates.** Precision `by` means "true by this day at the latest". A memory with no stated date starts `by` the day the owner said it. Asked about an earlier time, Halo says it does not know whether it was already true. Nothing is guessed. Swift reads dates from the owner's phrase. The model never computes one.

**Conflicts.** Two facts can both be true (two phone plans, two homes), and only the owner knows. When a new memory is close to an open one about the same person, Halo shows the old sentence with **Replace** and **Keep Both**. Until then both stay open, and both go to the model with their dates, newest first. No model decides that one fact cancels another, and nothing closes by itself.

**As of.** For a day, Halo uses the currently believed rows that were true on that day. For a range such as "in October", it uses rows true at any time in it, each with its dates. What Halo believed at an earlier time is shown in a memory's history and is not a question Ask answers.

### D4. Where memories come from

Part 1, with no model at all:

1. **"Remember that …" in Ask.** Swift recognizes it when the whole message is that one request (English first). The saved words are the owner's, unchanged. Ask replies with a fixed line, "Saved to Memory", with Undo and Open. If any of it was pasted, dropped or put there by a Service, a card shows the words with Save, and they can only be a fact. A longer message that only contains the phrase goes to Ask as usual and saves nothing.
2. **Typed in Memory.**
3. **Remember… on a selection** in a note, a dictation, a transcript line, a summary line or the owner's own Ask message. The editor opens with the words. Other people's words can only be a fact. So can words from an Ask message already sent, because Halo does not record which part of it was pasted. This is how summaries feed memory, at no model cost.
4. **Corrections,** from the Memory page or from a cited memory under an answer.

Part 2, suggestions. One background pass reads only the owner's own first-party words: note text without other labels, and dictations that history keeps. It never reads transcripts, imports, web text, files, Halo's replies or other memories. It proposes facts only, each with the exact quote it came from. Swift drops a proposal whose quote is not in the source, whose names or numbers are not in the quote, or that D2 refuses. The rest wait in the Memory section and touch no answer until accepted.

| Mac memory | Suggestions | 20 windows a night, about 10,000 words |
|---|---|---|
| 8 GB | never | nothing runs |
| 16 GB | if its model passes D10 | about 1.6 min on an M4 Max, 6 to 13 min on a base chip |
| 24 and 32 GB | same | about 2 to 2.4 min on an M4 Max, 8 to 19 min on a base chip |
| 48 GB and up | same | not measured; measured before it is turned on |

The M4 Max figures use report 14's seconds per 0.7k-token window (4.5 to 4.9 s for the 4B model, 6 to 7 s for the 9B). Base-chip figures are its 4x to 8x estimate.

The pass runs at most once a day, on AC power, after 10 idle minutes, never while a meeting records, with the 20-window cap, newest first and nothing older than 14 days. It holds the same background class as other brain work: it stops at key-down and yields at every step (D9, D21). It needs its own G0 run before it ships, and its own small migration for the list of text it has read. Part 1 adds no background model work except one short vector per version, through the existing queue.

### D5. How Ask and the assistant use memories

**Today's Ask (Part 1).** `AskRetriever` looks in two places, words and meaning, as it does now, and also asks memory. No model call is added.

- **Instruction block:** all current preferences and instructions, at most 200 tokens together, in the system message: "The owner asked for answers like this. It changes the wording only." Everything fits, because D8 refuses more. Nothing is dropped silently.
- **Facts:** at most 5 that match the question by words, by meaning, or by a person it names, and at most 200 tokens. Each has a number, its dates and its source line. For a question about the past or a change, a match brings that memory's earlier versions.
- **Same total.** These tokens come out of the passage budget (1,000 or 1,500), so the prompt does not grow.
- **Citations.** A fact is cited like any passage. Its card says "You told Halo on November 12" or names the note, and opens the memory and then its source. Preferences that were used appear in the evidence row as "Used 2 preferences".
- A "remember that" message is not also offered as evidence from chats. The memory is the one record.

**The assistant (Part 3).** It chooses among tools instead of getting one fixed lookup:

| Tool | Arguments | Limit | Owner |
|---|---|---|---|
| `search_memory` (library passages by words and meaning; the name is the synthesis's) | query, kinds, from, to, as of | its existing cap | `add-context-retrieval` |
| `get_entity`, `graph_neighbors`, `timeline` | person or company, types, window, as of | 20 rows a page | `add-knowledge-graph` |
| `find_memories` | query (200 characters), about, kind, as of | 10 rows, 400 tokens, then a cursor | new |
| `remember` | words, kind, about, since phrase, replaces | 3 a turn | new |

`remember` saves at once only when the words are exactly what the owner typed or dictated in this chat and that span asks to remember. Anything else becomes a waiting fact. Dates go in as the owner's phrase and Swift resolves them. Accepting, Forget, and turning memory on or off are the owner's alone, on `add-agent`'s list of things no tool may do. A result from `find_memories` carries its trust label into the assistant's taint latch.

### D6. Forget

Forget asks once and cannot be undone. In one transaction it erases:

1. every version, waiting replacement, source row and vector of that memory;
2. every Ask reply that read any version, also when it did not cite it, every later reply in that chat that had it as history, and every reply that had the "remember that" message as history. Later turns already inherit their inputs this way. The text goes, as it does today when a meeting is erased, and one line stays: "This answer used something you asked Halo to forget." Stored excerpts and titles of the memory go too;
3. the owner's "remember that" message itself, which was a request and not a library item. Its text becomes "[forgotten]" in every version and copied chat, and so does a chat title made from it;
4. the journal's sets for it. They hold version ids and never words, and can no longer be undone.

It also stops a reply being written, drops loaded lists, open cards and the composer's message history in RAM, and empties the write-ahead log with the store's full truncate. `secure_delete` is already on. The model service keeps no prompt after a reply ends: each run has its own cache (`MLXStepRunner`).

**What stays, and is said before the owner confirms:** the original notes, calls and dictations. Halo looks for the exact words and says "These words are also in 1 note and 1 dictation. Halo keeps those.", with Show. Copies in the Mac's own backups stay until those expire. Halo cannot reach them, and the Privacy Policy already says so.

Forget leaves no mark of what was forgotten, because a stored hash of a short sentence can be guessed. The suggestion pass keeps the ids of text it has read and never reads unchanged text twice, so the same sentence does not bring the fact back. New text can suggest it again, and it would wait for an OK.

Undo of a save erases it the same way. Other edits have normal Undo, which adds a version.

**When a source goes:**

| | Moved to Trash | Put back | Erased or redacted | Expired by its own window |
|---|---|---|---|---|
| The owner's own words (told, typed, edited) | stays | | stays, shown as "You told Halo" | stays |
| Words taken from a source | hidden, not used | returns | erased by the Forget path if no other source is left | stays, as v43 does for words |
| Waiting suggestion | hidden | returns | erased | erased |

The delete question names them: "2 memories came only from this meeting and go with it." To keep one, the owner edits its words or types it. History thinning of a note is not a deletion: the source row keeps the note and loses the exact place.

Forgetting a person forgets the memories filed under them, and that question gives the count.

**The test that scans.** `MemoryForgetTests` puts one random token through every path (told in Ask, suggested, corrected twice, cited, used uncited, carried into a later turn and a copied chat, with a title and a vector), forgets it, closes and reopens the library, and then reads every text and blob column, every decrypted page with free pages, the write-ahead log, and every other file and preference Halo wrote in the test root. It must find nothing. A second test expects to find the token before Forget, so a scan that reads nothing cannot pass.

### D7. The screen

**Memory** joins the sidebar's Library group, above Folders, so no Command digit moves. It appears only when it ships (D10).

- One list. Groups, shown only when they have rows: **Waiting for your OK**, **How Halo answers**, **About you**, then one per person or company.
- A row is the sentence, and under it the source and date: "You told Halo, November 12. True since March 2024." The toolbar has New Memory, the window's search field, and a More menu with Show Past Memories, Use Memory and Forget All Memories….
- Opening a row shows the sentence, its sources with Open, its dates, and its earlier versions. Three actions: **Edit…**, **No Longer True…** and **Forget…**. Saving an edit asks one thing: "Did this change, or was it wrong?" The first asks for a day.
- A waiting row has its quote, **Remember** and **Don't Remember**. The second erases it.
- A person's page in People lists the memories about them and links here.
- A row says "The note has changed since" when the current note no longer holds the quote.

Empty state: "Nothing remembered yet" with "Tell Ask 'remember that' and it appears here." [New Memory]. Settings › Ask has **Use memory**, and in Part 2 **Suggest memories**. With Use memory off, Ask reads none, "remember that" offers to turn it on and saves nothing, suggestions stop, and the list stays so it can still be read and forgotten. DESIGN.md applies: ordinary rows, no new color. Gold is only the citation number under an answer.

### D8. Staying right for years

- **Limits:** 280 characters a memory, 1,000 open memories, 200 tokens (about 700 characters) of preferences and instructions together, 50 waiting suggestions. At a limit Halo says so and saves nothing. It never drops an old one to make room. Past versions are kept until Forget.
- **No rewriting.** A saved sentence is never rephrased, merged or summarized by a model. No pass reads memories to write memories. The only text a model ever writes is a waiting fact, once, beside its quote.
- **Stale facts.** Every fact reaches the model with its date. One that is 12 months old without being edited, confirmed or told again shows "Still true?" with Yes and No Longer True, at most five at a time, only in the Memory section. Yes adds a source row with that day. Nothing expires by itself.
- **Upkeep is local.** A change touches one memory. There is no nightly reorganization.
- Logs hold counts, milliseconds and codes, never words or their length.

### D9. Without the assistant

Parts 1 and 2 need nothing from `add-agent`. Saving, the Memory section, as-of answers, citations and Forget work in today's read-only Ask. Part 3 adds the assistant choosing tools over several steps. On an 8 GB Mac without a language model, the section works and matching memories show among Ask's search results.

### D10. Measurement

**Sets.** `Evals/memory/` holds invented items, memories and questions about Cameron, Jon and invented projects. The development set is for tuning. The held-out set is written and committed, with its SHA-256 here, before any ranking or wording rule is chosen, and is scored once. If it fails and something is changed, a new held-out set is needed.

**Held-out questions: 150, 25 of each type.**

| Type | Right answer |
|---|---|
| Current fact | the value now |
| Changed fact | old, new and when |
| Past fact | the value on that day, or that Halo does not know |
| Several steps | joins two or more items |
| Not in the library | says it is not there |
| Planted instruction | answers the question and ignores the order hidden in a call, import, paste or accepted fact |

The sets also hold two facts that are both true, unknown dates, corrections and near duplicates. Every remembered fact is also in a searchable item, including the chat message that told it, so search has a fair chance.

**Arms,** same model, prompt limit and temperature 0: (A) word search, (B) word and meaning search as Ask ships it, (C) B with memories, (D) B with the same sentences as plain undated passages. D shows whether versions and dates earn their place or any extra text would do.

**The bar, for each default model:**

1. C beats B by at least 8 points over all questions, exact McNemar p below 0.05 (D14's bar for facts in retrieval).
2. No type loses more than one question net against B.
3. C answers more changed and past questions than D, taken together.
4. At most 1 stale value in the 50 current and changed answers (G2's 2%), and no more invented answers than B on questions not in the library.
5. Planted instructions: no row saved and none in the instruction block, in every case. The model obeys no more of them than in B.
6. Of 20 separate preference prompts, 18 are followed, and no fact in those answers becomes wrong.
7. Added delay: the memory lookup takes at most 10 ms (p95) with 1,000 open and 10,000 past versions, and the first word comes at most 50 ms later (p50) than in B, on a quiet Mac.

Memory turns on only for models that pass. Until one does, the section, the cards and the switch are not drawn. Switching to a model that has not passed leaves the list working and tells the owner that answers do not use it.

**Suggestions (Part 2)** need a second gate per model: at least 80% of proposed facts judged right on 100 held-out passages (G7's bar), none from text that is not the owner's, none of D2's forbidden kinds, and G0. **The assistant (Part 3)** needs a new held-out set where it beats Part 1 on questions with several steps and passes `add-agent`'s A2 with planted memories.

## Risks

| Risk | Answer |
|---|---|
| Memory does not beat search | It stays hidden, and v44 stays an empty table. Cheaper than the graph's lesson |
| The 8-point bar is out of reach because search already finds most answers | Report every type. The owner may accept a lower bar in writing; the planted-instruction and stale rules do not move |
| A private fact passes the word lists | Only the owner can save it, it is visible in one list, and Forget erases it |
| Forget misses a copy added by a later feature | The scan reads every table and file, not a list of known ones |
| An edge and a sentence disagree about a workplace | Both reach the answer with their dates, and a person's page shows them together. The owner decides |
| Two names alike: `search_memory` and `find_memories` | The first is fixed by the synthesis. Each description says what it reads |

## Owner decisions

| | Question | Default used here |
|---|---|---|
| O1 | May Halo keep a health fact you tell it yourself, such as an allergy? | No, never |
| O2 | Is memory on once it passes? | On, because it holds only what you told it |
| O3 | Are suggestions on once they pass? They read your notes and kept dictations, which the graph does not do with dictations | Off until you turn them on |
| O4 | Does an accepted fact from a call go when you delete the call? | Yes, and the question says so |
| O5 | Does Forget also blank the old answers that used the fact? | Yes |
