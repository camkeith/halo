-- add-agent-memory: one sentence per memory version, its sources, which replies read it, and where the words of a sent
-- message came from.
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

-- Chats branched before this version. A branch is younger than its own first message, and its messages repeat the words,
-- the time and the order of an older chat from the start. Nothing less counts as a copy. Two chats can start alike in the
-- same second, and then nothing shows which of them was branched, so nothing is linked. Chats that are copies of each
-- other count as one. The + keeps SQLite from trying every chat against every other.
WITH RECURSIVE start(copy,original) AS MATERIALIZED (
  SELECT c.id,o.id FROM ask_version c
    JOIN ask_turn ct ON ct.id=c.turn_id AND ct.parent_version_id IS NULL
    JOIN ask_conversation chat ON chat.id=ct.conversation_id AND chat.created_at>c.sent_at
    JOIN ask_version o ON o.sent_at=c.sent_at AND o.text=c.text AND o.rowid<c.rowid
    JOIN ask_turn ot ON ot.id=o.turn_id AND +ot.parent_version_id IS NULL AND ot.conversation_id<>ct.conversation_id
), pair(copy,original) AS (
  SELECT copy,original FROM start WHERE copy IN (
    SELECT copy FROM start WHERE original NOT IN (SELECT copy FROM start) GROUP BY copy HAVING count(*)=1)
  UNION
  SELECT c.id,o.id FROM pair
    JOIN ask_turn ct ON ct.parent_version_id=pair.copy JOIN ask_version c ON c.turn_id=ct.id
    JOIN ask_turn ot ON ot.parent_version_id=pair.original
    JOIN ask_version o ON o.turn_id=ot.id AND o.sent_at=c.sent_at AND o.text=c.text AND o.rowid<c.rowid
)
UPDATE ask_version SET copied_from=first.original FROM (
  SELECT copy,original FROM pair WHERE original NOT IN (SELECT copy FROM pair) GROUP BY copy HAVING count(*)=1
) AS first WHERE first.copy=ask_version.id;

ALTER TABLE ask_reply ADD COLUMN erased_for TEXT CHECK(erased_for IN ('memory'));
-- An earlier version that said something forgotten and that the owner kept: Ask reads it no more.
ALTER TABLE note_version ADD COLUMN kept_from_ask INTEGER NOT NULL DEFAULT 0 CHECK(kept_from_ask IN (0,1));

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
