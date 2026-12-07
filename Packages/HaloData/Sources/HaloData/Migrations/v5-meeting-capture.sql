-- meeting capture (add-meeting-capture D6)
ALTER TABLE meeting ADD COLUMN state TEXT NOT NULL DEFAULT 'done'
  CHECK (state IN ('recording', 'paused', 'processing', 'done', 'interrupted', 'failed'));
ALTER TABLE meeting ADD COLUMN source_app TEXT;
ALTER TABLE meeting ADD COLUMN in_person INTEGER NOT NULL DEFAULT 0 CHECK (in_person IN (0, 1));
ALTER TABLE meeting ADD COLUMN calendar_series_key TEXT;
ALTER TABLE meeting ADD COLUMN occurrence_date TEXT;
ALTER TABLE meeting ADD COLUMN others_captured TEXT NOT NULL DEFAULT 'unknown'
  CHECK (others_captured IN ('yes', 'no', 'unknown'));
ALTER TABLE meeting ADD COLUMN auto_stop_reason TEXT;
ALTER TABLE meeting ADD COLUMN trashed_at TEXT;
ALTER TABLE meeting ADD COLUMN language TEXT;
ALTER TABLE meeting ADD COLUMN duration_ms INTEGER;
ALTER TABLE meeting ADD COLUMN final_engine TEXT;
ALTER TABLE meeting ADD COLUMN final_ms INTEGER;
ALTER TABLE meeting ADD COLUMN final_stopped_ms INTEGER;
ALTER TABLE meeting ADD COLUMN speaker_others TEXT;
ALTER TABLE recording ADD COLUMN track TEXT CHECK (track IS NULL OR track IN ('me', 'others'));
ALTER TABLE recording ADD COLUMN start_offset_ms INTEGER NOT NULL DEFAULT 0;

CREATE TABLE meeting_span (
  id TEXT PRIMARY KEY NOT NULL,
  meeting_id TEXT NOT NULL REFERENCES meeting(id) ON DELETE CASCADE,
  track TEXT CHECK (track IS NULL OR track IN ('me', 'others')),
  start_ms INTEGER NOT NULL,
  end_ms INTEGER NOT NULL,
  reason TEXT NOT NULL CHECK (
    reason IN ('rebuild', 'stall', 'paused', 'dictation', 'othersUnavailable', 'speakers', 'bleedGate'))
);

CREATE TABLE transcript_segment (
  id TEXT PRIMARY KEY NOT NULL,
  meeting_id TEXT NOT NULL REFERENCES meeting(id) ON DELETE CASCADE,
  track TEXT NOT NULL CHECK (track IN ('me', 'others')),
  pass TEXT NOT NULL CHECK (pass IN ('live', 'final')),
  start_ms INTEGER NOT NULL,
  end_ms INTEGER NOT NULL,
  text TEXT NOT NULL,
  taint TEXT NOT NULL CHECK (taint IN ('first-party', 'mixed')),
  gated INTEGER NOT NULL DEFAULT 0 CHECK (gated IN (0, 1))
);

CREATE INDEX transcript_segment_meeting ON transcript_segment (meeting_id, pass, start_ms);
CREATE INDEX meeting_span_meeting ON meeting_span (meeting_id, start_ms);
CREATE INDEX meeting_trashed_at ON meeting (trashed_at);

CREATE VIRTUAL TABLE transcript_fts USING fts5(
  text,
  content='transcript_segment',
  content_rowid='rowid',
  tokenize='unicode61'
);

INSERT INTO transcript_fts(transcript_fts, rank) VALUES('secure-delete', 1);

CREATE TRIGGER transcript_fts_insert AFTER INSERT ON transcript_segment BEGIN
  INSERT INTO transcript_fts(rowid, text) VALUES (new.rowid, new.text);
END;

CREATE TRIGGER transcript_fts_delete AFTER DELETE ON transcript_segment BEGIN
  INSERT INTO transcript_fts(transcript_fts, rowid, text) VALUES ('delete', old.rowid, old.text);
END;

CREATE TRIGGER transcript_fts_update AFTER UPDATE ON transcript_segment BEGIN
  INSERT INTO transcript_fts(transcript_fts, rowid, text) VALUES ('delete', old.rowid, old.text);
  INSERT INTO transcript_fts(rowid, text) VALUES (new.rowid, new.text);
END;

CREATE TRIGGER meeting_journal_ad
AFTER DELETE ON meeting
BEGIN
  UPDATE change_field
  SET before_value = NULL, after_value = NULL
  WHERE object_kind = 'meeting' AND object_id = old.id;
  UPDATE change_set
  SET undo_state = 'tombstone'
  WHERE id IN (
    SELECT change_set_id FROM change_field
    WHERE object_kind = 'meeting' AND object_id = old.id
  );
END;
