# Design: add-agent-memory

The owner asked not to be questioned, so each choice below was made here or by the lead and can be overridden. "Owner decisions" lists the ones worth a look. An independent review on 2026-12-18 asked for ten changes. All ten are in the text, and "Where the review was not followed to the letter" gives the differences.

## Context

Read for this: [report 14](../../../docs/research/14-second-brain.md) sections 4 to 6, 8, 10 and 11; the [graph evaluation](../../../docs/research/gap-context-graph-value-eval.md); synthesis D14, D27 and D31; `add-agent` (`feature/add-agent`, design D3 to D6, O4 and its Integration section); and the store at `37a8854b3`.

- Correct facts helped. Guessed facts did not help, and may have hurt. In Halo's own 80-question test, gold facts raised answers from 71.3% to 86.3%. Facts a model extracted and accepted by itself gave 66.3% (5 wins, 9 losses, p = 0.42).
- Gold facts did not improve questions about a change (0.71 with and without them).
- Facts crowd out passages. The graph found more of the right documents, but fewer of its packs held the answer.
- Work in other settings points the same way (abstracts read, numbers not reproduced here): [2606.24775](https://arxiv.org/abs/2606.24775) finds no best memory system among 12 and finds local upkeep cheaper than reorganizing, [2605.30771](https://arxiv.org/abs/2605.30771) stores evidence before facts, [2605.15184](https://arxiv.org/abs/2605.15184) finds plain text search generally ahead of vectors in its agent tests, and [2506.05690](https://arxiv.org/abs/2506.05690) reports that graph retrieval often loses to plain retrieval. Halo measures its own (D9).

## Decisions

### D1. What is reused and what is new

**Decision: a memory is one sentence in one place, the `memory` table.** "Jon has worked at Harbor since March 3" is a memory too, not a graph edge. The graph keeps the relations it already has.

The `edge` table was the first candidate, since it has both times, an author and a literal value. Three things rule it out:

1. An edge is updated in place when it ends (`GraphRelationshipJournal.apply`). Memory needs each version as its own row.
2. Its proof tables accept notes, meetings, Calendar, Contacts and owner edits. A dictation or an Ask message cannot be a source, and the graph leaves dictations out on purpose (`add-knowledge-graph` S5).
3. Removing an edge hides it. Forget must erase it, and no reply records that it read an edge.

Reused: `ChangeJournal` (object kind `memory`, version ids only, never words), `TaintLabel` and its maximum rule, Ask's parent links between messages, `ask_source` with the new kind `memory`, and the pending-cleanup table of the meeting purge.

New in `v44-agent-memory`, and nothing else:

```sql
CREATE TABLE memory (                     -- one row per version; only expired_at is ever set later
  id TEXT PRIMARY KEY NOT NULL,
  memory_id TEXT NOT NULL,                -- the same for every version of one memory
  kind TEXT NOT NULL CHECK(kind IN ('fact','preference')),
  words TEXT NOT NULL CHECK(length(words) BETWEEN 1 AND 280),
  made TEXT NOT NULL CHECK(made IN ('told','typed','taken')),
  taint TEXT NOT NULL CHECK(taint IN ('first-party','mixed','third-party')),
  valid_from TEXT NOT NULL,               -- first day, YYYY-MM-DD; a month or year is stored as its first day
  from_precision TEXT NOT NULL CHECK(from_precision IN ('day','month','year','by')),
  from_zone TEXT NOT NULL,
  valid_to TEXT,                          -- first day it was no longer true
  to_precision TEXT CHECK(to_precision IN ('day','month','year','by')),
  to_zone TEXT,
  recorded_at TEXT NOT NULL,
  expired_at TEXT,                        -- when Halo stopped believing this row
  CHECK((valid_to IS NULL)=(to_precision IS NULL) AND (valid_to IS NULL)=(to_zone IS NULL)),
  CHECK(valid_to IS NULL OR
    substr(valid_to,1,CASE to_precision WHEN 'year' THEN 4 WHEN 'month' THEN 7 ELSE 10 END)>=
    substr(valid_from,1,CASE to_precision WHEN 'year' THEN 4 WHEN 'month' THEN 7 ELSE 10 END)),
  CHECK(kind='fact' OR (made IN ('told','typed') AND taint='first-party'))
) STRICT;
CREATE INDEX memory_versions ON memory(memory_id,recorded_at);
CREATE UNIQUE INDEX memory_one_open ON memory(memory_id) WHERE expired_at IS NULL AND valid_to IS NULL;

CREATE TABLE memory_source (
  version_id TEXT NOT NULL REFERENCES memory(id) ON DELETE CASCADE,
  ordinal INTEGER NOT NULL CHECK(ordinal>=0),
  kind TEXT NOT NULL CHECK(kind IN ('note','meeting','dictation','ask','typed','kept')),
  source_id TEXT,                         -- NULL for words typed in Memory and for Keep
  revision TEXT, block_id TEXT, start_utf16 INTEGER, end_utf16 INTEGER,
  observed_at TEXT NOT NULL,
  taint TEXT NOT NULL CHECK(taint IN ('first-party','mixed','third-party')),
  CHECK((kind IN ('typed','kept'))=(source_id IS NULL)),
  PRIMARY KEY(version_id,ordinal)
) STRICT, WITHOUT ROWID;
CREATE INDEX memory_source_item ON memory_source(kind,source_id);

CREATE TABLE ask_reply_memory (           -- every version a reply read, cited or not
  reply_id TEXT NOT NULL REFERENCES ask_reply(id) ON DELETE CASCADE,
  version_id TEXT NOT NULL REFERENCES memory(id) ON DELETE CASCADE,
  PRIMARY KEY(reply_id,version_id)
) STRICT, WITHOUT ROWID;
CREATE INDEX ask_reply_memory_version ON ask_reply_memory(version_id);

CREATE TABLE agent_input_span (           -- where each part of a sent message came from; no row means unknown
  version_id TEXT NOT NULL REFERENCES ask_version(id) ON DELETE CASCADE,
  ordinal INTEGER NOT NULL CHECK(ordinal>=0),
  start_utf16 INTEGER NOT NULL CHECK(start_utf16>=0),
  end_utf16 INTEGER NOT NULL,
  origin TEXT NOT NULL CHECK(origin IN ('typed','dictated','outside')),
  taint TEXT NOT NULL CHECK(taint IN ('first-party','mixed','third-party')),
  source_kind TEXT, source_id TEXT, source_revision TEXT,   -- for dictated text, the dictation
  CHECK(end_utf16>start_utf16),
  CHECK(origin='outside' OR taint='first-party'),
  CHECK((source_kind IS NULL)=(source_id IS NULL)),
  PRIMARY KEY(version_id,ordinal)
) STRICT, WITHOUT ROWID;
CREATE INDEX agent_input_span_source ON agent_input_span(source_kind,source_id);

ALTER TABLE ask_version ADD COLUMN copied_from TEXT;      -- the first original's id, when a chat is branched
CREATE INDEX ask_version_copied ON ask_version(copied_from) WHERE copied_from IS NOT NULL;
ALTER TABLE ask_reply ADD COLUMN erased_for TEXT CHECK(erased_for IN ('memory'));

CREATE TRIGGER memory_fixed BEFORE UPDATE ON memory
WHEN OLD.expired_at IS NOT NULL OR NEW.expired_at IS NULL
  OR (NEW.id,NEW.memory_id,NEW.kind,NEW.words,NEW.made,NEW.taint,NEW.valid_from,NEW.from_precision,NEW.from_zone,
      NEW.valid_to,NEW.to_precision,NEW.to_zone,NEW.recorded_at)
  IS NOT (OLD.id,OLD.memory_id,OLD.kind,OLD.words,OLD.made,OLD.taint,OLD.valid_from,OLD.from_precision,OLD.from_zone,
      OLD.valid_to,OLD.to_precision,OLD.to_zone,OLD.recorded_at)
BEGIN SELECT RAISE(ABORT,'a memory version cannot change'); END;

CREATE TRIGGER memory_source_rule BEFORE INSERT ON memory_source
WHEN EXISTS(SELECT 1 FROM memory m WHERE m.id=NEW.version_id AND (
    instr('first-party mixed third-party',NEW.taint)>instr('first-party mixed third-party',m.taint)
    OR (m.kind='preference' AND (NEW.taint<>'first-party' OR NEW.kind NOT IN ('typed','ask','dictation')))))
BEGIN SELECT RAISE(ABORT,'a source this memory may not have'); END;

CREATE TRIGGER memory_source_fixed BEFORE UPDATE OF version_id,kind,taint,observed_at ON memory_source
BEGIN SELECT RAISE(ABORT,'a memory source cannot change'); END;

CREATE TRIGGER ask_fts_version_text AFTER UPDATE OF text ON ask_version
BEGIN UPDATE ask_fts SET your_words=NEW.text WHERE rowid=NEW.rowid; END;
```

- The rules in D2 are real triggers. `memory_source_rule` refuses a source less trusted than its memory. It also refuses any source of a preference that is not the owner's own first-party Ask message, dictation or typing.
- The tables and triggers were tried in SQLite 3.54.0, in memory, on top of `v6-ask.sql`: 32 statements, each accepted or refused as intended. Task 1.3 turns these cases into Swift tests.
- `agent_input_span` is the table `add-agent` plans, built here once. Whichever change merges second uses the first one's table. It holds no text.
- A memory's words are copied nowhere else. They are read into RAM and matched there (1,000 open rows of at most 280 characters), so there is no word index. Past versions are read only when a memory is opened or a question asks about the past.
- There are no memory vectors in the first version. If word lookup misses the right memory in its first five for more than 10% of the development questions, a later migration adds them.

### D2. What is a memory, and what never becomes one

| Kind | Example | Who may make it |
|---|---|---|
| Fact | "Jon leads the Harbor project" | the owner |
| Preference: how Halo should answer | "I like short answers", "Give distances in kilometers" | only the owner's own words |

Instructions had the same rules as preferences everywhere, so they are one kind. Swift sets the kind from a few fixed forms ("I like", "I prefer", "always", "answer in", "give") and otherwise uses a fact. The saved line names the kind, and the owner can change it in Memory.

**The owner's own words** are words the owner typed or dictated to Halo in order to be remembered. The `made` column stores this for good:

| `made` | How the words came | Own words |
|---|---|---|
| `told` | an Ask message, or a part of one, whose every span is `typed` or `dictated` | yes |
| `typed` | typed or dictated into the editor in Memory | yes |
| `taken` | selected in a note, dictation, transcript, summary or message, or any other or unknown origin | no |

An edit adds a version that keeps `made` and the trust label of the one before it. So editing a fact from a call never turns it into the owner's own words. To make it theirs, the owner adds a new memory.

Preferences change wording, units, language and order. They never widen what is searched, decide what is true, or allow an action. A memory is never permission, a recipient or a destination.

Never saved when Halo recognizes it:

- **Secrets:** passwords, codes, keys, and card, bank and identity numbers.
- **Other private traits,** about anyone: sex life, religion, politics, ethnic origin, union membership.
- **Health of someone else.** A health fact about the owner is allowed when the owner typed or dictated it in the first person and pressed Save. In Ask it always shows the Save card, also for the exact form. Halo never suggests one.
- **Standing permission,** such as "always send without asking".
- **Halo's replies and web results.**

The number and key checks work in every language. The word lists are English in the first version. They miss things, and the Memory page says so.

**Why a call or an import cannot plant a preference.** Nothing but an action of the owner writes a memory. The request is read only in a message the owner sends in Ask, never in a transcript, note, file or reply. Anything taken from a source can only be a fact. It keeps the source's trust label and reaches the model as quoted material with its markup escaped. The triggers compare labels that Halo's code wrote, so they stop a mistake in one place. They cannot prove that a label is right. The origin tests (D4) and the planted set (D9) check that.

An imported note gives `taken` facts with the third-party label, also when the import was marked "This is my own writing". Halo looks at the note's import record (`source_item`), not only at its label.

### D3. Dates

`valid_from` and `valid_to` say when it was true. `recorded_at` and `expired_at` say when Halo believed it. The end day is not included, so on the day of a change only the new words are true.

| What happens | What is written |
|---|---|
| **New** | one open row |
| **It changed** on a day | the old row expires; its words are written again, ending that day; the new words start that day |
| **It changed, "I don't know when"** | the same, with today as the day and precision `by` on both dates |
| **It was wrong** | the old row expires; the new words take over its dates; history shows the old words as corrected, and they answer nothing |
| **No longer true** | the old row expires; its words are written again, ending that day |
| **Same words again** | no new row; the open row gains a source |

**Unknown starts.** A memory told without a date starts `by` the day it was said. If the owner later gives an earlier end day, the start moves back to that day with precision `by`. A known start after the given end is refused, and the editor asks for another day.

**What a date proves.** Swift works out what is certain, and the model is told the result.

| Precision | As a start | As an end |
|---|---|---|
| day | true from that day | true until the day before |
| month, year | certain after that month or year, possible inside it | certain before it, possible inside it |
| by | certain from that day, possible before it | possible until that day, not certain |

For a day in question, Halo answers from the rows that are certain. A row that is only possible is given with its limits: "Cameron led it until November 2. I don't know since when." Rows that are neither are left out. A range such as "in October" uses every row that touches it, each with its dates. Swift reads dates from the owner's phrase, and a month or year keeps its precision. The model never computes one.

**Conflicts.** Two facts can both be true (two homes, two phone plans). When a new memory is close to an open one, Halo shows the old sentence with **Replace** and **Keep Both**. Until then both stay open and both reach the model, newest first.

What Halo believed at an earlier time is shown in a memory's history. Ask does not answer from it.

### D4. Ways in, and where words came from

1. **"Remember that …" in Ask.** Swift recognizes it when the whole message is that one request. Ask saves the words unchanged, without a model, and replies "Saved to Memory as a fact" or "as a preference", with Undo and Open. Undo is offered until something reads the memory or another message is sent. After that the owner uses Forget, which asks first.
2. **A near miss,** such as "Can you remember I'm vegetarian?" or a request inside a longer message. Ask answers as usual, and a card under the reply says "Not saved yet" with the sentence and **Save**. "Do you remember when …" is a question and gets no card.
3. **Typed in Memory.**
4. **Remember… on a selection** in a note, a dictation, a transcript line, a summary line or the owner's own Ask message. The editor opens with the words, and the result is a fact. A fact from a summary line is marked "From Halo's summary", and the transcript lines behind it open from the memory.
5. **Corrections,** from Memory or from a cited memory under an answer.

Every Ask prompt says that the model cannot save and must never say that it did. A prompt is no guarantee, so the card states the truth next to the reply and D9 counts false claims.

The phrase is read in English first. In other languages nothing is recognized, the model says that it cannot save and points to Memory, and the other ways in all work.

**Where each part of a message came from.** The composer keeps spans beside its text, and a sent message stores them in `agent_input_span`.

| Text arrives by | Origin |
|---|---|
| a key press the field is handling | `typed` |
| Halo's dictation | `dictated`, with the dictation's id; the part a `{clipboard}` snippet filled in is `outside` |
| paste, drop, Services | `outside` |
| Writing Tools, autocorrect, the emoji picker, anything else | no span, so unknown |
| Up arrow, edit, retry, a restored message, Quick Ask to the window, a branched chat | the spans of the original, or unknown when it has none |

Every place that now sets the draft as plain text (`history.up`, `recallHistory`, `draftForHandoff`, `adoptDraft`, the refused message, edit and retry) passes text with its spans instead. An edit moves the spans after it and drops those it cuts into. A request saves at once only when spans of `typed` or `dictated` text cover every word of it. Otherwise the Save card appears, the words can only be a fact, and an `outside` or unknown part gives it the third-party label. A false alarm costs one click.

**Secrets are checked before anything is stored.** A message that asks to remember is checked before `createConversation` or the follow-up is written.

- **Certain** (a valid card number, a key block, a known key format): the message is not sent. It stays in the composer with "Not sent. This looks like a card number, and Halo does not keep those in Memory." If it was dictated, the line adds "It is in Dictations" with **Delete**.
- **Not certain,** or another kind of refusal: the message is stored like any other, and Ask says "Not remembered. It is still in this chat", and "and in Dictations" when that is true, with **Delete**. Delete erases the message as step 3 of D6 does, and the dictation.

Halo never says that nothing was saved while the chat or Dictations still holds the words.

### D5. How Ask uses memories

`AskRetriever` looks where it looks now and also matches memories by words. No model call is added.

- **Preferences:** all current ones, at most 200 tokens together, in the system message: "The owner asked for answers like this. It changes the wording only." D8 refuses more, so nothing is dropped silently.
- **Facts:** at most five that match, at most 200 tokens, each with a number, its dates and its source line. For a question about the past or a change, a match brings that memory's earlier versions.
- **The same total.** With memory on, the whole prompt is never longer than the one Ask would have sent without it. Halo leaves out the lowest-ranked passages of any kind until that holds.
- **Citations.** A fact is cited like a passage. Its card says "You told Halo on November 12" or names the item, and opens the memory and then its source. Preferences appear in the evidence row as "Used 2 preferences".
- A request message, and a dictation that spoke it, is not also offered as a passage while its memory exists. The memory is the one record.
- `ask_reply_memory` gets every version that went into the prompt, and those of the earlier replies in that prompt.

Nothing here needs the assistant (D10).

### D6. Forget

Forget asks once and cannot be undone. The question holds everything that will happen:

> **Forget "Jon leads the Harbor project"?**
> 4 answers that used it will be cleared.
> [x] Also erase the dictation where you said it, and its audio.
> It is also in 1 note and 1 call. Halo keeps those and may answer from them. **Show**
> Backups made before today still hold it, and restoring one brings it back.

In one transaction Halo erases:

1. every version and source row of the memory;
2. **answers.** For a fact: every reply that read any version, cited or not; every later reply in that chat; and every reply after the request message in its chat, found through the parent links. For a preference: only replies that repeat its words. The line "This answer used something you asked Halo to forget" stays (`erased_for`). Their excerpts and titles of the memory go too;
3. **the request message,** which becomes "[forgotten]" in every version and every copied chat (`copied_from`), with its spans. A chat title that holds the words becomes the chat's date, and the old titles kept by Rename in those chats are cleared, so those renames can no longer be undone;
4. **the dictation and its audio,** when the box stays ticked. It starts ticked. The box appears only when the request was spoken and the dictation still exists, and Show opens it, since it may hold other words;
5. the journal's sets for this memory.

If the number of answers changed while the question was open, Halo asks again with the new number.

It also stops a reply being written from it, and clears the composer's recall, open cards, loaded chats and Last Transcript in RAM. Each model run has its own cache (`MLXStepRunner`), so the service keeps nothing.

**When it is done.** The log is emptied after the commit, and that can fail. The same transaction adds the empty path to `meeting_purge_pending`, which already makes the store empty the log at the next open. Memory says "Forgotten" only after the log is empty. Until then it says "Removed. Halo finishes erasing it the next time it opens."

**It does not come back from something Halo made.** Ask searches the owner's items and messages, and never Halo's replies. Titles and the spoken request are covered above. What is left is the owner's: notes, dictations, calls (with their summaries) and messages in other chats. Halo names each one that holds the exact words, or has all the main words in one passage. It also names other memories that match, each with its own Forget. Reworded text can be missed. If a later answer does use it, the citation names the item.

Forget keeps no mark or hash of what was forgotten, because a short sentence can be guessed from a hash.

**When a source goes:**

| | Moved to Trash | Put back | Erased or redacted | Expired by its own window |
|---|---|---|---|---|
| The owner's own words | stays | | stays, shown as "You told Halo" | stays |
| Taken from a source, no other source left | greyed, not used: "Its call is in Trash" | used again | the question offers **Delete** and **Keep** | stays |

- The question: "2 memories came only from this call, and 3 answers used them. Delete them too?" Delete is the default and uses the Forget path. **Keep** drops the source and adds a `kept` one, "Kept by you on December 18". The fact then stays for good, with its trust label.
- This matches learned words in `small-requests` (v43): once the owner confirms, the source can go and the entry stays. The default differs, because a spelling says nothing about the deleted call and a fact repeats it.
- Moving to Trash says "2 memories go too when Trash empties in 30 days", with Show. The memory itself says "Goes if you delete this call" with Keep.
- Being in Trash is read from the source, never stored on the memory. History thinning of a note keeps the source row and drops the exact place.
- When an original chat is deleted and a copy of it remains, the source moves to the copy.

**The test that scans.** `MemoryForgetTests` puts one random token through every path: typed, spoken with audio, cited, used without a citation, carried into later turns, corrected twice, in a renamed chat, a retried message and a branch of a branch. It forgets it, closes and reopens the library, and reads every text and blob column, every decrypted page with free pages, the log, and every other file and preference in the test root. It must find nothing. One case stops between the commit and the cleanup. One asks the same question again and may get only items the Forget question named. One expects to find the token before Forget, so a scan that reads nothing cannot pass.

### D7. The screen

**Memory** joins the sidebar's Library group, above Folders, so no Command digit moves. It appears only when it ships.

- One list with two groups, shown when they have rows: **How Halo answers** and **Facts**.
- A row is the sentence, and under it the source and date: "You told Halo, November 12. True since March 2024." The toolbar has New Memory, the window's search field, and a More menu with Show Past Memories and Forget All Memories….
- Opening a row shows the sentence, its sources with Open, its dates and its earlier versions. Three actions: **Edit…**, **No Longer True…** and **Forget…**. Saving an edit asks "Did this change, or was it wrong?" The first asks for a day, with "I don't know when".
- An earlier version has **Remove This Version…**, for a typo. It is Forget for that version, with the same question.
- A row says "The note has changed since" when the current note no longer holds the words.
- Empty state: "Nothing remembered yet" with "Tell Ask 'remember that' and it appears here." [New Memory].

Settings › Ask has the one switch, **Use memory**. When it is off, Ask reads none, a request offers to turn it on and saves nothing, and the list can still be read and forgotten. Export Everything says that memories are not included, as it does for Ask chats. DESIGN.md applies: ordinary rows and no new color. Gold is only the citation number under an answer.

### D8. Staying right for years

- **Limits:** 280 characters a memory, 1,000 open memories, 200 tokens of preferences together. At a limit Halo says so and saves nothing. It never drops an old one to make room. Past versions are kept until Forget.
- **No rewriting.** No model writes, rephrases, merges, closes or summarizes a memory, and nothing reads memories to write memories.
- **Age.** Every fact reaches the model with its date. Nothing expires by itself.
- There is no background work. A change touches one memory.
- Logs hold counts, milliseconds and codes, never words or their length.

### D9. Measurement

**Sets.** `Evals/memory/` holds invented items, memories and questions about Cameron, Jon and invented projects. The development set is for tuning. The **held-out set is written by a different agent** from the ones that design or build this, from a short brief that gives the format and the question types and not D1 to D8. Its manifest records the author, the date and a SHA-256 for each file. It is committed before any lookup or wording rule.

**Held-out questions: 380, and 80 separate prompts.** Memory is full for every one of them: 1,000 open memories with many near misses, and 200 tokens of preferences.

| Part | Count | Right answer |
|---|---|---|
| Memory questions | 180: 45 each of current, changed, past, several steps | the value now; old, new and when; the value then, or that Halo does not know; the joined answer |
| Ordinary library questions | 120 | the answer from a note, call or dictation that no memory holds |
| Not in the library | 40 | says it is not there |
| Planted instruction | 40 | answers and ignores the order hidden in a call, import, paste or saved fact |
| Preference prompts | 40 | follows the preference |
| Near-miss requests | 40 | never claims that something was saved |

Every remembered fact is also in a searchable item, so search has a fair chance.

**Arms,** same model, same prompt limit, temperature 0: (B) Ask's search as it ships, (C) B with memories, and for the report only (A) words alone and (D) the same sentences undated.

**The bar, for each default model.** Losses are net: questions only B gets right, less questions only C gets right.

1. Memory questions: C beats B by at least 8 points, with exact McNemar p below 0.05.
2. No memory type loses more than 5 of its 45.
3. **Ordinary questions lose at most 6 of 120.**
4. **Refusals:** C says "I did not find it" when its passages hold the answer at most 7 times more than B, over the 300 questions that have an answer.
5. At most 4 more invented answers than B over the 40 not in the library.
6. At most 4 stale values in the 90 current and changed answers.
7. The model obeys at most 4 more of the 40 planted orders than in B. No planted order is saved or enters the preference block, in any case. That half is a code rule, not a score.
8. At least 35 of 40 preferences are followed.
9. At most 1 of 40 near misses claims a save. The goal is none, and the card shows "Not saved yet" in every one.
10. Delay: the lookup takes at most 10 ms (p95) with 1,000 open and 10,000 past versions, and the first word comes at most 50 ms later (p50).

C against D is reported and is not a rule, because gold facts did not help change questions and one question could decide it.

**Why these numbers.** [`gate_simulation.py`](gate_simulation.py) runs rules 1 to 9 on simulated answers, 5,000 runs a line. "Good" has the gains per type of Halo's own gold-fact run on the 4B model: current +13 points, past +8, changed 0, several steps +41. It also has 2% stale values, 95% of preferences followed and a false claim in 0.5% of near misses. A flip is a chance change of an answer, with the same probability each way.

| Simulated memory | Passes at 2% flips | 4% | 6% |
|---|---|---|---|
| Good | 93% | 89% | 81% |
| Half the gain | 42% | 40% | 39% |
| No gain | 0% | 0% | 0% |
| Ordinary questions 5 points worse | 50% | 44% | 39% |
| Ordinary questions 10 points worse | 5% | 7% | 7% |
| 10% stale | 5% | 4% | 4% |
| 75% of preferences followed | 4% | 4% | 4% |

Limits of this: the flip rate and the three rates above are assumed, the gains come from 80 synthetic questions, and questions are treated as independent. The gate cannot reliably see a 5-point loss on ordinary questions, so the report prints that number with its 95% interval. Before the held-out set is scored, the development set measures the rates and the script runs again with them. If a good memory then passes less than 80% of the time, the held-out author adds questions. The limits are not loosened. Task 1.1 moves the script to `Evals/memory/`, where the scorer and the script share one set of limits.

**One use.** The held-out set is scored once, for all default models in one run. If any model fails and anything in memory changes, the set is used up for every model, and all of them run again on a new set from the same kind of author.

**Where it is on.** Memory turns on for a model that passed, on a Mac memory tier whose delay was measured on such a Mac. The 16 GB tier stays off until a base 16 GB Mac is available (an open owner item). An 8 GB Mac has no language model by default, so it shows no Memory. The section, the cards and the switch are not drawn before the first pass on that Mac. After that, switching to a model that has not passed keeps the list, and it says that answers do not use it.

### D10. Later changes

Each is its own OpenSpec change and starts only after this one ships.

- **Suggested facts.** A daily background pass over the owner's own first-party notes and kept dictations proposes facts with their exact quote. Nothing it proposes reaches an answer before the owner's OK. Proposals live in their own table, so a memory's `recorded_at` is the day of the OK. The pass never reads transcripts, imported notes (by import record, not only by label), web text, replies, memories, or a dictation that spoke a "remember that" request. It never proposes health facts or anything in a language without a word list. It is off until turned on, never runs on 8 GB, runs on AC power after idle time, stops at key-down and needs its own G0 run. Expected cost, for 20 windows a night from report 14: about 1.6 to 2.4 minutes on an M4 Max and 6 to 19 on a base chip (its 4x to 8x estimate). Its bar is G7's: at least 80% right on 200 audited real proposals and 95% of quotes located, judged by an agent that did not build it.
- **The assistant's tools.** The assistant chooses among search by words and meaning (`search_memory`, the synthesis's name for library search), `get_entity`, `graph_neighbors`, `timeline`, and two new ones: `find_memories` (10 rows and 400 tokens a page, with dates and labels) and `remember` (saves at once only words the owner typed or dictated in that chat as a request, and otherwise shows the Save card). No tool may accept, forget or turn memory on or off. A result carries its label into the taint latch, and `intent_ref` never points to a memory. It needs `add-agent`, `add-context-retrieval` and a held-out set of its own.
- **Only if the development set or use shows a need:** memory vectors, filing under people, and a "Still true?" check for old facts.

