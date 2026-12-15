-- add-notes-editor: graph core, attachments, aliases, properties, daily notes, templates
ALTER TABLE note ADD COLUMN title_key TEXT;
ALTER TABLE note ADD COLUMN daily_date TEXT;
ALTER TABLE note ADD COLUMN is_template INTEGER NOT NULL DEFAULT 0;
ALTER TABLE note ADD COLUMN indexed_at TEXT;
CREATE UNIQUE INDEX note_daily_date ON note (daily_date) WHERE daily_date IS NOT NULL;
CREATE INDEX note_title_key ON note (title_key);

CREATE TABLE note_alias (
  note_id TEXT NOT NULL REFERENCES note(id) ON DELETE CASCADE,
  alias TEXT NOT NULL,
  alias_key TEXT NOT NULL,
  PRIMARY KEY (note_id, alias_key)
) WITHOUT ROWID;
CREATE INDEX note_alias_key ON note_alias (alias_key);

CREATE TABLE note_property (
  note_id TEXT NOT NULL REFERENCES note(id) ON DELETE CASCADE,
  name_key TEXT NOT NULL,
  PRIMARY KEY (note_id, name_key)
) WITHOUT ROWID;

CREATE TABLE property_type (
  name_key TEXT PRIMARY KEY NOT NULL,
  name TEXT NOT NULL,
  type TEXT NOT NULL CHECK (type IN ('text', 'list', 'number', 'checkbox', 'date', 'link'))
);

CREATE TABLE graph_node (
  key TEXT PRIMARY KEY NOT NULL,
  kind TEXT NOT NULL,
  note_id TEXT REFERENCES note(id) ON DELETE CASCADE,
  label TEXT,
  created_at TEXT NOT NULL
);

CREATE TABLE edge (
  id TEXT PRIMARY KEY NOT NULL,
  src_key TEXT NOT NULL,
  dst_key TEXT,
  literal TEXT,
  dst_text TEXT,
  dst_text_key TEXT,
  type TEXT NOT NULL,
  layer TEXT NOT NULL CHECK (layer IN ('A', 'B', 'C', 'D', 'E')),
  valid_from TEXT,
  valid_from_zone TEXT,
  valid_from_phrase TEXT,
  valid_to TEXT,
  valid_to_zone TEXT,
  valid_to_phrase TEXT,
  recorded_at TEXT NOT NULL,
  expired_at TEXT,
  status TEXT NOT NULL CHECK (status IN ('accepted', 'suggested', 'superseded', 'ended')),
  confidence REAL NOT NULL DEFAULT 1.0,
  author TEXT NOT NULL CHECK (author IN ('owner', 'agent', 'system')),
  change_set_id TEXT,
  scope_key TEXT,
  CHECK ((dst_key IS NULL) <> (literal IS NULL))
);
CREATE INDEX edge_src ON edge (src_key, expired_at);
CREATE INDEX edge_dst ON edge (dst_key, expired_at);

CREATE TABLE edge_evidence (
  id TEXT PRIMARY KEY NOT NULL,
  edge_id TEXT NOT NULL REFERENCES edge(id) ON DELETE CASCADE,
  episode_kind TEXT NOT NULL,
  episode_id TEXT NOT NULL,
  chunk_id TEXT,
  span_start INTEGER,
  span_end INTEGER,
  anchor TEXT,
  observed_at TEXT NOT NULL,
  quote_hash TEXT,
  taint TEXT NOT NULL CHECK (taint IN ('first-party', 'mixed', 'third-party'))
);
CREATE INDEX edge_evidence_edge ON edge_evidence (edge_id);
CREATE INDEX edge_evidence_episode ON edge_evidence (episode_kind, episode_id);

CREATE TABLE attachment (
  id TEXT PRIMARY KEY NOT NULL,
  note_id TEXT NOT NULL REFERENCES note(id),
  name TEXT NOT NULL,
  name_key TEXT NOT NULL UNIQUE,
  content_type TEXT NOT NULL,
  byte_count INTEGER NOT NULL,
  sha256 TEXT NOT NULL,
  file_key BLOB NOT NULL,
  relative_path TEXT NOT NULL,
  taint TEXT NOT NULL CHECK (taint IN ('first-party', 'mixed', 'third-party')),
  created_at TEXT NOT NULL
);
CREATE INDEX attachment_note ON attachment (note_id);

DROP TRIGGER note_fts_update;
CREATE TRIGGER note_fts_update AFTER UPDATE OF title, body ON note BEGIN
  INSERT INTO note_fts(note_fts, rowid, title, body)
  VALUES ('delete', old.rowid, old.title, old.body);
  INSERT INTO note_fts(rowid, title, body) VALUES (new.rowid, new.title, new.body);
END;
