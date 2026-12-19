-- Vectors for search by meaning. Nothing wrote v20's one-vector-per-chunk table, so it has no rows to keep.
DROP TRIGGER retrieval_invalidate;
DROP TABLE retrieval_vector;

-- The one model whose vectors are stored. No row means search by meaning is off.
CREATE TABLE semantic_space (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  identity TEXT NOT NULL,
  dimensions INTEGER NOT NULL CHECK (dimensions > 0)
) STRICT;

-- A passage is a UTF-16 range of an open chunk's body or of a dictation's displayed text. The text is not copied.
-- An owner with no row is still to be indexed, so there is no separate queue.
CREATE TABLE semantic_passage (
  id INTEGER PRIMARY KEY,
  space_id INTEGER NOT NULL DEFAULT 1 REFERENCES semantic_space(id) ON DELETE CASCADE,
  chunk_id INTEGER REFERENCES retrieval_chunk(id) ON DELETE CASCADE,
  dictation_id TEXT REFERENCES dictation(id) ON DELETE CASCADE,
  start_offset INTEGER NOT NULL CHECK (start_offset >= 0),
  utf16_length INTEGER NOT NULL CHECK (utf16_length >= 0),
  embedding BLOB NOT NULL, -- one signed byte per dimension
  CHECK ((chunk_id IS NULL) <> (dictation_id IS NULL))
) STRICT;
CREATE UNIQUE INDEX semantic_passage_chunk ON semantic_passage(chunk_id, start_offset) WHERE chunk_id IS NOT NULL;
CREATE UNIQUE INDEX semantic_passage_dictation ON semantic_passage(dictation_id, start_offset)
  WHERE dictation_id IS NOT NULL;
CREATE INDEX semantic_passage_space ON semantic_passage(space_id);
CREATE INDEX retrieval_chunk_open ON retrieval_chunk(id) WHERE valid_until IS NULL;

CREATE TRIGGER semantic_passage_check BEFORE INSERT ON semantic_passage
WHEN length(new.embedding) IS NOT (SELECT dimensions FROM semantic_space WHERE id = new.space_id)
  OR (SELECT valid_until FROM retrieval_chunk WHERE id = new.chunk_id) IS NOT NULL BEGIN
  SELECT RAISE(ABORT, 'invalid passage');
END;
CREATE TRIGGER semantic_passage_immutable BEFORE UPDATE ON semantic_passage BEGIN
  SELECT RAISE(ABORT, 'immutable passage');
END;

-- A changed source loses its vectors in the same transaction and becomes work again.
CREATE TRIGGER semantic_chunk_changed AFTER UPDATE ON retrieval_chunk BEGIN
  DELETE FROM semantic_passage WHERE chunk_id = new.id;
END;
CREATE TRIGGER semantic_dictation_changed
AFTER UPDATE OF raw_text, cleaned_text, corrected_text, ai_edit_undone, state ON dictation BEGIN
  DELETE FROM semantic_passage WHERE dictation_id = new.id;
END;
-- The title is part of what is embedded.
CREATE TRIGGER semantic_note_titled AFTER UPDATE OF title ON note WHEN old.title IS NOT new.title BEGIN
  DELETE FROM semantic_passage WHERE chunk_id IN (SELECT id FROM retrieval_chunk WHERE note_id = new.id);
END;
CREATE TRIGGER semantic_meeting_titled AFTER UPDATE OF title ON meeting WHEN old.title IS NOT new.title BEGIN
  DELETE FROM semantic_passage WHERE chunk_id IN (SELECT id FROM retrieval_chunk WHERE meeting_id = new.id);
END;

-- The days Ask read from a question ("2026-03-08/2026-03-08"), with "/other" when it had to look at other dates.
ALTER TABLE ask_reply ADD COLUMN evidence_dates TEXT;