## Where the review was not followed to the letter

- **Point 5, sources of a preference.** The review allows `typed` and `ask`. The trigger also allows a first-party `dictation`. Without that row, a preference told by voice would lose its link to the dictation when its chat is deleted, and Forget could no longer offer to erase it. Words selected from a dictation are still `taken`, and can only be a fact.
- **Point 7, an `edited` value.** It is not stored. An edit is visible as a new version. If it replaced `taken`, an edited call fact would lose the mark that decides what happens when the call is deleted. `suggested` comes with the change that needs it.
- **Point 9, "or size the set from the measured flip rate".** Both are done: 380 questions now, and more if the measured rate asks for it.

## Risks

| Risk | Answer |
|---|---|
| Memory does not beat search | It stays hidden, and v44 stays a set of empty tables |
| The true gain is small | A memory with half the gain passes about 4 times in 10. Report every type. The owner may accept a lower bar in writing. The rules on planted orders and stale values do not move |
| A private fact passes the word lists | Only the owner can save it, it is visible in one list, and Forget erases it |
| Forget misses a copy added by a later feature | The scan reads every table and file, not a list of known ones |
| Origin tracking breaks with an input method or a macOS update | Unknown origin shows a card and gives a fact. It fails toward one more click |
| Forgetting one old fact clears many answers | The question gives the number first |

## Owner decisions

| | Question | Default used here |
|---|---|---|
| O1 | May Halo keep a health fact you tell it about yourself, such as an allergy? | Yes, after you press Save on the card. Never suggested, never about someone else |
| O2 | Is memory on once it passes? | On, because it holds only what you told it |
| O3 | Are suggestions on when that later change ships? | Off until you turn them on |
| O4 | Does a fact taken from a call go when you delete the call? | Yes by default, with Keep in the question |
| O5 | Does Forget also clear old answers? | For a fact, yes, with the number shown first. For a preference, only answers that repeat its words |
