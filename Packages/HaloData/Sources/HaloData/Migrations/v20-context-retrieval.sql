-- Derived data only. Source visibility and scope are resolved at read time.
CREATE TABLE retrieval_chunk (
  id INTEGER PRIMARY KEY,
  kind TEXT NOT NULL CHECK (kind IN ('note','meeting')),
  source_id TEXT NOT NULL,
  revision TEXT NOT NULL,
  generation INTEGER NOT NULL CHECK (generation >= 0),
  ordinal INTEGER NOT NULL CHECK (ordinal >= 0),
  note_id TEXT REFERENCES note(id) ON DELETE CASCADE,
  meeting_id TEXT REFERENCES meeting(id) ON DELETE CASCADE,
  body TEXT NOT NULL CHECK (length(body) > 0),
  taint TEXT NOT NULL CHECK (taint IN ('first-party','mixed','third-party')),
  observed_at TEXT NOT NULL,
  valid_from TEXT NOT NULL,
  valid_until TEXT CHECK (valid_until > valid_from),
  CHECK ((kind = 'note' AND note_id IS source_id AND meeting_id IS NULL)
      OR (kind = 'meeting' AND meeting_id IS source_id AND note_id IS NULL)),
  FOREIGN KEY (note_id, revision) REFERENCES note_version(note_id, id) ON DELETE CASCADE
);
CREATE UNIQUE INDEX retrieval_source ON retrieval_chunk(kind, source_id, revision, generation, ordinal, valid_from);
CREATE INDEX retrieval_interval ON retrieval_chunk(valid_from, valid_until);
CREATE INDEX retrieval_note ON retrieval_chunk(note_id, revision);
CREATE INDEX retrieval_meeting ON retrieval_chunk(meeting_id);

-- Block identifiers are historical anchors and may outlive a transcript remap.
CREATE TABLE retrieval_span (
  chunk_id INTEGER NOT NULL REFERENCES retrieval_chunk(id) ON DELETE CASCADE,
  window_start INTEGER NOT NULL CHECK (window_start >= 0),
  source_start INTEGER NOT NULL CHECK (source_start >= 0),
  utf16_length INTEGER NOT NULL CHECK (utf16_length > 0),
  section_ordinal INTEGER CHECK (section_ordinal >= 0),
  section_hash TEXT,
  block_id TEXT,
  track TEXT CHECK (track IN ('me','others')),
  provenance BLOB NOT NULL,
  start_at TEXT NOT NULL,
  end_at TEXT CHECK (end_at > start_at), -- NULL denotes a point
  CHECK ((section_ordinal IS NOT NULL AND section_hash IS NOT NULL AND block_id IS NULL AND track IS NULL)
      OR (section_ordinal IS NULL AND section_hash IS NULL AND block_id IS NOT NULL AND track IS NOT NULL)),
  PRIMARY KEY (chunk_id, window_start)
);
CREATE INDEX retrieval_span_time ON retrieval_span(start_at, end_at);

CREATE VIRTUAL TABLE retrieval_fts USING fts5(body, content='retrieval_chunk', content_rowid='id');
INSERT INTO retrieval_fts(retrieval_fts, rank) VALUES ('secure-delete', 1);
CREATE TRIGGER retrieval_insert AFTER INSERT ON retrieval_chunk BEGIN
  INSERT INTO retrieval_fts(rowid, body) VALUES (new.id, new.body);
END;
CREATE TRIGGER retrieval_delete AFTER DELETE ON retrieval_chunk BEGIN
  INSERT INTO retrieval_fts(retrieval_fts, rowid, body) VALUES ('delete', old.id, old.body);
END;
CREATE TRIGGER retrieval_update AFTER UPDATE OF body ON retrieval_chunk BEGIN
  INSERT INTO retrieval_fts(retrieval_fts, rowid, body) VALUES ('delete', old.id, old.body);
  INSERT INTO retrieval_fts(rowid, body) VALUES (new.id, new.body);
END;

CREATE TABLE retrieval_vector (
  chunk_id INTEGER PRIMARY KEY REFERENCES retrieval_chunk(id) ON DELETE CASCADE,
  model_id TEXT NOT NULL,
  revision TEXT NOT NULL,
  library_version TEXT NOT NULL,
  dimensions INTEGER NOT NULL CHECK (dimensions > 0),
  prefix_scheme TEXT NOT NULL,
  embedding BLOB NOT NULL CHECK (typeof(embedding) = 'blob' AND length(embedding) = 4 * dimensions)
);
CREATE TRIGGER retrieval_current BEFORE INSERT ON retrieval_vector
WHEN (SELECT valid_until FROM retrieval_chunk WHERE id = new.chunk_id) IS NOT NULL BEGIN
  SELECT RAISE(ABORT, 'historical chunk');
END;
CREATE TRIGGER retrieval_vector_owner BEFORE UPDATE OF chunk_id ON retrieval_vector
WHEN old.chunk_id <> new.chunk_id BEGIN
  SELECT RAISE(ABORT, 'immutable vector owner');
END;
CREATE TRIGGER retrieval_invalidate AFTER UPDATE ON retrieval_chunk BEGIN
  DELETE FROM retrieval_vector WHERE chunk_id = old.id;
END;

CREATE TABLE retrieval_work (
  kind TEXT NOT NULL CHECK (kind IN ('note','meeting')),
  source_id TEXT NOT NULL,
  revision TEXT NOT NULL,
  generation INTEGER NOT NULL CHECK (generation >= 0),
  operation TEXT NOT NULL CHECK (operation IN ('project','embed','purge')),
  queued_at TEXT NOT NULL,
  PRIMARY KEY (kind, source_id, revision, generation, operation)
);
CREATE INDEX retrieval_pending ON retrieval_work(operation, queued_at);
