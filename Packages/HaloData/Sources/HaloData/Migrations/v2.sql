ALTER TABLE note ADD COLUMN trashed_at TEXT;
ALTER TABLE note ADD COLUMN current_version_id TEXT;
CREATE INDEX note_trashed_at ON note (trashed_at);

CREATE TABLE change_set (
  id TEXT PRIMARY KEY NOT NULL,
  seq INTEGER NOT NULL UNIQUE,
  created_at TEXT NOT NULL,
  author TEXT NOT NULL CHECK (author IN ('owner', 'agent')),
  turn_id TEXT,
  message_key TEXT NOT NULL,
  message_refs TEXT NOT NULL,
  undo_state TEXT NOT NULL CHECK (undo_state IN ('available', 'expired', 'tombstone', 'undone')),
  pin_until TEXT
);

CREATE TABLE change_field (
  id TEXT PRIMARY KEY NOT NULL,
  change_set_id TEXT NOT NULL REFERENCES change_set(id),
  object_kind TEXT NOT NULL,
  object_id TEXT NOT NULL,
  field_name TEXT NOT NULL,
  before_version_id TEXT,
  after_version_id TEXT,
  before_value TEXT,
  after_value TEXT
);

CREATE TABLE section_blob (
  hash TEXT PRIMARY KEY NOT NULL,
  compressed BLOB NOT NULL,
  stored_bytes INTEGER NOT NULL,
  ref_count INTEGER NOT NULL CHECK (ref_count > 0)
);

CREATE TABLE note_version (
  id TEXT PRIMARY KEY NOT NULL,
  note_id TEXT NOT NULL REFERENCES note(id) ON DELETE CASCADE,
  created_at TEXT NOT NULL,
  taint_runs TEXT NOT NULL
);

CREATE TABLE note_version_section (
  version_id TEXT NOT NULL REFERENCES note_version(id) ON DELETE CASCADE,
  note_id TEXT NOT NULL,
  ordinal INTEGER NOT NULL,
  section_hash TEXT NOT NULL,
  PRIMARY KEY (version_id, ordinal)
);

CREATE TABLE section_seen (
  note_id TEXT NOT NULL,
  section_hash TEXT NOT NULL,
  first_written_at TEXT NOT NULL,
  PRIMARY KEY (note_id, section_hash)
);

CREATE INDEX change_set_turn ON change_set (turn_id, seq);
CREATE INDEX change_field_set ON change_field (change_set_id);
CREATE INDEX change_field_object ON change_field (object_kind, object_id);
CREATE INDEX note_version_note ON note_version (note_id, created_at, id);
CREATE INDEX note_version_section_hash ON note_version_section (section_hash);

CREATE TRIGGER note_version_section_ad
AFTER DELETE ON note_version_section
BEGIN
  UPDATE section_blob
  SET ref_count = ref_count - 1
  WHERE hash = old.section_hash AND ref_count > 1;
  DELETE FROM section_blob
  WHERE hash = old.section_hash
    AND NOT EXISTS (
      SELECT 1 FROM note_version_section WHERE section_hash = old.section_hash
    );
  DELETE FROM section_seen
  WHERE note_id = old.note_id
    AND section_hash = old.section_hash
    AND NOT EXISTS (
      SELECT 1 FROM note_version_section
      WHERE note_id = old.note_id AND section_hash = old.section_hash
    );
END;

CREATE TRIGGER note_journal_ad
AFTER DELETE ON note
BEGIN
  UPDATE change_field
  SET before_value = NULL, after_value = NULL
  WHERE object_kind = 'note' AND object_id = old.id;
  UPDATE change_set
  SET undo_state = 'tombstone'
  WHERE id IN (
    SELECT change_set_id FROM change_field
    WHERE object_kind = 'note' AND object_id = old.id
  );
END;
