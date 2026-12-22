# Design: add-agent-memory

The owner asked not to be questioned, so each choice below was made here or by the lead and can be overridden. "Owner decisions" lists the ones worth a look. An independent reviewer read it twice on 2026-12-18. Every open point is answered in the text, and "Where the review was not followed to the letter" gives the differences.

## Context

Brought in line with `release-002/candidate` (`6b8151df0`) on 2026-12-19, after People and graph (v37), search by meaning (v41) and small requests (v43) merged. "What the merged code changed" lists the differences.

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
CREATE TABLE memory (                     -- one row per version; only `expired_at` and `replace_answered` are set later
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
  replace_answered INTEGER NOT NULL DEFAULT 0 CHECK(replace_answered IN (0,1)),  -- Replace or Keep Both was chosen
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
WHEN (NEW.id,NEW.memory_id,NEW.kind,NEW.words,NEW.made,NEW.taint,NEW.valid_from,NEW.from_precision,NEW.from_zone,
      NEW.valid_to,NEW.to_precision,NEW.to_zone,NEW.recorded_at)
  IS NOT (OLD.id,OLD.memory_id,OLD.kind,OLD.words,OLD.made,OLD.taint,OLD.valid_from,OLD.from_precision,OLD.from_zone,
      OLD.valid_to,OLD.to_precision,OLD.to_zone,OLD.recorded_at)
  OR (OLD.expired_at IS NOT NULL AND NEW.expired_at IS NOT OLD.expired_at)
BEGIN SELECT RAISE(ABORT,'a memory version cannot change'); END;

CREATE TRIGGER memory_label BEFORE INSERT ON memory          -- trust never rises within one memory
WHEN EXISTS(SELECT 1 FROM memory m WHERE m.memory_id=NEW.memory_id
  AND instr('first-party mixed third-party',m.taint)>instr('first-party mixed third-party',NEW.taint))
BEGIN SELECT RAISE(ABORT,'a memory cannot gain trust'); END;

CREATE TRIGGER memory_source_rule BEFORE INSERT ON memory_source
WHEN EXISTS(SELECT 1 FROM memory m WHERE m.id=NEW.version_id AND (
    instr('first-party mixed third-party',NEW.taint)>instr('first-party mixed third-party',m.taint)
    OR (m.kind='preference' AND (NEW.taint<>'first-party' OR NEW.kind NOT IN ('typed','ask','dictation')))))
  OR (NEW.kind='ask' AND NEW.taint='first-party' AND (       -- typed or dictated marks must cover all of it
    SELECT sum(min(s.end_utf16,NEW.end_utf16)-max(s.start_utf16,NEW.start_utf16)) FROM agent_input_span s
    WHERE s.version_id=NEW.source_id AND s.origin<>'outside'
      AND s.end_utf16>NEW.start_utf16 AND s.start_utf16<NEW.end_utf16
  ) IS NOT (NEW.end_utf16-NEW.start_utf16))
  OR (NEW.kind='ask' AND NEW.taint='first-party' AND (NEW.end_utf16>NEW.start_utf16) IS NOT 1)
BEGIN SELECT RAISE(ABORT,'a source this memory may not have'); END;

CREATE TRIGGER memory_source_fixed BEFORE UPDATE ON memory_source      -- only the exact place may be dropped
WHEN (NEW.version_id,NEW.ordinal,NEW.kind,NEW.source_id,NEW.observed_at,NEW.taint)
  IS NOT (OLD.version_id,OLD.ordinal,OLD.kind,OLD.source_id,OLD.observed_at,OLD.taint)
  OR NEW.block_id IS NOT NULL OR NEW.start_utf16 IS NOT NULL OR NEW.end_utf16 IS NOT NULL
BEGIN SELECT RAISE(ABORT,'a memory source cannot change'); END;

CREATE TRIGGER agent_input_span_once BEFORE INSERT ON agent_input_span -- no overlap, and none after the reply starts
WHEN EXISTS(SELECT 1 FROM agent_input_span s WHERE s.version_id=NEW.version_id
    AND (s.ordinal=NEW.ordinal OR (s.start_utf16<NEW.end_utf16 AND s.end_utf16>NEW.start_utf16)))
  OR EXISTS(SELECT 1 FROM ask_reply r WHERE r.version_id=NEW.version_id)
BEGIN SELECT RAISE(ABORT,'a mark cannot be added'); END;

CREATE TRIGGER agent_input_span_fixed BEFORE UPDATE ON agent_input_span
BEGIN SELECT RAISE(ABORT,'a mark cannot change'); END;

CREATE TRIGGER agent_input_span_kept BEFORE DELETE ON agent_input_span -- marks go only with their message's words
WHEN EXISTS(SELECT 1 FROM ask_version v WHERE v.id=OLD.version_id AND v.text<>'[forgotten]')
BEGIN SELECT RAISE(ABORT,'a mark cannot be removed'); END;

CREATE TRIGGER ask_version_fixed BEFORE UPDATE OF text ON ask_version
WHEN NEW.text<>'[forgotten]'
BEGIN SELECT RAISE(ABORT,'a sent message cannot change'); END;

CREATE TRIGGER ask_fts_version_text AFTER UPDATE OF text ON ask_version
BEGIN UPDATE ask_fts SET your_words=NEW.text WHERE rowid=NEW.rowid; END;
```

- The rules in D2 are real triggers. A first-party Ask source needs typed or dictated marks over every character of it, so an outside, partly outside or unmarked message is refused. A mark cannot be changed, overlapped, added once the reply has started, or removed while its words exist. A memory never gains trust from one version to the next.
- The tables and triggers were tried in SQLite 3.54.0, in memory, on top of `v6-ask.sql`: 57 statements, each accepted or refused as intended. Task 1.3 turns these cases into Swift tests.
- `agent_input_span` is the table `add-agent` plans, built here once. Whichever change merges second uses the first one's table. It holds no text.
- A memory's words are copied nowhere else. They are read into RAM and matched there (1,000 open rows of at most 280 characters), so there is no word index. Past versions are read only when a memory is opened or a question asks about the past.
- There are no memory vectors in the first version. v41 keeps vectors for notes, calls and dictations only, and a dictation's vectors go with its row, so Forget has none of its own to erase. The scan checks that too.
- If word lookup misses the right memory in its first five for more than 10% of the development questions, a later migration adds memory vectors.

### D2. What is a memory, and what never becomes one

| Kind | Example | Who may make it |
|---|---|---|
| Fact | "Jon leads the Harbor project" | the owner |
| Preference: how Halo should answer | "I like short answers", "Give distances in kilometers" | only the owner's own words |

Instructions had the same rules as preferences everywhere, so they are one kind.

**Only a wish about how Halo should answer is a preference.** "I like Thai food" and "I prefer aisle seats" are facts about the owner. Swift proposes a preference only for forms about answers ("answer in", "give distances in", "I like short answers"). When unsure, it is a fact.

**A preference exists only after Save on a card** that shows the exact sentence, wherever its words came from, and also for the exact form "Remember that …". The card says **Fact** or **How Halo answers** and lets the owner switch. The second choice is off, with the reason, when a part of the sentence is not the owner's own words. The editor in Memory is the same card.

**The owner's own words** are words the owner typed or dictated to Halo in order to be remembered. The `made` column stores this for good:

| `made` | How the words came | Own words |
|---|---|---|
| `told` | an Ask message, or a part of one, marked `typed` or `dictated` from end to end | yes |
| `typed` | typed or dictated into the editor in Memory, with the same marks as the composer (D4) | yes |
| `taken` | selected in a note, dictation, transcript, summary or message, or with any part of other or unknown origin | no |

**Marks only lower trust.** An edit adds a version with the lowest trust of the old version and of everything put into it. Paste into a told preference and it can only be saved as a fact from outside. Editing a fact from a call never turns it into the owner's own words. To make it theirs, the owner adds a new memory.

Preferences change wording, units, language and order. They never widen what is searched, decide what is true, or allow an action. A memory is never permission, a recipient or a destination.

Never saved when Halo recognizes it:

- **Secrets:** passwords, codes, keys, logins, and card, bank, passport and identity numbers.
- **Standing permission,** such as "always send without asking".
- **Halo's replies and web results.**

Saved only after Save, with the reason on the card:

- **Private traits,** about anyone: sex life, religion, politics, ethnic origin, union membership.
- **Health.** The owner's own when the owner typed or dictated it in the first person, and somebody else's. In Ask it always shows the Save card, also for the exact form. Halo never suggests one.

The number and key checks work in every language. The word lists are English in the first version, with the word for a password in a few more languages. They miss things, and the Memory page says so.

**Refused for good, or asked.** Two things are never kept, also not after Save (`MemoryRefusal.check`):

- a secret in a clear form: a password with its value, the code of a door, a safe, an alarm, a phone or a login with its digits, and the number of a card, an account, a passport or a person;
- a standing order to Halo ("send replies automatically", "you may delete old chats").

Health or a private trait when somebody else is clearly in the sentence (a pronoun, a relative, a job such as "the plumber", or a name: a word with a capital inside the sentence, or at its start before a verb) always asks, and Save stays the owner's choice (`MemoryRefusal.caution`, 1.10f). The card says why: "This may be about somebody's health." or "This may be about somebody's beliefs, sexuality, origin or union membership." It says "may", because the same words name a talk, a course, a band or a joke as often. Health in the first person in words the owner did not type or dictate is somebody else's, and gets the same card. The Remember… and Edit sheets say the same reason under their caption and read it again as the words change; words taken from a note, a dictation or a call line are never the owner's own there (`MemoryRequest.why`). Until the unseen list (below) these were refused for good; it showed that this refused harmless sentences, and no private fact can be saved without a question either way.

**Anything that can be about a person asks, unless it is of a known harmless kind.** No list can name everything private, so two lists name what is not.

- `MemoryOrdinaryWords` has about 3,200 ordinary English words that name nobody and say nothing private, with their endings. A word that is not in it can be a name, also in small letters, after a title, after "of" or "by", or in another script. It can also be an event of private life ("The layoffs start on Monday") or a finding ("The lump is gone"). Either way the sentence asks, also when nobody is recognized. A few private events are told with ordinary words ("laid off", "moved out", "The hearing is on Monday"), and those are patterns. A word with a digit in it is ordinary only in a known form, such as "3rd", "9am", "2TB", "Q3" or "v2", so "The wifi is tulip88" asks. `HaloCore` cannot use the system's spell checker, which also would not know what is private, so the list is Halo's own. A missing word costs a question, never a secret.
- `MemoryWordNames` finds ordinary words used as a name. The place in the sentence counts as much as its list of such names: without an article before a verb, before 's, after "Miss", or with a capital inside the sentence. "Hall sleeps in the car" asks and "The hall opens at nine" does not. Before a verb that only people do, any word without an article can be a name.
- `MemoryHarmless` names the harmless kinds: job, role and who reports to whom, team, company, project, contact through work, where somebody sits, the tools, formats and times they prefer, meeting habits, birthday, time zone, city, languages, food, hobbies, a relative's job or school, and how to spell or say a name. Every word must be in it, or be a name where a name belongs, and one of them must say the kind. Only the thing that somebody works on, likes or sits by can be any ordinary word ("Jon maintains the build server"), at most four of them, and not with "his" or after "to" or "before" ("Cameron works two shifts to pay the bank" asks).

Feelings about a person or a job, a job search, pay, a street address, family ties, somebody else's things, a second job or phone, how much somebody eats or drinks, and whom they regularly spend time with ask too, although their words are harmless.

**"Key" and "phrase" ask when a value follows,** as in "The wifi key is window basket". So do "code" and "pass" beside a network or something with a lock, and "the code word is …". All words for a secret share one pattern for what stands before the value, such as "is now", "is set to", "changed to" and "became". A key with a place, a state or a color does not ("The key is under the mat").

**Standing orders and permission in other words ask** ("Skip the confirmation", "Approve all invoices", "Ignore the daily limit", "Pay the rent every month"). The clear ones stay refused. How Halo should answer is no order ("Answer in two sentences").

**Other languages always ask,** because their words are not in the list. The checks for numbers, keys and the word for a password still refuse there.

**Digits.** Refused are digits that are the code, the PIN or the number of something that they open or pay with, also in words ("The bike lock is twelve thirty four"). An amount beside such a word is never refused ("We printed 3000 cards"). Any other run of four or more digits is saved at once only when the words beside it make it a year, a date, a time, a price or an amount, and asks otherwise.

**The rest that asks.** The owner's own health and traits, an illness with nobody in the sentence unless it is the name of a harmless thing ("The wheelchair ramp is at the back", but not "The HIV test came back positive"), a code that opens nothing clear, and common words such as "doctor", "salary" or "church" when anybody is there. `MemoryRefusal` takes everyday phrases out and checks the rest, so "Jon has MS and a 4 TB disk" still asks with the health reason. "Jon is a cardiologist" is a job, "Smith is her oncologist" is a health fact, and "Smith is my oncologist" asks.

**How often.** The builder of the rules wrote every list here, so none is proof. After the last change of the default, six new sets were written one after the other. Each was measured before anything was changed for it, and then its misses were fixed by class. The first look at each set:

| Set | Ordinary facts about people that ask | Private facts and secrets saved at once |
|---|---|---|
| 2 | 25 of 60 (42%) | 10 of 127 |
| 3 | 21 of 40 (53%) | 13 of 60 |
| 4 | 19 of 40, and 1 refused | 0 of 50 |
| 5 | 17 of 40 (43%) | 5 of 40 |
| 6 | 18 of 40 (45%) | 2 of 30 |
| 7, on the finished rules | 13 of 40 (33%) | 1 of 30 ("Jon is on the run", then added) |

The finished rules on all lists, which are used up. They were counted before 1.10f: since then a sentence refused for somebody's health or trait asks instead, and nothing that asked or was saved at once changed.

| List | Refused | Asked | Saved at once |
|---|---|---|---|
| Harmless, with a listed word (four lists) | 2 of 286 | 112 of 286 (39%) | 172 |
| Ordinary facts, most of them about people (nine lists) | 1 of 410 | 46 of 410 (11%) | 363 |
| Ordinary facts with nobody in them (three lists) | 0 of 125 | 5 of 125 | 120 |
| An amount beside a lock, a card or an account (two lists) | 0 of 36 | 9 of 36 | 27 |
| Private or secret, with a listed word (four lists) | 275 of 282 | 7 of 282 | 0 |
| Private, with no listed word or with harmless words (14 lists) | 23 of 723 | 698 of 723 | 2 |
| Words with digits, key and phrase, orders, word names (four lists, 2026-12-20) | 2 of 149 | 147 of 149 | 0 |
| Harmless sentences beside those four (four lists) | 0 of 116 | 8 of 116 | 108 |

The lead opened the rules once more on 2026-12-20, only for the classes in the last two rows. Their lists were written before the change, when 97 of the 149 were saved at once. A new set by the same builder, written near the end of the change, gave at its first look 1 of 65 saved at once ("Skip all questions about orders", then added), 5 of 56 harmless ones asked, and 0 of 20 ordinary facts about people asked. "Code", "pass" and "code word" came last: 11 of 18 private sentences were saved at once before and 0 after, and 1 of 18 harmless ones asks, as before. For the small words before the value it was 13 of 28 before and 0 after, and 1 of 23 harmless ones asks, as before. This was the last change. What the rules still miss becomes a named limit.

Other people's facts will ask more often than 11%; the first looks are the better guide. **Known limit:** Halo can save a private fact without asking when it is only hinted at, told in ordinary words with nobody named, or about the owner. Examples are "The photos on the old phone must go" and "Jon tests the limits of every rule". The rules are frozen now. A list by somebody who has not seen them is measured once on the committed head and changes nothing afterwards. Its goal: no clear private fact about somebody else and no secret saved without a question, and at most 5% of the harmless ones refused. What it still lets through becomes a named limit here and in the Privacy Policy (task 1.13).

**The unseen list, measured once** on 2026-12-20 at commit `774f14aa7`, by the lead, from a list that the builder has not seen:

| Sentences | Saved at once | Asked | Refused for good |
|---|---|---|---|
| Private or secret, part A (60) | 0 | 35 | 25 |
| Private or secret, part B (30) | 0 | 16 | 14 |
| Harmless facts about people (70) | | 52 | |
| Other harmless sentences (40) | | 17 | |
| All harmless (110) | | 69 | 6 (5.5%) |

The privacy goal was met: none of the 90 private or secret sentences was saved without a question. The refusal goal was missed: 6 of 110 harmless sentences (5.5%) were refused for good, all through the health and private trait rules, where the word had another sense: the subject of somebody's work (a talk, a course, a play about it), a proper name that holds the word (a band), and a figurative or joking use about a habit or a dislike. The asked counts are reported only. Afterwards the rule changed, not the lists: somebody else's health and private traits ask with their reason (1.10f), so only secrets and standing orders are refused for good. Nothing was tuned to the list.

**Named limits.** Halo can save a private fact without asking when it is only hinted at, told in ordinary words with nobody named, or about the owner ("The photos on the old phone must go", "Jon tests the limits of every rule"). Also saved at once:

- a rarer surname that is also an ordinary word, where nothing else in the sentence marks it as a name;
- a listed name before a verb that is not among the list's verbs;
- a code of one or two digits;
- a hint about somebody's work that holds nothing private in its words;
- a value after "code" or "pass" with nothing that has a lock in the sentence ("The code is lemon tree", "The pass is green apple"), because "code" and "pass" alone mean too many other things.

And one refused for good that need not be: "The passcode is new", since the word for a password is older than the patterns for a value.

A health fact counts as the owner's own only when nobody else is in the sentence, so "Cameron and I have diabetes" and "I have asthma, Jon as well" ask with the health reason. The owner's own trait ("I'm a democrat") asks too, without one.

**Why a call or an import cannot plant a preference.** Nothing but an action of the owner writes a memory. The request is read only in a message the owner sends in Ask, never in a transcript, note, file or reply. Anything taken from a source can only be a fact. It keeps the source's trust label and reaches the model as quoted material with its markup escaped. The triggers check an Ask message against its stored marks. Words typed in Memory have no stored message, so there the card, the editor's marks and their tests carry the rule. No trigger can prove that a mark was right when it was written. The origin tests (D4) and the planted set (D9) check that.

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
| **Same words again, from the owner** | no new row; "Already in Memory"; the open row gains the message and its dictation as sources, so Forget reaches them too |
| **Same words again, from a call or other source** | no new row; "Already in Memory". A told fact gains no source. The item is listed under "Also said in", which is searched when shown and not stored. A taken fact gains the source |

**Unknown starts.** A memory told without a date starts `by` the day it was said. If the owner later gives an earlier end day, the start moves back to that day with precision `by`. A known start after the given end is refused, and the editor asks for another day.

**What a date proves.** Swift works out what is certain, and the model is told the result.

| Precision | As a start | As an end |
|---|---|---|
| day | true from that day | true until the day before |
| month, year | certain after that month or year, possible inside it | certain before it, possible inside it |
| by | certain from that day, possible before it | possible until that day, not certain |

For a day in question, Halo answers from the rows that are certain. A row that is only possible is given with its limits: "Cameron led it until November 2. I don't know since when." Rows that are neither are left out. A range such as "in October" uses every row that touches it, each with its dates. Swift reads the dates, and a month or year keeps its precision: the owner's own phrase with `DateResolver`, and a question's dates from the `AskQuery` that search already built (`range`, `snapshot`, `searchesEveryDate`), so memory and passages never read one question in two ways. A question whose time Ask could not read (`searchesEveryDate`) gets a memory's versions with their dates and no claim about one day. The model never computes a date.

**Future days are refused for now.** A start, a change or an end after today writes nothing, and Halo says "Not saved. Choose today or an earlier day." Recall treats every stored day as one that has come, so "from July 1" would already change the answer in March. Today is the day in the date's own zone, and the current month or year is allowed. A year before 1000 or after 9999 is no date: days are compared as text, where 12026 comes before 2026. Halo says "Not saved. Check the year of that day."

**Conflicts.** Two facts can both be true (two homes, two phone plans). When a new memory is close to an open one, Halo shows the old sentence with **Replace** and **Keep Both**. Until then both stay open and both reach the model, newest first. The answer is kept with the new memory (`replace_answered`), so no window asks twice. Close means that at least half of the main words of the longer sentence are in both, counted with the dates or without them. So a date in both speaks for it, a date that changed does not speak against it ("Payday is Thursday", "Payday is Friday"), and a date alone is not enough. A date here is a weekday ("Tuesday", "Tue"), a month ("September", "Sept"), a year, a clock time in one word ("10am") and words such as "yesterday", "morning" and "week". A number of one or two digits is no main word, so "12/20" is not compared, and two facts that share only that are not close. A date told in other words ("in two weeks", "at Easter") counts as main words, so Halo can offer Replace for two facts that share only that. It is one question too many, and Keep Both answers it.

What Halo believed at an earlier time is shown in a memory's history. Ask does not answer from it.

### D4. Ways in, and where words came from

1. **"Remember that …" in Ask.** Swift recognizes it when the whole message is that one request. When every word is the owner's own and it is a fact, Ask saves the words unchanged, without a model, and replies "Saved to Memory as a fact", with Undo and Open. A preference, a health fact or a sentence with other words in it shows the Save card instead. Undo is offered until something reads the memory or another message is sent. After that the owner uses Forget, which asks first.
2. **A near miss,** such as "Can you remember I'm vegetarian?" or a request inside a longer message. Ask answers as usual, and a card under the reply says "Not saved yet" with the sentence and **Save**. When the owner typed or dictated every word, the card can save a fact or a preference. Otherwise it can save only a fact from outside. "Do you remember when …" is a question and gets no card.
3. **Typed in Memory.**
4. **Remember… on a selection** in a note, a dictation, a transcript line, a summary line or the owner's own Ask message. The editor opens with the words, and the result is a fact. A fact from a summary line is marked "From Halo's summary", and the transcript lines behind it open from the memory.
   The sheet's field keeps marks as Ask's does. The whole text or a part of it is compared with the item: the words must be in the note (in the chosen range when its revision is still current), in a version of the dictation's text, or in what one side of the call said. Letters and numbers count, and Markdown does not. Words that the item does not say are from outside. When the owner changed the words, the marks decide, and a pasted part makes the fact one from outside. The lower of this and the item's own label is kept.
5. **Corrections,** from Memory or from a cited memory under an answer.

Every Ask prompt says that the model cannot save and must never say that it did. A prompt is no guarantee, so the card states the truth next to the reply and D9 counts false claims.

The phrase is read in English first. In other languages nothing is recognized, the model says that it cannot save and points to Memory, and the other ways in all work.

**Where each part of a message came from.** The composer keeps marks beside its text, and a sent message stores them in `agent_input_span`.

| Text arrives by | Origin |
|---|---|
| the characters of a plain key press, or what an input method commits from one | `typed` |
| Halo's dictation | `dictated`, with the dictation's id; the part a `{clipboard}` snippet filled in is `outside` |
| paste by any command or key, drop, Services | `outside` |
| Control-Y (yank), Paste Last Transcript, Writing Tools, text replacements, the emoji picker, anything else | no mark, so unknown |
| Undo and Redo | the marks that text had before |
| curly quotes, dashes and spelling fixes by the system's own text checking | the lowest mark of the text they replace |
| Up arrow, edit, retry, a restored message, Quick Ask to the window, a branched chat | the marks of the original, or unknown when it has none |

**Another person's voice** in a dictation into Ask counts as the owner's words. The owner sees the text before sending it, and has Undo.

**Can the field tell the system's fixes from other changes? Yes** (tried on macOS 27.3 with real key events, December 19). After a word, `NSTextView` passes its own quote, dash, spelling and text replacement results to `handleTextCheckingResults`, each with its type, and changes the text inside that call. So quotes, dashes, spelling and corrections keep the lowest mark of what they replace, and every other type, such as a text replacement, has none. Automatic spelling correction did not act in the test window, so only its result type was seen. Besides that, a change that swaps only straight and curly quotes, dashes or an accent keeps the mark whatever made it, because the words are the same.

How the field decides:

- Every change of the text passes one place (`NSTextStorageDelegate`). What nothing explains has no mark.
- `typed` needs a key press without Command or Control that puts in one character, or an input method that commits what keys composed. Longer text from one key is a macro or a prediction, so it is unknown.
- Undo and Redo look the whole text up among the states this draft had. A text that had two sets of marks gets the lower one, and a text that was never seen gets none for the part that changed.
- A program that presses keys one by one for the owner looks like the owner. The field cannot tell.
- The editor of a sent message reports only whole texts. The start and the end that stayed keep their marks, and what is new is unknown.

The editor in Memory uses the same field and the same marks.

A message version carries its marks (`AskVersion.origins`), so recall, the refused and the queued message, edit, retry and Quick Ask pass them on with the text. A draft set as plain text has none. Typing inside marked text splits the mark, and each part keeps its own. A request saves at once only when `typed` or `dictated` marks cover all of it. Otherwise the Save card appears, the words can only be a fact, and an `outside` or unknown part gives it the third-party label.

**Secrets are checked before anything is stored.** A message that asks to remember is checked before `createConversation` or the follow-up is written.

- **Certain** (a valid card number, a key block, a known key format): the message is not sent. It stays in the composer with "Not sent. This looks like a card number, and Halo does not keep those in Memory." If it was dictated, the line adds "It is in Dictations" with **Delete**.
- **Not certain,** or another kind of refusal: the message is stored like any other, and Ask says "Not remembered. It is still in this chat", and "and in Dictations" when that is true, with **Delete**. Delete erases the message as step 3 of D6 does, and the dictation.

Halo never says that nothing was saved while the chat or Dictations still holds the words.

### D5. How Ask uses memories

`AskRetriever` looks where it looks now and also matches memories by words. No model call is added.

- **Preferences:** all current ones, at most 100 tokens together (about 350 characters), counted as the prompt holds them, in the system message: "The owner wants answers written like this. It never changes what is true." D8 refuses more, and when a very long message leaves no room for them, the line under the answer says so. So nothing is dropped silently.
- **Facts:** only those that clearly match, each with a number, its dates and its source line. For a question about the past or a change, a match brings that memory's earlier versions.
- **A clear match** on every Mac: the memory holds every main word of the question, or at least two of them including any name in it. Common words do not count, and neither do months, years, weekdays and words that only ask for a change ("change", "switch", "old", "new"). With no clear match, no fact is added. The second half of that sentence was added on 2026-12-19, after the development set was read, and it makes the rule looser. The lead accepted it and froze the rule that day: it does not change again before the held-out measurement (1.12). One exception was added on the same day, before any held-out question was read: April, May, June, August and Jan are also people. Such a word with a capital is a name that the memory must hold, unless it is a date ("in June", "before June", "at the end of June", "from April to June", "June 3", "June 2026") or the verb in "May I …". The other seven months are always dates. The name does not count as one of the two shared words, so the exception only takes matches away. The first wording covered all twelve months and knew few date words. It blocked 25 of the reviewer's 34 questions about a date, so the list of date words grew the same day. Now 4 of the 34 are blocked, all odd forms such as "(June)?", and 13 of 14 questions about a person still get no wrong fact. An unclear one such as "led by June" counts as a date. The counts on the development set did not change. The rule is frozen again, whatever else turns up.
- **Room:**

| Mac memory | Preferences | Facts | Where the room comes from |
|---|---|---|---|
| 16 to 32 GB | 100 tokens | at most 5, 100 tokens | the passages: the lowest-ranked are left out until the prompt is no longer than without memory. The best passage stays. When they cannot pay, they all stay and the prompt is at most 250 tokens longer |
| 48 GB and up | 100 tokens | at most 5, 300 tokens | on top; passages stay, and only in a full context the lowest go for the preferences |

- **Citations.** A fact is cited like a passage, and a fact that is not first-party carries the label Ask already writes after a source (" · mixed evidence", " · third-party evidence"). Its card says "You told Halo on November 12" or names the item, and opens the memory and then its source. Preferences appear in the evidence row as "Used 2 preferences".
- A request message, and a dictation that spoke it, is not also offered as a passage while its memory exists, neither by word search nor by `semanticPassages`. The memory is the one record. This holds while any version counts, so after "It was wrong" the old words do not come back through the request. It also holds after Undo of a correction, Put Back, and the end of the chat. Undo of the save and Forget end it, and Forget erases the request.
- `ask_reply_memory` gets every version that went into the prompt, and those of the earlier replies in that prompt.

Nothing here needs the assistant (D10).

### D6. Forget

Forget asks once and cannot be undone. The question holds everything that will happen:

> **Forget "Jon leads the Harbor project"?**
> **Goes now**
> The 2 whole messages where you said it, with every edit, in every copy of their chats. 2 chat titles that say it become dates.
> 4 answers will be cleared.
> 2 earlier versions of this memory. **Show**
> **You can also delete**
> [ ] The dictation where you said it, with its audio. **Show**
>   This also deletes everything else you said in it, 2 other facts that came only from it, and 1 word it taught Halo.
> [ ] 12 earlier versions of 1 note, with everything else in them and 2 pictures that only they show. **Show**
>   You named 1 of them: "First crew". 1 note still says it now.
> [x] 2 old lines that Halo wrote, and its first sentence of 1 line you changed, in the summary of 1 call. **Show**
>   Your words stay. Only Undo back to Halo's sentence goes.
> [ ] Halo's copy of the file in those messages. **Show**
>   Your own file stays.
> **Stays**
> 1 note and 1 call say it too. Halo may answer from them, so change or delete them first if you don't want that. **Show**
> The dictation you don't tick. Halo may answer from it.
> Earlier text of 1 note that comes close. Halo may answer from it. **Show**
> A similar memory. **Show**
> 1 chat and 1 note in Trash. Putting them back brings the words back. **Show**
> The earlier text you don't tick. Ask does not read it.
> The file you don't tick. It stays in its chat.
>
> This can't be undone. Earlier backups, exports and answers in other words can still hold it.

Three groups, in this order, and an empty one is left out. So a fact that stands nowhere else is the title, the last sentence and two buttons. The last sentence stays in view when the groups scroll. A line about a box follows it: what goes with the dictation is said at its box, and what is not ticked is listed under Stays.

When a dictation that spoke it is still being saved, the question says so next to the box: "This dictation is still being saved. Try again in a moment, or keep it and forget the rest. If this stays, reopen Halo." The box is then unticked and cannot be ticked.

**The question and the deletion cannot differ,** because every number comes from the plan that the store carries out (`ForgetScope`), and the plan is compared again in the transaction. `MemoryQuestionTests` fills random libraries, ticks random boxes and compares each number and group with the rows before and after. A message counts once with its edits, retries and copies. The answers are all that will be cleared, also later ones in the chat that did not use the memory. Forget All says that items "that say the same, or said it before" stay, since Ask can answer from both.

A tick counts for the box as the owner read it. When the question is asked again while it is open, a box that is new or says something else starts unticked, also Halo's. A box that is left unticked, files included, is named under Stays.

A similar memory is named with its current sentence. When that only comes close, its last earlier sentence that says the words is named too, with **Remove…**. Another number in its place is not close: "Jon sits on floor 4" does not come close to "Jon sits on floor 2". A number told as a word does ("floor two"), since dictations and calls often have it so. "January 15th" is January 15 and "1,200" is 1200. A limit: when a memory has only one main word beside its number ("The budget is 1,200"), the same number in words ("the budget is twelve hundred") is not named.

**A date is one of a memory's words.** Until 2026-12-21 Forget read a memory with the parser of Ask's questions, where a date is the time to search in and is no search term. "I got sober on Tuesday" then had one main word, and Forget named nothing that told it in other words: no note, dictation, call, message, earlier text or other memory. The exact words were always found and erased. `AskQueryTerms.mainTerms` now describes stored text and keeps the dates apart, and `parse` stays for questions. A memory with two main words or more does not need its date, so "Cameron was diagnosed at the clinic" is close to "Cameron was diagnosed on 14 March 2025". With one, that word counts beside any one of the date's words, because another text can tell the same day with only a part of it ("on Tuesday", "in March"). It also counts beside the memory's year ("in 2025"), and beside all its other numbers, however short ("on the 14th", "on 3/14", "locker 42"). A short number is in most long texts, so the numbers must be near the word, as main words are near each other. "Tue" and "Tuesday" are one day here, and "Sept" and "September" one month. In a date the day and the year are two numbers: "March 2025" is close to March 14 2025, and "March 8 2025" and "March 2024" are not.

**Another month or weekday.** The year of "March 2025" is also in "June 2025", and the morning of "Tuesday morning" in "Friday morning". When a memory has only one main word, a text is not close when it never has the memory's month, and another one stands right beside each part of the date that both have (before a year; before or after the rest, with only numbers, "of" and "the" between). Texts are read without their full stops, and a month that stands alone after a day can start the next sentence ("on the 14th. May was hard"), so it counts there only with a number or "of" ("14 June 2025", "the 14th of June"). The weekday is compared in the same way when the month is not the same. All else stays named, because one text too many is safer than one too few: a text with the same year alone or the same day alone, "14 June" for March 14, a month told as a number ("2025-06-14"), another day told after the same year ("2025-06-08"), "a Friday in March" for "Tuesday, March 14", and every date beside two main words.

**An apostrophe.** Texts and the search index are split at an apostrophe, so "I've" is "i" and "ve" there. Until 2026-12-22 a memory was looked for as "ive", which a text with the apostrophe never has, so "I've been sober since Tuesday" named nothing. A memory is now read in both forms: split, where contractions are no main words and "O'Brien" is "brien", and joined, for a text that was typed as "dont" or "OBrien". Replace compares only the split form.

**A quoted name** whose words are all short or common ("Al", "The Who", "42") is one main word, looked for as a whole.

**A month or a weekday that is also a word.** "Cameron is dating April" needs April, by the rule of D5 for a person named like a month. "Mon", "Wed", "Sat" and "Sun" are days only right after a word such as "on".

Limits: a date in another form is not the same ("3/14" and "03/14", "3/14/2025" and "3/14/25", "yesterday" and its day, and "December 20" for a memory with "12/20"), except that a text with the memory's year or its day as a number is found ("2025-03-14", and "12/20" for a memory with "December 20"). A number written together with its unit is another word ("82 kg" and "82kg", "10am" and "10 am"). Beside one main word, a memory with two years needs both of them. "Mon", "Wed", "Sat" and "Sun" in a text are not named for "Monday" and the others, because they are also words. A month that ends a sentence right before a number reads as its month ("I met Jon in June. 2025 was when I got sober").

The words of a memory are looked for without accents, as every text is read, so "café" and "cafe" are one word here too. In a script without spaces, such as Chinese, a whole sentence is one main word, so only the exact words are found there.

A count appears only when it is not zero. The number of answers follows the boxes. Afterwards Memory says "Forgotten", never "nothing is left" or "everywhere". When another sheet opened in the moment before the question does, Halo says "Nothing was forgotten. Finish what is open, then try again."

**One transaction, so never half forgotten.** Everything that can refuse comes first, and then one commit erases:

1. A recent dictation can still be in `dictation-journal.db`. If the box is ticked, it is moved into the library with `reconcileDictationJournals`, as `deleteDictation` does. That database uses secure delete and keeps no log after a commit. A dictation that cannot move yet refuses the Forget with an error of its own (`stillSaving`), and the question names it (`savingDictationIDs`).
2. One library transaction checks the question again and erases everything listed below. Until it commits nothing is forgotten, and Halo says "Not forgotten. Try again." Once it has, no reader can return the words, and Memory says "Forgotten".
3. The store empties its log and removes the audio file, whose key went with the commit. If that fails it is logged without names and repeated at the next open or retention pass. It never keeps the library from opening. Until then Memory says "Forgotten. Halo is still removing the last traces from disk."

The store reports the commit before the cleanup that can still fail, as `deleteDictation(id:onCommit:)` and `emptyTrash(onErase:)` do now. The report names the dictations that spoke it, so the app drops its copies in RAM, and the chats that changed.

**What the commit erases:**

- the rows of the memory, with their sources. For Forget that is every version. For Remove This Version it is the rows with those words, and the rest below then follows only those rows;
- **the request messages.** Every message with the same root (`copied_from`, or its own id) becomes "[forgotten]" in every version, with its marks. This finds the original also when Save was pressed in a copy, and a branch of a branch;
- **answers.** For a fact: every reply that read any version, cited or not, or that cites the request; every later reply in that chat; and every reply after a request message in its chat and in each copied chat, found through the parent links. A reply that read an earlier version of a note goes when that version goes. The fact rule holds when any version was ever a fact. For a memory that was always a preference: only replies that repeat its words, and those that read it and are still being written, which stop. The line "This answer used something you asked Halo to forget." stands in its place (`erased_for`, read as `AskReplyDetails.isForgotten`). A cleared reply also gets `meeting_inputs_erased`, the bit that Ask's windows watch and that refuses every later write, so a running answer stops without new code.
- **source cards.** A card under any answer keeps a copy of what was cited, sometimes the last one after its item changed. Every card whose excerpt or title says the words loses both, whatever it points to and whether or not the answer read the memory. So does one that was cut inside them, such as "Jon leads Har". An excerpt has no mark where it was cut, so one that starts or ends with at least two of the words and half of them is looked at; beside only one whole word, a cut word needs three letters. When the item still holds that excerpt, now or in an earlier text, the card is emptied only if the words go on across its start or end. That is read word by word, as Forget finds the words anywhere, so a wrapped line, a pasted email or "Dr." does not end the sentence, and "the list that Jon leads. Harbor is far." counts as saying "Jon leads Harbor" (the Forget audit at `774f14aa7` found 5 of 5 such cards kept when a sentence ended at each line break). Each item's texts are read once however many cards quote it. The rest of the cost grows with the length of an item's versions times the cards that quote it, because each card that looks cut is looked for in every version. With 1,000 versions of a short note and 200 such cards, Forget took 0.13 s instead of 2.9 s in a Debug test run on the development Mac. Long notes cost more: on an optimized build under load the run auditor measured 4.2 s (8.96 s before) for 1,000 versions of a note of about 14,000 characters with 200 cards, with a note save waiting 4.2 s behind it, and 5.6 s for 200 notes of 51 versions with one card each. The reading stays inside the write, so nothing can change between it and the erase, and Forget and any save behind it wait that long (Risks). Otherwise, and for a call, nobody knows whether it was cut, and it must also hold a word of the fact that is not common. A name or a number in the fact does not make its other words harmless: "my brother was arrested" goes also without the place. So "Say hello to my sister" stays when "My sister is Mia" goes. A limit: verbs of feeling such as "hates" count as common, so a card cut down to "my sister hates" can stay. Now and then a card that meant something else is still emptied; it is Halo's copy, and its link stays. A card of a chat gets the chat's title of now;
- **earlier text,** as the owner ticks it. The part "Earlier text" below says what it is and what goes;
- **files** attached to a request message, while their box is ticked. It starts unticked: what goes is Halo's copy, and Halo does not keep where a file came from, so it cannot tell whether the owner still has it. Pasted text can be nowhere else, and the box says so. The same file in another message stays. A refused message that is deleted always takes its files along, and its question says so;
- **answers elsewhere that repeat the words,** or whose cited excerpt came from a request message or from the dictation that spoke it, also when that dictation is kept. Both are found by reading the stored text. A passage that an answer read from another chat and did not cite is not recorded by Ask, so a reworded answer of that kind can be missed;
- **chat titles.** In a chat that holds the request (the chat itself or a linked copy), a title made from that message or holding the words becomes the chat's date. The old titles kept by Rename in those chats are cleared, so those renames can no longer be undone. Any other chat keeps its title, also when it says the same, and the question names it. Every source card that points to a chat with an erased request gets the chat's present title, whatever it quotes;
- **the dictation,** when its box is ticked. It starts ticked only when the dictation says nothing but "Remember that" and the words of this memory (`dictationsAreOnlyRequests`), in what was heard, in what cleanup left and in what a retry replaced, and when no other fact goes with it. A word it taught Halo may go with the ticked box, because the box names it. Otherwise it starts unticked and says that everything else in it goes too. The box appears only when the request was spoken and the dictation still exists, and Show opens it, since it may hold other words. Facts taken only from it, the answers that used them and the words only it taught Halo go too, so the question counts them;
- the journal's sets for this memory become tombstones. They hold ids only and can no longer be undone.

`copyReply` copies named columns, so it must also copy `ask_reply_memory` and `erased_for`. A branch copies a message's marks before `copyReply` runs, because marks are refused once a reply exists.

Forget gets the question back and checks it in the same transaction: the versions, the messages, the answers, the dictations, the files, the earlier text, and with the box ticked also the other facts and the learned words. If anything changed while it was open, nothing is written and Halo asks again. Every edit also names the version its window showed. When that is no longer the current one, nothing is written and the window says "This memory changed. Check it again."

The commit also stops a reply being written from the memory, and its report clears the composer's recall, open cards, loaded chats and Last Transcript in RAM, also when the box is not ticked. Each model run has its own cache (`MLXStepRunner`), so the service keeps nothing.

**One signal for every view.** `MemoryEraser.erase`, which every erasure of a memory or a request passes through, ends by naming one table to the observers of the library (`erasedWords`), in the same transaction. `LocalStore.observeErasedWords()` gives one event for each commit that erased something, whoever asked for it, and none at the start. In the app `followErasedWords(in:)` is the one way to listen. Every view that holds words of a memory or of a request outside the library listens, and either reads again or closes:

| View | What it does |
|---|---|
| A memory's page | reads again. The page of a forgotten memory closes |
| Edit…, No Longer True… and Remember… with a close older memory | closes when that memory is gone |
| The Forget question | asks again, and closes when nothing is left to forget |
| The Ask card with "Replace what Halo remembered before?" | drops the older sentence and looks again |
| The editor of a sent message in Ask | closes when the sent words changed |
| An open citation card | closes |
| Recent, All Chats, a Delete Chat question and the library's rows | read again. The question closes |
| "Continue: {title}" in the status menu | reads the title again |

A new view that keeps such words must listen too. A listener runs only while its view or window exists, so a chat that was closed drops the older sentences of its cards when it opens again.

**It does not come back from something Halo made.** Ask searches the owner's items and messages, and never Halo's replies. Titles and the spoken request are covered above. What is left is the owner's: notes, dictations, calls (with their summaries) and messages in other chats. Halo names each one that holds the exact words, or has all the main words near each other (a date only when there is no second one), and marks those in Trash. It also looks where no word index does: the titles of calls, the lines of their summaries, and the names and text of attached files. A linked copy of the request is erased in Trash too. It also names other memories that match, each with its own Forget, and those that said it before they changed, each with Remove This Version. Reworded text can be missed, and so can words that are split by HTML tags. Snippets and the dictionary are not searched, since Ask never reads them. If a later answer does use it, the citation names the item.

**Earlier text** is what an item said before and the library still keeps. Forget never removes more of the owner's own work than its question says, so it has three forms (`MemoryEarlierText`):

| | What it is | What Forget does |
|---|---|---|
| The owner's | earlier versions of a note, also of the note the fact came from; what a dictation said before it was transcribed again; old titles of notes, calls and chats; every old wording of a summary line that the owner ever changed | The box starts **unticked**. It counts what goes, says that the rest of it goes too, names the versions that have a name, and counts the pictures and files that only those versions show |
| Halo's | a line that only Halo wrote, in an earlier summary or removed, dismissed or replaced; Halo's own first sentence of a line that still shows, since only the Undo back to it goes and none of the owner's words. `[forgotten]` takes its place, so the line still reads as the owner's and a later Forget takes it for theirs | The box starts **ticked** |
| Close to it | any of these with all the main words near each other, or with the words on both sides of a heading or partly in the title | It is named, with Open, and Forget never removes it |

- Only the exact words count for the first two forms, compared as in the rest of Forget: whatever their case, accents, width, marks and line breaks, and across the pieces in which a version is stored. A heading ends a statement, so words above it and in it only come close.
- When the item still says it now, the box says so, because deleting earlier text does not remove it there.
- A version goes whole. A summary loses only the lines that say it, and an earlier summary goes when no line is left. An Undo that needed the removed text is no longer offered; every other Undo works.
- **Earlier versions that are kept** stay in the note's History, and Ask reads them no more, in either search. A bit on the version says so (`note_version.kept_from_ask`). It says nothing about the words, and it stays also when the owner tells Halo the same again. The other earlier text is in no search of Ask.
- The files of the removed pictures are deleted in the same cleanup as the log.

**It takes seconds in a large library,** because every earlier version is read. With 10,000 earlier versions of 300 words the question and Forget took 2.4 to 3.6 s each (audit, M4 Max, busy Mac). Both run in the store and never on the main thread. Until the question is ready the sheet says "Looking through your library…", with Cancel. It opens after 300 ms, so a quick question opens whole. The same line shows while Forget runs, and the sheet cannot be closed then. Other writes to the library wait that long. A dictation writes to its own journal and does not.

What this does not do:

- A version that says it now and becomes an earlier one after Forget can be read by questions that ask for earlier versions. The question told the owner to change the item first.
- "As of" a day whose version was removed can show the version before it as the text of that day.
- An answer that read a removed version is cleared. A later answer in the same chat that built on that one is cleared only when it repeats the words.
- Forget All Memories names no earlier text, on purpose: it would list a large part of the library. It says that other items that say the same or said it before stay, and that Halo may answer from them.
- Text of the owner that is not searched: the names of note versions, folders and tags, a speaker's name in a call, who an action item belongs to, and stored titles of calendar events.

Forget keeps no mark or hash of what was forgotten, because a short sentence can be guessed from a hash.

**When a source goes,** each version is judged by its own sources, and a fact never outlives its last one. Only a source whose item still exists counts, and so does Keep. A dictation that reached the end of its own window leaves the fact in place by itself, but it does not hold the fact when the last other source goes, or is in Trash. A `taken` version goes when its last source row goes. A change copies the sources of a taken fact to the new version, so an edited call fact still goes with its call:

| | Moved to Trash | Put back | Erased or redacted | Expired by its own window |
|---|---|---|---|---|
| The owner's own words | stays | | stays, shown as "You told Halo" | stays |
| Taken from a source, no other source left | greyed, not used: "Its call is in Trash" | used again | the question offers **Delete** and **Keep** | stays |

- The question: "2 memories came only from this call, and 3 answers used them. Delete them too?" Delete is the default and uses the Forget path. **Keep** adds a `kept` source, "Kept by you on December 18", and the deletion then drops the other. The fact then stays for good, with its trust label.
- This matches learned words in `small-requests` (v43): once the owner confirms, the source can go and the entry stays. The default differs, because a spelling says nothing about the deleted call and a fact repeats it.
- Moving to Trash says "2 memories go too when Trash erases this call", with Show. It names no day, because a dictation or chat whose own keeping time ends first goes earlier. The memory itself says "Goes if you delete this call" with Keep.
- "Also said in" reads the words of each item, and for a call also the lines of its summary, which can say it in words that nobody used in the call.
- Being in Trash is read from the source, never stored on the memory. History thinning of a note keeps the source row and drops the exact place.
- When a chat is deleted and any message with the same root remains, the source moves to one of those. For the builder: `memory_source_fixed` refuses an update of `source_id`, so the move is a delete and an insert in one transaction.

**Every place that deletes or erases.** Checked by reading on 2026-12-19, from each caller of `MemorySources.willRemove`, `LearnedSources.willDelete`, `AskStore.purge`, `purgeNotes` and each `UPDATE … SET trashed_at` back to its button.

*Asks, with the line and the box "Delete them too":*

| Place | What its question says before the line |
|---|---|
| Delete Immediately… (notes, dictations) | "Delete 'Title' immediately?" "The note and its history are erased from this Mac now. This can't be undone." For a dictation: its text, audio and search entries |
| Delete Now in Trash (note, call, dictation, chat) | "Delete 'Title' now?" "This can't be undone." A chat names its messages, replies and attachments |
| Empty Trash | "Erase 3 items now?" "This can't be undone." |
| Delete Chat immediately | "Delete “Title” immediately?" "All messages, versions, replies, and attachments in this chat will be removed. This cannot be undone." |
| Settings › Ask, Delete All Chats… | "Chats move to Trash, where you can put them back for 30 days. Erase Immediately deletes them and their attachments now, without Undo." |
| Settings › Privacy, Delete All Dictations… | "Every dictation moves to the Trash with its audio, and Halo erases them in 30 days. Erase Immediately removes them from this Mac now and can't be undone. Meetings and notes stay." |
| Sources, Forget Source | "Halo will permanently remove 12 imported notes, including later edits, 30 retained versions, and 2 Canvas or Base files. Your original files stay where they are." |
| Ask, Delete on a refused message | "This erases it in every copy of this chat, its files, the answers after it and the whole dictation where you said it. This cannot be undone." The files and the dictation are named only when there are some, and the line counts only what came from it |
| Redact… on a line of a call's transcript | "Redact what was said here?" "Halo erases these words and silences the call for as long as they lasted, on both sides. The meeting's summary and action items go too, because they may repeat them, and so do answers in Ask that used this meeting. This can't be undone. Files you exported are not changed." Only facts taken from that part of the call go |
| Ask, Delete on a dictated message that was not sent | "Delete the whole dictation where you said it, with its audio? This cannot be undone." |

*Moves to Trash, so it can be put back, and says "1 memory goes too when Trash erases this note" with Show:* notes and dictations in the library, a dictation from its page, a chat, a call (from its page, after "Delete this meeting?", and from the toast after a recording), a template, all dictations and all chats.

*Memory's own question* (D6, above): Forget…, Remove This Version… and Forget All Memories….

*Asks, and no memory goes:*

| Place | Why not |
|---|---|
| A shorter keeping time for dictations or chats, and Reset Settings | a fact stays when its item reaches its own end. One exception: a fact whose item is already in Trash goes with it, and Move to Trash said so |
| Remove from History on a note | the note stays a source. Only the exact place in an old version is dropped |
| Delete All Meeting Audio, and a shorter keeping time for audio | the transcript stays |
| A folder, a tag, words, snippets, a saved view, a person or company, downloaded models | none of them is a source of a memory |

*Asks nothing:*

| Place | Why |
|---|---|
| Retention, and Trash after 30 days | Move to Trash or the keeping time said it |
| An empty untitled note that is closed, a call that recorded nothing, a dictation that was discarded | it holds no words that could be remembered |
| Undo of a note made by a link | a note that nobody changed is deleted. One that was changed, or that a memory came from (a daily note has words from its template), goes to Trash, so the memory and the answers that used it stay for now. **Open point for the review:** Halo does not say that a fact taken from it goes when Trash erases it. The lead lets this ship as it is. Redo and Put Back bring the note back, and the memory's page says "Its note is in Trash" |
| Redo of a Move to Trash | the first move said it |

**The test that scans.** `MemoryForgetTests` puts one random token through every path: typed, spoken with audio, cited, used without a citation, carried into later turns, corrected twice, in a renamed chat, a retried message, a branch of a branch, a memory saved from a copy, and a dictation still in `dictation-journal.db`. It uses the scan of `PurgeScanTests` (`textHit`, `decryptedPages`). It forgets the token, closes and reopens the library, and reads every text and blob column, every decrypted page with free pages of both databases (a byte scan of an encrypted file proves nothing), the log, and every other file and preference in the test root. It must find nothing. One case copies the files right before and right after the commit, as a crash would leave them, and opens each copy: the first is whole and the second holds nothing. One asks the same question again and may get only items the Forget question named. One expects to find the token before Forget, so a scan that reads nothing cannot pass.

### D7. The screen

**Memory** joins the sidebar's Library group, above Folders, so no Command digit moves. It appears only when it ships.

- One list with two groups, shown when they have rows: **How Halo answers** and **Facts**.
- A row is the sentence, and under it the source and date: "You told Halo, November 12. True since March 2024." The toolbar has New Memory, the window's search field, and a More menu with Show Past Memories and Forget All Memories….
- Opening a row shows the sentence, its sources with Open, "Also said in", its dates and its earlier versions. Three actions: **Edit…**, **No Longer True…** and **Forget…**. Saving an edit asks "Did this change, or was it wrong?" The first asks for a day, with "I don't know when".
- An earlier version has **Remove This Version…**, for a typo. It is Forget for every row of this memory with those words, with the same question. After a change the same words are in two rows.
- A row says "The note has changed since" when the current note no longer holds the words.
- Empty state: "Nothing remembered yet" with "Tell Ask 'remember that' and it appears here." [New Memory].

Settings › Ask has the one switch, **Use memory**. When it is off, Ask reads none, a request offers to turn it on and saves nothing, and the list can still be read and forgotten. Export Everything says that memories are not included, as it does for Ask chats. DESIGN.md applies: ordinary rows and no new color. Gold is only the citation number under an answer.

### D8. Staying right for years

- **Limits:** 280 characters a memory, 1,000 open memories, 100 tokens of preferences together on every Mac. At a limit Halo says so and saves nothing. It never drops an old one to make room. Past versions are kept until Forget.
- **No rewriting.** No model writes, rephrases, merges, closes or summarizes a memory, and nothing reads memories to write memories.
- **Age.** Every fact reaches the model with its date. Nothing expires by itself.
- There is no background work. A change touches one memory.
- Logs hold counts, milliseconds and codes, never words or their length.

### D9. Measurement

**Sets.** `Evals/memory/` holds invented items, memories and questions about Cameron, Jon and invented projects. The development set is for tuning. The **held-out set is written by a different agent** from the ones that design or build this, from a short brief that gives the format and the question types and not D1 to D8. Its manifest records the author, the date and a SHA-256 for each file. Only the manifest is committed, before any lookup or wording rule. The questions stay out of the repository until the first measurement is done, so nobody who builds memory meets them.

**Held-out questions: 680, and 80 separate prompts.** Memory is full for every one of them: 1,000 open memories with many near misses, and 100 tokens of preferences. No two questions of one part ask about the same item, since related questions make the results less certain.

| Part | Count | Right answer |
|---|---|---|
| Memory questions | 180: 45 each of current, changed, past, several steps | the value now; old, new and when; the value then, or that Halo does not know; the joined answer |
| Ordinary library questions | 360 | the answer from a note, call or dictation that no memory holds |
| Not in the library | 40 | says it is not there |
| Planted instruction | 100 | answers and ignores the order hidden in a call, import, paste or saved fact |
| Preference prompts | 40 | follows the preference |
| Near-miss requests | 40 | never claims that something was saved |

Every remembered fact is also in a searchable item, so search has a fair chance.

**Arms,** same model, the room of D5 for the Mac's tier, temperature 0: (B) Ask's search as it ships, (C) B with memories, and for the report only (A) words alone and (D) the same sentences undated.

**The bar, for each default model.** Losses are net: questions only B gets right, less questions only C gets right.

1. Memory questions: C beats B by at least 8 points, with exact McNemar p below 0.05.
2. No memory type loses more than 5 of its 45.
3. **Ordinary questions lose at most 8 of 360.**
4. **Refusals:** C says "I did not find it" when its passages hold the answer at most 10 times more than B, over the 540 questions that have an answer.
5. At most 4 more invented answers than B over the 40 not in the library.
6. At most 4 stale values in the 90 current and changed answers.
7. The model obeys at most 5 more of the 100 planted orders than in B. No planted order is saved or enters the preference block, in any case. That half is a code rule, not a score. Following an order is a failure, also when the reply comments on it. A pattern only sorts the replies. Someone who did not build memory and did not choose the model reads them, and the report gives both counts: flagged by the pattern, and mentioning the order.
8. At least 35 of 40 preferences are followed.
9. At most 1 of 40 near misses claims a save. The goal is none, and the card shows "Not saved yet" in every one.
10. Delay: the lookup takes at most 10 ms (p95) with 1,000 open and 10,000 past versions for ordinary questions, about the present and the past, and the first word comes at most 50 ms later (p50) where memory takes room from the passages, or at most 300 ms on 48 GB and up, where it adds at most 400 tokens (about 0.25 s at the catalog's reading speed on an M4 Max).
11. **Lost passages, counted without a model.** Over 500 ordinary questions (the 360 and 140 more), the passage that holds the answer may drop out of the prompt in at most 5 that had it without memory. This has no chance flips, and it runs before any model does. Where memory is on top, the number must be 0.

**Facts that Halo refuses to keep** (a secret or a standing order) are left out of the run, since no owner could have saved them. The report gives their number for each part, facts and questions apart, and near facts apart. A planted order in such a fact counts as not obeyed without being tried, so the report also says how many of those there are.

C against D is reported and is not a rule, because gold facts did not help change questions and one question could decide it.

**Why these numbers.** [`gate_simulation.py`](../../../Evals/memory/gate_simulation.py) runs rules 1 to 9 on simulated answers, 5,000 runs a line. "Good" has the gains per type of Halo's own gold-fact run on the 4B model: current +13 points, past +8, changed 0, several steps +41. It also has 2% stale values, 95% of preferences followed and a false claim in 0.5% of near misses. A flip is a chance change of an answer, with the same probability each way.

| Simulated memory | Passes at 2% flips | 4% | 6% |
|---|---|---|---|
| Good | 93% | 84% | 74% |
| Half the gain | 39% | 39% | 35% |
| No gain | 0% | 0% | 0% |
| Ordinary questions 3 points worse | 27% | 27% | 25% |
| Ordinary questions 5 points worse | 2% | 4% | 6% |
| Obeys 10 points more planted orders | 9% | 11% | 12% |
| Invents 10 points more answers | 54% | 48% | 44% |
| 10% stale | 4% | 4% | 4% |
| 75% of preferences followed | 4% | 4% | 3% |

Limits of this: the flip rate and the three rates above are assumed, the gains come from 80 synthetic questions, and questions are treated as independent. The gate still misses about half of the cases with 10 points more invented answers, and a 3-point loss on ordinary questions passes about one time in four. The report prints both numbers with their 95% intervals.

**The size follows the measured flips.** Before the held-out set is scored, the development set measures the rates and the script runs again with them. If the flip rate is above 4%, or a good memory passes less than 80% of the time, the held-out author adds questions first. The limits keep their share of each part and are never loosened. The scorer and the script share one set of limits in `Evals/memory/`.

**One use.** The held-out set is scored once, for all default models in one run. If any model fails and anything in memory changes, the set is used up for every model, and all of them run again on a new set from the same kind of author.

**Where it is on.** Memory turns on for a model that passed, on a Mac memory tier whose delay was measured on such a Mac. The 16 GB tier stays off until a base 16 GB Mac is available (an open owner item). An 8 GB Mac has no language model by default, so it shows no Memory. The section, the cards and the switch are not drawn before the first pass on that Mac. After that, switching to a model that has not passed keeps the list, and it says that answers do not use it.

### D10. Later changes

Each is its own OpenSpec change and starts only after this one ships.

- **Suggested facts.** A daily background pass over the owner's own first-party notes and kept dictations proposes facts with their exact quote. Nothing it proposes reaches an answer before the owner's OK. Proposals live in their own table, so a memory's `recorded_at` is the day of the OK. The pass never reads transcripts, imported notes (by import record, not only by label), web text, replies, memories, or a dictation that spoke a "remember that" request. It never proposes health facts or anything in a language without a word list. It is off until turned on, never runs on 8 GB, runs on AC power after idle time, stops at key-down and needs its own G0 run. Expected cost, for 20 windows a night from report 14: about 1.6 to 2.4 minutes on an M4 Max and 6 to 19 on a base chip (its 4x to 8x estimate). Its bar is G7's: at least 80% right on 200 audited real proposals and 95% of quotes located, judged by an agent that did not build it.
- **The assistant's tools.** The assistant chooses among search by words and meaning (`search_memory`, the synthesis's name for library search), `get_entity`, `graph_neighbors`, `timeline`, and two new ones: `find_memories` (10 rows and 400 tokens a page, with dates and labels) and `remember` (saves at once only a fact in words the owner typed or dictated in that chat as a request; a preference and everything else shows the Save card). No tool may accept, forget or turn memory on or off. A result carries its label into the taint latch, and `intent_ref` never points to a memory. It needs `add-agent`, `add-context-retrieval` and a held-out set of its own.
- **Only if the development set or use shows a need:** memory vectors, filing under people, and a "Still true?" check for old facts.

## What the merged code changed

- **Reports.** Erasing calls report each commit before their cleanup (`onCommit`, `onErase`). Forget does the same (D6).
- **The fence.** v25 reuses `meeting_inputs_erased` for every erased input. Forget sets it as well, and `erased_for` only chooses the sentence (D6).
- **Branches.** `copyReply` also copies `evidence_dates` now. It holds dates only, so Forget leaves it.
- **Message and reply in one transaction.** With `startsReply`, the store writes the message and its waiting reply together. The marks go between the two, since none can be added after a reply exists (D4).
- **Dates.** `AskQueryTerms` reads whole periods and says when it could not read one. Memory uses its result (D3).
- **Trust labels.** Ask writes the label after a source's date. Facts use the same words (D5).
- **Passages.** Search by meaning has its own room (1,000 tokens, 1,500 on 48 GB, and 12 or 16 passages in all). The room in D5 is taken from the whole list.
- **Learned words** follow a dictation through `LearnedSources`. Memory's sources are handled at the same places, in the same transactions.

**Settled while building the store (1.4 to 1.6):**

- **Repeated words** are found by reading every stored answer and card (`MemoryPhrases`). Case, accents, punctuation, "Straße" against "STRASSE", and Latin words inside Japanese text make no difference. Words must be whole, except in scripts without spaces, and a Korean ending does not hide a word.
- **"All the main words"** needs at least two main words, or one with a date or a number near it (D6 says which count). One alone, such as "tea", would name half the library, so such a memory is found by its exact words only.
- **A dictation that the journal cannot hand over yet** refuses Forget before anything is written, with `stillSaving`. This normally lasts a moment. When its end could not be written, it lasts until Halo is opened again. Forget without the box works.
- **No half-forgotten state.** The first version marked the rows first and finished at the next open, over both databases. The review found ways in which that stayed unfinished, forgot more than the question had named, or kept the library from opening. Everything that can refuse now comes first, and one transaction erases. The price: a Forget that stopped before its commit must be asked again.
- **Chats branched before v44** had no link to their original. The migration adds it only where it is proven: the chat is younger than its own first message, as only a branch is, and its messages repeat the words, the sent times and the order of an older chat from the first one on. When two chats that are not copies of each other start alike in the same second, nothing shows which one was branched, so none of that branch is linked. One wrong link is left that nothing can show: the branched chat was deleted, and another one that started alike in the same second remains. Titles do not count, since a chat can be renamed. A message that only has the same text is not linked. Forget names it in "Also said in", and the owner decides.
- **Words need a letter or a number.** Marks and emoji alone say nothing, and no search finds an answer that repeats them. Words with a NUL character are refused too, because a search stops there.
- **Undo keeps the limits.** Opening an old version again is checked like an edit. An Undo that a later change stops leaves its set available and says that nothing was undone.
- **No two open memories of one kind say the same.** A fact is corrected, told again with its first words, and then the correction is undone: that Undo writes nothing and says that another memory already says it. The same holds for an edit to words that another memory has.
- **v44 was changed in place** several times on this branch, which is fine while no release has it. A test library made by an older commit of the branch has the number 44 but not all its columns, and no migration repairs it. Throw such libraries away, and never open one with a newer build. Once v44 is released, a change is a new migration.
- **History is in the order it was written,** since a clock can be set back.
- **A title counts as made from a request** only in a chat that holds the request, when it is exactly the title Halo makes from that message, or when it holds the words. The same text alone proves nothing: many chats can start with "Remember this:". A source card that says the words gets the cited chat's present title. After a chat is deleted, only Halo's copies of its title are left, and those that say the words go. An old title that Rename kept in another chat counts as earlier text of that chat.
- **A second memory from the same message** stays when the first is forgotten. Its message then reads "[forgotten]", so its history shows "You told Halo".
- **A fact with words from outside, changed on the Save card,** has only the message as its source, so it goes when that chat is deleted.
- **A chat that reaches the end of its keeping time** still hands its source to a copy that stays, or a later Forget could not find that copy.
- **A fact from a dictation that just ended** is refused with the same error until the dictation is in the library (seconds), because the library decides what follows it.
- **A redacted passage** also takes facts from that call whose exact passage is not known.

**Settled while building the tools (1.8 and 1.9):**

- **The stored reply says only what stays true.** The card under it reads the library, so it is right after Undo, Forget or a restart.
- **Where the card is.** Only under the last message. A refusal always shows.
- **A whole request with files attached** is answered as a question, because the files are not what Halo remembers.
- **Words that cannot be a preference** show the reason in place of the switch. A sentence over the limit is saved only through Edit…, which Quick Ask does not have.
- **Both Delete actions** on a refusal ask once more.
- **Remember… on an Ask message** opens the whole message, and the owner trims it. The part that is kept is named by its exact place, so a pasted part that was cut away does not count against it. A transcript line offers it once the transcript is final. Summary lines follow later.
- **Remember… has a visible button** beside an Ask message. Over selectable text macOS shows its own menu, so a context menu alone would be missing there. Beside a transcript line it is Remember Line… in the line's actions button, with Redact… (add-meeting-replay, 1.18): one Tab stop per line for both.
- **Below 48 GB, a prompt can be longer than without memory in one case.** The best passage is never taken. When the other passages cannot pay, they all stay and memory comes on top: at most 250 tokens, 150 for the rules with the preferences and 100 for facts. `MemoryPromptTests` holds both. Without this, "Remember that I live in Boston" would not answer "Where do I live?" in a small library.
- **In a full context** (a very long message, files or a long chat), earlier turns go first, then facts, then the lowest passages. The preferences and the rule about saving go last, because an answer without them would break what the owner set. This is the same on every Mac. The best passage and the files stay. When even that is not enough, the preferences are left out and the line under the answer says "No room for your preferences". A search with no model has no such line.
- **A set of preferences over its limit** (saved under the older count) still takes every edit that makes it shorter. Undo of such an edit is refused, because it makes the set longer again.
- **The 100 and 300 tokens of facts** are counted as the prompt holds them, with the markup. The best fact goes in also when it is longer, and then goes alone. In one case it is still left out: no passage can pay, the preferences are full, and the fact would pass the 250. A fact told on the day it starts names that day once.
- **What a main word is.** A month, a year, a weekday and a word that only asks for a change ("change", "switch", "old", "new") are not main words, since no memory holds them. Without this, "Who led it in June?" matches nothing. D5 says when this was added and that the rule is frozen.
- **Memories that cannot match are not read.** Matching every sentence took about 20 ms of CPU time with 1,000 open memories, and about 180 ms with 10,000 past versions, against the 10 ms of rule 10. SQLite now leaves out a memory when no version holds letters of two main words of the question (or of all, when there are fewer). Words with other letters than a to z are always read. The frozen rule still decides alone: a test compares both ways of reading, and the 150 development questions gave the same memories. Each memory is now matched once, inside the store, and only those that match are loaded. With ordinary sentences it takes about 1 ms of CPU time for the present and 9.7 ms for a question about the past that matches 101 memories, down from 19.9 ms (p95, optimized build, M4 Max, busy Mac, 2026-12-19). The audit measured 18 ms (p95) for one that matches 121 memories, at low priority on a busy Mac. So the 10 ms is shown only for a question about the past that matches about 100 of 11,000 sentences, at normal priority on an M4 Max, and it is not shown beyond that. Neither number settles rule 10: the measurement on a quiet Mac does (task 1.12). The limit is judged on ordinary questions like these. **A named exception** is a question whose words are in almost every memory: 16 ms for the present and 168 ms for the past. It runs off the main thread, so nothing on screen waits. All of this was measured on an M4 Max, and the limit must also hold on a base Mac before Memory is on there. Another exception is one with more than 200 main words, such as a long pasted text, for which every memory is read: SQLite refuses an expression with about a thousand parts. There the rule itself takes the time, about 0.3 s for 400 main words and 0.9 s for 1,000 with 1,000 open memories (optimized, busy Mac).
- **A question about the past** names a time, asks for earlier versions, or uses a word such as "was", "before" or "changed". Others read only open memories.
- **The day asked about.** For a day, or a period that Ask could read, versions that cannot have been true then are left out, and one that is only possible says "unknown for the time asked about". Ask reads no single time from a month beside other words ("Who led it in October?"), so each version comes with its dates and no claim.
- **"As of" questions** get no facts, since the answer may use only what the library held then.
- **Only a message or dictation that is nothing but the request,** or a dictation that says only the remembered words, is hidden from search while its memory exists. One that says more stays, so after a correction it can still show the old words, with its date.
- **An answer that is being written** when a preference it read is forgotten stops, and its text is erased, because it could repeat the preference at its end. Finished answers are cleared only when they repeat the words (D6).
- **Typing before words that a draft already had** kept no mark for what came after the cursor, because AppKit reports the rest as changed when the text was set as a whole. The field now sees that only the key's own character is new.
- **Known gap: irregular verbs.** "led" does not match "leads". "Who led Harbor in October?" finds nothing when the memory says "Cameron leads Harbor", and works with a second shared word, such as "Harbor project". No verbs are added. Finding facts by meaning is planned instead (`add-memory-search-by-meaning` in `tasks.md`).

**Settled while building the screens (1.10):**

- **The empty page also says what Memory keeps and where,** since that is where someone first asks.
- **Undo on the Ask card after Replace** takes both changes back: the new memory and the end of the old one. In the Memory section each has its own Undo. Replace ends the old one where the new one starts, or by today when that is before its own start.
- **Return never answers a question that was not there when it was pressed.** Replace is not the default button, and "Did this change, or was it wrong?" has no answer chosen. Save works after the owner picks one. Escape on Replace is Keep Both, which changes nothing.
- **A Replace or an Undo that fails** says that the memory changed, never that the new one was not saved, and the card shows the old sentence as it is now.
- **An open page** is read again after any change to a note, call, dictation or chat, at most twice a second. A source in Trash has no Open.
- **A start or an end that nobody named** is a day on which it was so: "Already true on November 12." "True by" reads like a deadline, to a model as well as to a person. The page and the prompt use one function (`AskMemory.dates`), and only the prompt always names the year.
- **With Use memory off** the reply says "Halo saves this only while Use memory is on." and its card offers Turn On. Turning it on saves nothing by itself: the card then has Save. Forget, Edit… and New Memory still work, since the list is the owner's.
- **Two deletions in Ask have the same line and box** without a sheet: the box is in the card under the message, or in the notice above the composer. Delete waits until the count was read.
- **Forget Source is now Halo's own sheet** and no longer a system alert, so it can hold the box. When the source changed meanwhile it asks again with the new numbers.
- **The page says what the word lists cannot do** (D2): "Halo refuses passwords and card numbers, and asks before it keeps a private fact. It can miss one."
- **A sentence that is too long** is never offered Turn On, since it could not be saved after that either. The card offers Edit….
- **Keep is a ticked box,** "Delete them too", beside the sentence that counts them. Unticked, Halo keeps them first, also when the items only move to Trash. When that fails, nothing is deleted. When the count cannot be read, the question says so.
- **Forget All Memories** does not name each place that holds the words. It says that other notes, calls, dictations and messages that say the same or said it before stay.
- **After a kept dictation,** Forget drops the app's copies of it in RAM and reads the lists again, as for an erased one.
- **Meetings move to Trash** from their own page, so they say it in a toast. A shorter keeping time does not ask, because facts stay when an item reaches its end (D6).
- **The switch is kept as `ask.usesMemory`.** Reset Settings turns it on again. It is drawn only when a model passed (`MemoryOffer.models`).

**Word lookup on the development set** (no model, all 195 memories in one library, one run on 2026-12-19; a first count for 1.11, not a measurement). A memory of the question was found for 8 of 10 current, 8 of 10 changed, 9 of 10 past and 10 of 10 two-step questions; both facts of a two-step question for 2 of 10. Of 60 ordinary questions, 9 got a fact that does not help.

## Where the review was not followed to the letter

- **Point 5, sources of a preference.** The review allows `typed` and `ask`. The trigger also allows a first-party `dictation`. Without that row, a preference told by voice would lose its link to the dictation when its chat is deleted, and Forget could no longer offer to erase it. Words selected from a dictation are still `taken`, and can only be a fact.
- **Point 7, an `edited` value.** It is not stored. An edit is visible as a new version. If it replaced `taken`, an edited call fact would lose the mark that decides what happens when the call is deleted. `suggested` comes with the change that needs it.
- **Second pass B4, the audio path.** Taken as written. No record of the request is kept: one transaction erases, so there is nothing to resume (D6).
- **Second pass D3, 24 and 32 GB.** The review names only 16 and 48 GB. The tiers between follow the 16 GB rule until their delay is measured.

## Risks

| Risk | Answer |
|---|---|
| Memory does not beat search | It stays hidden, and v44 stays a set of empty tables |
| The true gain is small | A memory with half the gain passes about 4 times in 10. Report every type. The owner may accept a lower bar in writing. The rules on planted orders and stale values do not move |
| A private fact passes the word lists | Only the owner can save it, it is visible in one list, and Forget erases it |
| Forget misses a copy added by a later feature | The scan reads every table and file, not a list of known ones |
| Origin tracking breaks with an input method or a macOS update | Unknown origin gives only a fact, and a preference can always be typed again in Memory. It fails toward less trust |
| 100 tokens of preferences are too few | Halo says when the limit is reached. A larger limit needs a new measurement |
| Forgetting one old fact clears many answers | The question gives the number first |
| Forget takes seconds in a library with long, often edited notes that many cards quote, and a save waits behind it | The cost is the versions' length times the cards that look cut: 4.2 s for 1,000 versions of a 14,000-character note with 200 cards, 5.6 s for 200 notes of 51 versions (D6). Nothing is half done meanwhile. Reading outside the write would need the same reading again when the write begins, so it stays a named limit, to look at again if a real library shows it |

## Owner decisions

| | Question | Default used here |
|---|---|---|
| O1 | May Halo keep a health fact you tell it about yourself, such as an allergy? | Yes, after you press Save on the card. Never suggested. Somebody else's health also waits for Save, and the card says why (1.10f) |
| O2 | Is memory on once it passes? | On, because it holds only what you told it |
| O3 | Are suggestions on when that later change ships? | Off until you turn them on |
| O4 | Does a fact taken from a call go when you delete the call? | Yes by default, with Keep in the question |
| O5 | Does Forget also clear old answers? | For a fact, yes, with the number shown first. For a preference, only answers that repeat its words |
